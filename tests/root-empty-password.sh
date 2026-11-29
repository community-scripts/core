#!/usr/bin/env bash
# customize() ran "passwd -d root" for console autologin. An empty field makes
# PAM accept any password, so Cockpit and Proxmox Backup Server let root in.
set -uo pipefail

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf -- "$T"' EXIT
eval "$(awk '/^disable_empty_root_password[(][)] [{]/,/^}/' "$CORE_DIR/core/core.func")"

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

# Field 2 as given, then what the function returned and what the file holds.
run() {
  printf 'daemon:*:20000:0:99999:7:::\nroot:%s:20786:0:99999:7:::\ngames::20000:0:99999:7:::\n' "$1" >"$T/shadow"
  disable_empty_root_password "$T/shadow"
  printf 'rc=%s %s' "$?" "$(grep -E '^(root|games):' "$T/shadow" | cut -d: -f1-3 | tr '\n' ' ')"
}

expect "an empty field is closed, the rest of the line kept" "rc=0 root:*:20786 games::20000 " "$(run '')"
expect "the template's locked root is left alone" "rc=1 root:!*:20786 games::20000 " "$(run '!*')"
expect "a starred root is left alone" "rc=1 root:*:20786 games::20000 " "$(run '*')"
expect "a set password is left alone" "rc=1 root:\$y\$j9T\$abc\$def:20786 games::20000 " "$(run '$y$j9T$abc$def')"
expect "no shadow file is not an error to act on" "rc=1" "$(
  disable_empty_root_password "$T/none"
  printf 'rc=%s' "$?"
)"

expect "nothing in the engine empties root's password" "" \
  "$(grep -rnE 'passwd[[:space:]]+(-d|--delete)[[:space:]]+root' "$CORE_DIR" --include='*.func' --include='*.sh' --exclude-dir=tests --exclude-dir=.git)"
expect "customize closes the field instead" "1" \
  "$(awk '/^customize[(][)] [{]/,/^}/' "$CORE_DIR/lxc/install.func" | grep -c 'disable_empty_root_password')"
expect "an update closes it in containers installed before" "1" \
  "$(awk '/^_cs_run_update[(][)] [{]/,/^}/' "$CORE_DIR/ui/menu.func" | sed '/update_script/,$d' | grep -c 'disable_empty_root_password')"

printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
