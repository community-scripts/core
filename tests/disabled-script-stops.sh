#!/usr/bin/env bash
# start() returned when the status check refused a disabled script, and the ct
# script went on into build_container with no settings at all.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
eval "$(awk '/^start[(][)] [{]/,/^}/' "$CORE_DIR/ui/menu.func")"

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

_cs_source_func() { :; }
pveversion() { :; }
runtime_script_status_guard() { return "$GUARD_RC"; }
install_script() { echo install; }
build_container() { echo build; }

ct_script() {
  start
  build_container
}

GUARD_RC=1
out="$(ct_script | tr '\n' ' ')"
rc=$?
expect "a refused script builds nothing" "" "$out"
expect "and ends the run without an error" 0 "$rc"

GUARD_RC=0
out="$(ct_script | tr '\n' ' ')"
expect "an allowed script goes through the menu into the build" "install build " "$out"

echo "passed=${passed} failed=${failed}"
((failed == 0))
