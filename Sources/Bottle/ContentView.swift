import SwiftUI

struct ContentView: View {
    @Environment(WineManager.self) private var wine
    @State private var newName = ""
    @State private var showingNewBottle = false
    @State private var bottleToDelete: WineBottle?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            wineSection
            Divider()
            bottlesSection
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
        .alert("New Bottle", isPresented: $showingNewBottle) {
            TextField("Name, e.g. Stray", text: $newName)
            Button("Create") {
                let name = newName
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
            Text("Everything installed in it goes to the Trash too.")
        }
    }

    // MARK: - Wine

    @ViewBuilder private var wineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Wine")
                .font(.headline)
            switch wine.state {
            case .missing:
                Text("Wine isn't downloaded yet. It's about 200 MB.")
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

    private var wineReady: Bool {
        if case .ready = wine.state { return true }
        return false
    }

    private var bottlesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Bottles")
                    .font(.headline)
                Spacer()
                Button("New Bottle") {
                    newName = ""
                    showingNewBottle = true
                }
                .disabled(!wineReady)
            }
            if wine.bottles.isEmpty {
                Text(wineReady ? "No bottles yet. Make one for each game." : "Download Wine first.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                List(wine.bottles) { bottle in
                    row(for: bottle)
                }
                .frame(minHeight: 120)
            }
        }
    }

    private func row(for bottle: WineBottle) -> some View {
        let busy = wine.busyBottles.contains(bottle.name)
        return HStack(spacing: 10) {
            Image(systemName: "shippingbox")
            Text(bottle.name)
            if busy {
                ProgressView()
                    .controlSize(.small)
            }
            Spacer()
            Button("Wine Settings") { Task { await wine.openSettings(bottle) } }
                .disabled(busy || !wineReady)
            Button("C: Drive") { wine.openDriveC(bottle) }
            Button("Stop") { Task { await wine.stop(bottle) } }
                .disabled(!wineReady)
            Button {
                bottleToDelete = bottle
            } label: {
                Image(systemName: "trash")
            }
            .disabled(busy)
            .help("Move this bottle to the Trash")
        }
        .padding(.vertical, 2)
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
                .frame(minHeight: 100, maxHeight: 180)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                .onChange(of: wine.log.count) { _, count in
                    if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
                }
            }
        }
    }
}
