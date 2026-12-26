#!/usr/bin/env bash
# A service that does not start brings its journal into the log and the report.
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
eval "$(awk '/^(_eh_unit_journal|_eh_command_word)[(][)] [{]/,/^}/' "$CORE_DIR/core/error_handler.func")"

FAILED="other.service loaded failed failed Other"
systemctl() {
  case "$1" in
  --failed) echo "$FAILED" ;;
  is-active) [[ "$3" == "running" ]] ;;
  esac
}
journalctl() { echo "journal:$2"; }
timeout() { shift; "$@"; }

run() {
  _EH_ACTIVE_LOG="$TEST_DIR/log"
  : >"$_EH_ACTIVE_LOG"
  _eh_unit_journal "$1" "${2:-}"
  grep '^journal:' "$_EH_ACTIVE_LOG" | tr '\n' ' '
}

expect "the unit after the flags is read" "journal:app " "$(run 'systemctl enable -q --now app')"
expect "quotes and redirections are not units" "journal:app " "$(run 'systemctl restart "app" 2>/dev/null')"
expect "a second command on the line is left out" "journal:app " "$(run 'systemctl start app && systemctl start web')"
expect "a running unit is skipped" "journal:app " "$(run 'systemctl start running app')"
expect "a variable falls back to the failed units" "journal:other.service " "$(run 'systemctl start "$svc"')"
expect "another command adds nothing" "" "$(run 'php composer.phar install')"

echo "Job for app.service failed." >"$TEST_DIR/capture"
run 'systemctl start app' "$TEST_DIR/capture" >/dev/null
expect "the capture gets the journal too" 1 "$(grep -c '^journal:app' "$TEST_DIR/capture")"

echo "passed=$passed failed=$failed"
((failed == 0))
