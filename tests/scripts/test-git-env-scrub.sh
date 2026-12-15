#!/usr/bin/env bash
# Self-test for #687: the suites that build a scratch repo must not act on the surrounding repo when git exports
# GIT_DIR and GIT_INDEX_FILE (a hook, an alias). A throwaway HOST repo stands for the surrounding one; each suite
# runs with the leak exported on its command only, and HOST's HEAD, refs and commit count must not move.
# Modes ($1): named (the three suites of the issue, result judged too), all (every scratch-repo suite, host state
# only), guard (the git-scrub check of scripts/guards.cjs on GUARDS_ROOT trees). No argument: guard then all.
# bash 3.2 compatible. Trailer: [test-git-env-scrub] status=<ok|fail> passed=<n> failed=<n>
set -u
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
cd "$(dirname "$0")/../.." || exit 1
ROOT=$(pwd)
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/git-env-scrub.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT

HOST="$TMP/host"
git init -q "$HOST"
git -C "$HOST" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m host
snapshot() { printf '%s|%s|%s' "$(git -C "$HOST" rev-parse HEAD)" "$(git -C "$HOST" for-each-ref)" "$(git -C "$HOST" rev-list --count --all)"; }

# run_leaked <suite>: run it with the leak on its command only; sets OUT to the output file.
run_leaked() {
  OUT="$TMP/$(echo "$1" | tr '/' '_').out"
  GIT_DIR="$HOST/.git" GIT_INDEX_FILE="$HOST/.git/index" bash "$ROOT/$1" > "$OUT" 2>&1
}

host_case() { # <suite> <judge-result: 1|0>
  local before after
  before=$(snapshot)
  run_leaked "$1"
  after=$(snapshot)
  if [ "$before" = "$after" ]; then ok "$1 leaves the surrounding repo untouched under GIT_DIR and GIT_INDEX_FILE"
  else bad "$1 moved the surrounding repo (before=$before after=$after)"; fi
  if [ "$2" = 1 ]; then
    if command grep -qE 'status=.* failed=0$' "$OUT"; then ok "$1 ends with failed=0"
    else bad "$1 does not end with failed=0 (see $OUT: $(command grep -E 'status=' "$OUT" | tail -n 1))"; fi
  fi
}

mode_named() {
  local suite
  for suite in tests/scripts/test-agent-context.sh tests/scripts/test-context-audit.sh tests/scripts/test-context-print.sh; do host_case "$suite" 1; done
}

mode_all() {
  local suite list
  list=$(node "$ROOT/scripts/lib/git-scrub.cjs" suites "$ROOT")
  [ -n "$list" ] && ok "git-scrub lists the scratch-repo suites ($(echo "$list" | wc -l | tr -d ' '))" || bad "git-scrub lists no suite"
  for suite in $list; do host_case "$suite" 0; done
}

# guard_case <label> <expected exit> <expected text> <file content>: one tests/x/test-a.sh in a GUARDS_ROOT tree.
guard_case() {
  local tree="$TMP/g$PASS$FAIL" code text
  mkdir -p "$tree/tests/x"
  printf '%s\n' "$4" > "$tree/tests/x/test-a.sh"
  text=$(GUARDS_ROOT="$tree" GUARDS_ONLY=git-scrub node "$ROOT/scripts/guards.cjs" 2>&1); code=$?
  if [ "$code" = "$2" ] && printf '%s' "$text" | command grep -qF "$3"; then ok "guard: $1"
  else bad "guard: $1 (exit=$code, wanted $2 with '$3'; output: $text)"; fi
}

mode_guard() {
  local scrub='for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv'
  guard_case "git init without the scrub fails" 1 "FAIL: git-scrub: tests/x/test-a.sh" 'git init -q "$1"'
  guard_case "git -C d commit -q without the scrub fails" 1 "FAIL: git-scrub: tests/x/test-a.sh" 'git -C d commit -q -m x'
  guard_case "git init with the exact scrub passes" 0 "PASS: git-scrub" "$(printf '%s\n%s' "$scrub" 'git init -q "$1"')"
  guard_case "the scrub only in a comment still fails" 1 "FAIL: git-scrub: tests/x/test-a.sh" "$(printf '# %s\n%s' "$scrub" 'git init -q "$1"')"
  guard_case "a file with no git init or commit passes" 0 "PASS: git-scrub: 0 test files" 'echo hello'
  guard_case "git init only in a comment passes" 0 "PASS: git-scrub: 0 test files" '# git init is not run here'
}

MODE=${1:-}
case "$MODE" in
  named) mode_named ;;
  all) mode_all ;;
  guard) mode_guard ;;
  "") mode_guard; mode_all ;;
  *) echo "usage: $0 [named|all|guard]" >&2; exit 2 ;;
esac

STATUS=ok; [ "$FAIL" -eq 0 ] || STATUS=fail
echo "[test-git-env-scrub] status=${STATUS} passed=${PASS} failed=${FAIL}"
[ "$FAIL" -eq 0 ]
