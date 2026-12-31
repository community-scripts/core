#!/usr/bin/env bash
# ProxmoxVE #19696: a php.ini changed by setup_php made ucf ask during an update.
# The question went into the log, and the update waited for an answer for hours.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
eval "$(awk '/^(_cs_conffile_list|apt_conffile_guard|apt_conffile_report)[(][)] [{]/,/^}/' "$CORE_DIR/core/core.func")"

TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
TAB="" YW="" CL="" passed=0 failed=0
apt-get() { :; }
msg_warn() { echo "$*"; }
expect() {
  if [[ "$2" == "$3" ]]; then
    echo "PASS $1"
    passed=$((passed + 1))
  else
    echo "FAIL $1: expected <$2>, got <$3>" >&2
    failed=$((failed + 1))
  fi
}

export _CS_CONFFILE_ROOT="$TEST_DIR/etc"
mkdir -p "$_CS_CONFFILE_ROOT/php/8.4/cli"
unset UCF_FORCE_CONFFOLD DEBIAN_FRONTEND _CS_CONFFILE_GUARD APT_CONFIG
apt_conffile_guard

expect "ucf keeps the changed file" 1 "$(bash -c 'echo "${UCF_FORCE_CONFFOLD:-}"')"
expect "debconf does not open a dialog" noninteractive "$(bash -c 'echo "${DEBIAN_FRONTEND:-}"')"
expect "dpkg keeps the changed file" 1 "$(grep -c -- '--force-confold' "$APT_CONFIG")"
expect "apt waits for another package manager" 1 "$(grep -c '^DPkg::Lock::Timeout "300";$' "$APT_CONFIG")"

touch "$_CS_CONFFILE_ROOT/php/8.4/cli/php.ini.ucf-dist"
report="$(apt_conffile_report 2>&1)"
expect "the kept php.ini is reported" 1 "$(grep -c "cli/php.ini - new upstream version at .*php.ini.ucf-dist" <<<"$report")"
rm -f -- "$APT_CONFIG"

unset _CS_CONFFILE_GUARD APT_CONFIG
DEBIAN_FRONTEND=readline
apt_conffile_guard
expect "a frontend the caller chose stays" readline "$DEBIAN_FRONTEND"
rm -f -- "$APT_CONFIG"

echo "$passed passed, $failed failed"
((failed == 0))
