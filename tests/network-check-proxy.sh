#!/usr/bin/env bash
# A proxy-only VLAN (no direct route out, only an HTTP/HTTPS proxy) made every
# install die in network_check: the direct ping/TCP probes fail by design, so the
# container is condemned even though apt, curl and git all work through the
# proxy. The fix tests the configured proxy first and only falls back to the
# direct probes when it is unset or does not answer. These tests cover that
# change and nothing else.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# Extract only the functions under test, like tests/forge-connection.sh does.
for _fn in _net_proxy_reachable network_check; do
  eval "$(awk -v fn="$_fn" '$0 ~ "^"fn"\\(\\) \\{" {infn=1} infn {print} infn && /^}/ {exit}' "$CORE_DIR/lxc/install.func")"
done

TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
OUT="$TEST_DIR/out"
PASSED=0 FAILED=0
# network_check references these (its msg_custom calls pass "${YW}" and friends),
# but ShellCheck cannot see through the eval that extracts the function, so it
# reports them unused.
# shellcheck disable=SC2034
YW="" INFO="" RD="" CL="" NETWORK=""

msg_ok() { echo "OK $*" >>"$OUT"; }
msg_error() { echo "ERR $*" >>"$OUT"; }
msg_warn() { echo "WARN $*" >>"$OUT"; }
msg_custom() { echo "INFO $*" >>"$OUT"; }
fatal() { echo "FATAL $*" >>"$OUT"; exit 99; }
error_handler() { :; }
prompt_confirm() { return 0; }
get_ip() { echo "10.0.0.5"; }
post_progress_to_api() { :; }
sleep() { :; }

# System commands, stubbed so no test needs a network of its own. The timeout
# stub fails the direct TCP probe outright: no test depends on it succeeding,
# and a real /dev/tcp attempt would make the suite environment-dependent.
MOCK_PING_RC=1 MOCK_PING6_RC=1 MOCK_GETENT_RC=0 MOCK_CURL_RC=1
ping() { echo "PING $*" >>"$TEST_DIR/calls"; [[ "${1:-}" == "-6" ]] && return "$MOCK_PING6_RC" || return "$MOCK_PING_RC"; }
ping6() { echo "PING6 $*" >>"$TEST_DIR/calls"; return "$MOCK_PING6_RC"; }
getent() { [[ "$MOCK_GETENT_RC" == 0 ]] && { echo "93.184.216.34 $2"; return 0; }; return "$MOCK_GETENT_RC"; }
timeout() { return 1; }
curl() {
  echo "CURL $*" >>"$TEST_DIR/calls"
  return "$MOCK_CURL_RC"
}

run_nc() {
  : >"$OUT"
  : >"$TEST_DIR/calls"
  network_check
}
# Every case states its own mocks; prefix assignments do not survive the call.
reset_mocks() { MOCK_PING_RC=1 MOCK_PING6_RC=1 MOCK_GETENT_RC=0 MOCK_CURL_RC=1; }
expect() {
  local file="${3:-$OUT}"
  if grep -qF -- "$2" "$file"; then
    echo "PASS $1"
    PASSED=$((PASSED + 1))
  else
    echo "FAIL $1: missing <$2>" >&2
    FAILED=$((FAILED + 1))
  fi
}
expect_absent() {
  if grep -qF -- "$2" "$OUT"; then
    echo "FAIL $1: unexpected <$2>" >&2
    FAILED=$((FAILED + 1))
  else
    echo "PASS $1"
    PASSED=$((PASSED + 1))
  fi
}

# The host running the suite may itself sit behind a proxy, with HTTP_PROXY and
# friends exported. Every case starts from a clean slate so the environment
# cannot shadow the values under test.
clear_proxy_env() { unset HTTP_PROXY http_proxy var_http_proxy; }

# --- proxy configured and answering: direct probes are skipped -------------------
reset_mocks
clear_proxy_env
MOCK_CURL_RC=0 HTTP_PROXY="http://192.168.18.1:3128" run_nc
expect "proxy success reported as connected" "IPv4 Internet Connected (via HTTP proxy)"
expect_absent "direct IPv4 failure not reported" "IPv4 Internet Not Connected"
expect_absent "direct probes skipped behind proxy" "PING "
expect "curl was asked through the proxy" "-x http://192.168.18.1:3128" "$TEST_DIR/calls"

# --- proxy discovery: HTTP_PROXY, then http_proxy, then var_http_proxy -----------
reset_mocks
clear_proxy_env
MOCK_CURL_RC=0 HTTP_PROXY="http://upper-proxy:3128" http_proxy="http://lower-proxy:3128" var_http_proxy="http://var-proxy:3128" run_nc
expect "HTTP_PROXY wins over http_proxy and var_http_proxy" "-x http://upper-proxy:3128" "$TEST_DIR/calls"

reset_mocks
clear_proxy_env
MOCK_CURL_RC=0 http_proxy="http://lower-proxy:3128" run_nc
expect "lowercase http_proxy discovered when HTTP_PROXY unset" "-x http://lower-proxy:3128" "$TEST_DIR/calls"

reset_mocks
clear_proxy_env
MOCK_CURL_RC=0 var_http_proxy="http://var-proxy:3128" run_nc
expect "var_http_proxy discovered when env unset" "-x http://var-proxy:3128" "$TEST_DIR/calls"

# --- proxy configured but dead: fall back to the direct checks --------------------
reset_mocks
clear_proxy_env
MOCK_CURL_RC=7 HTTP_PROXY="http://dead-proxy:3128" MOCK_PING_RC=0 run_nc
expect "dead proxy is reported" "Configured HTTP proxy is not answering"
expect "direct checks still run after proxy failure" "IPv4 Internet Connected"

# --- no proxy: the direct checks run as before ------------------------------------
reset_mocks
MOCK_PING_RC=0
clear_proxy_env
run_nc
expect "no proxy, ping works" "IPv4 Internet Connected"
expect_absent "no proxy warning without a proxy" "not answering"

echo
echo "network-check-proxy: $PASSED passed, $FAILED failed"
[[ $FAILED -eq 0 ]]
