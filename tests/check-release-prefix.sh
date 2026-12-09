#!/usr/bin/env bash
# With a tag prefix the update check takes the release the maintainer marked as
# latest when it carries the prefix, as the deploy path does. A repo that
# publishes nightlies and other products' releases pushed every prefixed tag
# out of the newest 100, and the check found none.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
eval "$(sed -n '/^_FORGE_JQ_VKEY_DEF=/,/^_FORGE_JQ_VKEY=/p' "$CORE_DIR/lib/forge.func")"
eval "$(awk '/^_forge_(descriptor|strip_v|is_current|highest_version|same_shape|stable_filter|http_get|designated_release)[(][)] [{]/,/^}/' "$CORE_DIR/lib/forge.func")"
eval "$(awk '/^(check_for_release|_forge_previous_version)[(][)] [{]/,/^}/' "$CORE_DIR/lib/forge.func")"

TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
export HOME="$TEST_DIR/home"
mkdir -p "$HOME"
LOG="$TEST_DIR/log"
CALLS="$TEST_DIR/calls"
passed=0 failed=0

# jq on Windows prints CRLF; mapfile -t keeps the CR and the tag compare is exact.
jq() { command jq "$@" | tr -d '\r'; }
msg_info() { :; }
msg_ok() { :; }
msg_warn() { echo "warn: $*" >>"$LOG"; }
msg_error() { echo "error: $*" >>"$LOG"; }
ensure_dependencies() { :; }
getent() { return 0; }
sleep() { :; }
_github_token_from_vars() { :; }
_github_token_rejected() { return 1; }
_github_token_refused_by_org() { return 1; }
_github_release_noapi() { return 1; }

rel() { printf '{"tag_name":"%s","draft":false,"prerelease":%s}' "$1" "${2:-false}"; }
# The newest 100: nightlies flagged prerelease and other products' releases.
LIST="[$(rel 2026.12.08.2300-nightly true),$(rel desktop-v0.29.1),$(rel android-v0.19.1),$(rel smart-tv-v0.14.1)]"

# /releases/latest answers with $LATEST (404 when empty), the list with $LIST.
_forge_curl() {
  local out="$1" url="${*: -1}"
  echo "$url" >>"$CALLS"
  if [[ "$url" == */releases/latest ]]; then
    if [[ -n "${LATEST:-}" ]]; then
      printf '%s' "$LATEST" >"$out"
      echo 200
    else
      echo '{"message":"Not Found"}' >"$out"
      echo 404
    fi
    return 0
  fi
  printf '%s' "$LIST" >"$out"
  echo 200
}

expect() {
  if [[ "$2" == "$3" ]]; then
    echo "PASS $1"
    passed=$((passed + 1))
  else
    echo "FAIL $1: expected <$2>, got <$3>" >&2
    sed 's/^/    /' "$LOG" >&2
    failed=$((failed + 1))
  fi
}
# installed version, then the optional pin arguments; sets RC
check() {
  local installed="$1"
  shift
  : >"$LOG"
  : >"$CALLS"
  rm -f "$HOME/.app" "$HOME/.app.pending"
  echo "$installed" >"$HOME/.app"
  CHECK_UPDATE_RELEASE=""
  RC=0
  check_for_release github app owner/app "$@" >/dev/null 2>&1 || RC=$?
}
list_asked() { grep -c '/releases?' "$CALLS"; }

LATEST="$(rel v2.39.0)" check 2.38.1 "" "" "v"
expect "prefix: designated release that carries it is offered" "0 v2.39.0" "$RC $CHECK_UPDATE_RELEASE"
expect "prefix: the list is not asked for" "0" "$(list_asked)"

LATEST="$(rel v2.38.1)" check 2.38.1 "" "" "v"
expect "prefix: current designated release means no update" "1" "$RC"
expect "prefix: current release reports no error" "0" "$(grep -c '^error' "$LOG")"

LATEST="$(rel desktop-v0.29.1)" check 2.38.1 "" "" "v"
expect "prefix: another product's designated release falls back to the list" "250 1" "$RC $(list_asked)"
expect "prefix: the list without the prefix still says so" "1" "$(grep -c "^error: No stable releases matching prefix 'v'" "$LOG")"

LIST="[$(rel 2026.12.08.2300-nightly true),$(rel desktop-v0.29.1),$(rel v2.38.2)]" \
  LATEST="$(rel desktop-v0.29.1)" check 2.38.1 "" "" "v"
expect "prefix: the list still serves when the designated release lacks it" "0 v2.38.2" "$RC $CHECK_UPDATE_RELEASE"

LIST="[$(rel v2.38.2)]" LATEST="" check 2.38.1 "" "" "v"
expect "prefix: no designated release falls back to the list" "0 v2.38.2" "$RC $CHECK_UPDATE_RELEASE"

LATEST="$(rel v2.39.0)" check 2.38.1
expect "no prefix: unchanged" "0 v2.39.0" "$RC $CHECK_UPDATE_RELEASE"

LIST="[$(rel v2.40.0-rc.1 true),$(rel v2.39.0)]" LATEST="$(rel v2.39.0)" \
  GH_INCLUDE_PRERELEASE=1 check 2.38.1 "" "" "v"
expect "prereleases wanted: still read from the list" "0 v2.40.0-rc.1 0" "$RC $CHECK_UPDATE_RELEASE $(grep -c '/releases/latest' "$CALLS")"

echo "${passed} passed, ${failed} failed"
[[ "$failed" -eq 0 ]]
