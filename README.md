# Bottle

A small CrossOver-style Mac app for running Windows games with Wine. Made for an Intel iMac first; the app itself is universal (Intel and Apple Silicon).

## What it does

A CrossOver-style window: bottles on the left, the bottle's games as icons in the middle, the bottle's details and controls on the right.

- **Two Wine engines** (Settings, or the gear at the bottom of the sidebar):
  - **CrossOver 24 Wine**: Wine built from CrossOver 24's source (Sikarugir's WineCX engine) with Sikarugir's helper libraries and MoltenVK 1.4.1.
  - **Wine (latest)**: Gcenx's macOS builds of the newest Wine.
- **Bottles**: separate Windows setups, one per game. Each bottle remembers its engine.
- **C++ Runtimes**: Microsoft's Visual C++ 2015-2022 (64 and 32-bit).
- **DXVK**: DXVK for macOS (its `dxgi.dll` is left out; Wine's own works better on the Mac).
- **Games**: add a game's `.exe` from anywhere (it stays where it is). Double-click to play. Per game: launch options, graphics (Wine DirectX through Vulkan, or DXVK), FPS overlay (DXVK), and the Unreal Engine shader fix.
- **Run Command**: run any installer or Windows program once in a bottle.

## Running Stray

1. Download **CrossOver 24 Wine**, then make a bottle with it.
2. Install **C++ Runtimes** in the bottle.
3. **Add Game** and pick `Stray.exe`. Keep graphics on **Wine DirectX (Vulkan)** and the **Unreal Engine shader fix** on (both are set automatically).
4. Double-click Stray. The first launch builds shaders and can sit on a black screen for a few minutes. Setting graphics to Low in the game helps.

Stray uses geometry shaders, which Metal doesn't have, so DXVK shows a black screen with it. Some effects are missing with Wine DirectX too.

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
~/Library/Application Support/Bottle/Runtime           (Wine latest)
~/Library/Application Support/Bottle/Engines/WineCX24  (CrossOver 24 Wine)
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

Wine builds by [Gcenx](https://github.com/Gcenx/macOS_Wine_builds). CrossOver 24 Wine engine and helper libraries from [Sikarugir](https://github.com/Sikarugir-App). Wine on the Mac exists thanks to CodeWeavers, makers of CrossOver.
