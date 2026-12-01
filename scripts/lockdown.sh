#!/bin/bash
# Focus Locker - lock your Mac account (Time Vault).
#
#   cd ~/ninja/focuslocker.app && sudo ./scripts/lockdown.sh            # do it
#   sudo ./scripts/lockdown.sh --dry-run                                # checks + plan, changes nothing
#   sudo ./scripts/lockdown.sh --resume                                 # finish a run that stopped halfway
#
# What it does, in order. Any failure stops it with NO further changes:
#   1. Checks: root, protection daemon running (3.1.0+), real user known (not root).
#   2. Checks: you are an admin now, and no "lockadmin" account exists yet.
#   3. Asks the daemon for a new random password (kept in the Time Vault, root only).
#   4. Creates a hidden admin account "lockadmin" with that password.
#   5. Verifies: the password logs in, lockadmin is an admin, and the vault holds the same password.
#      If not: deletes lockadmin, stops. You stay admin.
#   6. Seals the password in the vault (from now on: request it in the app, wait 24h, see it 10 min).
#   7. Only then: makes YOUR account Standard. Verifies it.
#
# The password is never printed, logged, or written to disk by this script. It lives in a shell
# variable for a few seconds. `sysadminctl` and `dscl -authonly` only accept it as a command-line
# argument, so it is visible to `ps` on this Mac for a fraction of a second while they run.
# Nobody but you is logged in, and you are admin at that moment anyway.
#
# Secure token: lockadmin is created without a secure token (that would need your password typed
# in). It does not need one: your account keeps its token and still unlocks FileVault at startup.
#
# Undo (after the 24h reveal in Focus Locker -> Vault -> Mac admin password):
#   System Settings -> Users & Groups -> your name -> "Allow this user to administer this computer"
#   (type lockadmin + the password when asked), or in Terminal:
#   su lockadmin            then    sudo dseditgroup -o edit -a <you> -t user admin
#
# Testing: LOCKDOWN_TEST_MODE=1 LOCKDOWN_STUB_DIR=<dir> runs against stub commands from <dir>
# (see scripts/tests/test_lockdown.sh). Test mode refuses to run as root and never calls a real
# system command that changes anything.

set -euo pipefail
umask 077
set +x   # never trace: the password would show up

ADMIN_NAME="lockadmin"
ADMIN_FULL_NAME="Focus Locker Admin"
MIN_DAEMON_VERSION="3.1.0"
LABEL="com.focuslocker.enforcer"

DRY_RUN=0
RESUME=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --resume) RESUME=1 ;;
    -h|--help) sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg (use --dry-run, --resume, --help)" >&2; exit 64 ;;
  esac
done

say()  { printf '==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
fail() { printf '\nStopped: %s\n' "$1" >&2; [ $# -ge 2 ] && printf '%s\n' "$2" >&2; printf 'Nothing else was changed.\n' >&2; exit 1; }

# --- Commands. Every system command goes through one of these variables. -----------------
if [ "${LOCKDOWN_TEST_MODE:-0}" = "1" ]; then
  [ "$(/usr/bin/id -u)" != "0" ] || { echo "Test mode must not run as root." >&2; exit 70; }
  STUB_DIR="${LOCKDOWN_STUB_DIR:?LOCKDOWN_STUB_DIR is required in test mode}"
  case "$STUB_DIR" in /*) ;; *) echo "LOCKDOWN_STUB_DIR must be absolute." >&2; exit 70 ;; esac
  ID="$STUB_DIR/id"; DSCL="$STUB_DIR/dscl"; DSEDITGROUP="$STUB_DIR/dseditgroup"
  SYSADMINCTL="$STUB_DIR/sysadminctl"; LAUNCHCTL="$STUB_DIR/launchctl"; ENFORCER="$STUB_DIR/enforcer"
  for c in "$ID" "$DSCL" "$DSEDITGROUP" "$SYSADMINCTL" "$LAUNCHCTL" "$ENFORCER"; do
    [ -x "$c" ] || { echo "Missing stub: $c" >&2; exit 70; }
  done
else
  unset LOCKDOWN_STUB_DIR
  ID=/usr/bin/id; DSCL=/usr/bin/dscl; DSEDITGROUP=/usr/sbin/dseditgroup
  SYSADMINCTL=/usr/sbin/sysadminctl; LAUNCHCTL=/bin/launchctl
  ENFORCER=/Library/PrivilegedHelperTools/com.focuslocker.enforcer
fi

# 1.2.3 >= 1.2.0 ? (numeric, dot separated)
version_at_least() {
  local IFS=.
  # shellcheck disable=SC2206
  local have=($1) want=($2) i
  for i in 0 1 2; do
    local h="${have[$i]:-0}" w="${want[$i]:-0}"
    case "$h$w" in *[!0-9]*) return 1 ;; esac
    if [ "$h" -gt "$w" ]; then return 0; fi
    if [ "$h" -lt "$w" ]; then return 1; fi
  done
  return 0
}

is_admin() { "$DSEDITGROUP" -o checkmember -m "$1" admin 2>/dev/null | grep -q '^yes'; }
account_exists() { "$DSCL" . -read "/Users/$1" UniqueID >/dev/null 2>&1; }
vault_phase() { "$ENFORCER" --vault-phase macAdmin 2>/dev/null || true; }

# The vault's copy (on disk) equals $1. Password goes over stdin, not argv.
vault_holds() { printf '%s' "$1" | "$ENFORCER" --vault-check-admin-secret >/dev/null 2>&1; }

password_logs_in() { "$DSCL" . -authonly "$ADMIN_NAME" "$1" >/dev/null 2>&1; }

looks_like_password() {
  [ "${#1}" -eq 24 ] || return 1
  case "$1" in *[!ABCDEFGHJKMNPQRSTUVWXYZ23456789]*) return 1 ;; esac
  return 0
}

PW=""
cleanup() { PW=""; unset PW; }
trap cleanup EXIT

# --- 1. Who, what, is protection running -------------------------------------------------
say "Checking"
[ "$("$ID" -u)" = "0" ] || fail "Run with sudo." "  cd ~/ninja/focuslocker.app && sudo ./scripts/lockdown.sh"

"$LAUNCHCTL" print "system/$LABEL" >/dev/null 2>&1 \
  || fail "Focus Locker protection is not running." "Install it first: sudo ./scripts/install.sh"
[ -x "$ENFORCER" ] || fail "Protection binary missing at $ENFORCER." "Install it first: sudo ./scripts/install.sh"
DAEMON_VERSION="$("$ENFORCER" --daemon-version 2>/dev/null || true)"
[ -n "$DAEMON_VERSION" ] || fail "Protection is installed but did not answer."
version_at_least "$DAEMON_VERSION" "$MIN_DAEMON_VERSION" \
  || fail "Protection is version $DAEMON_VERSION. Need $MIN_DAEMON_VERSION or newer." "Rebuild, then: sudo ./scripts/install.sh"
note "Protection $DAEMON_VERSION: OK"

REAL_USER="${SUDO_USER:-}"
[ -n "$REAL_USER" ] || fail "Can't tell who you are (SUDO_USER is empty)." "Run it from your own account with sudo, not from a root shell."
[ "$REAL_USER" != "root" ] || fail "Run it from your own account with sudo, not as root."
[ "$REAL_USER" != "$ADMIN_NAME" ] || fail "Run it from your own account, not from $ADMIN_NAME."
REAL_UID="$("$ID" -u "$REAL_USER" 2>/dev/null || true)"
[ -n "$REAL_UID" ] && [ "$REAL_UID" != "0" ] || fail "User '$REAL_USER' not found or is root."
note "Your account: $REAL_USER"

# --- 2. You are admin now; lockadmin state matches the mode -------------------------------
is_admin "$REAL_USER" || fail "'$REAL_USER' is not an admin, so there is nothing to lock." \
  "Already locked? Request the Mac admin password in Focus Locker -> Vault."

PHASE="$(vault_phase)"
[ -n "$PHASE" ] || fail "Could not read the Time Vault from protection."
note "Vault, Mac admin password: $PHASE"

if [ "$RESUME" = "1" ]; then
  account_exists "$ADMIN_NAME" || fail "--resume needs an existing '$ADMIN_NAME' account. There is none." \
    "Run without --resume."
  [ "$PHASE" != "notSetUp" ] || fail "--resume: the vault has no Mac admin password." \
    "Delete the account (sudo sysadminctl -deleteUser $ADMIN_NAME), then run without --resume."
else
  if account_exists "$ADMIN_NAME"; then
    fail "An account named '$ADMIN_NAME' already exists." \
      "If an earlier run stopped halfway: sudo ./scripts/lockdown.sh --resume"
  fi
  case "$PHASE" in
    notSetUp|unsealed) ;;
    *) fail "The vault already holds a sealed Mac admin password, but '$ADMIN_NAME' is missing." \
            "Not safe to continue. Ask for help; nothing was changed." ;;
  esac
fi

if [ "$DRY_RUN" = "1" ]; then
  echo
  say "Dry run. All checks passed. Nothing was changed. The real run would:"
  if [ "$RESUME" = "1" ]; then
    note "1. Read the saved password from the vault (root only)."
    note "2. Verify it logs in to '$ADMIN_NAME', that '$ADMIN_NAME' is admin, and the vault matches."
    note "3. Seal it in the vault (if not sealed yet)."
    note "4. Make '$REAL_USER' a Standard user, then check that worked."
  else
    note "1. Get a new 24-character password from the vault (never shown)."
    note "2. Create hidden admin account '$ADMIN_NAME' ($ADMIN_FULL_NAME)."
    note "3. Verify the password logs in, '$ADMIN_NAME' is admin, and the vault matches."
    note "   If anything fails: delete '$ADMIN_NAME' and stop. You stay admin."
    note "4. Seal the password in the vault."
    note "5. Make '$REAL_USER' a Standard user, then check that worked."
  fi
  exit 0
fi

# Undo step 4 when we created the account in this run.
CREATED=0
rollback() {
  local why="$1"
  if [ "$CREATED" = "1" ]; then
    say "Undoing: deleting '$ADMIN_NAME'"
    "$SYSADMINCTL" -deleteUser "$ADMIN_NAME" >/dev/null 2>&1 || true
    if account_exists "$ADMIN_NAME"; then
      printf '\nStopped: %s\n' "$why" >&2
      printf "Could not delete '%s'. Delete it in System Settings -> Users & Groups.\n" "$ADMIN_NAME" >&2
      printf "You are still an admin. Your account was not changed.\n" >&2
      exit 1
    fi
  fi
  printf '\nStopped: %s\n' "$why" >&2
  printf "You are still an admin. Your account was not changed.\n" >&2
  exit 1
}

if [ "$RESUME" = "1" ]; then
  # --- 3 (resume). Saved password --------------------------------------------------------
  say "Reading the saved password from the vault"
  PW="$("$ENFORCER" --vault-read-admin-secret 2>/dev/null)" || PW=""
  looks_like_password "$PW" || fail "The vault did not return a usable password."
  "$DSCL" . -create "/Users/$ADMIN_NAME" IsHidden 1 >/dev/null 2>&1 || true
else
  # --- 3. New password ---------------------------------------------------------------------
  say "Getting a new password from the vault"
  PW="$("$ENFORCER" --vault-create-admin-secret 2>/dev/null)" || PW=""
  looks_like_password "$PW" || fail "The vault did not return a usable password."

  # --- 4. Hidden admin -----------------------------------------------------------------
  say "Creating hidden admin '$ADMIN_NAME'"
  CREATED=1
  "$SYSADMINCTL" -addUser "$ADMIN_NAME" -fullName "$ADMIN_FULL_NAME" -password "$PW" -admin </dev/null >/dev/null 2>&1 || true
  account_exists "$ADMIN_NAME" || rollback "Could not create '$ADMIN_NAME'."
  "$DSCL" . -create "/Users/$ADMIN_NAME" IsHidden 1 >/dev/null 2>&1 || rollback "Could not hide '$ADMIN_NAME'."
fi

# --- 5. Verify, three ways ------------------------------------------------------------------
say "Verifying '$ADMIN_NAME'"
if ! password_logs_in "$PW"; then
  [ "$RESUME" = "1" ] && fail "The saved password does not log in to '$ADMIN_NAME'." \
    "Delete it (sudo sysadminctl -deleteUser $ADMIN_NAME), then run without --resume."
  rollback "The new password does not log in to '$ADMIN_NAME'."
fi
note "Password works: OK"
if ! is_admin "$ADMIN_NAME"; then
  [ "$RESUME" = "1" ] && fail "'$ADMIN_NAME' is not an admin." \
    "Delete it (sudo sysadminctl -deleteUser $ADMIN_NAME), then run without --resume."
  rollback "'$ADMIN_NAME' is not an admin."
fi
note "'$ADMIN_NAME' is admin: OK"
if ! vault_holds "$PW"; then
  [ "$RESUME" = "1" ] && fail "The vault's saved password does not match."
  rollback "The vault did not save the same password."
fi
note "Vault holds the same password: OK"

# --- 6. Seal ----------------------------------------------------------------------------------
say "Sealing the password in the vault"
if [ "$(vault_phase)" = "unsealed" ]; then
  "$ENFORCER" --vault-seal macAdmin >/dev/null 2>&1 || true
fi
case "$(vault_phase)" in
  sealed|waiting|visible) note "Sealed: OK" ;;
  *) if [ "$RESUME" = "1" ]; then fail "Could not seal the password."; fi
     rollback "Could not seal the password." ;;
esac
PW=""

# --- 7. Demote you (last step) -------------------------------------------------------------
# Final re-check right before the only step that takes something away.
if ! is_admin "$ADMIN_NAME"; then
  printf "\nStopped: '%s' is not admin any more. Not demoting you. You are still admin.\n" "$ADMIN_NAME" >&2
  exit 1
fi
say "Making '$REAL_USER' a Standard user"
"$DSEDITGROUP" -o edit -d "$REAL_USER" -t user admin >/dev/null 2>&1 || true
if is_admin "$REAL_USER"; then
  printf "\n'%s' is still an admin (macOS refused, or another group grants admin).\n" "$REAL_USER" >&2
  printf "Nothing is locked yet. '%s' exists and its password is sealed in the vault.\n" "$ADMIN_NAME" >&2
  printf "Try again: sudo ./scripts/lockdown.sh --resume\n" >&2
  exit 1
fi
note "'$REAL_USER' is Standard: OK"

cat <<EOF

Done. Your Mac account is locked.
  - '$REAL_USER' is now a Standard user. sudo, Login Items and clock changes need '$ADMIN_NAME'.
  - '$ADMIN_NAME' is a hidden admin. Its password is sealed in the Time Vault.

To get admin back:
  1. Focus Locker -> Vault -> Mac admin password -> Request. Wait 24 hours.
  2. It shows for 10 minutes. Then either:
     - System Settings -> Users & Groups -> '$REAL_USER' -> turn on
       "Allow this user to administer this computer" (sign in as $ADMIN_NAME), or
     - Terminal:  su $ADMIN_NAME     then   sudo dseditgroup -o edit -a $REAL_USER -t user admin

Reinstalling Focus Locker now needs '$ADMIN_NAME' (same 24h request):
     su $ADMIN_NAME     then   sudo "$(cd "$(dirname "$0")" && pwd)/install.sh"

Emergency (protection broken, vault unreachable): restart into macOS Recovery and reset a
password with your Apple Account or FileVault recovery key. Your own account still logs in.
EOF
