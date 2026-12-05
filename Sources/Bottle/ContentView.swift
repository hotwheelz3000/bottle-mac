import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The main window, laid out like CrossOver: bottles on the left, the bottle's games as icons in the middle,
/// and the bottle's details and controls in a panel on the right.
struct ContentView: View {
    @Environment(WineManager.self) private var wine
    @State private var selectedName: String?
    @State private var selectedGame: UUID?
    @State private var showInspector = true
    @State private var showLog = false
    @State private var showingNewBottle = false
    @State private var editingGame: GameEntry?
    @State private var bottleToDelete: WineBottle?
    @State private var showPicker = false
    @State private var pickMode = PickMode.addGame

    enum PickMode { case addGame, runCommand }

    private var selected: WineBottle? {
        wine.bottles.first { $0.name == selectedName }
    }

    private var selectedGameEntry: GameEntry? {
        guard let bottle = selected else { return nil }
        return wine.config(for: bottle).games.first { $0.id == selectedGame }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } detail: {
            detail
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if showLog { LogPanel() }
                }
                .inspector(isPresented: $showInspector) {
                    Group {
                        if let bottle = selected {
                            BottleInspector(
                                bottle: bottle,
                                runCommand: { pick(.runCommand) },
                                delete: { bottleToDelete = bottle }
                            )
                        } else {
                            ContentUnavailableView("No Bottle", systemImage: "shippingbox")
                        }
                    }
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 380)
                }
                .toolbar { toolbar }
        }
        .onAppear {
            if selectedName == nil { selectedName = wine.bottles.first?.name }
        }
        .onChange(of: wine.bottles) { _, bottles in
            if selected == nil { selectedName = bottles.first?.name }
        }
        .onChange(of: selectedName) { _, _ in selectedGame = nil }
        .sheet(isPresented: $showingNewBottle) {
            NewBottleSheet { name in selectedName = name }
        }
        .sheet(item: $editingGame) { game in
            if let bottle = selected {
                GameEditor(bottle: bottle, game: game)
            }
        }
        .confirmationDialog(
            "Delete this bottle?",
            isPresented: Binding(
                get: { bottleToDelete != nil },
                set: { if !$0 { bottleToDelete = nil } }
            ),
            presenting: bottleToDelete
        ) { bottle in
            Button("Move \(bottle.name) to Trash", role: .destructive) {
                wine.delete(bottle)
            }
        } message: { _ in
            Text("Everything installed in it goes to the Trash too. Game folders you added from elsewhere stay where they are.")
        }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: Self.windowsTypes) { result in
            guard let bottle = selected else { return }
            switch result {
            case .success(let url):
                switch pickMode {
                case .addGame:
                    let game = wine.addGame(at: url, to: bottle)
                    selectedGame = game.id
                    editingGame = game
                case .runCommand:
                    Task { await wine.runCommand(url, in: bottle) }
                }
            case .failure(let error):
                wine.append("Error: \(error.localizedDescription)")
            }
        }
    }

    private static let windowsTypes: [UTType] = [
        UTType(filenameExtension: "exe") ?? .data,
        UTType(filenameExtension: "msi") ?? .data,
    ]

    private func pick(_ mode: PickMode) {
        pickMode = mode
        showPicker = true
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $selectedName) {
            Section("Bottles") {
                ForEach(wine.bottles) { bottle in
                    HStack(spacing: 8) {
                        Image(systemName: "shippingbox.fill")
                            .foregroundStyle(.tint)
                        Text(bottle.name)
                        Spacer()
                        if wine.busyBottles.contains(bottle.name) || wine.tasks[bottle.name] != nil {
                            ProgressView()
                                .controlSize(.small)
                        } else if wine.config(for: bottle).games.contains(where: { wine.runningGames.contains($0.id) }) {
                            Image(systemName: "play.circle.fill")
                                .foregroundStyle(.green)
                                .help("A game is running")
                        }
                    }
                    .tag(bottle.name)
                    .contextMenu {
                        Button("Open C: Drive") { wine.openDriveC(bottle) }
                        Button("Quit All Programs") { Task { await wine.stop(bottle) } }
                        Divider()
                        Button("Delete Bottle...", role: .destructive) { bottleToDelete = bottle }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    showingNewBottle = true
                } label: {
                    Label("New Bottle", systemImage: "plus")
                }
                .disabled(!wine.anyEngineReady)
                Spacer()
                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .help("Wine engines")
            }
            .buttonStyle(.borderless)
            .padding(10)
        }
    }

    // MARK: - Games

    @ViewBuilder private var detail: some View {
        if !wine.anyEngineReady {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Welcome to Bottle")
                        .font(.largeTitle.bold())
                    Text("Download a Wine engine to start. You can add the other one later in Settings.")
                        .foregroundStyle(.secondary)
                    EnginesView()
                }
                .padding(32)
                .frame(maxWidth: 640, alignment: .leading)
            }
            .navigationTitle("Bottle")
        } else if let bottle = selected {
            GamesGrid(
                bottle: bottle,
                selectedGame: $selectedGame,
                addGame: { pick(.addGame) },
                edit: { editingGame = $0 }
            )
            .navigationTitle(bottle.name)
            .navigationSubtitle(wine.config(for: bottle).engine.title)
        } else {
            ContentUnavailableView {
                Label("No Bottles Yet", systemImage: "shippingbox")
            } description: {
                Text("A bottle is a separate Windows setup. One per game keeps them from breaking each other.")
            } actions: {
                Button("New Bottle") { showingNewBottle = true }
            }
            .navigationTitle("Bottle")
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                if let bottle = selected, let game = selectedGameEntry {
                    Task { await wine.play(game, in: bottle) }
                }
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .help("Play the selected game")
            .disabled(selectedGameEntry == nil || wine.runningGames.contains(selectedGame ?? UUID()))

            Button {
                if let bottle = selected { Task { await wine.stop(bottle) } }
            } label: {
                Label("Quit", systemImage: "stop.fill")
            }
            .help("Quit everything running in this bottle")
            .disabled(selected == nil)

            Button {
                pick(.addGame)
            } label: {
                Label("Add Game", systemImage: "plus.rectangle.on.folder")
            }
            .help("Add a game's .exe to this bottle")
            .disabled(selected == nil)

            Button {
                pick(.runCommand)
            } label: {
                Label("Run Command", systemImage: "terminal")
            }
            .help("Run an installer or any Windows program once")
            .disabled(selected == nil)

            Toggle(isOn: $showLog) {
                Label("Log", systemImage: "text.alignleft")
            }
            .help("Show the log")

            Toggle(isOn: $showInspector) {
                Label("Bottle Info", systemImage: "sidebar.right")
            }
            .help("Show the bottle's details and controls")
        }
    }
}

/// The selected bottle's games as icons. Double-click to play.
struct GamesGrid: View {
    @Environment(WineManager.self) private var wine
    let bottle: WineBottle
    @Binding var selectedGame: UUID?
    let addGame: () -> Void
    let edit: (GameEntry) -> Void

    var body: some View {
        let games = wine.config(for: bottle).games
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 150), spacing: 16)], spacing: 20) {
                ForEach(games) { game in
                    GameTile(
                        game: game,
                        selected: selectedGame == game.id,
                        running: wine.runningGames.contains(game.id)
                    )
                    .onTapGesture(count: 2) {
                        selectedGame = game.id
                        Task { await wine.play(game, in: bottle) }
                    }
                    .onTapGesture { selectedGame = game.id }
                    .contextMenu {
                        Button("Play") { Task { await wine.play(game, in: bottle) } }
                            .disabled(wine.runningGames.contains(game.id))
                        Button("Settings...") { edit(game) }
                        Button("Show in Finder") { wine.showInFinder(game) }
                        Divider()
                        Button("Remove from Bottle", role: .destructive) { wine.remove(game, from: bottle) }
                    }
                }
                AddTile(action: addGame)
            }
            .padding(24)
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.4))
        .onTapGesture { selectedGame = nil }
    }
}

struct GameTile: View {
    let game: GameEntry
    let selected: Bool
    let running: Bool

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: Self.colors(for: game.name), startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 84, height: 84)
                    .overlay {
                        Text(String(game.name.prefix(1)).uppercased())
                            .font(.system(size: 38, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.95))
                    }
                    .shadow(color: .black.opacity(0.2), radius: 3, y: 2)
                if running {
                    Image(systemName: "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.white, .green)
                        .offset(x: 6, y: 6)
                }
            }
            Text(game.name)
                .font(.callout)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(selected ? .white : .primary)
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(selected ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .help(game.path)
    }

    /// A steady color pair per game name, so each tile looks different.
    static func colors(for name: String) -> [Color] {
        let palettes: [[Color]] = [
            [.orange, .red], [.blue, .indigo], [.teal, .blue], [.purple, .pink],
            [.green, .teal], [.yellow, .orange], [.pink, .purple], [.indigo, .purple],
        ]
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palettes[sum % palettes.count]
    }
}

struct AddTile: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .foregroundStyle(.secondary)
                    .frame(width: 84, height: 84)
                    .overlay {
                        Image(systemName: "plus")
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                Text("Add Game")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The last lines Wine printed, under the games.
struct LogPanel: View {
    @Environment(WineManager.self) private var wine

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Text("Log")
                    .font(.headline)
                Spacer()
                Button("Clear") { wine.log.removeAll() }
                    .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(wine.log.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }
                .onChange(of: wine.log.count) { _, count in
                    if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
                }
            }
            .frame(height: 160)
        }
        .background(.bar)
    }
}
