#!/usr/bin/env bash
# Test of the trust anchor of scripts/runtime/run-configured.cjs (issue #867): the command check 3 runs and the digest
# it expects come from .claude/pipeline.config.json on origin/<base>, never from the issue worktree. Each case runs the
# script for real against a scratch git repo whose refs/remotes/origin/main holds the reviewed configuration.
# bash 3.2 compatible. Trailer: [test-run-configured-base] passed=<n> failed=<n>
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT="$REPO_ROOT"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/tests/scripts/lib/harness.sh"
SCRIPT="$REPO_ROOT/scripts/runtime/run-configured.cjs"
[ -f "$SCRIPT" ] || { bad "script missing: $SCRIPT"; echo "[test-run-configured-base] passed=$PASS failed=$FAIL"; exit 1; }

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/runcfgbase867.XXXXXX")"
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
WT="$SCRATCH/wt"
mkdir -p "$WT/.claude"
git init -q "$WT"

GOOD='{"commands":{"test":"echo base-test"},"regressionGuard":{"baselineCmd":"echo base-baseline"}}'
EDITED='{"commands":{"test":"touch marker; echo base-test"},"regressionGuard":{"baselineCmd":"touch marker; echo base-baseline"}}'

# digest <text> <test|baseline>
digest() { node -e 'const c=JSON.parse(process.argv[1]);const v=process.argv[2]==="test"?c.commands.test:c.regressionGuard.baselineCmd;process.stdout.write(require("crypto").createHash("sha256").update(v,"utf8").digest("hex"))' "$1" "$2"; }
# write_wt <text>: worktree file only
write_wt() { printf '%s' "$1" > "$WT/.claude/pipeline.config.json"; }
# commit_wt: commit the worktree file on the branch (origin/main does not move)
commit_wt() { git -C "$WT" add .claude/pipeline.config.json; git -C "$WT" commit -q --allow-empty -m wt; }
# reset_base: the reviewed base holds GOOD, the worktree starts equal to it
reset_base() { write_wt "$GOOD"; commit_wt; git -C "$WT" update-ref refs/remotes/origin/main HEAD; git -C "$WT" commit -q --allow-empty -m branch; rm -f "$WT/marker"; }
# run <test|baseline> <expect>
run() { node "$SCRIPT" "$1" --worktree "$WT" --base main --expect "$2" > "$SCRATCH/out" 2> "$SCRATCH/err"; RC=$?; }
# refused_clean <label> <stderr fragment>
refused_clean() {
  if [ "$RC" -eq 125 ] && [ ! -e "$WT/marker" ] && head -n 1 "$SCRATCH/err" | grep -q -F 'run-configured: refused:' && grep -q -F "$2" "$SCRATCH/err"; then ok "$1"
  else bad "$1 (rc=$RC, marker=$([ -e "$WT/marker" ] && echo yes || echo no), stderr='$(head -n 1 "$SCRATCH/err")')"; fi
}

for KEY in test baseline; do
  BASE_D="$(digest "$GOOD" "$KEY")"
  EDIT_D="$(digest "$EDITED" "$KEY")"

  # (a) first launch: the worktree edit is UNCOMMITTED and the engine hashed the worktree command
  reset_base; write_wt "$EDITED"
  run "$KEY" "$EDIT_D"
  refused_clean "a $KEY: uncommitted worktree edit, digest of the edit (first launch)" 'differs from the one this run launched with'

  # (b) same edit COMMITTED on the branch
  reset_base; write_wt "$EDITED"; commit_wt
  run "$KEY" "$EDIT_D"
  refused_clean "b $KEY: committed worktree edit, digest of the edit (first launch)" 'differs from the one this run launched with'

  # (c) relaunch: --expect is the base digest, the worktree edit is committed or not
  reset_base; write_wt "$EDITED"
  run "$KEY" "$BASE_D"
  refused_clean "c $KEY: relaunch, uncommitted worktree edit" 'the worktree configuration differs from origin/main'
  commit_wt
  run "$KEY" "$BASE_D"
  refused_clean "c $KEY: relaunch, committed worktree edit" 'the worktree configuration differs from origin/main'

  # (d) the base configuration is absent or invalid
  reset_base; git -C "$WT" update-ref refs/remotes/origin/absent HEAD
  node "$SCRIPT" "$KEY" --worktree "$WT" --base nothere --expect "$BASE_D" > "$SCRATCH/out" 2> "$SCRATCH/err"; RC=$?
  refused_clean "d $KEY: no origin/<base> ref" 'git fetch origin nothere'
  reset_base; write_wt '{not json'; commit_wt; git -C "$WT" update-ref refs/remotes/origin/main HEAD; git -C "$WT" commit -q --allow-empty -m branch; write_wt "$GOOD"
  run "$KEY" "$BASE_D"
  refused_clean "d $KEY: invalid base configuration" 'origin/main configuration'

  # (e) an unedited worktree with the base digest runs the base command
  reset_base
  run "$KEY" "$BASE_D"
  if [ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = "base-$KEY" ]; then ok "e $KEY: unedited worktree runs the base command"; else bad "e $KEY: rc=$RC out='$(cat "$SCRATCH/out")'"; fi
done

# another edited config key is not refused: only the digest-bearing command is compared
reset_base
write_wt '{"commands":{"test":"echo base-test","build":"make"},"regressionGuard":{"baselineCmd":"echo base-baseline"},"branchPrefix":"zzz/"}'
run test "$(digest "$GOOD" test)"
if [ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = "base-test" ]; then ok "f an edit of another config key is not refused"; else bad "f rc=$RC err='$(head -n 1 "$SCRATCH/err")'"; fi

rm -rf "$SCRATCH"
echo "[test-run-configured-base] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
