import SwiftUI

@main
struct BottleApp: App {
    @State private var wine = WineManager()

    var body: some Scene {
        WindowGroup("Bottle") {
            ContentView()
                .environment(wine)
                .frame(minWidth: 640, minHeight: 520)
        }
    }
}
