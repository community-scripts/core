#!/usr/bin/env bash
# A proxy-only VLAN (no direct route out, only an HTTP/HTTPS proxy) made every
# install die in network_check: ping fails, the direct TCP probe fails, and the
# container is condemned even though apt, curl and git all work through the
# proxy. The check must prove the proxy first -- with curl, a base package that
# is already installed by the time the check runs -- and fall back to the direct
# probes when no proxy is set or it does not answer. Everything else (the IPv6
# probe, the fatal Git DNS check, the public-DNS injection) must stay exactly
# as it is on main: the fix is the proxy test alone.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# Extract only the functions under test, like tests/forge-connection.sh does.
for _fn in _net_proxy_reachable network_check; do
  eval "$(awk -v fn="$_fn" '$0 ~ "^"fn"\\(\\) \\{" {infn=1} infn {print} infn && /^}/ {exit}' "$CORE_DIR/lxc/install.func")"
done

TEST_DIR="$(mktemp -d)"
# The public-DNS injection branch writes /etc/resolv.conf for real. The
# injection case runs in a mount namespace when unshare is available, so the
# write lands on a throwaway file; RESOLV_BAK/cleanup are the fallback for
# environments without it. Restore before removing the temp dir, or the backup
# is deleted before it can be used.
RESOLV_BAK=""
RESOLV_BEFORE="$(cat /etc/resolv.conf 2>/dev/null || true)"
cleanup() {
  if [[ -n "$RESOLV_BAK" && -f "$RESOLV_BAK" ]]; then
    cp -f "$RESOLV_BAK" /etc/resolv.conf 2>/dev/null || true
  fi
  rm -rf -- "$TEST_DIR"
}
trap cleanup EXIT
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
MOCK_PING_RC=1 MOCK_PING6_RC=1 MOCK_GETENT_RC=0 MOCK_GETENT_DEBIAN_RC=0 MOCK_CURL_RC=1
ping() { echo "PING $*" >>"$TEST_DIR/calls"; [[ "${1:-}" == "-6" ]] && return "$MOCK_PING6_RC" || return "$MOCK_PING_RC"; }
ping6() { echo "PING6 $*" >>"$TEST_DIR/calls"; return "$MOCK_PING6_RC"; }
# MOCK_GETENT_DEBIAN_RC fails the APT-repository lookups only, leaving the Git
# DNS hosts resolvable -- the partial-resolver case that reaches the injection.
getent() {
  case "$2" in
  deb.debian.org | archive.ubuntu.com)
    [[ "$MOCK_GETENT_DEBIAN_RC" == 0 ]] && { echo "93.184.216.34 $2"; return 0; }
    return "$MOCK_GETENT_DEBIAN_RC"
    ;;
  esac
  [[ "$MOCK_GETENT_RC" == 0 ]] && { echo "93.184.216.34 $2"; return 0; }
  return "$MOCK_GETENT_RC"
}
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
reset_mocks() {
  MOCK_PING_RC=1 MOCK_PING6_RC=1 MOCK_GETENT_RC=0 MOCK_GETENT_DEBIAN_RC=0 MOCK_CURL_RC=1
}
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

# --- child mode: the injection case, inside the parent's mount namespace --------
# The parent re-execs this script with --injection-child after bind-mounting a
# throwaway file over /etc/resolv.conf, so the write lands there and never on
# the host. TEST_DIR/OUT are handed down so the parent can assert on the log.
if [[ "${1:-}" == "--injection-child" ]]; then
  # Drop the inherited trap and remove only the child's own mktemp dir; the
  # parent's TEST_DIR (handed down below) must survive for the parent to read.
  trap - EXIT
  rm -rf -- "$TEST_DIR"
  TEST_DIR="$NCP_TEST_DIR"
  OUT="$NCP_OUT"
  reset_mocks
  clear_proxy_env
  MOCK_CURL_RC=0 MOCK_GETENT_DEBIAN_RC=2 HTTP_PROXY="http://proxy:3128" run_nc
  exit 0
fi

# --- proxy configured and answering ---------------------------------------------
reset_mocks
clear_proxy_env
MOCK_CURL_RC=0 HTTP_PROXY="http://192.168.18.1:3128" run_nc
expect "proxy success reported as connected" "IPv4 Internet Connected (via HTTP proxy)"
expect_absent "direct IPv4 failure not reported" "IPv4 Internet Not Connected"
expect_absent "direct probes skipped behind proxy" "PING "
expect "curl was asked through the proxy" "-x http://192.168.18.1:3128" "$TEST_DIR/calls"
expect "DNS still verified behind proxy" "Git DNS:"
# The IPv6 probe is main's behaviour and stays unconditional: the fix is the
# proxy test alone, not a rework of what the check reports.
expect "IPv6 probe still runs behind proxy" "No IPv6 Internet"

# --- proxy discovery: environment first, then the script variable ---------------
reset_mocks
clear_proxy_env
MOCK_CURL_RC=0 http_proxy="http://lower-proxy:3128" run_nc
expect "lowercase http_proxy discovered" "-x http://lower-proxy:3128" "$TEST_DIR/calls"

reset_mocks
clear_proxy_env
MOCK_CURL_RC=0 var_http_proxy="http://var-proxy:3128" run_nc
expect "var_http_proxy discovered" "-x http://var-proxy:3128" "$TEST_DIR/calls"

reset_mocks
clear_proxy_env
MOCK_CURL_RC=0 HTTP_PROXY="http://upper-proxy:3128" http_proxy="http://lower-proxy:3128" var_http_proxy="http://var-proxy:3128" run_nc
expect "HTTP_PROXY wins over http_proxy and var_http_proxy" "-x http://upper-proxy:3128" "$TEST_DIR/calls"

# --- proxy configured but dead: fall back to direct checks -----------------------
reset_mocks
clear_proxy_env
MOCK_CURL_RC=7 HTTP_PROXY="http://dead-proxy:3128" MOCK_PING_RC=0 run_nc
expect "dead proxy is reported" "Configured HTTP proxy is not answering"
expect "direct checks still run after proxy failure" "IPv4 Internet Connected"

# --- no proxy: existing behaviour preserved ---------------------------------------
reset_mocks
MOCK_PING_RC=0
clear_proxy_env
run_nc
expect "no proxy, ping works" "IPv4 Internet Connected"
expect_absent "no proxy warning without a proxy" "not answering"
expect "DNS ok reported" "Git DNS: github.com:(OK)"
# fatal() exits, so run it in a subshell and inspect the log it wrote.
reset_mocks
clear_proxy_env
( MOCK_GETENT_RC=2 run_nc ) || true
expect "no proxy, broken DNS stays fatal" "FATAL Git DNS:"

# --- regression guards: the fix must not touch DNS behaviour ----------------------
# A broken local resolver behind a working proxy stays fatal, as on main: the
# install would die at the getent-based forge checks anyway, so warning here
# would only move the failure to a later, less obvious step. fatal() exits, so
# run it in a subshell and inspect the log it wrote.
reset_mocks
clear_proxy_env
( MOCK_CURL_RC=0 MOCK_GETENT_RC=2 HTTP_PROXY="http://proxy:3128" run_nc ) || true
expect "broken DNS behind working proxy stays fatal" "FATAL Git DNS:"
expect_absent "no proxy-downgrade warning behind proxy" "names are resolved by the proxy"

# The public-DNS injection is not gated on the proxy: it runs as on main when
# the APT repository hosts do not resolve (partial resolver failure). The
# branch writes /etc/resolv.conf for real, so run it in a mount namespace with
# a throwaway file bind-mounted over /etc/resolv.conf; fall back to
# backup/restore where unshare is unavailable.
: >"$OUT"
if command -v unshare >/dev/null 2>&1 && unshare -m -- true 2>/dev/null; then
  NCP_TEST_DIR="$TEST_DIR" NCP_OUT="$OUT" \
    unshare -m -- bash -c '
      fake="$(mktemp)"
      mount --bind "$fake" /etc/resolv.conf
      exec bash "$0" --injection-child
    ' "${BASH_SOURCE[0]}" >/dev/null 2>&1
else
  reset_mocks
  clear_proxy_env
  if [[ -f /etc/resolv.conf ]]; then
    RESOLV_BAK="$TEST_DIR/resolv.conf.bak"
    cp /etc/resolv.conf "$RESOLV_BAK"
  fi
  MOCK_CURL_RC=0 MOCK_GETENT_DEBIAN_RC=2 HTTP_PROXY="http://proxy:3128" run_nc
  # Restore immediately; the trap is the safety net for an unexpected exit.
  if [[ -n "$RESOLV_BAK" && -f "$RESOLV_BAK" ]]; then
    cp -f "$RESOLV_BAK" /etc/resolv.conf 2>/dev/null || true
    RESOLV_BAK=""
  fi
fi
expect "APT DNS injection unchanged behind proxy" "injecting public DNS servers"

# Safety net: whatever path ran, the host resolver must be exactly as found.
if [[ "$(cat /etc/resolv.conf 2>/dev/null || true)" != "$RESOLV_BEFORE" ]]; then
  echo "FAIL host /etc/resolv.conf was modified by the suite" >&2
  FAILED=$((FAILED + 1))
fi

echo
echo "network-check-proxy: $PASSED passed, $FAILED failed"
[[ $FAILED -eq 0 ]]
