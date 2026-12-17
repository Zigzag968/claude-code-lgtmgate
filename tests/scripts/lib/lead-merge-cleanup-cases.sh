#!/usr/bin/env bash
# post-merge worktree cleanup cases (#168, #633), sourced by tests/scripts/test-lead-merge.sh after the gate and release cases.
# The merge is run from the MAIN checkout (the documented flow): lead-merge enters the linked worktree of the PR head (feat/x under
# a temp worktree root) itself; main is checked out in the main tree. The fake gh answers the cleanup's PR lookup with
# $FAKE_PR_STATE (default MERGED). The removal is the default: worktreeCleanup false keeps the worktree.

[ -f "$BASE/good.md" ] || printf 'Closes #1\n<!-- acceptance:start -->\n- [x] a\n- [x] b\n<!-- acceptance:end -->\n- [ ] outside\n' > "$BASE/good.md"

# cl_setup <name>: fixture whose feat/x lives in a linked worktree $D/wtroot/wt; prints the fixture dir
cl_setup() {
  local d
  d="$(setup "$1")"
  git -C "$d/work" checkout -q main
  mkdir -p "$d/wtroot"
  git -C "$d/work" worktree add -q "$d/wtroot/wt" feat/x
  echo "$d"
}
# cl_run <dir> [extra run flags] [launch dir]: lead-merge launched from the main checkout (default) or from <launch dir>, the worktree root exported
cl_run() {
  local d="$1"
  RUN_CWD="${3:-$d/work}" RUN_FLAGS="${2:-}" LGTMGATE_WORKTREE_ROOT="$d/wtroot" run "$d" "$BASE/good.md"
}

D="$(cl_setup cm-default)"; cl_run "$D"; rc=$?
[ "$rc" -eq 0 ] && [ ! -d "$D/wtroot/wt" ] && grep -q 'lead-merge: REMOVED ' "$D/out" && ! git -C "$D/work" worktree list | grep -q 'wtroot/wt' \
  && ok "cleanup: no flag, from the main checkout, REMOVED, rc=0" \
  || bad "cleanup default removal (rc=$rc): $(tail -5 "$D/out")"

D="$(cl_setup cm-inside)"; cl_run "$D" "" "$D/wtroot/wt"; rc=$?
[ "$rc" -eq 0 ] && [ -d "$D/wtroot/wt" ] && grep -q 'this script ran from inside the worktree' "$D/out" && grep -q 'cleanup-worktree.sh' "$D/out" && ! grep -q 'lead-merge: REMOVED ' "$D/out" \
  && ok "cleanup: from inside the worktree, REFUSED with the command to run again, rc=0" \
  || bad "cleanup from inside the worktree (rc=$rc): $(tail -5 "$D/out")"

D="$(cl_setup cm-unmerged)"; FAKE_MERGED=false cl_run "$D"; rc=$?
[ "$rc" -ne 0 ] && [ -d "$D/wtroot/wt" ] && ! grep -qE 'worktree cleanup|to remove this merged worktree|REMOVED' "$D/out" \
  && ok "post-merge cleanup: a merge not read back as merged: non-zero, no offer, no removal" \
  || bad "post-merge cleanup unverified merge (rc=$rc): $(tail -4 "$D/out")"

D="$(setup cm-main-tree)"; run "$D" "$BASE/good.md"; rc=$?
[ "$rc" -eq 0 ] && grep -q 'worktree cleanup skipped (not a linked worktree)' "$D/out" && [ -d "$D/work" ] \
  && ok "post-merge cleanup: run from a non-linked checkout: skip line, rc=0" \
  || bad "post-merge cleanup main tree (rc=$rc): $(tail -4 "$D/out")"

D="$(cl_setup cm-dirty)"; FAKE_DIRTY_FILE="$D/wtroot/wt/left-behind.txt" cl_run "$D"; rc=$?
[ "$rc" -eq 0 ] && [ -d "$D/wtroot/wt" ] && grep -q 'class dirty' "$D/out" && grep -q 'to remove this merged worktree' "$D/out" \
  && ok "cleanup: dirty worktree REFUSED, rc=0" \
  || bad "cleanup dirty (rc=$rc): $(tail -5 "$D/out")"

D="$(cl_setup cm-unknown)"; FAKE_PR_STATE=garbage cl_run "$D"; rc=$?
[ "$rc" -eq 0 ] && [ -d "$D/wtroot/wt" ] && grep -q 'class unknown' "$D/out" \
  && ok "cleanup: unreadable PR state keeps the worktree, rc=0" \
  || bad "cleanup unreadable PR state (rc=$rc): $(tail -5 "$D/out")"

D="$(cl_setup cm-keep)"; mkdir -p "$D/work/.claude"; printf '{"worktreeCleanup": false}\n' > "$D/work/.claude/pipeline.config.local.json"; cl_run "$D"; rc=$?
[ "$rc" -eq 0 ] && [ -d "$D/wtroot/wt" ] && grep -q 'worktreeCleanup' "$D/out" && grep -q 'to remove this merged worktree' "$D/out" && ! grep -q 'lead-merge: REMOVED ' "$D/out" \
  && ok "cleanup: worktreeCleanup false prints the offer line, worktree kept, rc=0" \
  || bad "cleanup worktreeCleanup false (rc=$rc): $(tail -5 "$D/out")"

# B1: status.showUntrackedFiles=no must not hide a new untracked file, neither at the clean-tree check nor in the removal guard
D="$(cl_setup cm-untracked-hidden)"; git -C "$D/work" config status.showUntrackedFiles no
FAKE_DIRTY_FILE="$D/wtroot/wt/left-behind.txt" cl_run "$D"; rc=$?
[ "$rc" -eq 0 ] && [ -d "$D/wtroot/wt" ] && grep -q 'class dirty' "$D/out" \
  && ok "cleanup: status.showUntrackedFiles=no does not hide an untracked file, worktree kept, rc=0" \
  || bad "cleanup showUntrackedFiles=no (rc=$rc): $(tail -5 "$D/out")"

D="$(cl_setup cm-untracked-before)"; git -C "$D/work" config status.showUntrackedFiles no; : > "$D/wtroot/wt/new-file.txt"
cl_run "$D"; rc=$?
[ "$rc" -ne 0 ] && grep -q 'working tree not clean' "$D/out" \
  && ok "merge: status.showUntrackedFiles=no does not hide an untracked file at the clean-tree check" \
  || bad "merge showUntrackedFiles=no clean check (rc=$rc): $(tail -5 "$D/out")"

# B3: a long `git worktree list` must not give SIGPIPE (rc 141) to the first-line reads under pipefail
D="$(cl_setup cm-many-worktrees)"
mkdir -p "$D/many"
for i in $(seq 1 200); do git -C "$D/work" worktree add -q --detach "$D/many/detached-worktree-with-a-long-name-$i" main || break; done
cl_run "$D"; rc=$?
[ "$rc" -eq 0 ] && [ ! -d "$D/wtroot/wt" ] && grep -q 'lead-merge: REMOVED ' "$D/out" \
  && ok "cleanup: 200 registered worktrees, no SIGPIPE, REMOVED, rc=0" \
  || bad "cleanup with 200 worktrees (rc=$rc): $(tail -5 "$D/out")"

D="$(cl_setup cm-unreadable-config)"; mkdir -p "$D/work/.claude"; printf '{"worktreeCleanup": ' > "$D/work/.claude/pipeline.config.local.json"; cl_run "$D"; rc=$?
[ "$rc" -eq 0 ] && [ -d "$D/wtroot/wt" ] && grep -q 'cannot be read or parsed' "$D/out" && ! grep -q 'worktreeCleanup is false' "$D/out" \
  && ok "cleanup: an unreadable config keeps the worktree and says so, rc=0" \
  || bad "cleanup unreadable config (rc=$rc): $(tail -5 "$D/out")"
