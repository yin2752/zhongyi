#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
ARCH="$(uname -m)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/AppBundle/Info.plist")"

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/CodexBar Four Orbs.app"
ZIP_PATH="$DIST_DIR/CodexBar-Four-Orbs-v${VERSION}-macOS-${ARCH}.zip"

echo "==> Building CodexBar ($CONFIG, $ARCH)..."
cd "$ROOT_DIR"
swift build -c "$CONFIG" --product CodexBar

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN_PATH="$BIN_DIR/CodexBar"

rm -rf "$APP_BUNDLE" "$ZIP_PATH"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/Frameworks"

cp "$ROOT_DIR/AppBundle/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/CodexBar"
chmod +x "$APP_BUNDLE/Contents/MacOS/CodexBar"

if [ "$CONFIG" = "release" ]; then
  strip -x "$APP_BUNDLE/Contents/MacOS/CodexBar" || true
fi

cp -R "$ROOT_DIR/AppBundle/Resources/"* "$APP_BUNDLE/Contents/Resources/"

for bundle in "$BIN_DIR"/*.bundle; do
  [ -d "$bundle" ] && cp -R "$bundle" "$APP_BUNDLE/Contents/Resources/"
done

# Embed Sparkle.framework from build artifacts
SPARKLE_FW="$(find "$ROOT_DIR/.build" -type d -name "Sparkle.framework" -path "*macos*" | head -n 1 || true)"
if [ -n "$SPARKLE_FW" ]; then
  cp -R "$SPARKLE_FW" "$APP_BUNDLE/Contents/Frameworks/"
fi

if ! otool -l "$APP_BUNDLE/Contents/MacOS/CodexBar" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BUNDLE/Contents/MacOS/CodexBar"
fi

echo "==> Ad-hoc signing app bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --strict --deep "$APP_BUNDLE"

echo "==> Creating release zip: $ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
ls -lh "$ZIP_PATH"
echo "Done!"
