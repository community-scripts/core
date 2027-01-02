#!/usr/bin/env bash
# Before a container is created: does anybody hand out addresses on its bridge,
# does its gateway answer, and what may the user change when not.
set -Eeuo pipefail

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

eval "$(awk '/^_pve_(net_problem|net_ask_static|net_precheck|arp_probe)[(][)] [{]/,/^}/' "$CORE_DIR/pve/backend.func" |
  sed -e "s#/sys/class/net#$TEST_DIR/net#g" -e 's#|| ! -t 0 #|| -n "${NO_TTY:-}" #')"
eval "$(awk '/^validate_(ip_address|gateway_ip|gateway_in_subnet)[(][)] [{]/,/^}/' "$CORE_DIR/ui/validate.func")"
eval "$(awk '/^_cs_probe_(rc|drop)[(][)] [{]/,/^}/' "$CORE_DIR/core/core.func")"
eval "$(awk '/^_cs_probe(_run)?[(][)] [{]/,/^}/' "$CORE_DIR/core/build.func")"

mkdir -p "$TEST_DIR"/net/{vmbr0,vmbr1}/bridge "$TEST_DIR"/net/{fwbr101i0,docker0}/bridge "$TEST_DIR/net/eth0"
expect "a bridge that does not exist cannot be asked" 2 "$(_pve_arp_probe nosuchbr 10.0.0.1 1 && echo 0 || echo $?)"

msg_warn() { echo "warn: $*"; }
post_to_api() { echo "post"; }
post_update_to_api() { echo "update $*"; }
exit_script() { echo "exit"; exit 0; }
ss() { printf '%s' "${LISTENS:-}"; }
ip() { echo "2: vmbr1    inet 10.9.0.1/24 brd 10.9.0.255 scope global vmbr1"; }
_pve_dhcp_probe() { echo "dhcp $1" >>"$TEST_DIR/calls"; [[ " ${DHCP_ON:-} " == *" $1 "* ]]; }
_pve_arp_probe() { echo "arp $1 $2" >>"$TEST_DIR/calls"; [[ " ${ALIVE:-} " == *" $2 "* ]] || return "${ARP_RC:-1}"; }
whiptail() {
  local answer
  echo "$*" >>"$TEST_DIR/dialogs"
  answer="$(head -n 1 "$TEST_DIR/answers")"
  sed -i 1d "$TEST_DIR/answers"
  [[ "$answer" != ESC ]] || return 255
  printf '%s' "$answer" >&2
}

# check <answers, one per dialog> [VAR=value...] - calls and settings afterwards
check() {
  local answers="$1"
  shift
  : >"$TEST_DIR/calls"
  : >"$TEST_DIR/dialogs"
  printf '%s\n' ${answers//,/ } >"$TEST_DIR/answers"
  (
    TERM=xterm BRG=vmbr0 NET=dhcp GATE="" VLAN=""
    local kv
    for kv in "$@"; do declare -g "$kv"; done
    _pve_net_precheck
    echo "${BRG} ${NET} ${GATE}"
  ) | paste -sd'|'
}
calls() { paste -sd'|' "$TEST_DIR/calls"; }
dialogs() { grep -c . "$TEST_DIR/dialogs" || true; }

expect "a server answers: nothing is said" "vmbr0 dhcp " "$(check "" DHCP_ON=vmbr0)"
expect "and nothing is asked" 0 "$(dialogs)"
expect "a VLAN is not judged" "vmbr0 dhcp " "$(check "" VLAN=,tag=20)"
expect "nor probed" "" "$(calls)"
expect "a DHCP server on this host is not judged" "vmbr0 dhcp " "$(check "" LISTENS=udp)"
expect "nor probed either" "" "$(calls)"

expect "nobody answers, unattended: a warning, and on it goes" "warn: No DHCP server answers on vmbr0|vmbr0 dhcp " "$(check "" NO_TTY=1)"
expect "without a dialog" 0 "$(dialogs)"
expect "PHS_SILENT is unattended too" "warn: No DHCP server answers on vmbr0|vmbr0 dhcp " "$(check "" PHS_SILENT=1)"

expect "continue anyway keeps the settings" "warn: No DHCP server answers on vmbr0|vmbr0 dhcp " "$(check continue)"
expect "another bridge is checked as well" "warn: No DHCP server answers on vmbr0|vmbr1 dhcp " "$(check bridge,vmbr1 DHCP_ON=vmbr1)"
expect "in that order" "dhcp vmbr0|dhcp vmbr1" "$(calls)"
expect "firewall and docker bridges are not offered" 0 "$(grep -cE 'fwbr|docker0|eth0' "$TEST_DIR/dialogs" || true)"
expect "a static address with a live gateway" "warn: No DHCP server answers on vmbr0|vmbr0 192.168.1.50/24 ,gw=192.168.1.1" \
  "$(check static,192.168.1.50/24,192.168.1.1 ALIVE=192.168.1.1)"
expect "a gateway outside the network is turned down" "warn: No DHCP server answers on vmbr0|warn: No DHCP server answers on vmbr0|vmbr0 dhcp " \
  "$(check static,192.168.1.50/24,10.0.0.1,ok,continue)"
expect "leaving is reported as an abort" "warn: No DHCP server answers on vmbr0|post|update aborted 118|exit" "$(check ESC)"

expect "a gateway that answers" "vmbr0 192.168.1.50/24 192.168.1.1" "$(check "" NET=192.168.1.50/24 GATE=192.168.1.1 ALIVE=192.168.1.1)"
expect "one that does not, and DHCP instead" "warn: The gateway 192.168.1.9 does not answer on vmbr0|vmbr0 dhcp " \
  "$(check dhcp NET=192.168.1.50/24 GATE=192.168.1.9 DHCP_ON=vmbr0)"
expect "a gateway this host holds itself is fine" "vmbr1 10.9.0.5/24 10.9.0.1" "$(check "" BRG=vmbr1 NET=10.9.0.5/24 GATE=10.9.0.1)"
expect "without a probe" "" "$(calls)"
expect "a gateway outside the subnet is the user's own setup" "vmbr0 192.168.1.50/24 172.16.0.1" "$(check "" NET=192.168.1.50/24 GATE=172.16.0.1)"
expect "a host that could not ask goes on" "vmbr0 192.168.1.50/24 192.168.1.9" "$(check "" NET=192.168.1.50/24 GATE=192.168.1.9 ARP_RC=2)"

# The answer collected while the menu was open is used, a missing one is asked again.
export CS_PROBE_DIR="$TEST_DIR"
echo 0 >"$TEST_DIR/dhcp-vmbr0.rc"
: >"$TEST_DIR/dhcp-vmbr0.out"
check "" >/dev/null
expect "an early offer saves the second probe" "" "$(calls)"
echo 1 >"$TEST_DIR/dhcp-vmbr0.rc"
check "" DHCP_ON=vmbr0 >/dev/null
expect "early silence is asked again" "dhcp vmbr0" "$(calls)"

fails() { return 1; }
trap 'echo "ERR trap" >>"$TEST_DIR/err"' ERR
_cs_probe "$TEST_DIR" failing fails
expect "a failing background probe leaves its exit code" 1 "$(_cs_probe_rc failing)"
expect "and no trace in the error handler" no "$([[ -e "$TEST_DIR/err" ]] && echo yes || echo no)"

printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
