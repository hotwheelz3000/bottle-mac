import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(WineManager.self) private var wine
    @State private var selectedName: String?
    @State private var newName = ""
    @State private var showingNewBottle = false
    @State private var bottleToDelete: WineBottle?
    @State private var addingGame = false

    private var selected: WineBottle? {
        wine.bottles.first { $0.name == selectedName }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            wineSection
            Divider()
            HStack(alignment: .top, spacing: 16) {
                bottleList
                    .frame(width: 200)
                Divider()
                if let bottle = selected {
                    BottleDetail(bottle: bottle, addingGame: $addingGame, bottleToDelete: $bottleToDelete)
                } else {
                    Text(wine.bottles.isEmpty ? "Make a bottle to start." : "Pick a bottle.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minHeight: 260)
            Divider()
            logSection
            HStack {
                Spacer()
                Text(BuildInfo.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .onAppear {
            if selectedName == nil { selectedName = wine.bottles.first?.name }
        }
        .onChange(of: wine.bottles) { _, bottles in
            if selected == nil { selectedName = bottles.first?.name }
        }
        .alert("New Bottle", isPresented: $showingNewBottle) {
            TextField("Name, e.g. Stray", text: $newName)
            Button("Create") {
                let name = newName
                selectedName = name
                Task { await wine.createBottle(named: name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A bottle is a separate Windows setup. One per game keeps them from breaking each other.")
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
        .fileImporter(
            isPresented: $addingGame,
            allowedContentTypes: [UTType(filenameExtension: "exe") ?? .data]
        ) { result in
            guard let bottle = selected else { return }
            switch result {
            case .success(let url):
                wine.addGame(at: url, to: bottle)
            case .failure(let error):
                wine.append("Error: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Wine

    @ViewBuilder private var wineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Wine")
                .font(.headline)
            switch wine.state {
            case .missing:
                Text("Wine isn't downloaded yet. It's a few hundred MB.")
                    .foregroundStyle(.secondary)
                Button("Download Wine") { Task { await wine.downloadWine() } }
                    .buttonStyle(.borderedProminent)
            case .downloading(let fraction):
                ProgressView(value: fraction)
                Text("Downloading Wine... \(Int(fraction * 100))%")
                    .foregroundStyle(.secondary)
            case .installing:
                ProgressView()
                    .controlSize(.small)
                Text("Unpacking Wine...")
                    .foregroundStyle(.secondary)
            case .ready(let version):
                Label("Wine \(version) is installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Button("Try Again") { Task { await wine.downloadWine() } }
            }
        }
    }

    // MARK: - Bottles

    private var bottleList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Bottles")
                    .font(.headline)
                Spacer()
                Button {
                    newName = ""
                    showingNewBottle = true
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(!wine.wineReady)
                .help("New Bottle")
            }
            List(wine.bottles, selection: $selectedName) { bottle in
                HStack {
                    Image(systemName: "shippingbox")
                    Text(bottle.name)
                    Spacer()
                    if wine.busyBottles.contains(bottle.name) {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .tag(bottle.name)
            }
        }
    }

    // MARK: - Log

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Log")
                .font(.headline)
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
                    .padding(8)
                }
                .frame(minHeight: 90, maxHeight: 160)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                .onChange(of: wine.log.count) { _, count in
                    if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
                }
            }
        }
    }
}

/// Setup steps and games for one bottle.
struct BottleDetail: View {
    @Environment(WineManager.self) private var wine
    let bottle: WineBottle
    @Binding var addingGame: Bool
    @Binding var bottleToDelete: WineBottle?

    var body: some View {
        let config = wine.config(for: bottle)
        let busy = wine.busyBottles.contains(bottle.name)
        let ready = wine.wineReady
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(bottle.name)
                    .font(.title2.bold())
                if let task = wine.tasks[bottle.name] {
                    ProgressView()
                        .controlSize(.small)
                    Text(task)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Stop") { Task { await wine.stop(bottle) } }
                    .disabled(!ready)
                    .help("Quit everything running in this bottle")
                Button {
                    bottleToDelete = bottle
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(busy)
                .help("Move this bottle to the Trash")
            }

            GroupBox("Setup") {
                VStack(alignment: .leading, spacing: 8) {
                    setupRow(
                        title: "C++ Runtimes",
                        detail: "Visual C++ 2015-2022 (64 and 32-bit)",
                        done: config.vcRuntimes,
                        action: { Task { await wine.installVCRuntimes(bottle) } }
                    )
                    setupRow(
                        title: "DXVK",
                        detail: "DirectX 10/11 through Metal",
                        done: !config.dxvk.isEmpty,
                        action: { Task { await wine.installDXVK(bottle) } }
                    )
                    HStack {
                        Button("Wine Settings") { Task { await wine.openSettings(bottle) } }
                        Button("C: Drive") { wine.openDriveC(bottle) }
                    }
                    .disabled(busy || !ready)
                }
                .disabled(busy || !ready)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    if config.games.isEmpty {
                        Text("No games yet. Click Add Game and pick the game's .exe.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(config.games) { game in
                        GameRow(game: game, bottle: bottle, busy: busy || !ready)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            } label: {
                HStack {
                    Text("Games")
                    Spacer()
                    Button("Add Game...") { addingGame = true }
                        .disabled(!ready)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func setupRow(title: String, detail: String, done: Bool, action: @escaping () -> Void) -> some View {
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
        }
    }
}

/// One game: name, launch options and a Play button.
struct GameRow: View {
    @Environment(WineManager.self) private var wine
    let game: GameEntry
    let bottle: WineBottle
    let busy: Bool
    @State private var arguments = ""

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "gamecontroller")
            VStack(alignment: .leading, spacing: 2) {
                Text(game.name)
                    .bold()
                Text(game.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            TextField("Launch options", text: $arguments)
                .frame(width: 140)
                .onSubmit { save() }
                .help("Options passed to the game, e.g. -dx11. Press Return to save.")
            Button("Play") {
                save()
                var current = game
                current.arguments = arguments
                Task { await wine.play(current, in: bottle) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy)
            Button {
                wine.remove(game, from: bottle)
            } label: {
                Image(systemName: "minus.circle")
            }
            .help("Remove from the list (the game's files stay)")
        }
        .onAppear { arguments = game.arguments }
    }

    private func save() {
        guard arguments != game.arguments else { return }
        var changed = game
        changed.arguments = arguments
        wine.update(changed, in: bottle)
    }
}
