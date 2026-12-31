#!/usr/bin/env bash
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
eval "$(sed -n '/^_FORGE_JQ_VKEY_DEF=/,/^_FORGE_JQ_VKEY=/p' "$CORE_DIR/lib/forge.func")"
eval "$(awk '/^_forge_(descriptor|curl|designated_release|stable_filter|keep_raw|release_json|explain_failure|require_jq)[(][)] [{]/,/^}/' "$CORE_DIR/lib/forge.func")"
eval "$(awk '/^(get_latest_gh_tag|_forge_highest_version)[(][)] [{]/,/^}/' "$CORE_DIR/lib/forge.func")"
eval "$(grep '^_FORGE_PRERELEASE_TAG=' "$CORE_DIR/lib/forge.func")"

TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR" "${TOOLS_GH_REL_JSON:-}"' EXIT
CALLS="$TEST_DIR/calls"
LOG="$TEST_DIR/log"
OUT="$TEST_DIR/out"
passed=0 failed=0

msg_info() { echo "info: $*" >>"$LOG"; }
msg_ok() { echo "ok: $*" >>"$LOG"; }
msg_warn() { echo "warn: $*" >>"$LOG"; }
msg_error() { echo "error: $*" >>"$LOG"; }
getent() { return 0; }
_github_release_noapi() { return 1; }
ensure_dependencies() {
  echo "ensure_dependencies $*" >>"$CALLS"
  return "${MOCK_DEPS_RC:-0}"
}
# /releases/latest answers per MOCK_LATEST_*, every other URL per MOCK_*.
curl() {
  local out="" url="" i
  local -a args=("$@")
  for ((i = 0; i < ${#args[@]}; i++)); do
    case "${args[$i]}" in
    -o) out="${args[$((i + 1))]}" ;;
    https://*) url="${args[$i]}" ;;
    esac
  done
  echo "curl $url" >>"$CALLS"
  if [[ "$url" == */releases/latest ]]; then
    printf '%s' "${MOCK_LATEST_BODY:-null}" >"$out"
    printf '%s' "${MOCK_LATEST_CODE:-404}"
    return 0
  fi
  printf '%s' "${MOCK_BODY:-}" >"$out"
  printf '%s' "${MOCK_CODE:-200}"
  return "${MOCK_RC:-0}"
}

run() {
  : >"$CALLS"
  : >"$LOG"
  : >"$OUT"
  _forge_release_json github filebrowser/filebrowser latest "" "$OUT"
}
line_of() { grep -nF -- "$1" "$CALLS" | head -n1 | cut -d: -f1; }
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

MOCK_CODE=200 MOCK_BODY='<html><body>Blocked by proxy</body></html>' run
expect "an HTML page is reported as not JSON" 22 "$?"
expect "the message names the body" 1 "$(grep -c 'The response starts with: <html><body>Blocked by proxy</body></html>' "$LOG")"
expect "jq is ensured before the first request" yes "$( (($(line_of ensure_dependencies) < $(line_of curl))) && echo yes || echo no)"

MOCK_CODE=200 MOCK_BODY='' run
expect "an empty body is reported as not JSON" 22 "$?"
expect "the message says the body was empty" 1 "$(grep -c 'The response starts with: (empty)' "$LOG")"

MOCK_DEPS_RC=1 run
expect "a missing jq stops the lookup" 100 "$?"
expect "nothing is fetched without jq" 0 "$(grep -c curl "$CALLS")"

# Three attempts within 0.1 s all hit the same short network gap.
sleep() { echo "sleep $1" >>"$CALLS"; }
MOCK_CODE=000 MOCK_RC=7 run
expect "no connection is reported as such" 7 "$?"
expect "lookups wait between attempts" "sleep 2 sleep 4" "$(grep '^sleep' "$CALLS" | paste -sd ' ')"
MOCK_CODE=502 run
expect "a server error waits too" "sleep 2 sleep 4" "$(grep '^sleep' "$CALLS" | paste -sd ' ')"
unset -f sleep

# VM scripts load forge.func without system.func.
(
  unset -f ensure_dependencies
  MOCK_BODY='[{"tag_name":"v1.0.0","draft":false,"prerelease":false}]' run
)
expect "without system.func the lookup uses the jq that is there" 0 "$?"
expect "without system.func the release resolves" v1.0.0 "$(jq -r .tag_name "$OUT")"

(
  unset -f ensure_dependencies
  PATH="$TEST_DIR/no-bin"
  run
)
expect "without system.func a missing jq stops the lookup" 100 "$?"
expect "without system.func nothing is fetched without jq" 0 "$(grep -c curl "$CALLS")"

MOCK_BODY='[{"tag_name":"v1.0.0","draft":false,"prerelease":false},{"tag_name":"v2.0.0-rc.1","draft":false,"prerelease":true}]' run
expect "the release list still resolves" 0 "$?"
expect "the stable release wins" v1.0.0 "$(jq -r .tag_name "$OUT")"

MOCK_LATEST_CODE=200 MOCK_LATEST_BODY='{"tag_name":"v3.0.0","draft":false,"prerelease":false}' run
expect "the designated release still resolves" 0 "$?"
expect "the designated release is used" v3.0.0 "$(jq -r .tag_name "$OUT")"
expect "only one request was needed" 1 "$(grep -c curl "$CALLS")"

prefixed() {
  : >"$CALLS"
  : >"$OUT"
  _forge_release_json github maplibre/martin latest "martin-v" "$OUT"
}
MOCK_LATEST_CODE=200 MOCK_LATEST_BODY='{"tag_name":"martin-v1.16.1","draft":false,"prerelease":false}' \
  MOCK_BODY='[{"tag_name":"mbtiles-v0.15.0","draft":false,"prerelease":false}]' prefixed
expect "a prefix takes the designated release when it carries the prefix" martin-v1.16.1 "$(jq -r .tag_name "$OUT")"
expect "without asking for the list" 1 "$(grep -c curl "$CALLS")"
MOCK_LATEST_CODE=200 MOCK_LATEST_BODY='{"tag_name":"mbtiles-v0.15.0","draft":false,"prerelease":false}' \
  MOCK_BODY='[{"tag_name":"martin-v1.16.1","draft":false,"prerelease":false},{"tag_name":"mbtiles-v0.15.0","draft":false,"prerelease":false}]' prefixed
expect "another product's designated release falls back to the list" martin-v1.16.1 "$(jq -r .tag_name "$OUT")"

# databasement: without jq the prefixed lookup read "no tags" and built a URL without a version.
(
  ensure_dependencies() {
    echo "ensure_dependencies $*" >>"$CALLS"
    echo "apt output"
  }
  github_api_call() { printf '%s' '[{"ref":"refs/tags/100.9.0"},{"ref":"refs/tags/100.10.1"}]' >"$2"; }
  : >"$CALLS"
  get_latest_gh_tag mongodb/mongo-tools 100. >"$OUT" 2>/dev/null
)
expect "a tag lookup ensures jq" 1 "$(grep -c 'ensure_dependencies jq' "$CALLS")"
expect "the tag is all that reaches stdout" 100.10.1 "$(cat "$OUT")"

(
  github_api_call() { echo "api" >>"$CALLS"; }
  : >"$CALLS"
  MOCK_DEPS_RC=1 get_latest_gh_tag mongodb/mongo-tools 100. >"$OUT"
)
expect "a tag lookup without jq stops" 100 "$?"
expect "a tag lookup without jq asks nothing" 0 "$(grep -c api "$CALLS")"

# drupal/drupal: sort -V ranked 11.4.0 below 11.4.0-rc1, and a major prefix offered 11.5.0-beta1.
tags_of() { printf '['; local t sep=""; for t in "$@"; do printf '%s{"ref":"refs/tags/%s","name":"%s"}' "$sep" "$t" "$t"; sep=","; done; printf ']'; }
latest_tag() {
  (
    ensure_dependencies() { :; }
    github_api_call() { printf '%s' "$TAGS" >"$2"; }
    get_latest_gh_tag drupal/drupal "$@" 2>/dev/null
  )
}
TAGS="$(tags_of 11.4.0-beta1 11.4.0-rc1 11.4.0-rc2 11.4.0 11.4.11 11.4.12 11.5.0-beta1)"
expect "a prefixed tag lookup skips pre-releases" 11.4.12 "$(latest_tag 11.)"
TAGS="$(tags_of 11.4.0-beta1 11.4.0-rc1 11.4.0)"
expect "a final release outranks its release candidates" 11.4.0 "$(latest_tag 11.)"
TAGS="$(tags_of 12.0.0-alpha1 12.0.0-beta2)"
expect "only pre-releases: reported as no tag, not a crash" "" "$(set -eo pipefail; latest_tag 12.)"
TAGS="$(tags_of v2.0.0-rc.1 v1.9.3 v1.9.2)"
expect "without a prefix the newest stable tag wins" v1.9.3 "$(latest_tag)"
TAGS="$(tags_of release-2026-07-14c)"
expect "a revision letter is not a pre-release" release-2026-07-14c "$(latest_tag release-)"

printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
