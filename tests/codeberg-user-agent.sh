#!/usr/bin/env bash
# Codeberg refuses generic clients with 403; the other forges keep curl's name.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
eval "$(awk '/^_forge_curl[(][)] [{]/,/^}/' "$CORE_DIR/lib/forge.func")"

ARGS="$(mktemp)"
trap 'rm -f -- "$ARGS"' EXIT
curl() {
  printf '%s\n' "$@" >"$ARGS"
  printf 200
}

passed=0 failed=0
expect() {
  if [[ "$2" == "$3" ]]; then
    echo "PASS $1"
    passed=$((passed + 1))
  else
    echo "FAIL $1: want '$2', got '$3'"
    failed=$((failed + 1))
  fi
}

code="$(_forge_curl /dev/null -H "Accept: application/json" "https://codeberg.org/api/v1/repos/a/b/releases/latest")"
expect "the status still comes back" 200 "$code"
expect "Codeberg gets a name with a contact" 1 "$(grep -c '^community-scripts (+https://' "$ARGS")"
expect "the caller's headers stay" 1 "$(grep -c '^Accept: application/json$' "$ARGS")"
_forge_curl /dev/null "https://api.github.com/repos/a/b/releases/latest" >/dev/null
expect "GitHub is asked as before" 0 "$(grep -c '^-A$' "$ARGS")"

echo "$passed passed, $failed failed"
((failed == 0))
