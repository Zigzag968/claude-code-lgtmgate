#!/usr/bin/env bash
# Behaviour test of the new-file recognition (#752): a temporary repository, a base and a head commit, one call per case.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/lib/new-box.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/new-box.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR

repo() { git -C "$TMP" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

repo init -q || exit 1
mkdir -p "$TMP/suites" "$TMP/lib"
printf 'old content\nline two\nline three\n' > "$TMP/suites/old.sh"
printf 'kept\nfile\nto rename\n' > "$TMP/lib/before.js"
repo add -A && repo commit -q -m base || exit 1
repo tag base
printf 'brand new suite\n' > "$TMP/suites/new.sh"
repo mv lib/before.js lib/after.js
printf 'edited\n' >> "$TMP/suites/old.sh"
repo add -A && repo commit -q -m head || exit 1

failed=0
# check <label> <expected exit> <expected stdout> <base> <command>
check() {
  local label="$1" want="$2" out="$3" base="$4" command="$5" got code
  got="$(cd "$TMP" && bash "$SCRIPT" "$base" HEAD "$command" 2>/dev/null)"
  code=$?
  if [ "$code" = "$want" ] && [ "$got" = "$out" ]; then
    echo "ok: $label"
  else
    echo "FAIL: $label: exit $code (want $want), stdout '$got' (want '$out')"
    failed=$((failed + 1))
  fi
}

check "an added file" 0 "suites/new.sh" base "bash suites/new.sh"
check "an existing file" 1 "" base "bash suites/old.sh"
check "a glob on an added file" 0 "suites/new.sh" base "bash suites/n*.sh"
check "a glob matching no added file" 1 "" base "bash suites/o*.sh"
check "a renamed file" 0 "lib/after.js" base "node lib/after.js"
check "a quoted path with a trailing semicolon" 0 "suites/new.sh" base 'bash "suites/new.sh"; true'
check "a --flag= prefix and a leading ./" 0 "suites/new.sh" base "run --file=./suites/new.sh"
check "a bare name without its directory" 1 "" base "bash new.sh"
check "a directory names no file" 1 "" base "bash run-all.sh suites/"
check "a glob whose star would cross a directory" 1 "" base "bash ./*.sh"
check "two added files, each once" 0 "$(printf 'lib/after.js\nsuites/new.sh')" base "bash suites/new.sh lib/*.js suites/*.sh"
check "a bad ref" 2 "" no-such-ref "bash suites/new.sh"

(cd "$TMP" && bash "$SCRIPT" base HEAD >/dev/null 2>&1)
code=$?
if [ "$code" = 2 ]; then echo "ok: a missing argument"; else echo "FAIL: a missing argument: exit $code (want 2)"; failed=$((failed + 1)); fi

if [ "$failed" -ne 0 ]; then
  echo "[new-box] status=test-failed failed=$failed"
  exit 1
fi
echo "[new-box] status=test-ok failed=0"
