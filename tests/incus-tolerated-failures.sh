#!/usr/bin/env bash
# On Incus silent() was a copy that exited on every failure, so `$STD cmd || true`
# and retry loops ended the update there and only there.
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

run() {
  {
    cat <<EOF
_cs_source_func() { source "$CORE_DIR/\$1"; }
source "$CORE_DIR/incus/core.func"
load_incus_functions
_INCUS_HOST_LOGFILE="$TEST_DIR/run.log"
incus_catch_errors
incus_install_compat_aliases
VERBOSE=no STD=silent
EOF
    cat
  } >"$TEST_DIR/run.sh"
  : >"$TEST_DIR/run.log"
  out="$(DIAGNOSTICS=no bash "$TEST_DIR/run.sh" 2>&1 </dev/null)"
  rc=$?
}

run <<'EOF'
$STD bash -c 'exit 7' || true
echo "after or-true"
for i in 1 2 3; do $STD test "$i" -eq 3 && break; done
echo "retry $i"
if ! $STD false; then echo "if branch"; fi
EOF
expect "a tolerated failure goes on" 1 "$(grep -c '^after or-true$' <<<"$out")"
expect "a retry loop reaches its last attempt" 1 "$(grep -c '^retry 3$' <<<"$out")"
expect "a condition sees the failure" 1 "$(grep -c '^if branch$' <<<"$out")"
expect "and the run ends with 0" 0 "$rc"

run <<'EOF'
PASS=hunter2
$STD bash -c 'echo broken output; exit 7' "$PASS"
echo "not reached"
EOF
expect "an unhandled failure ends the run with its code" 7 "$rc"
expect "nothing runs after it" 0 "$(grep -c '^not reached$' <<<"$out")"
expect "the message names line and code" 1 "$(grep -cm1 -E 'in line [0-9]+: exit code 7' <<<"$out")"
expect "the end of the log is shown" 1 "$(grep -c '^broken output$' <<<"$out")"
expect "expanded arguments are not" 0 "$(grep -c 'hunter2' <<<"$out")"

run <<'EOF'
$STD false || true
ls /does-not-exist
EOF
expect "a later failure is not reported as the tolerated one" 1 "$(grep -c 'Unexpected error at line' <<<"$out")"

echo "$passed passed, $failed failed"
((failed == 0))
