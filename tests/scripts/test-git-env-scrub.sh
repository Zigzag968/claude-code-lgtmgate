#!/usr/bin/env bash
# Self-test for #687: the suites that build a scratch repo must not act on the surrounding repo when git exports
# GIT_DIR and GIT_INDEX_FILE (a hook, an alias). A throwaway HOST repo stands for the surrounding one; each suite
# runs with the leak exported on its command only, and HOST's HEAD, refs and commit count must not move.
# Modes ($1): named (the three suites of the issue, listed by git-scrub.cjs, result judged too), all (every
# scratch-repo suite, each for a GIT_SCRUB_SLICE time slice, host state only), guard (the git-scrub check of scripts/guards.cjs on GUARDS_ROOT trees), slice (a suite that ignores SIGTERM is KILLed after the grace). No argument: guard, slice, then all.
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
  local suite list
  list=$(node "$ROOT/scripts/lib/git-scrub.cjs" suites "$ROOT" 2>/dev/null)
  for suite in tests/scripts/test-agent-context.sh tests/scripts/test-context-audit.sh tests/scripts/test-context-print.sh; do
    if printf '%s\n' "$list" | command grep -qxF "$suite"; then ok "git-scrub lists $suite as a scratch-repo suite"
    else bad "git-scrub does not list $suite as a scratch-repo suite"; fi
    host_case "$suite" 1
  done
}

# mode_all: a leak shows at a suite's first scratch-repo commit, so each suite runs under a time slice
# (GIT_SCRUB_SLICE seconds, default 40; 0 = run to the end, about 13 minutes) and only its own throwaway
# host is judged. Suites run JOBS at a time (bash 3.2: no wait -n); no timeout binary = uncapped.
JOBS=11
# slice_bound <seconds>: sets bound to the timeout command line ("" = uncapped). TERM first, then KILL after a
# 5 s grace: a suite that ignores SIGTERM must not hold the slice (#921).
slice_bound() {
  bound=""
  if [ "$1" != 0 ]; then
    if command -v timeout > /dev/null 2>&1; then bound="timeout -k 5 $1"
    elif command -v gtimeout > /dev/null 2>&1; then bound="gtimeout -k 5 $1"; fi
  fi
}
mode_all() {
  local suite list key n=0 bound=""
  slice_bound "${GIT_SCRUB_SLICE:-40}"
  list=$(node "$ROOT/scripts/lib/git-scrub.cjs" suites "$ROOT")
  [ -n "$list" ] && ok "git-scrub lists the scratch-repo suites ($(echo "$list" | wc -l | tr -d ' '))" || bad "git-scrub lists no suite"
  mkdir -p "$TMP/h"
  for suite in $list; do
    key=$(echo "$suite" | tr '/' '_')
    git init -q "$TMP/h/$key"
    git -C "$TMP/h/$key" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m host
    HOST="$TMP/h/$key"; snapshot > "$TMP/h/$key.before"
    ( GIT_DIR="$HOST/.git" GIT_INDEX_FILE="$HOST/.git/index" $bound bash "$ROOT/$suite" > "$TMP/h/$key.out" 2>&1 ) &
    n=$((n+1)); [ $((n % JOBS)) -eq 0 ] && wait
  done
  wait
  for suite in $list; do
    key=$(echo "$suite" | tr '/' '_')
    HOST="$TMP/h/$key"
    if [ "$(cat "$TMP/h/$key.before")" = "$(snapshot)" ]; then ok "$suite leaves the surrounding repo untouched under GIT_DIR and GIT_INDEX_FILE"
    else bad "$suite moved the surrounding repo (before=$(cat "$TMP/h/$key.before") after=$(snapshot))"; fi
  done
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

# mode_slice: a suite that ignores SIGTERM is still cut by the slice (KILL after the grace), not waited for (#921).
mode_slice() {
  local bound="" stub="$TMP/ign.sh" code start elapsed
  slice_bound 1
  if [ -z "$bound" ]; then ok "slice: skipped, no timeout binary (the slice is uncapped)"; return; fi
  printf '%s\n' 'trap "" TERM' 'exec sleep 30' > "$stub"
  start=$SECONDS
  $bound bash "$stub" > /dev/null 2>&1; code=$?
  elapsed=$((SECONDS - start))
  if [ "$elapsed" -lt 15 ] && { [ "$code" = 137 ] || [ "$code" = 124 ]; }; then ok "slice: a suite that ignores SIGTERM is cut after ${elapsed}s (exit $code)"
  else bad "slice: a suite that ignores SIGTERM ran ${elapsed}s, exit $code (wanted under 15s, exit 137 or 124)"; fi
}

MODE=${1:-}
case "$MODE" in
  named) mode_named ;;
  all) mode_all ;;
  guard) mode_guard ;;
  slice) mode_slice ;;
  "") mode_guard; mode_slice; mode_all ;;
  *) echo "usage: $0 [named|all|guard|slice]" >&2; exit 2 ;;
esac

STATUS=ok; [ "$FAIL" -eq 0 ] || STATUS=fail
echo "[test-git-env-scrub] status=${STATUS} passed=${PASS} failed=${FAIL}"
[ "$FAIL" -eq 0 ]
