#!/usr/bin/env bash
# A prompt that asks again when nobody can answer never ends. The advanced
# wizard reads every dialog that fails as "Back"; a step that shows nothing sent
# it forward again, so Back did nothing there, and once the console was closed
# the two steps bounced off each other for good and filled the build log
# (15 GiB in /tmp in the report). The token and the mirror prompt took a read
# that failed for an empty answer.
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

# Its own process, so that $$ is the shell the wizard runs in.
cat >"$TEST_DIR/wizard.sh" <<'DRIVER'
CORE_DIR="$1" W="$2"
eval "$(awk '/^advanced_settings[(][)] [{]/,/^}/' "$CORE_DIR/ui/advanced.func")"
eval "$(awk '/^configure_ssh_settings[(][)] [{]/,/^}/' "$CORE_DIR/ui/menu.func")"
eval "$(awk '/^on_hangup[(][)] [{]/,/^}/' "$CORE_DIR/core/error_handler.func")"

: >"$W/calls"
BUILD_LOG="$W/build.log"
get_active_logfile() { echo "$BUILD_LOG"; }
stop_spinner() { :; }
tput() { :; }
timedatectl() { echo "Europe/Rome"; }
populate_advanced_bridge_menu() { BRIDGES="vmbr0" BRIDGE_MENU_OPTIONS=(vmbr0 " "); }
ssh_discover_default_files() { :; }
ssh_build_choices_from_files() { COUNT=0 CHOICES=(); }
msg_error() { echo "error: $*"; }
exit_script() {
  echo "left"
  exit 0
}
log_section() { :; }
log_msg() { :; }
_cs_host_version_line() { :; }
_cs_engine_ref_line() { :; }
_cs_scripts_ref_line() { :; }
for f in $(grep -oE '\bvalidate_[a-z0-9_]+' "$CORE_DIR/ui/advanced.func" | sort -u); do
  eval "$f() { return 0; }"
done
get_valid_container_id() { echo "$1"; }

# Answers like a user who accepts what each dialog offers. EVENT happens once,
# at the dialog titled EVENT_AT.
whiptail() {
  local args=("$@") a title="" kind="" at=0 n
  for ((a = 0; a < ${#args[@]}; a++)); do
    case "${args[a]}" in
    --title) title="${args[a + 1]}" ;;
    --yesno | --inputbox | --passwordbox | --menu | --radiolist | --checklist | --msgbox)
      kind="${args[a]#--}" at=$a
      ;;
    esac
  done
  n=$(($(wc -l <"$W/calls") + 1))
  echo "$title" >>"$W/calls"
  if ((n > 300)); then
    : >"$W/runaway"
    kill -KILL $$
  fi
  if [[ -e "$W/dead" ]]; then
    echo "Failed to open terminal." >&2
    return 255
  fi
  if [[ -n "${EVENT_AT:-}" && "$title" == "$EVENT_AT" && ! -e "$W/event" ]]; then
    : >"$W/event"
    case "$EVENT" in
    hangup)
      : >"$W/dead"
      kill -HUP $$
      return 129
      ;;
    dead)
      : >"$W/dead"
      echo "Failed to open terminal." >&2
      return 255
      ;;
    back) return 1 ;;
    esc) return 255 ;;
    esac
  fi
  case "$kind" in
  yesno)
    [[ "$title" == "CONFIRM SETTINGS" ]] && return 0
    return 1
    ;;
  inputbox) printf '%s' "${args[at + 4]:-}" >&2 ;;
  radiolist)
    for ((a = at + 4; a + 2 < ${#args[@]}; a += 3)); do
      [[ "${args[a + 2]}" == "ON" ]] && printf '%s' "${args[a]}" >&2
    done
    ;;
  menu)
    case "$title" in
    "SSH KEY SOURCE") printf 'none' >&2 ;;
    *) printf '%s' "${args[at + 4]:-}" >&2 ;;
    esac
    ;;
  esac
  return 0
}

trap on_hangup HUP
NSAPP=testapp APP=TestApp NEXTID=100 CT_ID=100 SESSION_ID=abc var_os=debian var_version=13
advanced_settings
echo "done tz=${CT_TIMEZONE:-} keyctl=${ENABLE_KEYCTL:-}"
DRIVER

# run_wizard <event> <dialog title> [VAR=value ...]; prints the exit code.
run_wizard() {
  local event="$1" at="$2"
  shift 2
  rm -f "$TEST_DIR"/{dead,event,runaway,build.log}
  env EVENT="$event" EVENT_AT="$at" "$@" timeout 60 bash "$TEST_DIR/wizard.sh" "$CORE_DIR" "$TEST_DIR" >"$TEST_DIR/out" 2>&1
  echo "$?"
}
# The dialog shown right after the first <title>.
shown_after() { awk -v t="$1" 'seen { print; exit } $0 == t { seen = 1 }' "$TEST_DIR/calls"; }
shown() { grep -cxF -- "$1" "$TEST_DIR/calls"; }

rc="$(run_wizard none "")"
expect "the wizard runs through with what each dialog offers" 0 "$rc"
expect "and applies the answers" 1 "$(grep -c '^done tz=Europe/Rome keyctl=1$' "$TEST_DIR/out")"
expect "an unprivileged container is not asked about keyctl" 0 "$(shown "KEYCTL SUPPORT")"

# Back, with a terminal: the step before the one that shows nothing.
if compgen -G "/usr/local/share/ca-certificates/*.crt" >/dev/null; then
  echo "SKIP Back from the timezone (this host has its own CA certificates, so that step is shown)"
else
  rc="$(run_wizard back "CONTAINER TIMEZONE")"
  expect "Back from the timezone still finishes" 0 "$rc"
  expect "Back from the timezone lands on the proxy step" "HTTP/HTTPS PROXY" "$(shown_after "CONTAINER TIMEZONE")"
fi
# On a yes/no box No is an answer; Esc is the way back.
rc="$(run_wizard esc "APT CACHER PROXY")"
expect "Back from the APT cacher still finishes" 0 "$rc"
expect "Back from the APT cacher lands on the GPU step" "GPU PASSTHROUGH" "$(shown_after "APT CACHER PROXY")"
rc="$(run_wizard esc "APT CACHER PROXY" var_unprivileged=0)"
expect "a privileged container is asked about keyctl on the way back" "KEYCTL SUPPORT" "$(shown_after "APT CACHER PROXY")"

# The console closes while the timezone dialog is open.
rc="$(run_wizard hangup "CONTAINER TIMEZONE")"
expect "a closed console ends the wizard" 0 "$([[ -e "$TEST_DIR/runaway" ]] && echo 1 || echo 0)"
expect "as a hangup, not as a finished run" 129 "$rc"
expect "the dialog is not asked again" 1 "$(shown "CONTAINER TIMEZONE")"
expect "and none after it" "CONTAINER TIMEZONE" "$(tail -n 1 "$TEST_DIR/calls")"
expect "the log says why" 1 "$(grep -c 'error: The terminal closed' "$TEST_DIR/build.log" 2>/dev/null)"
expect "nothing claims the settings were applied" 0 "$(grep -c '^done ' "$TEST_DIR/out" "$TEST_DIR/build.log" 2>/dev/null | awk -F: '{s+=$2} END{print s+0}')"

# The terminal is gone without the shell being told (nohup, a hangup that is ignored).
rc="$(run_wizard dead "CONTAINER TIMEZONE")"
expect "a dead terminal without a hangup ends the wizard too" 0 "$([[ -e "$TEST_DIR/runaway" ]] && echo 1 || echo 0)"
expect "by walking back out" 1 "$(grep -c '^left$' "$TEST_DIR/out")"
rc="$(run_wizard dead "APT CACHER PROXY")"
expect "also from the step after the keyctl one" 0 "$([[ -e "$TEST_DIR/runaway" ]] && echo 1 || echo 0)"

# The same from every dialog of a run, so a new step cannot bring the loop back.
stuck="" asked=0
for unprivileged in 1 0; do
  run_wizard none "" var_unprivileged="$unprivileged" >/dev/null
  mapfile -t titles < <(sort -u "$TEST_DIR/calls")
  for title in "${titles[@]}"; do
    run_wizard dead "$title" var_unprivileged="$unprivileged" >/dev/null
    asked=$((asked + 1))
    [[ -e "$TEST_DIR/runaway" ]] && stuck+="${title} (unprivileged=${unprivileged}); "
  done
done
expect "the run shows its dialogs to the test" 1 "$((asked > 40))"
expect "a dead terminal ends the wizard at every dialog" "" "$stuck"

# The GitHub token prompt: the first answer is "y", then the console is gone.
cat >"$TEST_DIR/token.sh" <<'DRIVER'
CORE_DIR="$1"
eval "$(awk '/^prompt_for_github_token[(][)] [{]/,/^}/' "$CORE_DIR/lib/forge.func")"
msg_warn() { :; }
msg_ok() { :; }
validate_github_token() { return 0; }
TAB="" reads=0
read() {
  reads=$((reads + 1))
  if ((reads > 50)); then
    echo "runaway"
    exit 9
  fi
  ((reads == 1)) || return 1
  printf -v "${!#}" y
}
prompt_for_github_token
echo "returned $? after $reads reads"
DRIVER
if command -v script >/dev/null 2>&1; then
  out="$(script -qec "bash '$TEST_DIR/token.sh' '$CORE_DIR'" /dev/null </dev/null 2>/dev/null | tr -d '\r')"
  expect "the token prompt gives up when the read fails" "returned 1 after 2 reads" "$out"
else
  echo "SKIP the token prompt (no script(1) to give it a terminal)"
fi

# The mirror prompt of the base package step, cut out of its function.
loop="$(awk '/^        while true; do$/ { buf = ""; grab = 1 }
  grab { buf = buf $0 "\n" }
  grab && /^        done$/ { if (buf ~ /Enter a mirror hostname/) { printf "%s", buf; exit }; grab = 0 }' "$CORE_DIR/pve/backend.func")"
expect "the mirror prompt is where the test looks for it" 1 "$(grep -c 'Enter a mirror hostname' <<<"$loop")"
cat >"$TEST_DIR/mirror.sh" <<'DRIVER'
msg_warn() { :; }
pct() { return 1; }
read() { return 1; }
custom_mirror="" CTID=100 _base_pkgs=""
eval "$1"
echo "mirror=$custom_mirror"
DRIVER
out="$(timeout 10 bash "$TEST_DIR/mirror.sh" "$loop" </dev/null 2>/dev/null)"
expect "the mirror prompt gives up when the read fails" "mirror=skip" "$out"

printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
