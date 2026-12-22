#!/usr/bin/env bash
# host/count.func: one run per instance, the first run's answers for the rest.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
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

mkdir "$WORK/bin"
printf '#!/bin/bash\necho pve-manager/9.1.0\n' >"$WORK/bin/pveversion"
printf '#!/bin/bash\necho 0\n' >"$WORK/bin/id"
# Draws on stdout, answers on stderr, and counts how often it was really shown.
cat >"$WORK/bin/whiptail" <<'STUB'
#!/bin/bash
echo x >>"$WORK/shown"
[[ "$*" == *--yesno* ]] && exit 1
printf 'pick %s' "$(wc -l <"$WORK/shown")" >&2
STUB
chmod +x "$WORK/bin/"*
export WORK CORE_DIR PATH="$WORK/bin:$PATH"

cat >"$WORK/app.sh" <<'APP'
if [[ -n "${var_count:-}${_CS_COUNT_INDEX:-}" ]]; then
  source "$CORE_DIR/host/count.func"
  cs_count_run "$@"
fi
msg_warn() { echo "warn: $*"; }
a=$(whiptail --title "Menu" --menu x 1 1 1 3>&1 1>&2 2>&3)
b=$(whiptail --title "Menu" --menu x 1 1 1 3>&1 1>&2 2>&3)
# Same title, other question, and only asked after the first run.
[[ "${_CS_COUNT_INDEX:-1}" == 1 ]] || d=$(whiptail --title "Menu" --menu other 1 1 1 3>&1 1>&2 2>&3)
whiptail --title "Sure" --yesno "Create app-${_CS_COUNT_INDEX:-1}?" 1 1; c=$?
declare -f cs_count_mode >/dev/null && cs_count_mode "${TEST_MODE:-default}"
hn=app
[[ -n "${_CS_COUNT_INDEX:-}" ]] && hn="$(cs_count_hostname app.example.com)"
echo "$hn|$a|$b|$c|id=${var_ctid:-next}|arg=${1:-}|leak=$(env | grep -c '_CS_COUNT\|^var_count')" >>"$WORK/runs"
[[ "${_CS_COUNT_INDEX:-}" == "${TEST_FAIL_AT:-}" && -n "${TEST_FAIL_AT:-}" ]] && exit 7
[[ "${_CS_COUNT_INDEX:-}" == "${TEST_CANCEL_AT:-}" && -n "${TEST_CANCEL_AT:-}" ]] && exit 0
declare -f cs_count_created >/dev/null && cs_count_created 100 "$hn"
exit 0
APP

run() { # <env...> -- runs the app the way the website's command does
  rm -f "$WORK/runs" "$WORK/shown"
  touch "$WORK/runs" "$WORK/shown"
  OUT="$(env "$@" bash -c "$(cat "$WORK/app.sh")" bash hello 2>&1)"
  RC=$?
}
runs() { wc -l <"$WORK/runs" | tr -d ' '; }
shown() { wc -l <"$WORK/shown" | tr -d ' '; }

run var_count=3 var_ctid=200
expect "three runs" 3 "$(runs)"
expect "answered dialogs are shown once, a new question every time" 5 "$(shown)"
expect "exit code" 0 "$RC"
expect "first run" "app-1.example.com|pick 1|pick 2|1|id=200|arg=hello|leak=0" "$(sed -n 1p "$WORK/runs")"
expect "third run: same answers, next free ID" "app-3.example.com|pick 1|pick 2|1|id=next|arg=hello|leak=0" "$(sed -n 3p "$WORK/runs")"
expect "summary" 1 "$(grep -c 'Created 3 of 3' <<<"$OUT")"

run var_count=1
expect "var_count=1 is a plain run" "1|app" "$(runs)|$(cut -d'|' -f1 "$WORK/runs")"

run var_count=3 TEST_FAIL_AT=2
expect "a failure stops the rest" "2|7" "$(runs)|$RC"
expect "and lists what exists" 1 "$(grep -c 'Created 1 of 3' <<<"$OUT")"

run var_count=3 TEST_CANCEL_AT=1
expect "a cancel stops the rest" "1|0" "$(runs)|$RC"

run var_count=2 TEST_MODE=generated
expect "the generator's mode" 2 "$(runs)"

run var_count=3 TEST_MODE=advanced
expect "advanced settings: one instance" 1 "$(runs)"
expect "and a warning" 1 "$(grep -c 'warn: var_count only works' <<<"$OUT")"

for bad in var_count=0 var_count=abc var_count=100 var_mac=02:00:00:00:00:01 VM_MAC=02:00:00:00:00:01 \
  var_net=10.0.0.5/24 var_ipv6_static=fd00::5/64 IPV6_ADDR=fd00::5/64; do
  run var_count=3 "$bad"
  expect "$bad is refused" "0|1" "$(runs)|$RC"
done
run var_count=2 var_net=10.0.0.5/24-10.0.0.9/24
expect "an IP range is fine" 2 "$(runs)"

# Incus: no pveversion, and any user may run it.
mkdir "$WORK/incus"
mv "$WORK/bin/pveversion" "$WORK/incus/"
printf '#!/bin/bash\necho 1000\n' >"$WORK/bin/id"
run var_count=2
expect "an Incus host, not as root" 2 "$(runs)"
APP_BODY="$(cat "$WORK/app.sh")"
rm -f "$WORK/runs"
var_count=2 bash -c "detect_lxc_platform() { echo incus-container; }
$APP_BODY" >/dev/null 2>&1
expect "an update inside a container runs once" 1 "$(runs)"
mv "$WORK/incus/pveversion" "$WORK/bin/"
run var_count=2
expect "Proxmox as a user is left to the root check" "1|app" "$(runs)|$(cut -d'|' -f1 "$WORK/runs")"
printf '#!/bin/bash\necho 0\n' >"$WORK/bin/id"

rm -f "$WORK/runs"
var_count=2 bash "$WORK/app.sh" >/dev/null 2>&1
expect "script as a file" 2 "$(runs)"
rm -f "$WORK/runs"; touch "$WORK/runs"
var_count=2 bash <(cat "$WORK/app.sh") >/dev/null 2>&1
expect "a script that cannot be repeated is refused" 0 "$(runs)"

long="$(printf 'a%.0s' {1..63})"
expect "a long host name stays within 63" 63 "$(source "$CORE_DIR/host/count.func"; _CS_COUNT_INDEX=12 cs_count_hostname "$long" | tr -d '\n' | wc -c | tr -d ' ')"

printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
