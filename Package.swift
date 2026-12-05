// swift-tools-version: 5.9

import PackageDescription

// A plain macOS app. The Build DMG workflow compiles this executable, then
// scripts/make-app.sh wraps it in Bottle.app and a .dmg.
let package = Package(
    name: "Bottle",
    platforms: [
        .macOS(.v14),
    ],
    targets: [
        .executableTarget(
            name: "Bottle",
            path: "Sources/Bottle"
        ),
    ]
)
