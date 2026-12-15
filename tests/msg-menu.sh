#!/usr/bin/env bash
# msg_menu: a dialog with numbered entries, Cancel ends the script, and a run
# nobody watches takes the default instead of waiting.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
passed=0 failed=0

expect() {
  if [[ "$2" == "$3" ]]; then
    echo "PASS $1"
    passed=$((passed + 1))
  else
    echo "FAIL $1: expected <$2>, got <$3>" >&2
    failed=$((failed + 1))
  fi
}

cat >"$TEST_DIR/run.sh" <<'RUN'
set -Eeuo pipefail
stty rows "${ROWS:-40}" cols 120 2>/dev/null || true
eval "$(awk '/^is_unattended[(][)] [{]/,/^}/' "$CORE_DIR/core/core.func")"
eval "$(awk '/^msg_menu[(][)] [{]/,/^}/' "$CORE_DIR/ui/menu.func")"
eval "$(awk '/^_cs_menu_cancelled[(][)] [{]/,/^}/' "$CORE_DIR/ui/menu.func")"
eval "$(grep '^trap _cs_menu_cancelled' "$CORE_DIR/ui/menu.func")"
TAB3="" BL="" CL="" GN=""
msg_warn() { echo "warn: $*"; }
exit_script() { echo "RESULT=cancelled"; exit; }
whiptail() {
  [[ -n "${WT_RC:-}" ]] || return 127
  echo "whiptail $*" >>"$CALLS"
  [[ "$WT_RC" == 0 ]] || return "$WT_RC"
  echo "$PICK" >&2
}
[[ -n "${WT_RC:-}" ]] || PATH="$NO_WHIPTAIL" unset -f whiptail
if [[ "${KIND:-os}" == os ]]; then
  r=$(msg_menu "Choose the container OS" debian "Debian 13" alpine "Alpine")
else
  r=$(msg_menu "Update" 1 "Update" 3 "Reset token")
fi
echo "RESULT=$r"
RUN

# A PATH with everything but whiptail, for the text version.
mkdir "$TEST_DIR/bin"
for c in bash env stty awk grep cat; do ln -s "$(command -v "$c")" "$TEST_DIR/bin/$c"; done
export CORE_DIR NO_WHIPTAIL="$TEST_DIR/bin" CALLS="$TEST_DIR/calls"
: >"$CALLS"
SCRIPT_BIN="$(command -v script)"

# run <typed input> [VAR=value...]
run() {
  local typed="$1"
  shift
  { sleep 0.5; printf '%s' "$typed"; sleep 0.5; } |
    env TERM=xterm PATH="$NO_WHIPTAIL" SHELL=/bin/bash "$@" "$SCRIPT_BIN" -qec "bash '$TEST_DIR/run.sh'" /dev/null |
    tr -d '\r' | grep -o 'RESULT=.*' | tail -1
}

expect "dialog, first entry" "RESULT=debian" "$(run "" WT_RC=0 PICK=1)"
expect "dialog, second entry" "RESULT=alpine" "$(run "" WT_RC=0 PICK=2)"
expect "entries are numbered" 1 "$(grep -c -m1 '1 Debian 13 2 Alpine' "$CALLS")"
expect "numeric tags keep their number" "RESULT=3" "$(run "" WT_RC=0 PICK=3 KIND=update)"
expect "Cancel ends the script" "RESULT=cancelled" "$(run "" WT_RC=1 PICK=)"
expect "Esc ends the script" "RESULT=cancelled" "$(run "" WT_RC=255 PICK=)"
expect "mode=default is not asked" "RESULT=debian" "$(run "" WT_RC=0 PICK=2 mode=default)"
expect "PHS_SILENT is not asked" "RESULT=debian" "$(run "" WT_RC=0 PICK=2 PHS_SILENT=1)"
expect "text, number" "RESULT=alpine" "$(run $'2\n')"
expect "text, tag" "RESULT=alpine" "$(run $'alpine\n')"
expect "text, Enter" "RESULT=debian" "$(run $'\n')"
expect "text, invalid" "RESULT=debian" "$(run $'9\n')"
expect "terminal too small for the dialog" "RESULT=alpine" "$(run $'2\n' WT_RC=0 PICK=1 ROWS=6)"

echo "passed: $passed, failed: $failed"
((failed == 0))
