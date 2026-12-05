#!/usr/bin/env bash
# A tool's bare exit 1 is reported under the code its command and output stand for.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
eval "$(awk '/^(_eh_refine_code|_eh_command_word)[(][)] [{]/,/^}/' "$CORE_DIR/core/error_handler.func")"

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
capture() { printf '%s\n' "$@" >"$TEST_DIR/out"; }

capture 'Error response from daemon: failed to create task for container: failed to create shim task: OCI runtime create failed: runc create failed: unable to start container process: error during container init: open sysctl net.ipv4.ip_unprivileged_port_start file: reopen fd 8: permission denied'
expect "docker compose hitting the LXC runc refusal is 10" 10 "$(_eh_refine_code 'docker compose up -d' "$TEST_DIR/out")"
expect "docker run hitting it is 10" 10 "$(_eh_refine_code 'docker run -d --name x img' "$TEST_DIR/out")"

capture 'Error response from daemon: Get "https://registry-1.docker.io/v2/": net/http: TLS handshake timeout'
expect "another docker failure stays 1" 1 "$(_eh_refine_code 'docker compose pull' "$TEST_DIR/out")"

capture 'Job for x.service failed.'
expect "a failed systemctl start is still 150" 150 "$(_eh_refine_code 'systemctl start x' "$TEST_DIR/out")"

echo "passed=$passed failed=$failed"
((failed == 0))
