#!/usr/bin/env bash
# The status check reads the website's answer: a disabled or deleted script
# stops, anything else goes on, and an outage warns instead of blocking.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
eval "$(awk '/^runtime_script_status_guard[(][)] [{]/,/^}/' "$CORE_DIR/ui/menu.func")"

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

YW=""
msg_error() { echo "error: $*"; }
msg_warn() { echo "warn: $*"; }
msg_custom() { echo "note: ${*:3}"; }
curl() {
  echo "${!#}" >"$URL_FILE"
  [[ -n "$ANSWER" ]] || return 22
  printf '%s' "$ANSWER"
}
URL_FILE="$(mktemp)"
trap 'rm -f "$URL_FILE"' EXIT

item() {
  printf '{"items":[{"slug":"casaos","is_disabled":%s,"is_deleted":%s,"disable_message":"%s","deleted_message":"%s","pin_reason":""}]}' "$@"
}
# check <answer> - "<exit code> <first line printed>"
check() {
  local out rc
  ANSWER="$1"
  out="$(NSAPP="Casa OS" runtime_script_status_guard install)"
  rc=$?
  echo "$rc $(head -1 <<<"$out")"
}

expect "a normal script goes on" "0 " "$(check "$(item false false "" "")")"
expect "it asks the website" "https://community-scripts.org/api/script-status?slug=casa-os" "$(cat "$URL_FILE")"
expect "an unknown script goes on" "0 " "$(check '{"items":[]}')"
expect "a disabled script stops" "1 error: This script is currently disabled in community-scripts." "$(check "$(item true false "Broken upstream" "")")"
ANSWER="$(item true false "Broken upstream" "")"
expect "and says why" 1 "$(NSAPP=casaos runtime_script_status_guard install | grep -c 'Broken upstream')"
expect "a deleted script stops" "1 error: This script is no longer available in community-scripts." "$(check "$(item false true "" "Gone")")"
expect "an outage only warns" "0 warn: Script status check is unavailable. Continuing without status verification." "$(check "")"
var_ignore_disable=yes
expect "a disabled script can be forced" "0 warn: This script is currently disabled in community-scripts." "$(check "$(item true false "" "")")"

echo "passed=${passed} failed=${failed}"
((failed == 0))
