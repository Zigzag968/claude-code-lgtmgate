#!/usr/bin/env bash
# Test of scripts/runtime/run-configured.cjs (issue #867): check 3 of the review preflight runs the commands of the
# repository configuration through this script, as written, instead of a model typing them. Each case runs the
# script for real against a scratch worktree that holds its own .claude/pipeline.config.json.
# bash 3.2 compatible. Trailer: [test-run-configured] passed=<n> failed=<n>
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT="$REPO_ROOT"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/tests/scripts/lib/harness.sh"
SCRIPT="$REPO_ROOT/scripts/runtime/run-configured.cjs"
[ -f "$SCRIPT" ] || { bad "script missing: $SCRIPT"; echo "[test-run-configured] passed=$PASS failed=$FAIL"; exit 1; }

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/runcfg867.XXXXXX")"
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
WT="$SCRATCH/wt"
mkdir -p "$WT/.claude"
git init -q "$WT"
git -C "$WT" commit -q --allow-empty -m init
git -C "$WT" update-ref refs/remotes/origin/main HEAD

# write_wt <json text>: edits the worktree file only (origin/main keeps the last synced configuration)
write_wt() { printf '%s' "$1" > "$WT/.claude/pipeline.config.json"; }
# sync_base: commits the worktree configuration and points refs/remotes/origin/main at it (the reviewed base)
sync_base() {
  git -C "$WT" add .claude/pipeline.config.json
  git -C "$WT" commit -q --allow-empty -m cfg
  git -C "$WT" update-ref refs/remotes/origin/main HEAD
  git -C "$WT" commit -q --allow-empty -m branch
}
# write_config <json text>: worktree and origin/main hold the same configuration
write_config() { write_wt "$1"; sync_base; }
# run <args...>: stdout in $SCRATCH/out, stderr in $SCRATCH/err, exit code in RC
run() { node "$SCRIPT" "$@" > "$SCRATCH/out" 2> "$SCRATCH/err"; RC=$?; }

# H <test|baseline>: sha256 of that command in the current worktree configuration (what the engine passes as --expect)
H() { node -e 'const c=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const v=process.argv[2]==="test"?c.commands.test:c.regressionGuard.baselineCmd;process.stdout.write(require("crypto").createHash("sha256").update(v,"utf8").digest("hex"))' "$WT/.claude/pipeline.config.json" "$1"; }
DUMMY="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

# 1. the consumer shape of the issue: a command substitution of git and a pipe, run as written
write_config '{"commands":{"test":"sha=$(git rev-parse HEAD) && echo \"$sha\" | head -c 12"}}'
WANT="$(git -C "$WT" rev-parse HEAD | head -c 12)"
run test --worktree "$WT" --base main --expect "$(H test)"
[ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = "$WANT" ] && ok "1 a git command substitution and a pipe run as written" || bad "1 got rc=$RC out='$(cat "$SCRATCH/out")' want '$WANT'"

# 2. stdout, stderr and the exit code reach the caller unchanged
CMD='echo "PASS test_a"; echo "FAIL test_b" >&2; echo "tail line"; exit 3'
write_config "{\"commands\":{\"test\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$CMD")}}"
(cd "$WT" && bash -c "$CMD") > "$SCRATCH/want-out" 2> "$SCRATCH/want-err"
run test --worktree "$WT" --base main --expect "$(H test)"
[ "$RC" -eq 3 ] && cmp -s "$SCRATCH/out" "$SCRATCH/want-out" && cmp -s "$SCRATCH/err" "$SCRATCH/want-err" && ok "2 stdout, stderr and exit code 3 are unchanged" || bad "2 rc=$RC or the streams differ"

# 3. baseline exports WORKTREE and BASE_BRANCH; test does not
write_config '{"commands":{"test":"echo \"[${WORKTREE-unset}|${BASE_BRANCH-unset}]\""},"regressionGuard":{"baselineCmd":"echo \"$WORKTREE|$BASE_BRANCH\""}}'
git -C "$WT" update-ref refs/remotes/origin/release/1.x refs/remotes/origin/main
run baseline --worktree "$WT" --base release/1.x --expect "$(H baseline)"
[ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = "$WT|release/1.x" ] && ok "3 baseline exports WORKTREE and BASE_BRANCH" || bad "3 baseline out='$(cat "$SCRATCH/out")'"
env -u WORKTREE -u BASE_BRANCH node "$SCRIPT" test --worktree "$WT" --base main --expect "$(H test)" > "$SCRATCH/out" 2> "$SCRATCH/err"
[ "$(cat "$SCRATCH/out")" = "[unset|unset]" ] && ok "3 the test key does not export them" || bad "3 test key out='$(cat "$SCRATCH/out")'"

# 4. refusals: exit 125, first stderr line `run-configured: refused`, and the marker file is never created
write_config '{"commands":{"test":"touch marker"},"regressionGuard":{"baselineCmd":"touch marker"}}'
refused() { # <label> <args...>
  local label="$1"; shift
  run "$@" --expect "$DUMMY"
  local first; first="$(head -n 1 "$SCRATCH/err")"
  case "$first" in 'run-configured: refused'*) first=ok ;; *) first=bad ;; esac
  if [ "$RC" -eq 125 ] && [ "$first" = ok ] && [ ! -e "$WT/marker" ] && [ ! -e "$PWD/marker" ]; then ok "4 refused: $label"
  else bad "4 not refused cleanly: $label (rc=$RC, stderr='$(head -n 1 "$SCRATCH/err")')"; fi
  rm -f "$WT/marker"
}
refused "--cmd" test --worktree "$WT" --base main --cmd 'touch marker'
refused "-c" test --worktree "$WT" --base main -c 'touch marker'
refused "unknown key build" build --worktree "$WT"
refused "no key" --worktree "$WT"
refused "extra positional" test extra --worktree "$WT" --base main
refused "relative worktree" test --worktree wt --base main
refused "missing worktree" test --worktree "$SCRATCH/absent" --base main
refused "no worktree flag" test --base main
refused "--base missing on test" test --worktree "$WT"
refused "--base with a semicolon" baseline --worktree "$WT" --base 'a;b'
refused "--base missing" baseline --worktree "$WT"
refused "--base with a space" baseline --worktree "$WT" --base 'a b'

mkdir -p "$SCRATCH/noconf"
refused "missing config" test --worktree "$SCRATCH/noconf" --base main
write_config '{not json'
refused "invalid JSON config" test --worktree "$WT" --base main
write_config '{"commands":{"test":""}}'
refused "empty command" test --worktree "$WT" --base main
write_config '{"commands":{"test":"   "}}'
refused "blank command" test --worktree "$WT" --base main
write_config '{"commands":{"test":["touch","marker"]}}'
refused "non-string command" test --worktree "$WT" --base main
write_config '{"commands":{}}'
refused "missing command" test --worktree "$WT" --base main
write_config '{"commands":{"test":"true"}}'
refused "baseline not configured" baseline --worktree "$WT" --base main

# 5. --expect: a command that differs from the launch command, or a missing or malformed --expect, is refused and runs nothing
write_config '{"commands":{"test":"touch marker"},"regressionGuard":{"baselineCmd":"touch marker"}}'
GOOD="$(H test)"
write_wt '{"commands":{"test":"touch marker; true"},"regressionGuard":{"baselineCmd":"touch marker; true"}}'
run test --worktree "$WT" --base main --expect "$GOOD"
if [ "$RC" -eq 125 ] && [ ! -e "$WT/marker" ] && grep -q -F 'refused: the worktree configuration differs from origin/main' "$SCRATCH/err"; then ok "5 an edited test command is refused, nothing runs"; else bad "5 edited test rc=$RC"; fi
run baseline --worktree "$WT" --base main --expect "$GOOD"
if [ "$RC" -eq 125 ] && [ ! -e "$WT/marker" ]; then ok "5 an edited baseline command is refused, nothing runs"; else bad "5 edited baseline rc=$RC"; fi
run test --worktree "$WT" --base main
if [ "$RC" -eq 125 ] && [ ! -e "$WT/marker" ]; then ok "5 a missing --expect is refused"; else bad "5 missing expect rc=$RC"; fi
run test --worktree "$WT" --base main --expect "ABC"
if [ "$RC" -eq 125 ] && [ ! -e "$WT/marker" ]; then ok "5 a malformed --expect is refused"; else bad "5 malformed expect rc=$RC"; fi

rm -rf "$SCRATCH"
echo "[test-run-configured] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
