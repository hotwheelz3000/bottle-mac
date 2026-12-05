# Bottle

A small CrossOver-style Mac app for running Windows games with Wine. Made for an Intel iMac first; the app itself is universal (Intel and Apple Silicon).

## What it does

- Downloads Wine (Gcenx's macOS builds) into the app's own folder.
- Makes **bottles**: separate Windows setups, one per game.
- **C++ Runtimes**: installs Microsoft's Visual C++ 2015-2022 runtime (64 and 32-bit) in a bottle.
- **DXVK**: installs DXVK for macOS (DirectX 10/11 through Vulkan/MoltenVK and Metal) in a bottle.
- **Add Game**: pick a game's `.exe` from anywhere (an external drive is fine); it stays where it is.
- **Play**: launches the game with its launch options (`-dx11` by default).
- Wine Settings, the bottle's C: drive, and Stop (quits everything running in a bottle).

## Running Stray

1. Download Wine, then make a bottle called `Stray`.
2. In the bottle, install **C++ Runtimes** and **DXVK**.
3. **Add Game...** and pick `Stray.exe` in your Stray folder.
4. Click **Play**. Keep `-dx11`: Stray runs in DirectX 11 by default, and DirectX 12 only adds ray tracing.

## Download

Every push to `main` replaces the `latest` release:

```
https://github.com/hotwheelz3000/bottle-mac/releases/latest
```

## First open

The app isn't notarized (no paid Apple account), so macOS blocks the first open.

1. Open the DMG and drag **Bottle** into **Applications**.
2. Open it once. When macOS blocks it, go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

Or run this once in Terminal:

```
xattr -dr com.apple.quarantine "/Applications/Bottle.app"
```

## Where things live

```
~/Library/Application Support/Bottle/Runtime   (Wine)
~/Library/Application Support/Bottle/Bottles   (one folder per bottle)
```

Each bottle keeps its games and what's installed in `bottle.json`. Deleting a bottle in the app moves its folder to the Trash; game folders added from elsewhere aren't touched.

## Building

GitHub Actions (`.github/workflows/build-dmg.yml`) builds on every push:

1. `swift build -c release --arch arm64 --arch x86_64`
2. `scripts/make-app.sh` wraps it in `Bottle.app`, ad-hoc signs it and makes the DMG.
3. On `main`, the DMG is published as the `latest` release.

The version is `CFBundleShortVersionString` in `Resources/Info.plist`. The build number is counted by the workflow (`Bottle-1.0.dmg`, then `Bottle-1.0-2.dmg`, ...).

## Credits

Wine builds by [Gcenx](https://github.com/Gcenx/macOS_Wine_builds). Wine on the Mac exists thanks to CodeWeavers, makers of CrossOver.
