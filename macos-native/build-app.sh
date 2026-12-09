#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

echo "▸ Compiling 2D Puppet Studio (Release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/2DPuppetStudio"
APP_DIR="build/2D Puppet Studio.app"

rm -rf "$APP_DIR" "build/Puppet Studio.app" "build/HandOSC Native.app"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/2DPuppetStudio"
cp "Info.plist" "$APP_DIR/Contents/Info.plist"
if [ -f "Resources/AppIcon.icns" ]; then
    cp "Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi
if [ -f "../human_character.puppet.json" ]; then
    cp "../human_character.puppet.json" "$APP_DIR/Contents/Resources/human_character.puppet.json"
fi

# Strip extended attributes (Finder info/resource forks) before signing
xattr -cr "$APP_DIR"

# Ad-hoc codesign so macOS TCC camera permissions bind cleanly to the app bundle
codesign --force --deep --sign - "$APP_DIR"

echo "✓ Built native macOS app: $(pwd)/$APP_DIR"
echo "  Binary size: $(du -h "$APP_DIR/Contents/MacOS/2DPuppetStudio" | cut -f1)"
