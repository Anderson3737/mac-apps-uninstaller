#!/bin/zsh
# Creates a fake app plus fake leftover files to test uninstalling safely.
# Usage: make-test-app.sh [Name]   (default: UninstallerTestApp)
# Everything is named "<Name>" / "local.<name>.app".
set -euo pipefail

NAME="${1:-UninstallerTestApp}"
LOWER="$(echo "$NAME" | tr '[:upper:]' '[:lower:]')"
APP="$HOME/Applications/$NAME.app"
ID="local.$LOWER.app"
LIB="$HOME/Library"

mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
# A tiny real app (no window) so it can be launched and asked to quit.
SRC="$(mktemp -t uninstaller-test).swift"
printf 'import AppKit\nlet app = NSApplication.shared\napp.setActivationPolicy(.accessory)\napp.run()\n' > "$SRC"
swiftc -O "$SRC" -o "$APP/Contents/MacOS/$NAME" 2>/dev/null
rm -f "$SRC"
codesign --force --sign - "$APP" 2>/dev/null
dd if=/dev/zero of="$APP/Contents/MacOS/payload.bin" bs=1m count=2 2>/dev/null

# Exact matches (selected by default)
defaults write "$ID" testKey -string "hello"
mkdir -p "$LIB/Caches/$ID" && dd if=/dev/zero of="$LIB/Caches/$ID/cache.db" bs=1k count=300 2>/dev/null
mkdir -p "$LIB/Application Support/$NAME" && echo data > "$LIB/Application Support/$NAME/data.json"
mkdir -p "$LIB/Saved Application State/$ID.savedState" && echo state > "$LIB/Saved Application State/$ID.savedState/windows.plist"
mkdir -p "$LIB/Logs/$NAME" && echo log > "$LIB/Logs/$NAME/app.log"
mkdir -p "$LIB/HTTPStorages/$ID" && echo cookies > "$LIB/HTTPStorages/$ID/httpstorages.sqlite"

# Possible match (left unchecked by default)
mkdir -p "$LIB/Application Support/$NAME Helper" && echo shared > "$LIB/Application Support/$NAME Helper/shared.txt"

echo "Created $APP and its test leftovers."
