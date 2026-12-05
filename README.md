# Bottle

A small CrossOver-style Mac app for running Windows games with Wine. Made for an Intel iMac first; the app itself is universal (Intel and Apple Silicon).

## What it does (version 1.0)

- Downloads Wine (Gcenx's macOS builds) into the app's own folder.
- Makes **bottles**: separate Windows setups, one per game.
- Opens Wine Settings, the bottle's C: drive, and stops everything running in a bottle.

Coming next: Visual C++ runtimes, DXVK (DirectX 11), adding a game's `.exe` and a Play button. First target: Stray (`-dx11`).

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

Deleting a bottle in the app moves its folder to the Trash.

## Building

GitHub Actions (`.github/workflows/build-dmg.yml`) builds on every push:

1. `swift build -c release --arch arm64 --arch x86_64`
2. `scripts/make-app.sh` wraps it in `Bottle.app`, ad-hoc signs it and makes the DMG.
3. On `main`, the DMG is published as the `latest` release.

The version is `CFBundleShortVersionString` in `Resources/Info.plist`. The build number is counted by the workflow (`Bottle-1.0.dmg`, then `Bottle-1.0-2.dmg`, ...).

## Credits

Wine builds by [Gcenx](https://github.com/Gcenx/macOS_Wine_builds). Wine on the Mac exists thanks to CodeWeavers, makers of CrossOver.
