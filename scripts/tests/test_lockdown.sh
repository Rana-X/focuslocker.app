#!/bin/bash
# Tests scripts/lockdown.sh against stub commands in a temp folder.
# Runs as YOUR user (never root). No real dscl / sysadminctl / dseditgroup / daemon is touched:
# lockdown.sh in LOCKDOWN_TEST_MODE only calls the stubs written below.
#
#   ./scripts/tests/test_lockdown.sh

set -uo pipefail
[ "$(/usr/bin/id -u)" != "0" ] || { echo "Do not run tests as root." >&2; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../lockdown.sh"
PW_GOOD="ABCDEFGHJKMNPQRSTUVWXYZ2"
PASS=0; FAILS=0
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lockdown-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

make_stubs() {
  local bin="$1"
  mkdir -p "$bin"
  # Every stub logs its call, then acts on files in $STATE.
  cat > "$bin/_lib" <<'LIB'
STATE="$(cd "$(dirname "$0")/../state" && pwd)"
echo "$(basename "$0") $*" >> "$STATE/calls.log"
flag() { [ -e "$STATE/flag_$1" ]; }
in_list() { grep -qx "$2" "$STATE/$1" 2>/dev/null; }
add_to() { in_list "$1" "$2" || echo "$2" >> "$STATE/$1"; }
remove_from() { grep -vx "$2" "$STATE/$1" > "$STATE/$1.tmp" 2>/dev/null; mv "$STATE/$1.tmp" "$STATE/$1"; }
LIB
  cat > "$bin/id" <<'S'
#!/bin/bash
. "$(dirname "$0")/_lib"
if [ "$1" = "-u" ] && [ $# -eq 1 ]; then cat "$STATE/euid"; exit 0; fi
if [ "$1" = "-u" ]; then in_list users "$2" && { echo 501; exit 0; }; exit 1; fi
exit 1
S
  cat > "$bin/launchctl" <<'S'
#!/bin/bash
. "$(dirname "$0")/_lib"
flag daemon_down && exit 113
exit 0
S
  cat > "$bin/dseditgroup" <<'S'
#!/bin/bash
. "$(dirname "$0")/_lib"
# -o checkmember -m USER admin   |   -o edit -d USER -t user admin
if [ "$2" = "checkmember" ]; then
  if in_list admins "$4"; then echo "yes $4 is a member of admin"; else echo "no $4 is NOT a member of admin"; fi
  exit 0
fi
if [ "$2" = "edit" ] && [ "$3" = "-d" ]; then
  flag demote_noop || remove_from admins "$4"; exit 0
fi
exit 1
S
  cat > "$bin/sysadminctl" <<'S'
#!/bin/bash
. "$(dirname "$0")/_lib"
if [ "$1" = "-addUser" ]; then
  name="$2"; pw=""
  while [ $# -gt 0 ]; do [ "$1" = "-password" ] && pw="$2"; shift; done
  flag fail_create && { echo "Creating user record failed" >&2; exit 0; }   # real sysadminctl often exits 0 on failure
  add_to users "$name"; flag lockadmin_not_admin || add_to admins "$name"
  printf '%s' "$pw" > "$STATE/pw_$name"; exit 0
fi
if [ "$1" = "-deleteUser" ]; then
  flag fail_delete && exit 0
  remove_from users "$2"; remove_from admins "$2"; rm -f "$STATE/pw_$2" "$STATE/hidden_$2"; exit 0
fi
exit 1
S
  cat > "$bin/dscl" <<'S'
#!/bin/bash
. "$(dirname "$0")/_lib"
# dscl . -read /Users/NAME UniqueID | . -authonly NAME PW | . -create /Users/NAME IsHidden 1
case "$2" in
  -read) in_list users "${3#/Users/}" && { echo "UniqueID: 502"; exit 0; }; echo "eDSRecordNotFound" >&2; exit 56 ;;
  -authonly) flag fail_authonly && exit 1; [ "$(cat "$STATE/pw_$3" 2>/dev/null)" = "$4" ] && exit 0; exit 1 ;;
  -create) in_list users "${3#/Users/}" || exit 1; touch "$STATE/hidden_${3#/Users/}"; exit 0 ;;
esac
exit 1
S
  cat > "$bin/enforcer" <<'S'
#!/bin/bash
. "$(dirname "$0")/_lib"
case "$1" in
  --daemon-version) cat "$STATE/daemon_version" ;;
  --vault-phase) cat "$STATE/phase" ;;
  --vault-create-admin-secret)
    [ "$(cat "$STATE/phase")" = "sealed" ] && { echo "Already sealed." >&2; exit 1; }
    if flag bad_secret; then echo "short"; exit 0; fi
    cat "$STATE/new_pw" > "$STATE/vault_pw"; echo unsealed > "$STATE/phase"; cat "$STATE/vault_pw"; echo ;;
  --vault-read-admin-secret) cat "$STATE/vault_pw"; echo ;;
  --vault-check-admin-secret)
    input="$(cat)"; flag vault_mismatch && exit 1; [ "$input" = "$(cat "$STATE/vault_pw")" ] || exit 1 ;;
  --vault-seal) flag fail_seal && exit 1; echo sealed > "$STATE/phase" ;;
  *) exit 64 ;;
esac
S
  chmod +x "$bin"/*
}

# setup <name>: fresh sandbox. Default: ranax is admin, protection 3.1.0, vault empty.
setup() {
  CASE="$WORK/$1"
  mkdir -p "$CASE/state"
  make_stubs "$CASE/bin"
  echo 0 > "$CASE/state/euid"
  echo "3.1.0" > "$CASE/state/daemon_version"
  echo notSetUp > "$CASE/state/phase"
  printf '%s' "$PW_GOOD" > "$CASE/state/new_pw"
  printf 'ranax\n' > "$CASE/state/users"
  printf 'ranax\n' > "$CASE/state/admins"
  : > "$CASE/state/calls.log"
}
set_flag() { touch "$CASE/state/flag_$1"; }

run() {
  OUT="$(cd "$CASE" && LOCKDOWN_TEST_MODE=1 LOCKDOWN_STUB_DIR="$CASE/bin" SUDO_USER="${RUN_USER-ranax}" \
         /bin/bash "$SCRIPT" "$@" 2>&1)"
  CODE=$?
}

ok()   { PASS=$((PASS + 1)); }
bad()  { FAILS=$((FAILS + 1)); printf 'FAIL [%s] %s\n' "$CASE_NAME" "$1"; printf '%s\n' "$OUT" | sed 's/^/      | /'; }
expect_code() { [ "$CODE" = "$1" ] && ok || bad "exit $CODE, wanted $1"; }
expect_out()  { printf '%s' "$OUT" | grep -q -- "$1" && ok || bad "output missing: $1"; }
is_admin()    { grep -qx "$1" "$CASE/state/admins"; }
exists()      { grep -qx "$1" "$CASE/state/users"; }
expect_admin()     { is_admin "$1" && ok || bad "$1 should be admin"; }
expect_not_admin() { is_admin "$1" && bad "$1 should NOT be admin" || ok; }
expect_exists()    { exists "$1" && ok || bad "$1 should exist"; }
expect_missing()   { exists "$1" && bad "$1 should not exist" || ok; }
expect_phase() { [ "$(cat "$CASE/state/phase")" = "$1" ] && ok || bad "phase $(cat "$CASE/state/phase"), wanted $1"; }
expect_no_secret_in_output() {
  printf '%s' "$OUT" | grep -q "$PW_GOOD" && bad "password leaked to output" || ok
}
# No call that changes anything was made.
expect_no_changes() {
  grep -E -- '-addUser|-deleteUser| -create |--vault-create-admin-secret|--vault-seal|-o edit' "$CASE/state/calls.log" \
    && bad "made a changing call" || ok
}
line_of() { grep -n -- "$1" "$CASE/state/calls.log" | head -1 | cut -d: -f1; }
expect_order() {
  local a b; a="$(line_of "$1")"; b="$(line_of "$2")"
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] && ok || bad "'$1' should run before '$2'"
}
t() { CASE_NAME="$1"; setup "$1"; }

# --- Happy path ---------------------------------------------------------------
t happy; run
expect_code 0; expect_out "Your Mac account is locked"
expect_not_admin ranax; expect_admin lockadmin; expect_exists lockadmin; expect_phase sealed
[ -e "$CASE/state/hidden_lockadmin" ] && ok || bad "lockadmin not hidden"
expect_order "-addUser lockadmin" "-authonly lockadmin"
expect_order "-authonly lockadmin" "--vault-check-admin-secret"
expect_order "--vault-check-admin-secret" "--vault-seal macAdmin"
expect_order "--vault-seal macAdmin" "-o edit -d ranax"
expect_no_secret_in_output
grep -q -- "--vault-check-admin-secret $PW_GOOD" "$CASE/state/calls.log" && bad "password passed as argv to enforcer" || ok

# --- Dry run ------------------------------------------------------------------
t dry_run; run --dry-run
expect_code 0; expect_out "Dry run"; expect_out "Nothing was changed"
expect_no_changes; expect_admin ranax; expect_missing lockadmin; expect_phase notSetUp

t dry_run_resume; printf 'lockadmin\n' >> "$CASE/state/users"; echo unsealed > "$CASE/state/phase"; run --dry-run --resume
expect_code 0; expect_out "Read the saved password"; expect_no_changes

# --- Refusals before any change ----------------------------------------------
t not_root; echo 501 > "$CASE/state/euid"; run
expect_code 1; expect_out "Run with sudo"; expect_no_changes

t daemon_down; set_flag daemon_down; run
expect_code 1; expect_out "not running"; expect_no_changes

t daemon_old; echo "3.0.0" > "$CASE/state/daemon_version"; run
expect_code 1; expect_out "Need 3.1.0"; expect_no_changes

t daemon_newer; echo "3.10.0" > "$CASE/state/daemon_version"; run --dry-run
expect_code 0

# Daemon 3.2.0 (24h site timer removed; vault unchanged) passes the 3.1.0 minimum.
t daemon_3_2_dry; echo "3.2.0" > "$CASE/state/daemon_version"; run --dry-run
expect_code 0; expect_no_changes

t daemon_3_2; echo "3.2.0" > "$CASE/state/daemon_version"; run
expect_code 0; expect_out "Your Mac account is locked"; expect_not_admin ranax; expect_phase sealed

t no_sudo_user; RUN_USER="" run
expect_code 1; expect_out "SUDO_USER is empty"; expect_no_changes

t sudo_user_root; RUN_USER=root run
expect_code 1; expect_out "not as root"; expect_no_changes

t unknown_user; RUN_USER=ghost run
expect_code 1; expect_out "not found"; expect_no_changes

t not_admin; : > "$CASE/state/admins"; run
expect_code 1; expect_out "not an admin"; expect_no_changes

t lockadmin_exists; printf 'lockadmin\n' >> "$CASE/state/users"; run
expect_code 1; expect_out "already exists"; expect_out "--resume"; expect_no_changes; expect_admin ranax

t sealed_without_account; echo sealed > "$CASE/state/phase"; run
expect_code 1; expect_out "Not safe"; expect_no_changes

t bad_secret; set_flag bad_secret; run
expect_code 1; expect_out "usable password"; expect_missing lockadmin; expect_admin ranax
grep -q -- "-addUser" "$CASE/state/calls.log" && bad "created account with bad secret" || ok

t bad_option; run --yolo
expect_code 64; expect_no_changes

# --- Failures after creating the account: roll back, you stay admin ----------
t create_fails; set_flag fail_create; run
expect_code 1; expect_out "Could not create"; expect_admin ranax; expect_missing lockadmin; expect_phase unsealed

t authonly_fails; set_flag fail_authonly; run
expect_code 1; expect_out "does not log in"; expect_admin ranax; expect_missing lockadmin; expect_phase unsealed
expect_no_secret_in_output

t lockadmin_not_admin; set_flag lockadmin_not_admin; run
expect_code 1; expect_out "is not an admin"; expect_admin ranax; expect_missing lockadmin

t vault_mismatch; set_flag vault_mismatch; run
expect_code 1; expect_out "did not save the same"; expect_admin ranax; expect_missing lockadmin; expect_phase unsealed

t seal_fails; set_flag fail_seal; run
expect_code 1; expect_out "Could not seal"; expect_admin ranax; expect_missing lockadmin

t rollback_delete_fails; set_flag fail_authonly; set_flag fail_delete; run
expect_code 1; expect_out "Could not delete"; expect_admin ranax

t demote_noop; set_flag demote_noop; run
expect_code 1; expect_out "still an admin"; expect_out "--resume"; expect_admin ranax; expect_phase sealed

# --- Resume -------------------------------------------------------------------
t resume_unsealed
printf 'lockadmin\n' >> "$CASE/state/users"; printf 'lockadmin\n' >> "$CASE/state/admins"
printf '%s' "$PW_GOOD" > "$CASE/state/pw_lockadmin"; printf '%s' "$PW_GOOD" > "$CASE/state/vault_pw"
echo unsealed > "$CASE/state/phase"; run --resume
expect_code 0; expect_not_admin ranax; expect_phase sealed; expect_no_secret_in_output
grep -q -- "--vault-create-admin-secret" "$CASE/state/calls.log" && bad "resume made a new password" || ok

t resume_sealed
printf 'lockadmin\n' >> "$CASE/state/users"; printf 'lockadmin\n' >> "$CASE/state/admins"
printf '%s' "$PW_GOOD" > "$CASE/state/pw_lockadmin"; printf '%s' "$PW_GOOD" > "$CASE/state/vault_pw"
echo sealed > "$CASE/state/phase"; run --resume
expect_code 0; expect_not_admin ranax
grep -q -- "--vault-seal" "$CASE/state/calls.log" && bad "re-sealed an already sealed entry" || ok

t resume_wrong_password
printf 'lockadmin\n' >> "$CASE/state/users"; printf 'lockadmin\n' >> "$CASE/state/admins"
printf 'SOMETHINGELSE23456789ABC' > "$CASE/state/pw_lockadmin"; printf '%s' "$PW_GOOD" > "$CASE/state/vault_pw"
echo unsealed > "$CASE/state/phase"; run --resume
expect_code 1; expect_out "does not log in"; expect_admin ranax; expect_exists lockadmin
grep -q -- "-deleteUser" "$CASE/state/calls.log" && bad "resume deleted an account it did not create" || ok

t resume_without_account; run --resume
expect_code 1; expect_out "needs an existing"; expect_no_changes

echo
echo "lockdown.sh tests: $PASS passed, $FAILS failed"
[ "$FAILS" = "0" ]
