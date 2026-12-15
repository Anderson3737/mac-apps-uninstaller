#!/bin/zsh
# Installs a fake app the way real system apps are installed, to test removal
# that needs the administrator password. Asks for your password (sudo).
#
# Creates:
#   /Applications/UninstallerSystemTest.app       (root-owned, installed from a .pkg)
#   /usr/local/bin/uninstallersystemtest-cli      (installed by the same .pkg)
#   receipt local.uninstallersystemtest.pkg       (in /private/var/db/receipts)
#   /Library/Application Support/UninstallerSystemTest
#   /Library/LaunchDaemons/local.uninstallersystemtest.app.daemon.plist (running)
#   ~/Library/Preferences/local.uninstallersystemtest.app.plist
set -euo pipefail

ID="local.uninstallersystemtest.app"
PKG_ID="local.uninstallersystemtest.pkg"
WORK="$(mktemp -d -t uninstaller-systemtest)"
ROOT="$WORK/root"
APP="$ROOT/Applications/UninstallerSystemTest.app"

mkdir -p "$APP/Contents/MacOS" "$ROOT/usr/local/bin"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleName</key><string>UninstallerSystemTest</string>
  <key>CFBundleExecutable</key><string>UninstallerSystemTest</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
printf 'import AppKit\nlet app = NSApplication.shared\napp.setActivationPolicy(.accessory)\napp.run()\n' > "$WORK/main.swift"
swiftc -O "$WORK/main.swift" -o "$APP/Contents/MacOS/UninstallerSystemTest" 2>/dev/null
codesign --force --sign - "$APP" 2>/dev/null
printf '#!/bin/sh\necho "fake tool"\n' > "$ROOT/usr/local/bin/uninstallersystemtest-cli"
chmod +x "$ROOT/usr/local/bin/uninstallersystemtest-cli"

pkgbuild --root "$ROOT" --identifier "$PKG_ID" --version 1.0 --install-location / "$WORK/test.pkg" >/dev/null

echo "Installing (your password may be requested)…"
sudo installer -pkg "$WORK/test.pkg" -target / >/dev/null

sudo mkdir -p "/Library/Application Support/UninstallerSystemTest"
echo data | sudo tee "/Library/Application Support/UninstallerSystemTest/data.txt" >/dev/null

DAEMON="/Library/LaunchDaemons/$ID.daemon.plist"
sudo tee "$DAEMON" >/dev/null <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$ID.daemon</string>
  <key>ProgramArguments</key><array><string>/bin/sleep</string><string>86400</string></array>
  <key>RunAtLoad</key><true/>
</dict></plist>
PLIST
sudo chown root:wheel "$DAEMON" && sudo chmod 644 "$DAEMON"
sudo launchctl bootstrap system "$DAEMON"

defaults write "$ID" testKey -string "hello"
rm -rf "$WORK"

echo
echo "Done. Check:"
ls -ld /Applications/UninstallerSystemTest.app /usr/local/bin/uninstallersystemtest-cli "$DAEMON"
pkgutil --pkgs | grep "$PKG_ID"
sudo launchctl print "system/$ID.daemon" | grep -m1 "state"
