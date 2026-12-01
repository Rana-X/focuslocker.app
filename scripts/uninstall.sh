#!/bin/zsh
# Focus Locker - remove website protection.
#
#   sudo ./scripts/uninstall.sh
#
# Needs an open unlock window: tap 1000 times in the app (window lasts
# 2 minutes), OR a finished 24-hour timer. The running daemon checks this, not this script.

set -euo pipefail

LABEL="com.focuslocker.enforcer"
BIN_DEST="/Library/PrivilegedHelperTools/com.focuslocker.enforcer"
PLIST_DEST="/Library/LaunchDaemons/com.focuslocker.enforcer.plist"
STATE_DIR="/Library/Application Support/FocusLocker"
LOG_DIR="/Library/Logs/FocusLocker"

say()  { print -P "%B==>%b $*"; }
fail() { print -P "%F{red}%BError:%b%f $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || fail "Run with sudo:  sudo $0"

if launchctl print "system/$LABEL" >/dev/null 2>&1 && [[ -x "$BIN_DEST" ]]; then
  say "Asking protection for permission"
  if ! "$BIN_DEST" --authorize-uninstall; then
    fail "Open Focus Locker and tap 1000 times first."
  fi
else
  print "Protection is not running. Cleaning up what is left."
fi

say "Stopping protection"
launchctl bootout "system/$LABEL" 2>/dev/null || true
sleep 1

say "Removing blocks"
if [[ -x "$BIN_DEST" ]]; then
  "$BIN_DEST" --teardown || true
fi

rm -f "$PLIST_DEST" "$BIN_DEST"
# Keep the Time Vault (vault.json): it may hold the only copy of the lockadmin password.
# Everything else in the state folder goes.
if [[ -d "$STATE_DIR" ]]; then
  find "$STATE_DIR" -mindepth 1 -maxdepth 1 ! -name 'vault*.json' -exec rm -rf {} +
  if [[ -n "$(find "$STATE_DIR" -maxdepth 1 -name 'vault*.json' -print -quit)" ]]; then
    print "Kept the Time Vault in $STATE_DIR (root only). Reinstall to use it again."
  else
    rmdir "$STATE_DIR" 2>/dev/null || true
  fi
fi
rm -rf "$LOG_DIR"
dscacheutil -flushcache || true
killall -HUP mDNSResponder 2>/dev/null || true

cat <<'EOF'

Removed. Website blocking is off.
The app is still in /Applications. Drag it to the Trash if you want it gone.
Restart your browsers.
EOF
