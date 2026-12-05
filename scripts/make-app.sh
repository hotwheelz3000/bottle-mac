#!/bin/bash
# Wraps the compiled binary in Bottle.app, ad-hoc signs it and makes a .dmg.
# Run after: swift build -c release --arch arm64 --arch x86_64
# Usage: scripts/make-app.sh <dmg-file-name-without-.dmg>
set -euo pipefail

NAME="Bottle"
OUT="${1:-$NAME}"
PLIST="Resources/Info.plist"
BIN=".build/apple/Products/Release/$NAME"
APP="dist/$NAME.app"

if [ ! -f "$BIN" ]; then
  echo "::error::Built binary not found at $BIN"
  exit 1
fi

rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"
cp "$PLIST" "$APP/Contents/Info.plist"
# Everything else in Resources/ (icon, images) goes into the app's Resources folder.
find Resources -mindepth 1 -maxdepth 1 ! -name Info.plist -exec cp -R {} "$APP/Contents/Resources/" \;
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ad-hoc signature: Apple Silicon Macs refuse to run unsigned code.
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
lipo -info "$APP/Contents/MacOS/$NAME"

mkdir -p dist/dmg
cp -R "$APP" dist/dmg/
ln -s /Applications dist/dmg/Applications
hdiutil create -volname "$NAME" -srcfolder dist/dmg -ov -format UDZO "dist/$OUT.dmg"
ls -la dist
