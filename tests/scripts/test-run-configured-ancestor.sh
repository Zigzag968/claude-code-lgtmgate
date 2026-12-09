#!/usr/bin/env bash
# Test of the ancestor refusal of scripts/runtime/run-configured.cjs (issue #867): a branch head that is an ancestor of
# origin/<base> is refused (exit 125, nothing runs), whatever configuration the base holds; a branch ahead of or diverged
# from the base runs. Each case runs the script for real against a scratch git repo.
# bash 3.2 compatible. Trailer: [test-run-configured-ancestor] passed=<n> failed=<n>
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT="$REPO_ROOT"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/tests/scripts/lib/harness.sh"
SCRIPT="$REPO_ROOT/scripts/runtime/run-configured.cjs"
[ -f "$SCRIPT" ] || { bad "script missing: $SCRIPT"; echo "[test-run-configured-ancestor] passed=$PASS failed=$FAIL"; exit 1; }

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/runcfgancestor867.XXXXXX")"
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
WT="$SCRATCH/wt"
mkdir -p "$WT/.claude"
git init -q "$WT"

CFG='{"commands":{"test":"touch marker; echo ok"},"regressionGuard":{"baselineCmd":"touch marker; echo ok"}}'
printf '%s' "$CFG" > "$WT/.claude/pipeline.config.json"
git -C "$WT" add .claude/pipeline.config.json
git -C "$WT" commit -q -m cfg
BASE_COMMIT="$(git -C "$WT" rev-parse HEAD)"

digest() { node -e 'const c=JSON.parse(process.argv[1]);const v=process.argv[2]==="test"?c.commands.test:c.regressionGuard.baselineCmd;process.stdout.write(require("crypto").createHash("sha256").update(v,"utf8").digest("hex"))' "$CFG" "$1"; }
# reset: HEAD back on the configuration commit, every origin ref removed, no marker
reset() {
  git -C "$WT" checkout -q --detach "$BASE_COMMIT"
  for r in $(git -C "$WT" for-each-ref --format='%(refname)' refs/remotes); do git -C "$WT" update-ref -d "$r"; done
  rm -f "$WT/marker"
}
# run <key> <base>
run() { node "$SCRIPT" "$1" --worktree "$WT" --base "$2" --expect "$(digest "$1")" > "$SCRATCH/out" 2> "$SCRATCH/err"; RC=$?; }
refused_ancestor() {
  if [ "$RC" -eq 125 ] && [ ! -e "$WT/marker" ] && head -n 1 "$SCRATCH/err" | grep -q -F 'run-configured: refused:' && grep -q -F "an ancestor of origin/$2" "$SCRATCH/err"; then ok "$1"
  else bad "$1 (rc=$RC, marker=$([ -e "$WT/marker" ] && echo yes || echo no), stderr='$(head -n 1 "$SCRATCH/err")')"; fi
}
ran() {
  if [ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = "ok" ]; then ok "$1"; else bad "$1 (rc=$RC, out='$(cat "$SCRATCH/out")', err='$(head -n 1 "$SCRATCH/err")')"; fi
}

for KEY in test baseline; do
  # (a) the issue scenario: the worktree baseBranch is the pushed issue branch, the command runs
  reset
  git -C "$WT" update-ref refs/remotes/origin/issue-x HEAD
  run "$KEY" issue-x
  refused_ancestor "a $KEY: base set to the pushed issue branch" issue-x

  # (b) origin/main strictly ahead of HEAD (the branch is merged)
  reset
  git -C "$WT" commit -q --allow-empty -m next
  git -C "$WT" update-ref refs/remotes/origin/main HEAD
  git -C "$WT" checkout -q --detach "$BASE_COMMIT"
  run "$KEY" main
  refused_ancestor "b $KEY: origin/main strictly ahead of HEAD" main

  # (c) origin/main equals HEAD
  reset
  git -C "$WT" update-ref refs/remotes/origin/main HEAD
  run "$KEY" main
  refused_ancestor "c $KEY: origin/main equals HEAD" main

  # (d) control: HEAD one commit ahead of origin/main
  reset
  git -C "$WT" update-ref refs/remotes/origin/main HEAD
  git -C "$WT" commit -q --allow-empty -m branch
  run "$KEY" main
  ran "d $KEY: a branch ahead of the base runs"

  # (e) control: diverged, an own commit on each side
  reset
  git -C "$WT" commit -q --allow-empty -m base-side
  git -C "$WT" update-ref refs/remotes/origin/main HEAD
  git -C "$WT" checkout -q --detach "$BASE_COMMIT"
  git -C "$WT" commit -q --allow-empty -m branch-side
  run "$KEY" main
  ran "e $KEY: a diverged branch runs"
done

rm -rf "$SCRATCH"
echo "[test-run-configured-ancestor] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
