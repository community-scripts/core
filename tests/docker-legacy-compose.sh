#!/usr/bin/env bash
set -euo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
passed=0 failed=0

# Only the helper, with its fixed system paths redirected into TEST_DIR.
eval "$(awk '/^_docker_remove_legacy_compose\(\) \{/,/^}/' "$CORE_DIR/lib/runtime.func" |
  sed -e "s#/usr/#$TEST_DIR/usr/#g" -e "s#/root/#$TEST_DIR/root/#g")"

msg_info() { echo "info: $*" >>"$TEST_DIR/msg.log"; }
msg_ok() { :; }
docker() { echo "v5.8.1"; }
# Owns a path only when it is listed in TEST_DIR/owned.
dpkg() { [[ "$1" == "-S" ]] && grep -qxF "$2" "$TEST_DIR/owned" 2>/dev/null; }

packaged="$TEST_DIR/usr/libexec/docker/cli-plugins/docker-compose"
root_legacy="$TEST_DIR/root/.docker/cli-plugins/docker-compose"
local_legacy="$TEST_DIR/usr/local/lib/docker/cli-plugins/docker-compose"

check() {
  if [[ "$3" == "$2" ]]; then
    echo "PASS $1"
    passed=$((passed + 1))
  else
    echo "FAIL $1: expected <$2>, got <$3>" >&2
    failed=$((failed + 1))
  fi
}
# put <path>: an executable fake compose binary.
put() {
  mkdir -p "$(dirname "$1")"
  printf '#!/bin/sh\necho v2.24.1\n' >"$1"
  chmod +x "$1"
}
reset() {
  rm -rf "${TEST_DIR:?}/usr" "${TEST_DIR:?}/root" "${TEST_DIR:?}/custom" "$TEST_DIR/owned" "$TEST_DIR/msg.log"
}
exists() { [[ -e "$1" ]] && echo yes || echo no; }
run() { (HOME="$TEST_DIR/root" DOCKER_CONFIG="${1:-}" _docker_remove_legacy_compose); }

reset
put "$packaged"
put "$root_legacy"
run
check "removes ~/.docker binary when packaged" "no" "$(exists "$root_legacy")"
check "keeps packaged plugin" "yes" "$(exists "$packaged")"
check "names old version and path" "yes" "$(grep -qF "v2.24.1 ($root_legacy)" "$TEST_DIR/msg.log" && echo yes || echo no)"

reset
put "$TEST_DIR/usr/lib/docker/cli-plugins/docker-compose"
put "$local_legacy"
run
check "removes /usr/local/lib binary with plugin in /usr/lib" "no" "$(exists "$local_legacy")"

reset
put "$root_legacy"
put "$local_legacy"
run
check "keeps ~/.docker binary without packaged plugin" "yes" "$(exists "$root_legacy")"
check "keeps /usr/local/lib binary without packaged plugin" "yes" "$(exists "$local_legacy")"

reset
put "$packaged"
put "$local_legacy"
echo "$local_legacy" >"$TEST_DIR/owned"
run
check "keeps a binary dpkg owns" "yes" "$(exists "$local_legacy")"

reset
put "$packaged"
put "$TEST_DIR/custom/cli-plugins/docker-compose"
run "$TEST_DIR/custom"
check "honours DOCKER_CONFIG" "no" "$(exists "$TEST_DIR/custom/cli-plugins/docker-compose")"

reset
put "$packaged"
run
check "fresh install says nothing" "no" "$(exists "$TEST_DIR/msg.log")"

echo "passed=$passed failed=$failed"
((failed == 0))
