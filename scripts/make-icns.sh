#!/bin/zsh
# Regenerates Resources/Icon/AppIcon.icns from scripts/make-icon.swift.
set -euo pipefail
cd "$(dirname "$0")/.."

SET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$SET"
# Draw each size directly (sharper than shrinking the 1024 image).
for size in 16 32 128 256 512; do
  swift scripts/make-icon.swift "$SET/icon_${size}x${size}.png" $size >/dev/null
  swift scripts/make-icon.swift "$SET/icon_${size}x${size}@2x.png" $((size * 2)) >/dev/null
done
swift scripts/make-icon.swift Resources/Icon/icon-1024.png 1024 >/dev/null
iconutil -c icns "$SET" -o Resources/Icon/AppIcon.icns
rm -rf "$(dirname "$SET")"
echo "Wrote Resources/Icon/AppIcon.icns"
