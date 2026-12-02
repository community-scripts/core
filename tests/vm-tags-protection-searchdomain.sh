#!/usr/bin/env bash
# The VM wizard had no question for tags, protection or the DNS search domain.
# All three are asked from functions every VM script already calls.
set -uo pipefail

COMMUNITY_SCRIPTS_CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
export COMMUNITY_SCRIPTS_CORE_DIR
pveversion() { :; }
# shellcheck disable=SC1091
source "${COMMUNITY_SCRIPTS_CORE_DIR}/pve/vm-core.func"
# shellcheck disable=SC1091
source "${COMMUNITY_SCRIPTS_CORE_DIR}/vm/cloud-init.func"
set +e -uo pipefail
trap - ERR

T="$(mktemp -d)"
trap 'rm -rf -- "$T"' EXIT
passed=0 failed=0
BOLD="" DGN="" BGN="" CL="" NETWORK="" CONTAINERTYPE="" GATEWAY=""
export BOLD DGN BGN CL NETWORK CONTAINERTYPE GATEWAY

expect() {
  if [[ "$2" == "$3" ]]; then
    echo "PASS $1"
    passed=$((passed + 1))
  else
    echo "FAIL $1: expected <$2>, got <$3>" >&2
    failed=$((failed + 1))
  fi
}

stop_spinner() { :; }
exit_script() { exit 0; }
msg_warn() { echo "$1" >>"$T/warn"; }
qm() {
  case "$1" in
  config) echo "tags: ${QM_TAGS:-community-script}" ;;
  status) [[ "${QM_EXISTS:-yes}" == "yes" ]] ;;
  *) echo "$*" >>"$T/qm" ;;
  esac
}
# Answers come from a file, one "rc|text" per dialog, and every title is noted.
whiptail() {
  local title="" line n
  while (($#)); do
    [[ "$1" == "--title" ]] && title="$2"
    shift
  done
  echo "$title" >>"$T/asked"
  n=$(wc -l <"$T/asked")
  line="$(sed -n "${n}p" "$T/answers")"
  [[ -n "${line#*|}" ]] && printf '%s' "${line#*|}" >&2
  return "${line%%|*}"
}
answers() {
  : >"$T/asked"
  : >"$T/qm"
  : >"$T/warn"
  printf '%s\n' "$@" >"$T/answers"
}
asked() { paste -sd, "$T/asked"; }

expect "tags are lowered, split on ; , and spaces, and listed once" "prod;web;db" "$(_vm_normalize_tags 'Prod; web,db  web')"
expect "a tag Proxmox would refuse fails" "rc=1" "$(
  _vm_normalize_tags 'ok;not ok!' >/dev/null
  echo "rc=$?"
)"
expect "an empty list is no tags" "rc=0 <>" "$(
  out="$(_vm_normalize_tags '')"
  echo "rc=$? <$out>"
)"

answers '0|not ok!' '0|' '0|Prod;web'
expect "a bad tag is asked again, a good list is kept" "TAGS,INVALID INPUT,TAGS prod;web" "$(
  vm_prompt_tags >/dev/null
  echo "$(asked) $VM_TAGS"
)"

answers '0|backup' '0|' '0|'
expect "the last question of every script brings tags and protection with it" \
  "TAGS,VM PROTECTION,START VIRTUAL MACHINE backup yes yes" "$(
    unset VM_TAGS DELETE_PROTECTION
    vm_prompt_start_vm yes >/dev/null
    echo "$(asked) $VM_TAGS $DELETE_PROTECTION $START_VM"
  )"

answers '0|' '1|' '0|' '0|again' '1|' '1|'
expect "a script that asks for tags itself is not asked twice, a Do-Over asks again" \
  "TAGS,VM PROTECTION,START VIRTUAL MACHINE,TAGS,VM PROTECTION,START VIRTUAL MACHINE again no no" "$(
    unset VM_TAGS DELETE_PROTECTION
    vm_prompt_tags >/dev/null
    vm_prompt_start_vm yes >/dev/null
    vm_prompt_start_vm yes >/dev/null
    echo "$(asked) $VM_TAGS $DELETE_PROTECTION $START_VM"
  )"

# What reaches qm set --tags: "<argument> warned=<n>"
tagged() {
  : >"$T/qm"
  : >"$T/warn"
  VMID=100 _vm_apply_tags
  printf '%s warned=%s' "$(sed -n 's/.*--tags //p' "$T/qm")" "$(wc -l <"$T/warn" | tr -d ' ')"
}
expect "extra tags join the ones the VM was created with" "community-script;debian13;prod;web warned=0" "$(
  QM_TAGS='community-script;debian13' VM_TAGS='prod;web' tagged
)"
expect "a tag the VM already has is not doubled" "community-script;prod warned=0" "$(
  VM_TAGS='prod;community-script' tagged
)"
expect "without extra tags the VM is left alone" " warned=0" "$(
  unset VM_TAGS
  tagged
)"
expect "a bad VM_TAGS from the environment is skipped with a warning" " warned=1" "$(
  VM_TAGS='not ok!' tagged
)"

# cleanup after exit code $1: what it sent to qm
protected() {
  : >"$T/qm"
  (exit "$1")
  VMID=100 cleanup >/dev/null 2>&1
  tr '\n' ' ' <"$T/qm"
}
expect "protection is switched on after a successful run" "set 100 --protection 1 " "$(DELETE_PROTECTION=yes protected 0)"
expect "a failed run stays removable" "" "$(DELETE_PROTECTION=yes protected 1)"
expect "no protection unless asked for" "" "$(DELETE_PROTECTION=no protected 0)"
expect "a run that created no VM protects nothing" "" "$(QM_EXISTS=no DELETE_PROTECTION=yes protected 0)"

expect "VM_PROTECTION sets it for an unattended run" "yes" "$(
  unset DELETE_PROTECTION
  VM_PROTECTION=yes vm_apply_env_overrides
  echo "$DELETE_PROTECTION"
)"

# The Advanced Cloud-Init questions: "<titles> <search domain>"
search_domain() {
  CLOUDINIT_SEARCH_DOMAIN=local
  configure_cloud_init_advanced >/dev/null 2>&1
  echo "$(asked) $CLOUDINIT_SEARCH_DOMAIN"
}
answers '0|' '0|1.1.1.1' '0|home.lan'
expect "the search domain is asked after the DNS servers" "NETWORK MODE,DNS SERVERS,DNS SEARCH DOMAIN home.lan" "$(search_domain)"
answers '0|' '0|1.1.1.1' '0|not a domain' '0|' '0|example.com'
expect "an invalid domain is asked again" \
  "NETWORK MODE,DNS SERVERS,DNS SEARCH DOMAIN,INVALID DOMAIN,DNS SEARCH DOMAIN example.com" "$(search_domain)"
answers '0|' '0|1.1.1.1' '0|'
expect "an empty answer keeps the default" "NETWORK MODE,DNS SERVERS,DNS SEARCH DOMAIN local" "$(search_domain)"
answers '0|' '0|1.1.1.1' '1|'
expect "cancel keeps the default" "NETWORK MODE,DNS SERVERS,DNS SEARCH DOMAIN local" "$(search_domain)"

printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
