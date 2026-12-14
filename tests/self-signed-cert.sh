#!/usr/bin/env bash
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
command -v openssl >/dev/null 2>&1 || {
  echo "SKIP: no openssl"
  exit 0
}

TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
eval "$(awk '/^create_self_signed_cert\(\) \{/,/^}/' "$CORE_DIR/lib/system.func" | sed "s#/etc/ssl#${TEST_DIR}#g")"
passed=0 failed=0

check() {
  if [[ "$3" == "$2" ]]; then
    echo "PASS $1"
    passed=$((passed + 1))
  else
    echo "FAIL $1: expected <$2>, got <$3>" >&2
    failed=$((failed + 1))
  fi
}

# shellcheck disable=SC2034  # read by the eval'd helper
STD=""
msg_error() { echo "error: $*" >&2; }
ensure_dependencies() { :; }
crt="$TEST_DIR/demo/demo.crt"
days_left() { local d=$((($(date -d "$(openssl x509 -enddate -noout -in "$crt" | cut -d= -f2)" +%s) - $(date +%s)) / 86400)); ((d >= 824 && d <= 825)) && echo 825 || echo "$d"; }
serial() { openssl x509 -serial -noout -in "$crt"; }

create_self_signed_cert demo
check "a new certificate is valid for 825 days" "825" "$(days_left)"

before="$(serial)"
create_self_signed_cert demo
check "a valid certificate is kept" "$before" "$(serial)"

openssl req -new -newkey rsa:2048 -days 10 -nodes -x509 -subj "/CN=old" \
  -keyout "$TEST_DIR/demo/demo.key" -out "$crt" >/dev/null 2>&1
create_self_signed_cert demo
check "an expiring certificate is renewed" "825" "$(days_left)"
check "and the key stays private" "600" "$(stat -c %a "$TEST_DIR/demo/demo.key")"

# GitHub's runners have a 66-character FQDN; a CN takes at most 64.
hostname() { case "$1" in -f) echo "runnervmccnms.3w315rw44o5elhmmntizv1xeth.bx.internal.cloudapp.net" ;; *) command hostname "$@" ;; esac; }
mv "$TEST_DIR/demo" "$TEST_DIR/demo.before"
create_self_signed_cert demo
check "a FQDN longer than a CN allows still gets a certificate" "825" "$(days_left)"
check "with the full name in its SAN" 1 "$(openssl x509 -noout -ext subjectAltName -in "$crt" 2>/dev/null | grep -c 'runnervmccnms.3w315rw44o5elhmmntizv1xeth.bx.internal.cloudapp.net')"
unset -f hostname

# An Alpine install loads lib/alpine.func alone, so the helper lives there too.
helper_sum() { awk '/^create_self_signed_cert\(\) \{/,/^}/' "$CORE_DIR/lib/$1.func" | cksum; }
check "lib/alpine.func carries the same helper" "$(helper_sum system)" "$(helper_sum alpine)"

echo "${passed} passed, ${failed} failed"
[[ "$failed" -eq 0 ]]
