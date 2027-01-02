#!/usr/bin/env bash
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_SOURCE=ProxmoxVE
for part in exitcodes errorlog sysinfo telemetry; do
  # shellcheck disable=SC1090
  source "$CORE_DIR/api/${part}.func"
done
eval "$(awk '/^_eh_(explanation|tools_for|command_is|command_word)[(][)] [{]/,/^}/' "$CORE_DIR/core/error_handler.func")"
TELEMETRY_PAYLOAD_VERSION=3 TELEMETRY_TIMEOUT=5 STATUS_TIMEOUT=10

TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
LOG="$TEST_DIR/install.log"
SENT="$TEST_DIR/sent.json"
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
json_field() {
  if command -v jq >/dev/null 2>&1; then
    jq -r --arg k "$2" '.[$k] | tostring' "$1" | tr -d '\r'
  else
    python3 -c 'import json,sys; v=json.load(open(sys.argv[1]))[sys.argv[2]]; print(v if not isinstance(v,bool) else str(v).lower())' "$1" "$2" | tr -d '\r'
  fi
}
reset() {
  : >"$LOG"
  rm -f "$SENT" "$TEST_DIR"/*.errinfo
  unset TELEMETRY_ERRINFO FAILED_COMMAND FAILED_LINE FAILED_FUNCTION CS_STEP CS_STEP_DONE CS_ERROR_MSG ERROR_CATEGORY_OVERRIDE ERROR_ORIGIN
  unset TM_ERR_CODE TM_ERR_EXPLANATION _TM_TOOL_REPORTED
  POST_TO_API_DONE=true POST_UPDATE_DONE=false
}
_tm_send() {
  printf '%s' "$1" >"$SENT"
  json_field "$SENT" status >>"$TEST_DIR/statuses"
}
telemetry_collect_sysinfo() { :; }
DIAGNOSTICS=yes RANDOM_UUID=00000000-0000-4000-8000-000000000000 SESSION_ID=test NSAPP=demo
BUILD_LOG="$LOG" INSTALL_LOG="$TEST_DIR/none.log"

# --- noise filter ---
printf '%s\n' \
  'Get:1 http://deb.debian.org/debian trixie InRelease [140 kB]' \
  'Setting up libssl3t64:amd64 (3.5.1-1) ...' \
  'update-alternatives: using /usr/bin/node to provide /usr/bin/js (js) in auto mode' \
  '     0K ........ ........ ........ ........ 25% 8.29M 11s' \
  '+ umask 022' \
  '  WARNING: You have not turned on protection against thin pools running out of space.' \
  'E: Unable to locate package foo' \
  '[2026-01-01 10:00:00] Setup uv 0.9.5 from 192.168.1.101' >"$LOG"
out="$(_tm_clean_log <"$LOG")"
expect "progress chatter is dropped" 2 "$(wc -l <<<"$out" | tr -d ' ')"
expect "the apt error survives" 1 "$(grep -c '^E: Unable to locate package foo$' <<<"$out")"
expect "versions survive, addresses do not" "[2026-01-01 10:00:00] Setup uv 0.9.5 from 192.x.x.x" "$(tail -n1 <<<"$out")"

# --- step scoping ---
printf '%s\n' '[2026-01-01 10:00:00] [INFO] Installing Dependencies' 'old output' \
  '[2026-01-01 10:00:05] [OK] Installed Dependencies' \
  '[2026-01-01 10:00:06] [INFO] Setting up Demo' 'curl: (22) The requested URL returned error: 404' >"$LOG"
expect "only the failing step is kept" "[2026-01-01 10:00:06] [INFO] Setting up Demo|curl: (22) The requested URL returned error: 404" "$(_tm_focus <"$LOG" | paste -sd'|')"

# jumpserver: yarn crashed in Node, and the minified source lines it printed filled the budget before the error.
{
  echo '[2026-01-01 10:00:06] [INFO] Building Lina'
  for _ in $(seq 30); do printf '%*s\n' 5000 '' | tr ' ' x; done
  echo 'Error: the real reason'
} >"$LOG"
out="$(_tm_focus <"$LOG")"
expect "the error after minified lines survives" "Error: the real reason" "$(tail -n1 <<<"$out")"
expect "no line keeps more than 1000 characters" 0 "$(awk 'length > 1000' <<<"$out" | wc -l | tr -d ' ')"
expect "the trace stays within its budget" yes "$( (($(printf '%s' "$out" | wc -c) <= 10240)) && echo yes || echo no)"

# --- a container failure, read by the host ---
reset
printf '%s\n' 'EXIT_CODE=7' 'LINE=24' 'COMMAND=setup_uv' 'FUNCTION=' 'STEP=Setup uv' \
  'MESSAGE=Failed to download uv from https://github.com/astral-sh/uv/releases/x.tar.gz' 'PHASE=container' \
  '--- OUTPUT ---' '[2026-01-01 10:00:06] [INFO] Setup uv' 'curl: (7) Failed to connect to github.com port 443' >"$TEST_DIR/ct.errinfo"
TELEMETRY_ERRINFO="$TEST_DIR/ct.errinfo"
CS_ERROR_MSG="Installation failed in container 100 (exit code: 7)" CS_STEP="Starting install"
post_update_to_api failed 7
expect "the container's message wins over the host's" "Failed to download uv from https://github.com/astral-sh/uv/releases/x.tar.gz" "$(json_field "$SENT" error_message)"
expect "the container's step" "Setup uv" "$(json_field "$SENT" error_step)"
expect "phase" container "$(json_field "$SENT" error_phase)"
expect "failed command" setup_uv "$(json_field "$SENT" failed_command)"
expect "a dead network in the container is not the script's" environment "$(json_field "$SENT" error_origin)"
expect "payload version" 3 "$(json_field "$SENT" payload_version)"
expect "header" "exit_code=7 | setup_uv exited with status 7 | step: Setup uv | at line 24: setup_uv" "$(json_field "$SENT" error | head -n1)"

# --- a capture for an earlier failure is not used ---
reset
printf '%s\n' 'EXIT_CODE=100' 'LINE=3' 'COMMAND=apt-get install -y foo' 'PHASE=host' '--- OUTPUT ---' 'E: old' >"$LOG.errinfo"
printf '%s\n' '[2026-01-01 10:00:00] [INFO] Creating container' 'unable to create CT 101 - storage full' >"$LOG"
CS_ERROR_MSG="Container creation failed" CS_STEP="Creating container"
post_update_to_api failed 209
expect "mismatched capture ignored" 209 "$(json_field "$SENT" exit_code)"
expect "host message" "Container creation failed" "$(json_field "$SENT" error_message)"
expect "host phase" host "$(json_field "$SENT" error_phase)"
expect "step output instead" 1 "$(json_field "$SENT" error | grep -c 'storage full')"

# --- whose failure it was ---
for pair in 118:environment 119:environment 214:environment 236:environment 64:input 206:input 209:script 1:script; do
  reset
  post_update_to_api failed "${pair%%:*}"
  expect "origin of exit ${pair%%:*}" "${pair##*:}" "$(json_field "$SENT" error_origin)"
done
expect "a host code from inside the container says nothing about the host" script "$(error_origin 214 container)"

full='npm warn tar TAR_ENTRY_ERROR ENOSPC: no space left on device, write'
expect "a failed build is the script's" script "$(error_origin 249 container "npm error code ELIFECYCLE")"
expect "DNS in a build's output" environment "$(error_origin 128 container "fatal: unable to access 'https://github.com/x/': Could not resolve host: github.com")"
expect "an unreachable mirror" environment "$(error_origin 100 container "E: Temporary failure resolving 'deb.debian.org'")"
expect "the app's own port is not the network" script "$(error_origin 7 container "curl: (7) Failed to connect to localhost port 8080 after 0 ms")"
expect "a full host storage" environment "$(error_origin 235 host "zstd: error 70 : No space left on device")"
expect "a container disk below the default" environment "$(APP_DEFAULT_DISK=10 DISK_SIZE=3 error_origin 249 container "$full")"
expect "the default disk is too small" script "$(APP_DEFAULT_DISK=20 DISK_SIZE=20 error_origin 105 container "$full")"
expect "an error that was retried earlier does not count" script "$(error_origin 1 container "$(printf 'Could not resolve host: x\n'; printf 'line %s\n' 1 2 3 4 5 6 7 8)")"
reset
ERROR_ORIGIN=environment
post_update_to_api failed 7
expect "what the engine diagnosed wins over the code" environment "$(json_field "$SENT" error_origin)"
telemetry_new_attempt
expect "a new attempt starts without it" script "$(error_origin 7)"
reset
post_update_to_api aborted 118
expect "an abort has no origin" "" "$(json_field "$SENT" error_origin)"

# --- status mapping ---
reset
post_update_to_api failed 130
expect "Ctrl-C is an abort" aborted "$(json_field "$SENT" status)"
expect "an abort sends no message" "" "$(json_field "$SENT" error_message)"
reset
post_update_to_api done none
expect "done is success" success "$(json_field "$SENT" status)"
expect "success carries no error" "" "$(json_field "$SENT" error)"
reset
post_update_to_api failed ""
expect "a lost code is 199" 199 "$(json_field "$SENT" exit_code)"
reset
POST_UPDATE_DONE=true
post_update_to_api failed 1
expect "one terminal event per execution" no "$([[ -f "$SENT" ]] && echo yes || echo no)"

# --- a host check failing before the install was reported ---
reset
unset POST_TO_API_DONE
: >"$TEST_DIR/statuses"
CS_ERROR_MSG="Not enough space on 'local'. Required: 500GB, Available: 23.2GB"
post_update_to_api failed 214
expect "a failed check sends nothing" "" "$(paste -sd' ' "$TEST_DIR/statuses")"
reset
POST_TO_API_DONE=false
: >"$TEST_DIR/statuses"
post_update_to_api failed 214
expect "a failure after an install record that did not go out still does" failed "$(paste -sd' ' "$TEST_DIR/statuses")"
reset
unset POST_TO_API_DONE
: >"$TEST_DIR/statuses"
post_update_to_api failed 130
expect "an early abort is not" "" "$(paste -sd' ' "$TEST_DIR/statuses")"

# --- JSON stays valid with awkward text ---
reset
CS_ERROR_MSG=$'quote " backslash \\ tab \t done' CS_STEP='Step "x"'
printf '%s\n' '[2026-01-01 10:00:00] [INFO] Step "x"' 'line with "quotes"' >"$LOG"
post_update_to_api failed 1
expect "message with quotes and backslashes round-trips" 'quote " backslash \ tab done' "$(json_field "$SENT" error_message)"

# --- tools and add-ons carry the same fields ---
reset
CS_ERROR_MSG="Backup of CT 105 failed" CS_STEP="Backing up containers"
post_tool_to_api demo-tool failed 235
expect "tool failures stay failures" failed "$(json_field "$SENT" status)"
expect "tool type" pve "$(json_field "$SENT" type)"
expect "tool message" "Backup of CT 105 failed" "$(json_field "$SENT" error_message)"
reset
CS_ERROR_MSG="No LXC containers found"
post_tool_to_api demo-tool failed 234
expect "a tool without anything to work on sends nothing" no "$([[ -f "$SENT" ]] && echo yes || echo no)"
reset
post_addon_to_api demo-addon failed 10
expect "an add-on whose prerequisite is missing sends nothing" no "$([[ -f "$SENT" ]] && echo yes || echo no)"

# --- what ended a tool, from its EXIT trap ---
reset
TELEMETRY_TOOL_NAME=demo-tool CS_STEP_DONE="Loaded 3 containers"
_telemetry_report_exit 1 'CHOICE=$(whiptail --menu "Proceed?" 10 58 2 yes " " no " " 3>&2 2>&1 1>&3)'
expect "Cancel in a dialog is an abort" aborted "$(json_field "$SENT" status)"
expect "an abort is filed as the user's" user_aborted "$(json_field "$SENT" error_category)"
expect "the abort says what happened" "exit_code=1 | Dialog cancelled, or no terminal to show it | step: after Loaded 3 containers" "$(json_field "$SENT" error)"
reset
_telemetry_report_exit 255 'whiptail --backtitle x --msgbox "About fstrim" 16 88'
expect "Esc in a dialog is an abort" aborted "$(json_field "$SENT" status)"
reset
_telemetry_report_exit 1 'read -rp "This will add Tailscale to an existing LXC Container ONLY. Proceed (y/n)? " yn'
expect "a prompt that reads no answer is an abort" aborted "$(json_field "$SENT" status)"
reset
FAILED_COMMAND='read -rp "Proceed (y/n)? " yn'
_telemetry_report_exit 1 'exit "$exit_code"'
expect "so is one an ERR trap ended with exit" aborted "$(json_field "$SENT" status)"
reset
_telemetry_report_exit 2 'read -r line <"$file"'
expect "a read that fails otherwise stays a failure" failed "$(json_field "$SENT" status)"
reset
_telemetry_report_exit 255 'fstrim_output=$(pct fstrim 105 2>&1)'
expect "any other command stays a failure" failed "$(json_field "$SENT" status)"
expect "and is named" 'fstrim_output=$(pct fstrim 105 2>&1)' "$(json_field "$SENT" failed_command)"
reset
_telemetry_report_exit 1 'exit 1'
expect "an explicit exit names no command" "" "$(json_field "$SENT" failed_command)"
reset
cat >"$TEST_DIR/tool.sh" <<EOF
set -eEuo pipefail
for part in exitcodes errorlog sysinfo telemetry; do source "$CORE_DIR/api/\${part}.func"; done
REPO_SOURCE=ProxmoxVE TELEMETRY_PAYLOAD_VERSION=3 TELEMETRY_TIMEOUT=5
telemetry_collect_sysinfo() { :; }
_tm_send() { printf '%s' "\$1" >"$SENT"; }
whiptail() { return "\$1"; }
init_tool_telemetry demo-tool pve
DIAGNOSTICS=yes
excluded=\$(whiptail "\$1" | tr -d '"')
EOF
bash "$TEST_DIR/tool.sh" 255
expect "the trap sees the dialog errexit stopped at" aborted "$(json_field "$SENT" status)"

addon_run() {
  local order="$1" body="$2"
  rm -f "$SENT" "$TEST_DIR/count"
  cat >"$TEST_DIR/addon.sh" <<EOF
for part in exitcodes errorlog sysinfo telemetry; do source "$CORE_DIR/api/\${part}.func"; done
source "$CORE_DIR/core/error_handler.func"
REPO_SOURCE=ProxmoxVE TELEMETRY_PAYLOAD_VERSION=3 TELEMETRY_TIMEOUT=5 TELEMETRY_CONTEXT=host
telemetry_collect_sysinfo() { :; }
_tm_send() { printf '%s' "\$1" >"$SENT"; echo x >>"$TEST_DIR/count"; }
$order
DIAGNOSTICS=yes
$body
EOF
  bash "$TEST_DIR/addon.sh" >/dev/null 2>&1
}
first=$'init_tool_telemetry demo-addon addon\ncatch_errors'
last=$'catch_errors\ninit_tool_telemetry demo-addon addon'
addon_run "$first" 'true'
expect "an add-on that arms catch_errors after its telemetry still reports" success "$(json_field "$SENT" status)"
expect "under its own name" demo-addon "$(json_field "$SENT" nsapp)"
expect "once" 1 "$(wc -l <"$TEST_DIR/count" | tr -d ' ')"
addon_run "$first" 'false'
expect "its failure is reported" failed "$(json_field "$SENT" status)"
expect "with the exit code" 1 "$(json_field "$SENT" exit_code)"
addon_run "$first" 'exit 130'
expect "an interrupt is an abort" aborted "$(json_field "$SENT" status)"
addon_run "$last" 'true'
expect "the other order reports once too" 1 "$(wc -l <"$TEST_DIR/count" | tr -d ' ')"

printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
