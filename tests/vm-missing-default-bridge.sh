#!/usr/bin/env bash
# A VM's default bridge that the node does not have is replaced or refused.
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
eval "$(awk '/^_vm_check_bridge[(][)] [{]/,/^}/' "$CORE_DIR/pve/vm-core.func")"
msg_warn() { :; }
msg_error() { :; }

ip() {
  case "$*" in
  "-o link show type bridge") for b in $BRIDGES; do echo "4: $b: <BROADCAST> mtu 1500"; done ;;
  "-o link show type openvswitch") for b in $OVS; do echo "5: $b: <BROADCAST> mtu 1500"; done ;;
  "-o route show default") [[ -z "$UPLINK" ]] || echo "default via 10.0.0.1 dev $UPLINK proto kernel onlink" ;;
  "-o link show "*) [[ " $BRIDGES $OVS " == *" $4 "* ]] ;;
  esac
}
run() (
  BRG="$1"
  VM_BRIDGE="${2:-}"
  _vm_check_bridge || exit
  echo "$BRG"
)

BRIDGES="vmbr0 vmbr1" OVS="" UPLINK="vmbr1"
expect "an existing vmbr0 stays" vmbr0 "$(run vmbr0)"
BRIDGES="vmbr1 vmbr2 fwbr100i0"
expect "a missing vmbr0 becomes the bridge with the default route" vmbr1 "$(run vmbr0)"
expect "a bridge set by hand is not replaced" 208 "$(run vmbr9 vmbr9 >/dev/null; echo $?)"
UPLINK="eno1"
expect "without an uplink bridge it stops" 208 "$(run vmbr0 >/dev/null; echo $?)"
BRIDGES="" OVS="vmbr5" UPLINK="vmbr5"
expect "an Open vSwitch bridge counts" vmbr5 "$(run vmbr0)"

echo "passed=$passed failed=$failed"
((failed == 0))
