#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

JOBS="$(sysctl -n hw.logicalcpu 2>/dev/null || echo 8)"
echo "▸ Compiling 2D Puppet Studio (Apple Silicon arm64 Release, -O WMO, ${JOBS} cores)..."
swift build -c release --arch arm64 -j "$JOBS" \
    -Xswiftc -O \
    -Xswiftc -whole-module-optimization

BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)/2DPuppetStudio"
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

# Also copy cleanly to workspace built-apps/ alongside the Electron build
if [ -d "../built-apps" ]; then
    rm -rf "../built-apps/Puppet Studio.app" "../built-apps/2D Puppet Studio (Native Apple Silicon).app"
    cp -R "$APP_DIR" "../built-apps/2D Puppet Studio (Native Apple Silicon).app"
fi

echo "✓ Built native Apple Silicon app: $(pwd)/$APP_DIR"
echo "  Architecture: $(lipo -archs "$APP_DIR/Contents/MacOS/2DPuppetStudio")"
echo "  Binary size:  $(du -h "$APP_DIR/Contents/MacOS/2DPuppetStudio" | cut -f1)"
