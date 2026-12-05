import Foundation

/// Which Wine a bottle runs on.
enum EngineKind: String, Codable, CaseIterable, Identifiable {
    /// Gcenx's builds of the latest Wine.
    case gcenx
    /// Wine built from CrossOver 24's source (Sikarugir's WineCX engine) with Sikarugir's helper libraries.
    case crossover24

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gcenx: "Wine (latest)"
        case .crossover24: "CrossOver 24 Wine"
        }
    }

    var blurb: String {
        switch self {
        case .gcenx: "Newest Wine from Gcenx. Good for older and DXVK games."
        case .crossover24: "Wine built from CrossOver 24's source code, with MoltenVK 1.4.1. Runs Stray."
        }
    }
}

/// How a game's DirectX 10/11 is turned into Mac graphics.
enum GraphicsMode: String, Codable, CaseIterable, Identifiable {
    /// Wine's own DirectX, drawing through Vulkan (MoltenVK) and Metal.
    case wined3d
    /// DXVK for macOS.
    case dxvk

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wined3d: "Wine DirectX (Vulkan)"
        case .dxvk: "DXVK"
        }
    }
}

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
    var graphics: GraphicsMode = .wined3d
    var showFPS = false
    /// Gives Unreal Engine games 10 minutes (not 2) to build shaders before they give up.
    var unrealFix = false

    init(name: String, path: String, arguments: String, graphics: GraphicsMode) {
        self.name = name
        self.path = path
        self.arguments = arguments
        self.graphics = graphics
    }

    // Reads games saved by older builds, which lack the newer fields.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try values.decode(String.self, forKey: .name)
        path = try values.decode(String.self, forKey: .path)
        arguments = try values.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        graphics = try values.decodeIfPresent(GraphicsMode.self, forKey: .graphics) ?? .dxvk
        showFPS = try values.decodeIfPresent(Bool.self, forKey: .showFPS) ?? false
        unrealFix = try values.decodeIfPresent(Bool.self, forKey: .unrealFix) ?? false
    }
}

/// What's installed in a bottle, saved as bottle.json inside it.
struct BottleConfig: Codable, Equatable {
    var engine: EngineKind = .gcenx
    var games: [GameEntry] = []
    var vcRuntimes = false
    /// DXVK DLL names installed (e.g. d3d11, d3d10core). Empty when DXVK isn't installed.
    var dxvk: [String] = []

    init(engine: EngineKind = .gcenx) {
        self.engine = engine
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        engine = try values.decodeIfPresent(EngineKind.self, forKey: .engine) ?? .gcenx
        games = try values.decodeIfPresent([GameEntry].self, forKey: .games) ?? []
        vcRuntimes = try values.decodeIfPresent(Bool.self, forKey: .vcRuntimes) ?? false
        // dxgi.dll from DXVK is no longer used (Wine's own works better on the Mac).
        dxvk = (try values.decodeIfPresent([String].self, forKey: .dxvk) ?? []).filter { $0 != "dxgi" }
    }
}

enum EngineState: Equatable {
    case missing
    case downloading(Double, String)
    case installing(String)
    case ready(String)
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .downloading, .installing: true
        default: false
        }
    }
}

struct BottleError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
