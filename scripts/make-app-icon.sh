#!/bin/bash
# Rebuilds every app icon from the brand master (1024 px PNG):
#   AppResources/AppIcon.icns                       (all 10 sizes, 16 … 512@2x = 1024 px)
#   AppResources/Assets.xcassets/AppIcon.appiconset (all 10 mac slots)
#
#   ./scripts/make-app-icon.sh [/path/icon-mac-1024.png]
#
# Why a checked-in .icns: Xcode's actool writes a thinned AppIcon.icns (16/32/128/256 only)
# even with --include-all-app-icons, so Finder/Get Info/Dock fall back to blurry upscales.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:-$ROOT/../brand/icon-mac-1024.png}"
[ "$(sips -g pixelWidth "$SRC" | awk '/pixelWidth/ {print $2}')" = "1024" ] || { echo "Need a 1024 px PNG: $SRC" >&2; exit 1; }

SET="$ROOT/AppResources/Assets.xcassets/AppIcon.appiconset"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
ICONSET="$WORK/AppIcon.iconset"; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  d=$((s * 2))
  sips -s format png -z "$s" "$s" "$SRC" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -s format png -z "$d" "$d" "$SRC" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
cp "$ICONSET"/*.png "$SET/"
iconutil -c icns -o "$ROOT/AppResources/AppIcon.icns" "$ICONSET"

# Verify: 10 files, 512@2x is 1024 px.
CHECK="$WORK/check.iconset"
iconutil -c iconset -o "$CHECK" "$ROOT/AppResources/AppIcon.icns"
count="$(ls "$CHECK" | wc -l | tr -d ' ')"
big="$(sips -g pixelWidth "$CHECK/icon_512x512@2x.png" | awk '/pixelWidth/ {print $2}')"
[ "$count" = "10" ] && [ "$big" = "1024" ] || { echo "icns check failed: $count files, 512@2x=$big px" >&2; exit 1; }
echo "AppIcon.icns: $count sizes, 512@2x = ${big}px"
