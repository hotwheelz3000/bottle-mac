import SwiftUI

@main
struct BottleApp: App {
    @State private var wine = WineManager()

    var body: some Scene {
        WindowGroup("Bottle") {
            ContentView()
                .environment(wine)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1100, height: 700)

        // Bottle > Settings... (Command-,): the Wine engines.
        Settings {
            EnginesView()
                .environment(wine)
                .frame(width: 560)
                .padding(20)
        }
    }
}
