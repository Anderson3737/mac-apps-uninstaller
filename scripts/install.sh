#!/bin/zsh
# Builds the app and installs it into /Applications, replacing the previous copy.
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Mac Apps Uninstaller"
DEST="/Applications/${APP_NAME}.app"

./scripts/build-app.sh

# Quit the installed copy if it's open.
osascript -e "tell application id \"local.macappsuninstaller\" to quit" 2>/dev/null || true
for _ in {1..20}; do
  pgrep -f "${DEST}/Contents/MacOS" >/dev/null || break
  sleep 0.25
done

rm -rf "$DEST"
ditto "build/${APP_NAME}.app" "$DEST"
codesign --verify --deep "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
open "$DEST"
echo "Installed: $DEST"
