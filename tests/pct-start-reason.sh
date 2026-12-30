#!/usr/bin/env bash
# _pct_start_failed runs under the host's errexit and ERR trap. Its journal
# filter ends in grep -v, which exits 1 when nothing survives, so the helper
# that explains a failed start was itself reported as the failure.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
eval "$(awk '/^_pct_start_failed[(][)] [{]/,/^}/' "$CORE_DIR/pve/backend.func")"

TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
export TAB="  " YW="" CL=""
BUILD_LOG="$TEST_DIR/build.log"
JOURNAL="$TEST_DIR/journal"
: >"$JOURNAL"
passed=0 failed=0

journalctl() { cat "$JOURNAL"; }
msg_custom() { :; }

expect() {
  if [[ "$2" == "$3" ]]; then
    echo "PASS $1"
    passed=$((passed + 1))
  else
    echo "FAIL $1: expected <$2>, got <$3>" >&2
    failed=$((failed + 1))
  fi
}

# The helper as the host runs it: errexit, errtrace, pipefail and an ERR trap.
run_helper() {
  (
    set -Eeo pipefail
    trap 'echo TRAPPED; exit 99' ERR
    _pct_start_failed 100 "$1"
    echo "rc=$?"
  ) 2>&1
}

out="$(run_helper "startup for container '100' failed")"
expect "an empty journal does not trip the ERR trap" 0 "$(grep -c TRAPPED <<<"$out")"
expect "the helper returns 0" 1 "$(grep -c '^rc=0$' <<<"$out")"
expect "the pct output is shown instead" 1 "$(grep -c "startup for container" <<<"$out")"
expect "the build log gets the pct output" 1 "$(grep -c "startup for container" "$BUILD_LOG")"

: >"$BUILD_LOG"
printf '%s\n' 'Starting pve-container@100.service - PVE LXC Container: 100...' \
  'lxc-start: 100: conf.c: mount_entry: No such file or directory' \
  'pve-container@100.service: Control process exited, code=exited, status=1/FAILURE' \
  'Failed to start pve-container@100.service - PVE LXC Container: 100.' >"$JOURNAL"
out="$(run_helper "pct out")"
expect "the journal reason survives the filter" 1 "$(grep -c 'conf.c: mount_entry' <<<"$out")"
expect "systemd bookkeeping is dropped" 0 "$(grep -c 'Control process exited' <<<"$out")"
expect "a journal with lines does not trip the trap either" 0 "$(grep -c TRAPPED <<<"$out")"
expect "the reason lands in the build log" 1 "$(grep -c 'conf.c: mount_entry' "$BUILD_LOG")"

# Proxmox 9: the unit's journal holds one "Started" line per start this ID ever
# had and no reason; the failed hook's own words are in a debug start.
HOOK_OUT="run_buffer: 569 Script exited with status 32
lxc_init: 1037 Failed to run lxc.hook.pre-start for container \"100\"
startup for container '100' failed"
PCT_CALLS="$TEST_DIR/pct-calls"
PCT_STATUS="status: stopped"
_cs_shield_hangup() { "$@"; }
pct() {
  echo "$*" >>"$PCT_CALLS"
  case "$1 ${3:-}" in
  "start --debug")
    echo "INFO     confile - ../src/lxc/confile.c:set_config_idmaps:2273 - Read uid map: type u nsid 0 hostid 100000 range 65536"
    echo "DEBUG    utils - ../src/lxc/utils.c:run_buffer:558 - Script exec /usr/share/lxc/hooks/lxc-pve-prestart-hook '100' 'lxc' 'pre-start' produced output: mount: /var/lib/lxc/.pve-staged-mounts/mp0: wrong fs type, bad option, bad superblock on /dev/mapper/pve-vm--100--disk--1"
    echo "ERROR    utils - ../src/lxc/utils.c:run_buffer:569 - Script exited with status 32"
    return 255
    ;;
  "status ") echo "$PCT_STATUS" ;;
  esac
}

: >"$BUILD_LOG"
: >"$PCT_CALLS"
printf '%s\n' 'Started pve-container@100.service - PVE LXC Container: 100.' \
  'pve-container@100.service: Deactivated successfully.' \
  'Started pve-container@100.service - PVE LXC Container: 100.' \
  'pve-container@100.service: Main process exited, code=exited, status=1/FAILURE' \
  "pve-container@100.service: Failed with result 'exit-code'." >"$JOURNAL"
out="$(run_helper "$HOOK_OUT")"
expect "old starts of the same ID are not shown as the reason" 0 "$(grep -c 'Started pve-container@' <<<"$out")"
expect "what the failed hook printed is" 1 "$(grep -c 'mp0: wrong fs type' <<<"$out")"
expect "without the debug log around it" 0 "$(grep -cE 'set_config_idmaps|produced output' <<<"$out")"
expect "it lands in the build log next to pct's own lines" 2 "$(grep -cE 'mp0: wrong fs type|Failed to run lxc.hook.pre-start' "$BUILD_LOG")"
expect "a container that stayed down is not stopped" 0 "$(grep -c '^stop ' "$PCT_CALLS")"
expect "the helper still returns 0" 1 "$(grep -c '^rc=0$' <<<"$out")"

: >"$PCT_CALLS"
PCT_STATUS="status: running"
out="$(run_helper "$HOOK_OUT")"
expect "one that came up on the second start is stopped again" 1 "$(grep -c '^stop 100' "$PCT_CALLS")"

: >"$PCT_CALLS"
: >"$JOURNAL"
out="$(run_helper "storage 'nas' is not online")"
expect "a start pct explains itself is not repeated" 0 "$(grep -c '^start ' "$PCT_CALLS")"

# A share that lost the disk: say which storage, and record what is left there.
pvesm() {
  case "$1" in
  path) echo "$TEST_DIR/images/100/vm-100-disk-0.raw" ;;
  status) printf 'Name Type Status Total\nnas cifs active 1\n' ;;
  esac
}
mkdir -p "$TEST_DIR/images/100"
: >"$BUILD_LOG"
out="$(run_helper "volume 'nas:100/vm-100-disk-0.raw' does not exist")"
expect "a lost disk names the storage and its type" 1 "$(grep -c "gone from storage 'nas' (cifs, active)" <<<"$out")"
expect "the build log says what stat answers" 1 "$(grep -c 'vm-100-disk-0.raw.*No such file' "$BUILD_LOG")"
expect "a lost disk does not trip the trap" 0 "$(grep -c TRAPPED <<<"$out")"
touch "$TEST_DIR/images/100/vm-100-disk-0.raw"
out="$(run_helper "volume 'nas:100/vm-100-disk-0.raw' does not exist")"
expect "a disk that showed up late is reported as such" 1 "$(grep -c 'It is back now: 0 bytes' <<<"$out")"

echo "$passed passed, $failed failed"
((failed == 0))
