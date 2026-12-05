import AppKit
import Foundation
import Observation

/// One Windows environment (a Wine prefix) in ~/Library/Application Support/Bottle/Bottles.
struct WineBottle: Identifiable, Hashable {
    let name: String
    let url: URL
    var id: String { name }
    var driveC: URL { url.appendingPathComponent("drive_c", isDirectory: true) }
}

/// Downloads Wine (Gcenx's macOS builds), creates bottles and runs Wine tools in them.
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
    var log: [String] = []
    var busyBottles: Set<String> = []

    let baseDir: URL
    var runtimeDir: URL { baseDir.appendingPathComponent("Runtime", isDirectory: true) }
    var bottlesDir: URL { baseDir.appendingPathComponent("Bottles", isDirectory: true) }
    private var versionFile: URL { runtimeDir.appendingPathComponent("version.txt") }
    private var pathFile: URL { runtimeDir.appendingPathComponent("wine-path.txt") }

    private let releasesURL = URL(string: "https://api.github.com/repos/Gcenx/macOS_Wine_builds/releases/latest")

    init() {
        let fileManager = FileManager.default
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        baseDir = support.appendingPathComponent("Bottle", isDirectory: true)
        try? fileManager.createDirectory(at: bottlesDir, withIntermediateDirectories: true)
        refresh()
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

    // MARK: - Downloading Wine

    private struct Release: Decodable {
        let tagName: String
        let assets: [Asset]
    }

    private struct Asset: Decodable {
        let name: String
        let browserDownloadUrl: URL
    }

    /// Picks the Intel/universal tarball from the newest Gcenx release: stable first, then devel, then staging.
    private func latestAsset() async throws -> (tag: String, asset: Asset) {
        guard let releasesURL else { throw BottleError("Bad releases address") }
        var request = URLRequest(url: releasesURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw BottleError("GitHub answered \(http.statusCode) when asked for the latest Wine build")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let release = try decoder.decode(Release.self, from: data)
        let tarballs = release.assets.filter { $0.name.hasSuffix(".tar.xz") }
        let preferred = tarballs.filter { $0.name.contains("osx64") || $0.name.contains("osx") }
        let pool = preferred.isEmpty ? tarballs : preferred
        for flavour in ["stable", "devel", "staging"] {
            if let match = pool.first(where: { $0.name.contains(flavour) }) {
                return (release.tagName, match)
            }
        }
        guard let first = pool.first else {
            throw BottleError("No Wine download found in release \(release.tagName)")
        }
        return (release.tagName, first)
    }

    func downloadWine() async {
        state = .downloading(0)
        do {
            let (tag, asset) = try await latestAsset()
            append("Downloading \(asset.name) (Wine \(tag))")
            let downloader = Downloader { [weak self] fraction in
                Task { @MainActor in
                    if case .downloading = self?.state { self?.state = .downloading(fraction) }
                }
            }
            let archive = try await downloader.fetch(asset.browserDownloadUrl)
            state = .installing
            append("Unpacking...")
            let fileManager = FileManager.default
            try? fileManager.removeItem(at: runtimeDir)
            try fileManager.createDirectory(at: runtimeDir, withIntermediateDirectories: true)
            let code = try await run(
                URL(fileURLWithPath: "/usr/bin/tar"),
                ["-xJf", archive.path, "-C", runtimeDir.path],
                env: [:],
                quiet: true
            )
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

    // MARK: - Bottles

    private func environment(for bottle: URL) -> [String: String] {
        [
            "WINEPREFIX": bottle.path,
            "WINEDEBUG": "-all",
            // Stops Wine adding Windows shortcuts to the Mac's menus and Dock.
            "WINEDLLOVERRIDES": "winemenubuilder.exe=d",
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
        busyBottles.insert(name)
        append("Creating bottle \(name). The first one takes a minute...")
        do {
            let code = try await run(wine, ["wineboot", "--init"], env: environment(for: dir))
            append(code == 0 ? "Bottle \(name) is ready" : "wineboot finished with code \(code)")
        } catch {
            append("Error: \(error.localizedDescription)")
        }
        busyBottles.remove(name)
        refresh()
    }

    func openSettings(_ bottle: WineBottle) async {
        guard let wine = wineBinary() else { return }
        busyBottles.insert(bottle.name)
        append("Opening Wine settings for \(bottle.name)")
        _ = try? await run(wine, ["winecfg"], env: environment(for: bottle.url))
        busyBottles.remove(bottle.name)
    }

    func stop(_ bottle: WineBottle) async {
        guard let wine = wineBinary() else { return }
        let server = wine.deletingLastPathComponent().appendingPathComponent("wineserver")
        append("Stopping everything running in \(bottle.name)")
        _ = try? await run(server, ["-k"], env: environment(for: bottle.url))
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

    // MARK: - Running programs

    /// Runs a program and waits for it to exit. Its output goes to the log unless `quiet`.
    @discardableResult
    func run(_ program: URL, _ arguments: [String], env: [String: String], quiet: Bool = false) async throws -> Int32 {
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in env { environment[key] = value }
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        if quiet {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        } else {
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

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func fetch(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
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
            .appendingPathComponent(UUID().uuidString + ".tar.xz")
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
