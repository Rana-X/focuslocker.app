#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="FocusLocker"
AGENT_NAME="FocusLockerAgent"
BUILD_DIR="$ROOT_DIR/.build/release"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/$APP_NAME.app"
AGENT_APP_DIR="$APP_DIR/Contents/Library/LoginItems/$AGENT_NAME.app"
ICON_WORK_DIR="$ROOT_DIR/.build/app-icon"
ICONSET_DIR="$ICON_WORK_DIR/AppIcon.iconset"
ICNS_FILE="$ICON_WORK_DIR/AppIcon.icns"

cd "$ROOT_DIR"

swift build -c release

rm -rf "$APP_DIR"
rm -rf "$ICON_WORK_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$APP_DIR/Contents/Library/LoginItems"
mkdir -p "$AGENT_APP_DIR/Contents/MacOS" "$AGENT_APP_DIR/Contents/Resources"
mkdir -p "$ICONSET_DIR"

# App icon: the brand icon set lives in AppResources/Assets.xcassets (made from brand/icon-mac-1024.png).
cp "$ROOT_DIR"/AppResources/Assets.xcassets/AppIcon.appiconset/icon_*.png "$ICONSET_DIR/"

iconutil -c icns "$ICONSET_DIR" -o "$ICNS_FILE"

cp "$BUILD_DIR/$APP_NAME" "$APP_DIR/Contents/MacOS/$APP_NAME"
cp "$BUILD_DIR/$AGENT_NAME" "$AGENT_APP_DIR/Contents/MacOS/$AGENT_NAME"
cp "$BUILD_DIR/FocusLockerEnforcer" "$APP_DIR/Contents/MacOS/FocusLockerEnforcer"
install -m 755 "$ROOT_DIR/scripts/install.sh" "$APP_DIR/Contents/Resources/install.sh"
install -m 755 "$ROOT_DIR/scripts/uninstall.sh" "$APP_DIR/Contents/Resources/uninstall.sh"
cp "$ROOT_DIR/AppResources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$ROOT_DIR/AppResources/$AGENT_NAME-Info.plist" "$AGENT_APP_DIR/Contents/Info.plist"
cp "$ICNS_FILE" "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$ICNS_FILE" "$AGENT_APP_DIR/Contents/Resources/AppIcon.icns"

chmod +x "$APP_DIR/Contents/MacOS/$APP_NAME"
chmod +x "$AGENT_APP_DIR/Contents/MacOS/$AGENT_NAME"
codesign --force --sign - --identifier com.focuslocker.enforcer "$APP_DIR/Contents/MacOS/FocusLockerEnforcer" >/dev/null
codesign --force --sign - "$AGENT_APP_DIR" >/dev/null
codesign --force --sign - "$APP_DIR" >/dev/null

echo "$APP_DIR"
