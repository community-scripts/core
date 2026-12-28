#!/usr/bin/env bash
# A proxy-only VLAN (no direct route out, only an HTTP/HTTPS proxy) made every
# install die in network_check: ping fails, the direct TCP probe fails, and the
# container is condemned even though apt, curl and git all work through the
# proxy. The check must prove the proxy instead, and must not overwrite
# /etc/resolv.conf with public DNS the network cannot reach.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# Extract only the functions under test, like tests/forge-connection.sh does.
for _fn in _net_proxy_endpoint _net_proxy_raw_probe _net_proxy_reachable network_check; do
  eval "$(awk -v fn="$_fn" '$0 ~ "^"fn"\\(\\) \\{" {infn=1} infn {print} infn && /^}/ {exit}' "$CORE_DIR/lxc/install.func")"
done

TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
OUT="$TEST_DIR/out"
PASSED=0 FAILED=0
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

# System commands, stubbed so no test needs a network of its own.
MOCK_PING_RC=1 MOCK_PING6_RC=1 MOCK_GETENT_RC=2 MOCK_CURL_RC=1
ping() { [[ "${1:-}" == "-6" ]] && return "$MOCK_PING6_RC" || return "$MOCK_PING_RC"; }
ping6() { return "$MOCK_PING6_RC"; }
getent() { [[ "$MOCK_GETENT_RC" == 0 ]] && echo "93.184.216.34 $2"; return "$MOCK_GETENT_RC"; }
timeout() { shift 2; eval "$@"; }
command() {
  if [[ "${1:-}" == "-v" && "$2" == "curl" && "${MOCK_CURL_RC}" != 127 ]]; then
    return 0
  fi
  if [[ "${1:-}" == "-v" && "$2" == "wget" && "${MOCK_WGET_RC:-127}" != 127 ]]; then
    return 0
  fi
  builtin command "$@"
}
curl() {
  echo "CURL $*" >>"$TEST_DIR/calls"
  return "$MOCK_CURL_RC"
}
wget() {
  echo "WGET $*" >>"$TEST_DIR/calls"
  return "${MOCK_WGET_RC:-0}"
}

run_nc() {
  : >"$OUT"
  : >"$TEST_DIR/calls"
  network_check
}
# Every case states its own mocks; prefix assignments do not survive the call.
reset_mocks() {
  MOCK_PING_RC=1 MOCK_PING6_RC=1 MOCK_GETENT_RC=0 MOCK_CURL_RC=1 MOCK_WGET_RC=127
}
expect() {
  local file="${3:-$OUT}"
  if grep -qF -- "$2" "$file"; then
    echo "PASS $1"
    PASSED=$((PASSED + 1))
  else
    echo "FAIL $1: missing <$2>" >&2
    failed=1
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

# --- _net_proxy_endpoint parsing -------------------------------------------------
ep() { _net_proxy_endpoint "$1"; }
[[ "$(ep "http://192.168.18.1:3128")" == "192.168.18.1 3128" ]] && { echo "PASS endpoint host:port"; PASSED=$((PASSED + 1)); } || { echo "FAIL endpoint host:port" >&2; FAILED=$((FAILED + 1)); }
[[ "$(ep "http://user:pass@proxy.corp:8080/path/")" == "proxy.corp 8080" ]] && { echo "PASS endpoint userinfo and path stripped"; PASSED=$((PASSED + 1)); } || { echo "FAIL endpoint userinfo and path stripped" >&2; FAILED=$((FAILED + 1)); }
[[ "$(ep "http://[fd00::1]:3128")" == "[fd00::1] 3128" ]] && { echo "PASS endpoint IPv6 literal"; PASSED=$((PASSED + 1)); } || { echo "FAIL endpoint IPv6 literal" >&2; FAILED=$((FAILED + 1)); }
[[ "$(ep "http://proxy")" == "proxy 80" ]] && { echo "PASS endpoint default port"; PASSED=$((PASSED + 1)); } || { echo "FAIL endpoint default port" >&2; FAILED=$((FAILED + 1)); }
_net_proxy_endpoint "" && { echo "FAIL endpoint rejects empty" >&2; FAILED=$((FAILED + 1)); } || { echo "PASS endpoint rejects empty"; PASSED=$((PASSED + 1)); }

# --- proxy configured and answering ---------------------------------------------
reset_mocks
MOCK_CURL_RC=0 HTTP_PROXY="http://192.168.18.1:3128" run_nc
expect "proxy success reported as connected" "IPv4 Internet Connected (via HTTP proxy)"
expect_absent "direct IPv4 failure not reported" "IPv4 Internet Not Connected"
expect_absent "IPv6 probe skipped behind proxy" "No IPv6 Internet"
expect "curl was asked through the proxy" "-x http://192.168.18.1:3128" "$TEST_DIR/calls"
expect "DNS still verified behind proxy" "Git DNS:"

# --- proxy configured, DNS broken locally: must warn, not fatal ------------------
reset_mocks
MOCK_CURL_RC=0 MOCK_GETENT_RC=2 HTTP_PROXY="http://proxy:3128" run_nc
expect "broken local DNS behind proxy is a warning" "names are resolved by the proxy"
expect_absent "no fatal on broken local DNS behind proxy" "FATAL"
expect_absent "resolv.conf not rewritten behind proxy" "injecting public DNS servers"

# --- proxy configured but dead: fall back to direct checks -----------------------
reset_mocks
MOCK_CURL_RC=7 HTTP_PROXY="http://dead-proxy:3128" MOCK_PING_RC=0 run_nc
expect "dead proxy is reported" "Configured HTTP proxy is not answering"
expect "direct checks still run after proxy failure" "IPv4 Internet Connected"

# --- no proxy: existing behaviour preserved ---------------------------------------
reset_mocks
MOCK_PING_RC=0
unset HTTP_PROXY http_proxy var_http_proxy
CS_PROXY_PROFILE="$TEST_DIR/nonexistent-profile" run_nc
expect "no proxy, ping works" "IPv4 Internet Connected"
expect "DNS ok reported" "Git DNS: github.com:(OK)"
# fatal() exits, so run it in a subshell and inspect the log it wrote.
reset_mocks
( CS_PROXY_PROFILE="$TEST_DIR/nonexistent-profile" MOCK_GETENT_RC=2 run_nc ) || true
expect "no proxy, broken DNS stays fatal" "FATAL Git DNS:"

# --- proxy picked up from the profile.d file --------------------------------------
reset_mocks
printf 'http_proxy="http://file-proxy:3128"\n' >"$TEST_DIR/90-http-proxy.sh"
CS_PROXY_PROFILE="$TEST_DIR/90-http-proxy.sh" MOCK_CURL_RC=0 run_nc
expect "profile.d proxy is discovered" "file-proxy:3128" "$TEST_DIR/calls"

echo
echo "network-check-proxy: $PASSED passed, $FAILED failed"
[[ $FAILED -eq 0 ]]