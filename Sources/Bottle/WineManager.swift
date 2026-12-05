import AppKit
import Foundation
import Observation

/// Downloads Wine engines, creates bottles, installs runtimes and runs games.
@MainActor
@Observable
final class WineManager {
    var engines: [EngineKind: EngineState] = [:]
    var bottles: [WineBottle] = []
    var configs: [String: BottleConfig] = [:]
    var log: [String] = []
    var busyBottles: Set<String> = []
    var runningGames: Set<UUID> = []
    /// Shown for a bottle while something is downloading or installing in it.
    var tasks: [String: String] = [:]

    let baseDir: URL
    var bottlesDir: URL { baseDir.appendingPathComponent("Bottles", isDirectory: true) }

    init() {
        let fileManager = FileManager.default
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        baseDir = support.appendingPathComponent("Bottle", isDirectory: true)
        try? fileManager.createDirectory(at: bottlesDir, withIntermediateDirectories: true)
        refresh()
    }

    // MARK: - Engines

    func engineRoot(_ kind: EngineKind) -> URL {
        switch kind {
        case .gcenx: baseDir.appendingPathComponent("Runtime", isDirectory: true)
        case .crossover24: baseDir.appendingPathComponent("Engines/WineCX24", isDirectory: true)
        }
    }

    func isReady(_ kind: EngineKind) -> Bool {
        if case .ready = engines[kind] { return true }
        return false
    }

    var anyEngineReady: Bool { EngineKind.allCases.contains(where: isReady) }

    /// The `wine` program of an engine, or nil when it isn't downloaded.
    func wineBinary(_ kind: EngineKind) -> URL? {
        let fileManager = FileManager.default
        let root = engineRoot(kind)
        switch kind {
        case .crossover24:
            let wine = root.appendingPathComponent("wswine.bundle/bin/wine")
            return fileManager.isExecutableFile(atPath: wine.path) ? wine : nil
        case .gcenx:
            let pathFile = root.appendingPathComponent("wine-path.txt")
            if let saved = try? String(contentsOf: pathFile, encoding: .utf8) {
                let path = saved.trimmingCharacters(in: .whitespacesAndNewlines)
                if fileManager.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
            }
            guard fileManager.fileExists(atPath: root.path),
                  let walker = fileManager.enumerator(at: root, includingPropertiesForKeys: nil)
            else { return nil }
            for case let url as URL in walker where url.path.hasSuffix("/bin/wine") {
                if fileManager.isExecutableFile(atPath: url.path) {
                    try? url.path.write(to: pathFile, atomically: true, encoding: .utf8)
                    return url
                }
            }
            return nil
        }
    }

    private func engineVersion(_ kind: EngineKind) -> String {
        let root = engineRoot(kind)
        let file = kind == .gcenx
            ? root.appendingPathComponent("version.txt")
            : root.appendingPathComponent("wswine.bundle/version")
        let text = (try? String(contentsOf: file, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? "installed" : text
    }

    /// Extra environment an engine needs to find its libraries.
    private func engineEnvironment(_ kind: EngineKind) -> [String: String] {
        switch kind {
        case .gcenx:
            return [:]
        case .crossover24:
            let root = engineRoot(kind)
            let lib = root.appendingPathComponent("wswine.bundle/lib")
            return ["DYLD_FALLBACK_LIBRARY_PATH": "\(root.path):\(lib.path):/usr/lib"]
        }
    }

    func downloadEngine(_ kind: EngineKind) async {
        engines[kind] = .downloading(0, "Wine")
        do {
            switch kind {
            case .gcenx: try await installGcenx()
            case .crossover24: try await installCrossOver24()
            }
            engines[kind] = .missing
            refresh()
        } catch {
            engines[kind] = .failed(error.localizedDescription)
            append("Error: \(error.localizedDescription)")
        }
    }

    private func progress(_ kind: EngineKind, _ label: String) -> Downloader {
        Downloader { [weak self] fraction in
            Task { @MainActor in
                if case .downloading = self?.engines[kind] { self?.engines[kind] = .downloading(fraction, label) }
            }
        }
    }

    private func installGcenx() async throws {
        let kind = EngineKind.gcenx
        let (tag, asset) = try await gcenxAsset()
        append("Downloading \(asset.name) (Wine \(tag))")
        let archive = try await progress(kind, "Wine").fetch(asset.browserDownloadUrl, suffix: ".tar.xz")
        defer { try? FileManager.default.removeItem(at: archive) }
        engines[kind] = .installing("Unpacking Wine")
        let root = engineRoot(kind)
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let code = try await unpack(archive, into: root)
        guard code == 0 else { throw BottleError("Unpacking failed (tar exit code \(code))") }
        guard wineBinary(kind) != nil else { throw BottleError("Unpacked, but no wine program was found inside") }
        try tag.write(to: root.appendingPathComponent("version.txt"), atomically: true, encoding: .utf8)
        append("Wine \(tag) installed")
    }

    /// Sikarugir's WineCX 24 engine, plus the libraries (and MoltenVK 1.4.1) from Sikarugir's wrapper template.
    private func installCrossOver24() async throws {
        let kind = EngineKind.crossover24
        let fileManager = FileManager.default
        let engineAsset = try await newestAsset(repo: "Sikarugir-App/Engines", prefix: "WS12WineCX24")
        let templateAsset = try await newestAsset(repo: "Sikarugir-App/Wrapper", prefix: "Template-")

        append("Downloading \(engineAsset.name)")
        let engineArchive = try await progress(kind, "Wine").fetch(engineAsset.browserDownloadUrl, suffix: ".tar.xz")
        defer { try? fileManager.removeItem(at: engineArchive) }
        engines[kind] = .installing("Unpacking Wine")
        let root = engineRoot(kind)
        try? fileManager.removeItem(at: root)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var code = try await unpack(engineArchive, into: root)
        guard code == 0, wineBinary(kind) != nil else { throw BottleError("Unpacking the CrossOver 24 Wine failed") }
        try? fileManager.removeItem(at: engineArchive)

        engines[kind] = .downloading(0, "helper libraries")
        append("Downloading \(templateAsset.name) (helper libraries and MoltenVK)")
        let templateArchive = try await progress(kind, "helper libraries")
            .fetch(templateAsset.browserDownloadUrl, suffix: ".tar.xz")
        defer { try? fileManager.removeItem(at: templateArchive) }
        engines[kind] = .installing("Unpacking helper libraries")
        let work = fileManager.temporaryDirectory.appendingPathComponent("template-" + UUID().uuidString)
        defer { try? fileManager.removeItem(at: work) }
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        // Only the libraries are needed, not the whole template app.
        code = try await run(
            URL(fileURLWithPath: "/usr/bin/tar"),
            [
                "-xf", templateArchive.path, "-C", work.path,
                "--include", "*/Contents/Frameworks/*.dylib",
                // Skip GStreamer's and the renderers' copies; only the top-level libraries are used.
                "--exclude", "*.framework/*", "--exclude", "*/renderer/*",
            ],
            env: [:],
            quiet: true
        )
        guard code == 0, let frameworks = Self.shallowestFolder(named: "Frameworks", in: work) else {
            throw BottleError("Unpacking the helper libraries failed")
        }
        let libraries = (try? fileManager.contentsOfDirectory(at: frameworks, includingPropertiesForKeys: nil)) ?? []
        var copied = 0
        for library in libraries where library.pathExtension == "dylib" {
            let destination = root.appendingPathComponent(library.lastPathComponent)
            try? fileManager.removeItem(at: destination)
            try fileManager.copyItem(at: library, to: destination)
            copied += 1
        }
        guard copied > 0 else { throw BottleError("No helper libraries found in \(templateAsset.name)") }
        try "\(engineAsset.name)\n\(templateAsset.name)\n".write(
            to: root.appendingPathComponent("engine.txt"), atomically: true, encoding: .utf8
        )
        append("CrossOver 24 Wine installed (\(copied) helper libraries)")
    }

    /// The folder called `name` closest to the top of `root`. Kept synchronous: enumerators can't be used in async code.
    private nonisolated static func shallowestFolder(named name: String, in root: URL) -> URL? {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return nil
        }
        return walker.compactMap { $0 as? URL }
            .filter { $0.lastPathComponent == name }
            .min { $0.pathComponents.count < $1.pathComponents.count }
    }

    private func unpack(_ archive: URL, into folder: URL) async throws -> Int32 {
        try await run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xf", archive.path, "-C", folder.path], env: [:], quiet: true)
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

    /// The highest-numbered .tar.xz starting with `prefix` across a repo's releases.
    private func newestAsset(repo: String, prefix: String) async throws -> Asset {
        let assets = try await releases(of: repo)
            .flatMap(\.assets)
            .filter { $0.name.hasPrefix(prefix) && $0.name.hasSuffix(".tar.xz") }
        guard let newest = assets.max(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) else {
            throw BottleError("No \(prefix) download found in \(repo)")
        }
        return newest
    }

    /// Gcenx Wine: the tarball from the newest release; stable, then devel, then staging.
    private func gcenxAsset() async throws -> (tag: String, asset: Asset) {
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

    /// DXVK for macOS. "repack" releases rely on CrossOver's patched Wine, so skip them.
    private func dxvkAsset() async throws -> (tag: String, asset: Asset) {
        for release in try await releases(of: "Gcenx/DXVK-macOS")
        where !release.prerelease && !release.tagName.contains("repack") {
            let archives = release.assets.filter { $0.name.hasSuffix(".tar.gz") || $0.name.hasSuffix(".tar.xz") }
            if let plain = archives.first(where: { !$0.name.contains("async") }) ?? archives.first {
                return (release.tagName, plain)
            }
        }
        throw BottleError("No DXVK download found")
    }

    // MARK: - State

    func refresh() {
        for kind in EngineKind.allCases {
            let current = engines[kind] ?? .missing
            if current.isBusy { continue }
            if wineBinary(kind) != nil {
                engines[kind] = .ready(engineVersion(kind))
            } else if case .failed = current {
                continue
            } else {
                engines[kind] = .missing
            }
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
               let saved = try? JSONDecoder().decode(BottleConfig.self, from: data) {
                loaded[bottle.name] = saved
            } else if let pending = configs[bottle.name] {
                loaded[bottle.name] = pending
            } else {
                // Bottles made by hand for CrossOver 24 Wine were named ...CX (e.g. StrayCX).
                loaded[bottle.name] = BottleConfig(engine: bottle.name.hasSuffix("CX") ? .crossover24 : .gcenx)
            }
        }
        configs = loaded
    }

    func config(for bottle: WineBottle) -> BottleConfig {
        configs[bottle.name] ?? BottleConfig()
    }

    private func save(_ settings: BottleConfig, for bottle: WineBottle) {
        configs[bottle.name] = settings
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(settings).write(to: bottle.configFile, options: .atomic)
        } catch {
            append("Couldn't save \(bottle.name) settings: \(error.localizedDescription)")
        }
    }

    // MARK: - Environment

    private func environment(for bottle: WineBottle, game: GameEntry? = nil) -> [String: String] {
        let settings = config(for: bottle)
        // winemenubuilder off: stops Wine adding Windows shortcuts to the Mac's menus and Dock.
        var overrides = ["winemenubuilder.exe=d"]
        var env = engineEnvironment(settings.engine)
        env["WINEPREFIX"] = bottle.url.path
        env["WINEDEBUG"] = "-all"
        // MoltenVK's messages slow games down and nobody reads them.
        env["MVK_CONFIG_LOG_LEVEL"] = "0"
        if let game {
            switch game.graphics {
            case .wined3d:
                // Wine's own DirectX, even if DXVK files are in the bottle.
                overrides.append("d3d11,d3d10core,dxgi=b")
            case .dxvk:
                let dlls = settings.dxvk.filter { $0 != "dxgi" }
                if !dlls.isEmpty { overrides.append(dlls.joined(separator: ",") + "=n,b") }
                // DXVK's dxgi.dll gives a black screen on the Mac; Wine's works.
                overrides.append("dxgi=b")
                // Wine doesn't handle Vulkan's "device lost" error; this lets MoltenVK recover.
                env["MVK_CONFIG_RESUME_LOST_DEVICE"] = "1"
                if game.showFPS { env["DXVK_HUD"] = "fps,devinfo" }
            }
        }
        env["WINEDLLOVERRIDES"] = overrides.joined(separator: ";")
        return env
    }

    private func wine(for bottle: WineBottle) -> URL? {
        let engine = config(for: bottle).engine
        guard let wine = wineBinary(engine) else {
            append("Download \(engine.title) first (gear button at the bottom of the sidebar)")
            return nil
        }
        return wine
    }

    // MARK: - Bottles

    /// Makes a bottle and returns its name (cleaned of odd characters), or nil if it couldn't be made.
    func createBottle(named raw: String, engine: EngineKind) async -> String? {
        let name = String(raw.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || " -_".unicodeScalars.contains($0)
        }).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { append("Give the bottle a name (letters, numbers, spaces, - or _)"); return nil }
        guard let wine = wineBinary(engine) else { append("Download \(engine.title) first"); return nil }
        let dir = bottlesDir.appendingPathComponent(name, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: dir.path) else {
            append("A bottle named \(name) already exists")
            return nil
        }
        let bottle = WineBottle(name: name, url: dir)
        configs[name] = BottleConfig(engine: engine)
        busyBottles.insert(name)
        tasks[name] = "Creating bottle..."
        append("Creating bottle \(name) with \(engine.title). The first one takes a minute...")
        do {
            let code = try await run(wine, ["wineboot", "--init"], env: environment(for: bottle))
            append(code == 0 ? "Bottle \(name) is ready" : "wineboot finished with code \(code)")
            if FileManager.default.fileExists(atPath: dir.path) {
                save(BottleConfig(engine: engine), for: bottle)
            }
        } catch {
            append("Error: \(error.localizedDescription)")
        }
        busyBottles.remove(name)
        tasks[name] = nil
        refresh()
        return name
    }

    func openSettings(_ bottle: WineBottle) async {
        guard let wine = wine(for: bottle) else { return }
        append("Opening Wine configuration for \(bottle.name)")
        _ = try? await run(wine, ["winecfg"], env: environment(for: bottle))
    }

    /// Runs any Windows program (an installer, a setup tool) once in the bottle.
    func runCommand(_ program: URL, in bottle: WineBottle) async {
        guard let wine = wine(for: bottle) else { return }
        let arguments = program.pathExtension.lowercased() == "msi"
            ? ["msiexec", "/i", program.path]
            : [program.path]
        tasks[bottle.name] = "Running \(program.lastPathComponent)"
        append("Running \(program.lastPathComponent) in \(bottle.name)")
        do {
            let code = try await run(
                wine, arguments, env: environment(for: bottle), workingDirectory: program.deletingLastPathComponent()
            )
            append("\(program.lastPathComponent) finished (code \(code))")
        } catch {
            append("Error: \(error.localizedDescription)")
        }
        tasks[bottle.name] = nil
    }

    func stop(_ bottle: WineBottle) async {
        guard let wine = wine(for: bottle) else { return }
        let server = wine.deletingLastPathComponent().appendingPathComponent("wineserver")
        append("Quitting everything running in \(bottle.name)")
        _ = try? await run(server, ["-k"], env: environment(for: bottle))
        busyBottles.remove(bottle.name)
        for game in config(for: bottle).games { runningGames.remove(game.id) }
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
        guard let wine = wine(for: bottle) else { return }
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

    /// DXVK for macOS: DirectX 10/11 through Vulkan (MoltenVK) and Metal. Its dxgi.dll is left out.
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
                let base = dll.deletingPathExtension().lastPathComponent.lowercased()
                guard base != "dxgi", let folder = targets[dll.deletingLastPathComponent().lastPathComponent] else {
                    continue
                }
                let destinationDir = windows.appendingPathComponent(folder, isDirectory: true)
                guard fileManager.fileExists(atPath: destinationDir.path) else { continue }
                let destination = destinationDir.appendingPathComponent(dll.lastPathComponent)
                try? fileManager.removeItem(at: destination)
                try fileManager.copyItem(at: dll, to: destination)
                installed.insert(base)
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

    @discardableResult
    func addGame(at url: URL, to bottle: WineBottle) -> GameEntry {
        var settings = config(for: bottle)
        let folderName = url.deletingLastPathComponent().lastPathComponent
        let fileName = url.deletingPathExtension().lastPathComponent
        // Launchers are often called game.exe or launcher.exe; the folder name reads better then.
        let generic = ["game", "launcher", "start", "setup", "play"]
        let name = generic.contains(fileName.lowercased()) ? folderName : fileName
        let graphics: GraphicsMode = settings.engine == .gcenx && !settings.dxvk.isEmpty ? .dxvk : .wined3d
        var game = GameEntry(name: name, path: url.path, arguments: "", graphics: graphics)
        game.unrealFix = Self.unrealProject(next: url) != nil
        settings.games.append(game)
        save(settings, for: bottle)
        append("Added \(name) to \(bottle.name)")
        return game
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

    func showInFinder(_ game: GameEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: game.path)])
    }

    func play(_ game: GameEntry, in bottle: WineBottle) async {
        guard !runningGames.contains(game.id), let wine = wine(for: bottle) else { return }
        let exe = URL(fileURLWithPath: game.path)
        guard FileManager.default.fileExists(atPath: exe.path) else {
            append("Can't find \(game.path). Is the drive plugged in?")
            return
        }
        if game.graphics == .dxvk && config(for: bottle).dxvk.isEmpty {
            append("\(game.name) is set to DXVK, but DXVK isn't installed in \(bottle.name). Install it in the bottle panel first.")
            return
        }
        if game.unrealFix { applyUnrealFix(for: exe, in: bottle) }
        let arguments = game.arguments.split(separator: " ").map(String.init)
        runningGames.insert(game.id)
        append("Starting \(game.name) (\(game.graphics.title)) \(game.arguments)")
        do {
            let code = try await run(
                wine,
                [exe.path] + arguments,
                env: environment(for: bottle, game: game),
                workingDirectory: exe.deletingLastPathComponent(),
                quiet: true
            )
            append("\(game.name) closed (code \(code))")
        } catch {
            append("Error: \(error.localizedDescription)")
        }
        runningGames.remove(game.id)
    }

    /// The Unreal Engine project folder next to a game's .exe (e.g. Hk_project for Stray), if there is one.
    nonisolated static func unrealProject(next exe: URL) -> String? {
        let fileManager = FileManager.default
        let folder = exe.deletingLastPathComponent()
        guard fileManager.fileExists(atPath: folder.appendingPathComponent("Engine/Binaries").path) else { return nil }
        let items = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.first {
            $0.lastPathComponent != "Engine"
                && fileManager.fileExists(atPath: $0.appendingPathComponent("Binaries/Win64").path)
        }?.lastPathComponent
    }

    /// Unreal Engine gives up after 2 minutes of building shaders, which Wine on a Mac can exceed. Raise it to 10.
    private func applyUnrealFix(for exe: URL, in bottle: WineBottle) {
        guard let project = Self.unrealProject(next: exe) else {
            append("Unreal fix: no Unreal Engine project folder next to \(exe.lastPathComponent)")
            return
        }
        let dir = bottle.driveC.appendingPathComponent(
            "users/\(NSUserName())/AppData/Local/\(project)/Saved/Config/WindowsNoEditor", isDirectory: true
        )
        let file = dir.appendingPathComponent("Engine.ini")
        let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        guard !existing.contains("g.TimeoutForBlockOnRenderFence") else { return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let addition = "\n[SystemSettings]\ng.TimeoutForBlockOnRenderFence=600000\n"
            try (existing + addition).write(to: file, atomically: true, encoding: .utf8)
            append("Unreal fix: shader timeout set to 10 minutes for \(project)")
        } catch {
            append("Unreal fix failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Running programs

    /// Runs a program and waits for it to exit. Its output goes to the log unless `quiet`.
    @discardableResult
    func run(
        _ program: URL,
        _ arguments: [String],
        env: [String: String],
        workingDirectory: URL? = nil,
        quiet: Bool = false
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
