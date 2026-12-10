#!/usr/bin/env bash
# A pin that names a prerelease is offered by the update check, as the deploy
# path already installs it. Without a pin prereleases stay filtered out.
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

release() {
  printf '{"tag_name":"%s","name":"%s","draft":false,"prerelease":%s,"upcoming_release":%s,"body":"","assets":[]}' "$1" "$1" "$2" "$2"
}
RC="$(release v4.0.0-rc.1 true)"
STABLE="$(release v3.4.2 false)"
OLD="$(release v3.4.0 false)"

# ONE=down makes the single-release endpoint fail, so the pin is looked up in the list.
_forge_curl() {
  local out="$1" url="${*: -1}"
  case "$url" in
  */releases/tags/v4.0.0-rc.1 | */releases/v4.0.0-rc.1)
    if [[ "${ONE:-up}" == up ]]; then
      echo "$RC" >"$out"
      echo 200
    else
      echo '{}' >"$out"
      echo 404
    fi
    ;;
  */releases/tags/v3.4.0 | */releases/v3.4.0)
    echo "$OLD" >"$out"
    echo 200
    ;;
  */releases/latest | */releases/permalink/latest)
    echo "$STABLE" >"$out"
    echo 200
    ;;
  */releases\?*)
    echo "[$RC,$STABLE,$OLD]" >"$out"
    echo 200
    ;;
  *)
    echo '{}' >"$out"
    echo 404
    ;;
  esac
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
# forge, installed version, then the optional pin arguments; sets RESULT
check() {
  local forge="$1" installed="$2" rc=0
  shift 2
  : >"$LOG"
  rm -f "$HOME/.app" "$HOME/.app.pending"
  echo "$installed" >"$HOME/.app"
  CHECK_UPDATE_RELEASE=""
  check_for_release "$forge" app owner/app "$@" >/dev/null 2>&1 || rc=$?
  RESULT="$rc $CHECK_UPDATE_RELEASE"
}
logged() { grep -c "^$1" "$LOG"; }

check github 3.4.2 v4.0.0-rc.1
expect "pinned prerelease: update offered" "0 v4.0.0-rc.1" "$RESULT"
expect "pinned prerelease: no error" "0" "$(logged error)"

check github 4.0.0-rc.1 v4.0.0-rc.1
expect "pinned prerelease installed: no update" "1 " "$RESULT"

ONE=down check github 3.4.2 v4.0.0-rc.1
expect "pinned prerelease from the list: update offered" "0 v4.0.0-rc.1" "$RESULT"

check gitlab 3.4.2 v4.0.0-rc.1
expect "gitlab pinned upcoming release: update offered" "0 v4.0.0-rc.1" "$RESULT"

check codeberg 3.4.2 v4.0.0-rc.1
expect "codeberg pinned prerelease: update offered" "0 v4.0.0-rc.1" "$RESULT"

check github 3.4.2 v3.4.0
expect "pinned stable: unchanged" "0 v3.4.0" "$RESULT"

check github 3.4.2 v9.9.9
expect "unknown pin: refused" "250 " "$RESULT"
expect "unknown pin: named" "1" "$(logged 'error: Pinned version v9.9.9 not found upstream')"

check github 3.4.0
expect "no pin: latest stable, not the prerelease" "0 v3.4.2" "$RESULT"

check github 3.4.0 "" "" "v"
expect "no pin, list path: prerelease filtered out" "0 v3.4.2" "$RESULT"

GH_INCLUDE_PRERELEASE=1 check github 3.4.2
expect "prereleases wanted: offered as before" "0 v4.0.0-rc.1" "$RESULT"

echo "${passed} passed, ${failed} failed"
[[ "$failed" -eq 0 ]]
