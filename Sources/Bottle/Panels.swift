import SwiftUI

/// The right-hand panel: the bottle's details, setup and controls (like CrossOver's bottle sidebar).
struct BottleInspector: View {
    @Environment(WineManager.self) private var wine
    let bottle: WineBottle
    let runCommand: () -> Void
    let delete: () -> Void

    var body: some View {
        let settings = wine.config(for: bottle)
        let busy = wine.busyBottles.contains(bottle.name)
        let engineReady = wine.isReady(settings.engine)
        Form {
            Section {
                LabeledContent("Name", value: bottle.name)
                LabeledContent("Engine", value: settings.engine.title)
                LabeledContent("Games", value: "\(settings.games.count)")
                if !engineReady {
                    Label("\(settings.engine.title) isn't downloaded", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    SettingsLink { Text("Manage Engines...") }
                }
                if let task = wine.tasks[bottle.name] {
                    HStack {
                        ProgressView()
                            .controlSize(.small)
                        Text(task)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Bottle")
            }

            Section {
                setupRow(
                    "C++ Runtimes",
                    detail: "Visual C++ 2015-2022, 64 and 32-bit",
                    done: settings.vcRuntimes
                ) { Task { await wine.installVCRuntimes(bottle) } }
                setupRow(
                    "DXVK",
                    detail: "Only needed for games set to DXVK",
                    done: !settings.dxvk.isEmpty
                ) { Task { await wine.installDXVK(bottle) } }
            } header: {
                Text("Setup")
            }
            .disabled(busy || !engineReady)

            Section {
                Button("Run Command...", systemImage: "terminal", action: runCommand)
                Button("Wine Configuration", systemImage: "wineglass") { Task { await wine.openSettings(bottle) } }
                Button("Open C: Drive", systemImage: "folder") { wine.openDriveC(bottle) }
                Button("Quit All Programs", systemImage: "stop.circle") { Task { await wine.stop(bottle) } }
            } header: {
                Text("Controls")
            }
            .disabled(!engineReady)

            Section {
                Button("Delete Bottle...", systemImage: "trash", role: .destructive, action: delete)
                    .disabled(busy)
            }
        }
        .formStyle(.grouped)
        .buttonStyle(.borderless)
    }

    private func setupRow(_ title: String, detail: String, done: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? .green : .secondary)
            VStack(alignment: .leading) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(done ? "Reinstall" : "Install", action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }
}

/// New bottle: a name and which Wine it runs on.
struct NewBottleSheet: View {
    @Environment(WineManager.self) private var wine
    @Environment(\.dismiss) private var dismiss
    let created: (String) -> Void
    @State private var name = ""
    @State private var engine = EngineKind.crossover24

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Bottle")
                .font(.title2.bold())
            Text("A bottle is a separate Windows setup. One per game keeps them from breaking each other.")
                .foregroundStyle(.secondary)
            Form {
                TextField("Name", text: $name, prompt: Text("e.g. Stray"))
                Picker("Engine", selection: $engine) {
                    ForEach(EngineKind.allCases) { kind in
                        Text(wine.isReady(kind) ? kind.title : "\(kind.title) (not downloaded)")
                            .tag(kind)
                    }
                }
                Text(engine.blurb)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") {
                    let chosenName = name
                    let chosenEngine = engine
                    dismiss()
                    Task {
                        if let made = await wine.createBottle(named: chosenName, engine: chosenEngine) {
                            created(made)
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || !wine.isReady(engine))
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            if !wine.isReady(engine), let ready = EngineKind.allCases.first(where: wine.isReady) {
                engine = ready
            }
        }
    }
}

/// A game's settings: name, launch options and graphics.
struct GameEditor: View {
    @Environment(WineManager.self) private var wine
    @Environment(\.dismiss) private var dismiss
    let bottle: WineBottle
    @State private var game: GameEntry

    init(bottle: WineBottle, game: GameEntry) {
        self.bottle = bottle
        _game = State(initialValue: game)
    }

    var body: some View {
        let settings = wine.config(for: bottle)
        VStack(alignment: .leading, spacing: 16) {
            Text("Game Settings")
                .font(.title2.bold())
            Form {
                TextField("Name", text: $game.name)
                LabeledContent("Program") {
                    Text(game.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
                TextField("Launch options", text: $game.arguments, prompt: Text("e.g. -dx11 -windowed"))
                Picker("Graphics", selection: $game.graphics) {
                    ForEach(GraphicsMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                if game.graphics == .dxvk && settings.dxvk.isEmpty {
                    Label("Install DXVK in the bottle panel first.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                }
                Toggle("Show FPS", isOn: $game.showFPS)
                    .disabled(game.graphics != .dxvk)
                    .help("DXVK's on-screen frame counter (DXVK only)")
                Toggle("Unreal Engine shader fix", isOn: $game.unrealFix)
                    .help("Gives Unreal Engine games 10 minutes instead of 2 to build shaders, so they don't quit on the first launch.")
            }
            .formStyle(.grouped)
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    wine.update(game, in: bottle)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(game.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private var note: String {
        switch game.graphics {
        case .wined3d: "Wine DirectX works with most DirectX 11 games, including Stray on CrossOver 24 Wine. Some effects may be missing."
        case .dxvk: "DXVK is faster when it works, but games that use geometry shaders (like Stray) show a black screen."
        }
    }
}

/// Download, check and reinstall the Wine engines. Shown in Settings and on first launch.
struct EnginesView: View {
    @Environment(WineManager.self) private var wine

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(EngineKind.allCases) { kind in
                GroupBox {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: kind == .crossover24 ? "wineglass.fill" : "wineglass")
                            .font(.title)
                            .foregroundStyle(.tint)
                            .frame(width: 32)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(kind.title)
                                .font(.headline)
                            Text(kind.blurb)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            status(kind)
                        }
                        Spacer()
                    }
                    .padding(6)
                }
            }
        }
    }

    @ViewBuilder private func status(_ kind: EngineKind) -> some View {
        switch wine.engines[kind] ?? .missing {
        case .missing:
            Button("Download") { Task { await wine.downloadEngine(kind) } }
                .buttonStyle(.borderedProminent)
        case .downloading(let fraction, let what):
            ProgressView(value: fraction) {
                Text("Downloading \(what)... \(Int(fraction * 100))%")
                    .font(.caption)
            }
        case .installing(let what):
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text("\(what)...")
                    .font(.caption)
            }
        case .ready(let version):
            HStack {
                Label(version, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
                Button("Reinstall") { Task { await wine.downloadEngine(kind) } }
                    .controlSize(.small)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
                Button("Try Again") { Task { await wine.downloadEngine(kind) } }
                    .controlSize(.small)
            }
        }
    }
}
