#!/bin/zsh
# Builds "Mac Apps Uninstaller.app" into ./build (release, ad-hoc signed for personal use).
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Mac Apps Uninstaller"
EXEC="MacAppsUninstaller"
OUT="build/${APP_NAME}.app"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/${EXEC}"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN" "$OUT/Contents/MacOS/${EXEC}"
cp Resources/Info.plist "$OUT/Contents/Info.plist"
cp Resources/Icon/AppIcon.icns "$OUT/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$OUT"
touch "$OUT"  # so Finder and the Dock pick up icon changes
echo "Built: $OUT"
