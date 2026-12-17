#!/usr/bin/env bash
# post-merge-cleanup.sh — sourced by scripts/lead-merge.sh (#168, #633), never executed directly.
#
# lm_enter_head_worktree <head_branch>: step 2 of lead-merge.sh. Records the launch directory, then moves into the worktree
# that has <head_branch> checked out, so the Lead runs the script from the main checkout (the removal needs that). A miss
# leaves the cwd alone; always returns 0.
# lm_cleanup_enabled <0|1>: rc 0 when the merged worktree is to be removed. --cleanup (1) forces; else the key worktreeCleanup
# of .claude/pipeline.config.local.json then .claude/pipeline.config.json (main checkout first, then the current tree, the first
# file holding the key wins) decides: no key = on, `false` = off, an unreadable file = off (fail closed: the worktree stays).
# lm_post_merge_cleanup <0|1>: called once, after the merge was read back as merged. The merged worktree is removed by default,
# through the sanctioned scripts/cleanup-worktree.sh run from the main checkout; worktreeCleanup: false keeps it and prints one
# offer line naming the command. The call sets LM_POST_MERGE_CALL=1: an ancestor process with its cwd inside counts as live. A refusal, a launch from inside the worktree or a failure only prints its reason: the exit code
# of a merged PR never changes.
# Needs $SCRIPT_DIR (the directory of lead-merge.sh, which holds cleanup-worktree.sh).

lm_enter_head_worktree() {
  local wt
  LM_LAUNCH_DIR="$(pwd -P)"
  export LM_LAUNCH_DIR
  wt="$(git worktree list --porcelain 2>/dev/null | awk -v want="branch refs/heads/$1" '
    /^worktree /{p=substr($0,10)} $0==want&&!d{print p; d=1}')" || wt=""
  if [ -n "$wt" ] && [ -d "$wt" ] && cd "$wt" 2>/dev/null; then
    echo "lead-merge: running in the worktree of $1"
  fi
  return 0
}

lm_cleanup_enabled() {
  local v main here files=() d
  LM_CLEANUP_WHY=""
  [ "${1:-0}" = 1 ] && return 0
  main="$(git worktree list --porcelain 2>/dev/null | awk '/^worktree /&&!d{sub(/^worktree /,""); print; d=1}')"
  here="$(git rev-parse --show-toplevel 2>/dev/null)" || here=""
  for d in "$main" "$here"; do
    [ -n "$d" ] || continue
    files+=("$d/.claude/pipeline.config.local.json" "$d/.claude/pipeline.config.json")
  done
  v="$(python3 -c '
import json, os, sys
for f in sys.argv[1:]:
    if not os.path.isfile(f):
        continue
    try:
        with open(f) as fh:
            d = json.load(fh)
    except Exception:
        print("unreadable")
        sys.exit(0)
    if isinstance(d, dict) and "worktreeCleanup" in d:
        print(str(d["worktreeCleanup"]).lower())
        sys.exit(0)
print("true")
' "${files[@]}" 2>/dev/null)" || v=unreadable
  LM_CLEANUP_WHY="$v"
  [ "$v" != false ] && [ "$v" != unreadable ]
}

lm_post_merge_cleanup() {
  local flag="${1:-0}" here main offer out
  here="$(cd "$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null && pwd -P)" || here=""
  main="$(git worktree list --porcelain 2>/dev/null | awk '/^worktree /&&!d{sub(/^worktree /,""); print; d=1}')"
  main="$(cd "$main" 2>/dev/null && pwd -P)" || main=""
  if [ -z "$here" ] || [ -z "$main" ] || [ "$here" = "$main" ]; then
    echo "lead-merge: worktree cleanup skipped (not a linked worktree)"
    return 0
  fi
  offer="lead-merge: to remove this merged worktree, sync the main checkout, then run from it: bash $SCRIPT_DIR/cleanup-worktree.sh \"$here\""
  if ! lm_cleanup_enabled "$flag"; then
    if [ "${LM_CLEANUP_WHY:-}" = unreadable ]; then
      echo "$offer (a pipeline config file cannot be read or parsed, so the worktree is kept)"
    else
      echo "$offer (worktreeCleanup is false in the pipeline config)"
    fi
    return 0
  fi
  case "${LM_LAUNCH_DIR:-}" in
    "$here"|"$here"/*)
      echo "lead-merge: worktree cleanup: REFUSED - this script ran from inside the worktree; from the main checkout run: bash $SCRIPT_DIR/cleanup-worktree.sh \"$here\""
      return 0 ;;
  esac
  # leave the worktree in the shell itself, so no process of this script keeps its cwd inside (the lsof guard would see it)
  cd "$main" || return 0
  if out="$(LM_POST_MERGE_CALL=1 bash "$SCRIPT_DIR/cleanup-worktree.sh" "$here" 2>&1)"; then
    printf '%s\n' "$out" | sed 's/^/lead-merge: /'
  else
    printf '%s\n' "$out" | sed 's/^/lead-merge: worktree cleanup: /'
    echo "$offer"
  fi
  return 0
}
