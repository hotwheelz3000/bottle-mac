import AppKit
import Foundation
import Observation

/// One Windows environment (a Wine prefix) in ~/Library/Application Support/Bottle/Bottles.
struct WineBottle: Identifiable, Hashable {
    let name: String
    let url: URL
    var id: String { name }
    var driveC: URL { url.appendingPathComponent("drive_c", isDirectory: true) }
    var configFile: URL { url.appendingPathComponent("bottle.json") }
}

/// A Windows program the user added to a bottle.
struct GameEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var path: String
    var arguments: String
}

/// What's installed in a bottle, saved as bottle.json inside it.
struct BottleConfig: Codable, Equatable {
    var games: [GameEntry] = []
    var vcRuntimes = false
    /// DXVK DLL names installed (e.g. d3d11, dxgi). Empty when DXVK isn't installed.
    var dxvk: [String] = []
}

/// Downloads Wine (Gcenx's macOS builds), creates bottles, installs runtimes and runs games.
@MainActor
@Observable
final class WineManager {
    enum WineState: Equatable {
        case missing
        case downloading(Double)
        case installing
        case ready(String)
        case failed(String)
    }

    var state: WineState = .missing
    var bottles: [WineBottle] = []
    var configs: [String: BottleConfig] = [:]
    var log: [String] = []
    var busyBottles: Set<String> = []
    /// Shown next to a bottle while something is downloading or installing in it.
    var tasks: [String: String] = [:]

    let baseDir: URL
    var runtimeDir: URL { baseDir.appendingPathComponent("Runtime", isDirectory: true) }
    var bottlesDir: URL { baseDir.appendingPathComponent("Bottles", isDirectory: true) }
    private var versionFile: URL { runtimeDir.appendingPathComponent("version.txt") }
    private var pathFile: URL { runtimeDir.appendingPathComponent("wine-path.txt") }

    init() {
        let fileManager = FileManager.default
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        baseDir = support.appendingPathComponent("Bottle", isDirectory: true)
        try? fileManager.createDirectory(at: bottlesDir, withIntermediateDirectories: true)
        refresh()
    }

    var wineReady: Bool {
        if case .ready = state { return true }
        return false
    }

    // MARK: - State

    func refresh() {
        if wineBinary() != nil {
            let version = (try? String(contentsOf: versionFile, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
            state = .ready(version)
        } else if case .ready = state {
            state = .missing
        }
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: bottlesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        bottles = folders
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map { WineBottle(name: $0.lastPathComponent, url: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        var loaded: [String: BottleConfig] = [:]
        for bottle in bottles {
            if let data = try? Data(contentsOf: bottle.configFile),
               let config = try? JSONDecoder().decode(BottleConfig.self, from: data) {
                loaded[bottle.name] = config
            } else {
                loaded[bottle.name] = BottleConfig()
            }
        }
        configs = loaded
    }

    func config(for bottle: WineBottle) -> BottleConfig {
        configs[bottle.name] ?? BottleConfig()
    }

    private func save(_ config: BottleConfig, for bottle: WineBottle) {
        configs[bottle.name] = config
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(config).write(to: bottle.configFile, options: .atomic)
        } catch {
            append("Couldn't save \(bottle.name) settings: \(error.localizedDescription)")
        }
    }

    /// The `wine` program inside the downloaded runtime. The path is found once and remembered.
    func wineBinary() -> URL? {
        let fileManager = FileManager.default
        if let saved = try? String(contentsOf: pathFile, encoding: .utf8) {
            let path = saved.trimmingCharacters(in: .whitespacesAndNewlines)
            if fileManager.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        guard fileManager.fileExists(atPath: runtimeDir.path),
              let walker = fileManager.enumerator(at: runtimeDir, includingPropertiesForKeys: nil)
        else { return nil }
        for case let url as URL in walker where url.path.hasSuffix("/bin/wine") {
            if fileManager.isExecutableFile(atPath: url.path) {
                try? url.path.write(to: pathFile, atomically: true, encoding: .utf8)
                return url
            }
        }
        return nil
    }

    // MARK: - GitHub releases

    private struct Release: Decodable {
        let tagName: String
        let prerelease: Bool
        let assets: [Asset]
    }

    private struct Asset: Decodable {
        let name: String
        let browserDownloadUrl: URL
    }

    private func releases(of repo: String) async throws -> [Release] {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=15") else {
            throw BottleError("Bad releases address for \(repo)")
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw BottleError("GitHub answered \(http.statusCode) when asked for \(repo) releases")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([Release].self, from: data)
    }

    /// Wine: the Intel/universal tarball from the newest Gcenx release; stable, then devel, then staging.
    private func wineAsset() async throws -> (tag: String, asset: Asset) {
        guard let release = try await releases(of: "Gcenx/macOS_Wine_builds").first(where: { !$0.prerelease }) else {
            throw BottleError("No Wine release found")
        }
        let tarballs = release.assets.filter { $0.name.hasSuffix(".tar.xz") }
        let preferred = tarballs.filter { $0.name.contains("osx") }
        let pool = preferred.isEmpty ? tarballs : preferred
        for flavour in ["stable", "devel", "staging"] {
            if let match = pool.first(where: { $0.name.contains(flavour) }) {
                return (release.tagName, match)
            }
        }
        guard let first = pool.first else { throw BottleError("No Wine download in release \(release.tagName)") }
        return (release.tagName, first)
    }

    /// DXVK for macOS. "repack" releases drop dxgi.dll (they rely on CrossOver's patched Wine), so skip them.
    private func dxvkAsset() async throws -> (tag: String, asset: Asset) {
        let all = try await releases(of: "Gcenx/DXVK-macOS")
        for release in all where !release.prerelease && !release.tagName.contains("repack") {
            let archives = release.assets.filter { $0.name.hasSuffix(".tar.gz") || $0.name.hasSuffix(".tar.xz") }
            if let plain = archives.first(where: { !$0.name.contains("async") }) ?? archives.first {
                return (release.tagName, plain)
            }
        }
        throw BottleError("No DXVK download found")
    }

    // MARK: - Downloading Wine

    func downloadWine() async {
        state = .downloading(0)
        do {
            let (tag, asset) = try await wineAsset()
            append("Downloading \(asset.name) (Wine \(tag))")
            let downloader = Downloader { [weak self] fraction in
                Task { @MainActor in
                    if case .downloading = self?.state { self?.state = .downloading(fraction) }
                }
            }
            let archive = try await downloader.fetch(asset.browserDownloadUrl, suffix: ".tar.xz")
            state = .installing
            append("Unpacking...")
            let fileManager = FileManager.default
            try? fileManager.removeItem(at: runtimeDir)
            try fileManager.createDirectory(at: runtimeDir, withIntermediateDirectories: true)
            let code = try await unpack(archive, into: runtimeDir)
            try? fileManager.removeItem(at: archive)
            guard code == 0 else { throw BottleError("Unpacking failed (tar exit code \(code))") }
            guard wineBinary() != nil else { throw BottleError("Unpacked, but no wine program was found inside") }
            try tag.write(to: versionFile, atomically: true, encoding: .utf8)
            append("Wine \(tag) installed")
            refresh()
        } catch {
            state = .failed(error.localizedDescription)
            append("Error: \(error.localizedDescription)")
        }
    }

    private func unpack(_ archive: URL, into folder: URL) async throws -> Int32 {
        try await run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xf", archive.path, "-C", folder.path], env: [:], quiet: true)
    }

    // MARK: - Bottles

    private func environment(for bottle: WineBottle) -> [String: String] {
        // winemenubuilder off: stops Wine adding Windows shortcuts to the Mac's menus and Dock.
        var overrides = ["winemenubuilder.exe=d"]
        let dxvk = config(for: bottle).dxvk
        if !dxvk.isEmpty {
            overrides.append(dxvk.joined(separator: ",") + "=n,b")
        }
        return [
            "WINEPREFIX": bottle.url.path,
            "WINEDEBUG": "-all",
            "WINEDLLOVERRIDES": overrides.joined(separator: ";"),
        ]
    }

    func createBottle(named raw: String) async {
        let name = String(raw.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || " -_".unicodeScalars.contains($0)
        }).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { append("Give the bottle a name (letters, numbers, spaces, - or _)"); return }
        guard let wine = wineBinary() else { append("Download Wine first"); return }
        let dir = bottlesDir.appendingPathComponent(name, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: dir.path) else {
            append("A bottle named \(name) already exists")
            return
        }
        let bottle = WineBottle(name: name, url: dir)
        busyBottles.insert(name)
        tasks[name] = "Creating..."
        append("Creating bottle \(name). The first one takes a minute...")
        do {
            let code = try await run(wine, ["wineboot", "--init"], env: environment(for: bottle))
            append(code == 0 ? "Bottle \(name) is ready" : "wineboot finished with code \(code)")
        } catch {
            append("Error: \(error.localizedDescription)")
        }
        busyBottles.remove(name)
        tasks[name] = nil
        refresh()
    }

    func openSettings(_ bottle: WineBottle) async {
        guard let wine = wineBinary() else { return }
        busyBottles.insert(bottle.name)
        append("Opening Wine settings for \(bottle.name)")
        _ = try? await run(wine, ["winecfg"], env: environment(for: bottle))
        busyBottles.remove(bottle.name)
    }

    func stop(_ bottle: WineBottle) async {
        guard let wine = wineBinary() else { return }
        let server = wine.deletingLastPathComponent().appendingPathComponent("wineserver")
        append("Stopping everything running in \(bottle.name)")
        _ = try? await run(server, ["-k"], env: environment(for: bottle))
        busyBottles.remove(bottle.name)
    }

    func openDriveC(_ bottle: WineBottle) {
        _ = NSWorkspace.shared.open(bottle.driveC)
    }

    func delete(_ bottle: WineBottle) {
        do {
            try FileManager.default.trashItem(at: bottle.url, resultingItemURL: nil)
            append("Moved \(bottle.name) to the Trash")
        } catch {
            append("Error: \(error.localizedDescription)")
        }
        refresh()
    }

    // MARK: - Runtimes

    /// Microsoft's Visual C++ 2015-2022 runtime, 64-bit and 32-bit, installed silently.
    func installVCRuntimes(_ bottle: WineBottle) async {
        guard let wine = wineBinary() else { return }
        let installers = [
            ("64-bit", "https://aka.ms/vs/17/release/vc_redist.x64.exe"),
            ("32-bit", "https://aka.ms/vs/17/release/vc_redist.x86.exe"),
        ]
        busyBottles.insert(bottle.name)
        var allGood = true
        for (label, address) in installers {
            guard let url = URL(string: address) else { continue }
            do {
                tasks[bottle.name] = "Downloading C++ runtime (\(label))..."
                append("Downloading Visual C++ runtime \(label)")
                let file = try await Downloader { _ in }.fetch(url, suffix: ".exe")
                tasks[bottle.name] = "Installing C++ runtime (\(label))..."
                append("Installing Visual C++ runtime \(label)")
                let code = try await run(wine, [file.path, "/install", "/quiet", "/norestart"], env: environment(for: bottle))
                try? FileManager.default.removeItem(at: file)
                // 0 = installed, 1638 = a newer version is already there, 3010 = restart wanted (not needed in Wine).
                if [0, 1638, 3010].contains(code) {
                    append("Visual C++ runtime \(label) installed")
                } else {
                    allGood = false
                    append("Visual C++ runtime \(label) installer finished with code \(code)")
                }
            } catch {
                allGood = false
                append("Error: \(error.localizedDescription)")
            }
        }
        if allGood {
            var settings = config(for: bottle)
            settings.vcRuntimes = true
            save(settings, for: bottle)
        }
        tasks[bottle.name] = nil
        busyBottles.remove(bottle.name)
    }

    /// DXVK for macOS: DirectX 10/11 through Vulkan (MoltenVK) and Metal.
    func installDXVK(_ bottle: WineBottle) async {
        busyBottles.insert(bottle.name)
        tasks[bottle.name] = "Downloading DXVK..."
        let fileManager = FileManager.default
        let work = fileManager.temporaryDirectory.appendingPathComponent("dxvk-" + UUID().uuidString)
        defer {
            try? fileManager.removeItem(at: work)
            tasks[bottle.name] = nil
            busyBottles.remove(bottle.name)
        }
        do {
            let (tag, asset) = try await dxvkAsset()
            append("Downloading \(asset.name) (DXVK \(tag))")
            let suffix = asset.name.hasSuffix(".tar.xz") ? ".tar.xz" : ".tar.gz"
            let archive = try await Downloader { _ in }.fetch(asset.browserDownloadUrl, suffix: suffix)
            tasks[bottle.name] = "Installing DXVK..."
            try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
            let code = try await unpack(archive, into: work)
            try? fileManager.removeItem(at: archive)
            guard code == 0 else { throw BottleError("Unpacking DXVK failed (tar exit code \(code))") }

            // x64 DLLs go to system32, x32 DLLs to syswow64 (Windows' folder for 32-bit DLLs).
            let windows = bottle.driveC.appendingPathComponent("windows", isDirectory: true)
            let targets = ["x64": "system32", "x32": "syswow64"]
            var installed = Set<String>()
            for dll in Self.dllFiles(in: work) {
                let arch = dll.deletingLastPathComponent().lastPathComponent
                guard let folder = targets[arch] else { continue }
                let destinationDir = windows.appendingPathComponent(folder, isDirectory: true)
                guard fileManager.fileExists(atPath: destinationDir.path) else { continue }
                let destination = destinationDir.appendingPathComponent(dll.lastPathComponent)
                try? fileManager.removeItem(at: destination)
                try fileManager.copyItem(at: dll, to: destination)
                installed.insert(dll.deletingPathExtension().lastPathComponent.lowercased())
            }
            guard !installed.isEmpty else { throw BottleError("No DXVK DLLs found in \(asset.name)") }
            var settings = config(for: bottle)
            settings.dxvk = installed.sorted()
            save(settings, for: bottle)
            append("DXVK \(tag) installed: \(settings.dxvk.joined(separator: ", "))")
        } catch {
            append("Error: \(error.localizedDescription)")
        }
    }

    /// Every .dll under `folder`. Kept synchronous: folder enumerators can't be iterated in async code.
    private nonisolated static func dllFiles(in folder: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else {
            return []
        }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension.lowercased() == "dll" }
    }

    // MARK: - Games

    func addGame(at url: URL, to bottle: WineBottle) {
        var settings = config(for: bottle)
        let name = url.deletingPathExtension().lastPathComponent
        settings.games.append(GameEntry(name: name, path: url.path, arguments: "-dx11"))
        save(settings, for: bottle)
        append("Added \(name) to \(bottle.name)")
    }

    func update(_ game: GameEntry, in bottle: WineBottle) {
        var settings = config(for: bottle)
        guard let index = settings.games.firstIndex(where: { $0.id == game.id }) else { return }
        settings.games[index] = game
        save(settings, for: bottle)
    }

    func remove(_ game: GameEntry, from bottle: WineBottle) {
        var settings = config(for: bottle)
        settings.games.removeAll { $0.id == game.id }
        save(settings, for: bottle)
    }

    func play(_ game: GameEntry, in bottle: WineBottle) async {
        guard let wine = wineBinary() else { return }
        let exe = URL(fileURLWithPath: game.path)
        guard FileManager.default.fileExists(atPath: exe.path) else {
            append("Can't find \(game.path). Is the drive plugged in?")
            return
        }
        let arguments = game.arguments.split(separator: " ").map(String.init)
        busyBottles.insert(bottle.name)
        tasks[bottle.name] = "\(game.name) is running"
        append("Starting \(game.name) \(game.arguments)")
        do {
            let code = try await run(
                wine,
                [exe.path] + arguments,
                env: environment(for: bottle),
                workingDirectory: exe.deletingLastPathComponent()
            )
            append("\(game.name) closed (code \(code))")
        } catch {
            append("Error: \(error.localizedDescription)")
        }
        tasks[bottle.name] = nil
        busyBottles.remove(bottle.name)
    }

    // MARK: - Running programs

    /// Runs a program and waits for it to exit. Its output goes to the log unless `quiet`.
    @discardableResult
    func run(
        _ program: URL,
        _ arguments: [String],
        env: [String: String],
        quiet: Bool = false,
        workingDirectory: URL? = nil
    ) async throws -> Int32 {
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        if let workingDirectory { process.currentDirectoryURL = workingDirectory }
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in env { environment[key] = value }
        process.environment = environment
        let pipe = Pipe()
        if quiet {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        } else {
            process.standardOutput = pipe
            process.standardError = pipe
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in self?.append(text) }
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }

    func append(_ text: String) {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        log.append(contentsOf: lines)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }
}

struct BottleError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Downloads one file with progress. Progress is reported in whole-percent steps.
final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<URL, Error>?
    private let onProgress: @Sendable (Double) -> Void
    private var lastPercent = -1
    private var suffix = ""

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    /// Downloads `url` to a temporary file ending in `suffix` and returns its location.
    func fetch(_ url: URL, suffix: String) async throws -> URL {
        self.suffix = suffix
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        let percent = Int(fraction * 100)
        guard percent != lastPercent else { return }
        lastPercent = percent
        onProgress(fraction)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            finish(.failure(BottleError("Download failed (HTTP \(http.statusCode))")))
            return
        }
        // The file at `location` is deleted when this method returns, so move it now.
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + suffix)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
        session.finishTasksAndInvalidate()
    }

    private func finish(_ result: Result<URL, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}
