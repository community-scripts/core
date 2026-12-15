#!/usr/bin/env bash
# Scripts from a foreign repository ask before they run on a host, and only
# print a note when nobody can answer or the run is an update in a container.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
passed=0 failed=0
RAW="https://raw.githubusercontent.com"

expect() {
  if [[ "$2" == "$3" ]]; then
    echo "PASS $1"
    passed=$((passed + 1))
  else
    echo "FAIL $1: expected <$2>, got <$3>" >&2
    failed=$((failed + 1))
  fi
}

source "$CORE_DIR/host/source-origin.func"

official() { cs_is_official_source "$1" && echo yes || echo no; }
expect "ProxmoxVE main" yes "$(official "$RAW/community-scripts/ProxmoxVE/main")"
expect "DevScripts branch" yes "$(official "$RAW/community-scripts/DevScripts/some/branch")"
expect "owner in other case" yes "$(official "$RAW/Community-Scripts/Incus/main")"
expect "fork" no "$(official "$RAW/someuser/ProxmoxVE/main")"
expect "look-alike owner" no "$(official "$RAW/community-scripts-pro/ProxmoxVE/main")"
expect "look-alike host" no "$(official "https://raw.githubusercontent.com.evil.example/community-scripts/ProxmoxVE/main")"
expect "path that climbs out" no "$(official "$RAW/community-scripts/../someuser/ProxmoxVE/main")"
expect "plain http" no "$(official "http://raw.githubusercontent.com/community-scripts/ProxmoxVE/main")"

expect "label of a fork" "someuser/ProxmoxVE" "$(cs_source_label "$RAW/someuser/ProxmoxVE/main")"
expect "label hides credentials" "https://git.example.com/x/y" "$(cs_source_label "https://user:secret@git.example.com/x/y?token=abc")"

mkdir "$TEST_DIR/bin"
cat >"$TEST_DIR/bin/whiptail" <<'STUB'
#!/usr/bin/env bash
echo asked >>"$ASKED"
exit "$WHIPTAIL_RC"
STUB
chmod +x "$TEST_DIR/bin/whiptail"
cat >"$TEST_DIR/run.sh" <<'RUN'
set -euo pipefail
source "$CORE_DIR/host/source-origin.func"
cs_confirm_source ${ARG:-}
cs_confirm_source ${ARG:-}
echo CONTINUED
RUN
export CORE_DIR ASKED="$TEST_DIR/asked" PATH="$TEST_DIR/bin:$PATH"

# run <tty|pipe> [VAR=value...] - prints "<times asked> <continued|stopped> <note|quiet>"
run() {
  local how="$1" out asked
  shift
  : >"$ASKED"
  if [[ "$how" == tty ]]; then
    out="$(env TERM=xterm WHIPTAIL_RC=1 "$@" script -qec "bash '$TEST_DIR/run.sh'" /dev/null </dev/null)"
  else
    out="$(env TERM=xterm WHIPTAIL_RC=1 "$@" bash "$TEST_DIR/run.sh" </dev/null)"
  fi
  asked="$(wc -l <"$ASKED" | tr -d ' ')"
  echo "$asked $([[ "$out" == *CONTINUED* ]] && echo continued || echo stopped) $([[ "$out" == *"Not an official"* ]] && echo note || echo quiet)"
}

FORK="COMMUNITY_SCRIPTS_URL=$RAW/someuser/ProxmoxVE/main"
expect "official run is silent" "0 continued quiet" "$(run tty "COMMUNITY_SCRIPTS_URL=$RAW/community-scripts/ProxmoxVE/main")"
expect "fork, Cancel" "1 stopped quiet" "$(run tty "$FORK")"
expect "fork, Esc" "1 stopped quiet" "$(run tty "$FORK" WHIPTAIL_RC=255)"
expect "fork, Continue asks once" "1 continued quiet" "$(run tty "$FORK" WHIPTAIL_RC=0)"
expect "fork, skipped by variable" "0 continued quiet" "$(run tty "$FORK" COMMUNITY_SCRIPTS_ALLOW_UNOFFICIAL=1)"
expect "fork, update in a container" "0 continued note" "$(run tty "$FORK" ARG=note)"
expect "fork, unattended VM" "0 continued note" "$(run tty "$FORK" VM_UNATTENDED=1)"
expect "fork, no terminal" "0 continued note" "$(run pipe "$FORK")"

echo "passed: $passed, failed: $failed"
((failed == 0))
