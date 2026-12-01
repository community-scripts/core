#!/usr/bin/env bash
# A Cloud-Init VM always got a password, generated if none was entered, and
# sshd was always told to accept it. With a key that can be left out.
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
trap 'rm -rf -- "$T" /tmp/kotest-*-cloud-init-credentials.txt' EXIT
passed=0 failed=0
BOLD="" DGN="" BGN="" CL="" INFO=""
export BOLD DGN BGN CL INFO

expect() {
  if [[ "$2" == "$3" ]]; then
    echo "PASS $1"
    passed=$((passed + 1))
  else
    echo "FAIL $1: expected <$2>, got <$3>" >&2
    failed=$((failed + 1))
  fi
}

msg_info() { :; }
msg_ok() { :; }
msg_error() { :; }
msg_warn() { echo "$1" >>"$T/warn"; }
qm() {
  [[ "${QM_FAIL_KEYS:-0}" == "1" && "$*" == *--sshkeys* ]] && return 1
  echo "$*" >>"$T/qm"
}
whiptail() {
  echo asked >>"$T/asked"
  return "${WHIP_RC:-1}"
}

printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFakeKeyForTheTestOnly000000000000000000000 test\n' >"$T/key.pub"

# What setup_cloud_init did with password and keys: "<password> <keys> <left for the caller> <warnings>"
provision() {
  : >"$T/qm"
  : >"$T/warn"
  setup_cloud_init 100 local "kotest-$RANDOM" yes ubuntu >/dev/null 2>&1
  local pw=no
  grep -q -- '--cipassword' "$T/qm" && pw="set"
  grep -q -- "--cipassword ${CLOUDINIT_CHOSEN:-@none@}\$" "$T/qm" && pw="chosen"
  printf '%s keys=%s left=%s warned=%s' "$pw" "$(grep -c -- '--sshkeys' "$T/qm")" \
    "${CLOUDINIT_PASSWORD:+password}" "$(wc -l <"$T/warn" | tr -d ' ')"
}

expect "no key, no password: one is generated, as before" "set keys=0 left=password warned=0" "$(
  unset CLOUDINIT_KEY_ONLY CLOUDINIT_PASSWORD
  CLOUDINIT_SSH_KEYS="" provision
)"
expect "a key without the wish keeps the entered password" "chosen keys=1 left=password warned=0" "$(
  unset CLOUDINIT_KEY_ONLY
  CLOUDINIT_PASSWORD=Entered1 CLOUDINIT_CHOSEN=Entered1 CLOUDINIT_SSH_KEYS="$T/key.pub" provision
)"
expect "key only: the keys are set and no password" "no keys=1 left= warned=0" "$(
  unset CLOUDINIT_PASSWORD
  CLOUDINIT_KEY_ONLY=yes CLOUDINIT_SSH_KEYS="$T/key.pub" provision
)"
expect "key only drops a password entered earlier in the wizard" "no keys=1 left= warned=0" "$(
  CLOUDINIT_KEY_ONLY=yes CLOUDINIT_PASSWORD=Entered1 CLOUDINIT_SSH_KEYS="$T/key.pub" provision
)"
expect "key only without a key still gets a password, and says so" "set keys=0 left=password warned=1" "$(
  unset CLOUDINIT_PASSWORD
  CLOUDINIT_KEY_ONLY=yes CLOUDINIT_SSH_KEYS="" provision
)"
expect "key only with keys Proxmox refuses still gets a password" "set keys=0 left=password warned=2" "$(
  unset CLOUDINIT_PASSWORD
  QM_FAIL_KEYS=1 CLOUDINIT_KEY_ONLY=yes CLOUDINIT_SSH_KEYS="$T/key.pub" provision
)"

# The credentials file and the summary must not show an empty password.
summary() {
  unset CLOUDINIT_PASSWORD
  export CLOUDINIT_KEY_ONLY=yes
  export CLOUDINIT_SSH_KEYS="$T/key.pub"
  setup_cloud_init 100 local "kotest-$RANDOM" yes ubuntu >/dev/null 2>&1
  printf '%s|%s|%s' "$(grep '^Password:' "$CLOUDINIT_CRED_FILE")" \
    "$(display_cloud_init_info | grep -c 'Password: none (SSH key only)')" \
    "$(display_cloud_init_info | grep -c 'after noting password')"
}
expect "credentials file and summary name the missing password" \
  "Password: none - sign in with your SSH key|1|0" "$(summary)"

# The question: "<asked> <answer>"
ask() {
  : >"$T/asked"
  configure_cloudinit_key_only >/dev/null
  printf '%s %s' "$(wc -l <"$T/asked" | tr -d ' ')" "$CLOUDINIT_KEY_ONLY"
}
expect "without a key the question is not asked" "0 no" "$(
  unset CLOUDINIT_KEY_ONLY
  CLOUDINIT_SSH_KEYS="" WHIP_RC=0 ask
)"
expect "with a key, Yes turns it on" "1 yes" "$(
  unset CLOUDINIT_KEY_ONLY
  CLOUDINIT_SSH_KEYS="$T/key.pub" WHIP_RC=0 ask
)"
expect "with a key, No or Esc leaves the password" "1 no" "$(
  unset CLOUDINIT_KEY_ONLY
  CLOUDINIT_SSH_KEYS="$T/key.pub" WHIP_RC=1 ask
)"
expect "a caller that already decided is not asked" "0 yes" "$(
  CLOUDINIT_KEY_ONLY=yes CLOUDINIT_SSH_KEYS="$T/key.pub" WHIP_RC=1 ask
)"

# What the image step tells sshd.
vm_ensure_virt_customize() { return 0; }
vm_timezone_default() { :; }
vm_keyboard_default() { :; }
vm_enable_consoles() { :; }
vm_install_guest_agent() { :; }
_vm_customize() { [[ "$1" == "sshd password login" ]] && echo "$4" >"$T/sshd"; }
sshd_step() {
  vm_prepare_cloud_image "$T/image" vm >/dev/null 2>&1
  grep -o -E '(PermitRootLogin|PasswordAuthentication) [a-z-]+' "$T/sshd" | tr '\n' ' '
}
expect "the image accepts passwords when one is set" "PermitRootLogin yes PasswordAuthentication yes " "$(
  unset CLOUDINIT_KEY_ONLY
  CLOUDINIT_SSH_KEYS="$T/key.pub" sshd_step
)"
expect "key only: the image refuses passwords" "PermitRootLogin prohibit-password PasswordAuthentication no " "$(
  CLOUDINIT_KEY_ONLY=yes CLOUDINIT_SSH_KEYS="$T/key.pub" sshd_step
)"
expect "key only without a key: the image still accepts the password" "PermitRootLogin yes PasswordAuthentication yes " "$(
  CLOUDINIT_KEY_ONLY=yes CLOUDINIT_SSH_KEYS="" sshd_step
)"

printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
