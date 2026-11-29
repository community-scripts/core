#!/usr/bin/env bash
# A ct script that calls base_settings before variables (ct/authelia.sh did)
# stopped on Incus at its banner: unset names end the run there from the start.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
eval "$(awk '/^base_settings[(][)] [{]/,/^}/' "$CORE_DIR/incus/build.func")"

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

incus_pick_default_network() { echo incusbr0; }
# Reads what the shared base_settings reads first.
_pve_base_settings() {
  : "${var_ctid:-$NEXTID}" "${var_hostname:-$NSAPP}"
  echo "settled ${var_brg:-}"
}

early="$(
  set -u
  unset NSAPP NEXTID var_brg var_ctid var_hostname
  base_settings 2>&1
  echo "rc=$? brg=${var_brg-unset}"
)"
expect "before variables it settles nothing and the run goes on" "rc=0 brg=unset" "$early"

later="$(
  set -u
  unset var_brg var_ctid var_hostname
  NSAPP=authelia NEXTID=authelia
  base_settings 2>&1
  echo "rc=$?"
)"
expect "after variables it picks the network and settles" $'settled incusbr0\nrc=0' "$later"

printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
