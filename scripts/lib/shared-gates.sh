#!/usr/bin/env bash
# Steps shared by scripts/lead-merge.sh and scripts/ready-replay.sh (#822): review freshness, bringing the base in, the audit of the
# merged tree. Sourced by both. bash 3.2 safe. Defines functions, one constant and one global (LM_REVIEWED_SHA, set by lm_gate_review_fresh); no side effect on source.
#   lm_gate_review_fresh <pr-head>   needs $lm_tmp/comments.json, the globals PR, REPO, LM_BASE and die(), review_* of review-check.sh
#   lm_merge_base_in <base>          merges origin/<base> into HEAD (needs MANIFEST, WORKFLOW, die()). Only the version files in conflict:
#                                    only the base's version line is taken, the rest is merged (replayed by review_is_base_merge). Any other conflict: the merge is aborted, rc 1, names in $LM_CONFLICTS
#                                    A base already in HEAD is not merged (rc 0, any git). Otherwise git older than 2.38 is refused first (git-too-old); the merge runs with diff.algorithm=histogram, the one the replay uses.
#                                    A two-parent merge this run made (HEAD moved) is checked with review_is_base_merge; a mismatch is undone (git reset --keep,
#                                    verified) and refused: FAIL: base-merge-differs (#946)
#   lm_audit_applies                 rc 0 when the tree of the current folder holds the audit
#   lm_recount_applies               rc 0 when the tree holds scripts/readme-recount.cjs and README.md (engine repo only)
#   lm_recount_readme                rewrites the README test counts (node scripts/readme-recount.cjs); commits README.md alone as
#                                    `chore: recount README tests (lead-merge)` when it changed, no commit otherwise. rc 1: recount failed
#   LM_AUDIT_COMMAND                 the audit CI runs

export LM_AUDIT_COMMAND='GUARDS_ONLY=audit node scripts/guards.cjs'
LM_CONFLICTS=""
export LM_REVIEWED_SHA="" # read by lib/no-ci-gate.sh
lm_tmp="${lm_tmp:-}" # set by the caller before the first function runs

# The latest review verdict must name the PR head as it is NOW (before any script commit).
lm_gate_review_fresh() {
  local pr_head="$1" rf reviewed hb
  rf="$(review_fresh_state "$PR" "$pr_head" < "$lm_tmp/comments.json")" || die "cannot parse the comments of PR #$PR"
  case "$rf" in
    ok*) LM_REVIEWED_SHA="$pr_head" ;;
    none) die "FAIL: review-stale: PR #$PR has no review marker carrying a head sha (first line '<!-- pipeline-review-round pr=$PR sha=<40hex> -->'); re-run the review; nothing bumped, nothing merged" ;;
    *) reviewed="${rf#stale }"
       # a re-run after a partial run: the head may hold the merge script's own bump/merge commits on top of the reviewed sha
       hb="$(gh pr view "$PR" -R "$REPO" --json headRefName -q .headRefName)" || die "cannot read PR #$PR head branch"
       git fetch origin "+refs/heads/$hb:refs/remotes/origin/$hb" >/dev/null 2>&1 || true
       review_own_commits_only "$reviewed" "$pr_head" "origin/$LM_BASE" \
         || die "FAIL: review-stale: the latest review was made on $reviewed but the PR head is $pr_head; re-review first; nothing bumped, nothing merged"
       LM_REVIEWED_SHA="$reviewed"
       echo "${LM_PREFIX:-lead-merge}: head $pr_head only adds lead-merge's own commits to the reviewed $reviewed (a re-run)" ;;
  esac
}

# Resolves one conflicting version file: the three stages are read, review-check.sh:_rev_version_merge (the one merge review_is_base_merge
# replays) gives the text (the version line of the base wins, the rest is a masked 3-way merge), written back and added. rc 1: any conflict
# left, a missing stage or no version line.
lm_resolve_version_file() {
  local f="$1" tdir rc=0
  tdir="$(mktemp -d "${TMPDIR:-/tmp}/lm-vf.XXXXXX")" || return 1
  {
    git show ":2:$f" > "$tdir/ours" && git show ":1:$f" > "$tdir/base" && git show ":3:$f" > "$tdir/theirs" \
      && _rev_version_merge "$f" "$tdir/ours" "$tdir/base" "$tdir/theirs" > "$tdir/merged" \
      && cat "$tdir/merged" > "$f" \
      && git add -- "$f"
  } 2>/dev/null || rc=1
  rm -f "$tdir"/ours "$tdir"/base "$tdir"/theirs "$tdir"/merged
  rmdir "$tdir" 2>/dev/null || true
  return "$rc"
}

lm_merge_base_in() {
  local base="$1" f orig msg
  LM_CONFLICTS=""
  # the base is already in HEAD: nothing to merge, nothing to replay, so an old git is not a reason to refuse (#946)
  git merge-base --is-ancestor "origin/$base" HEAD 2>/dev/null && return 0
  # git too old for the replay: one refusal, before anything is merged (#946)
  msg="$(review_git_supported 2>&1)" || die "$msg"
  orig="$(git rev-parse HEAD)" || return 1
  # the algorithm the replay's `git merge-tree --write-tree` uses, whatever diff.algorithm the user set locally (#946)
  if git -c diff.algorithm=histogram merge --no-edit "origin/$base"; then
    _lm_base_merge_checked "$base" "$orig"; return
  fi
  LM_CONFLICTS="$(git diff --name-only --diff-filter=U)"
  if [ -n "$LM_CONFLICTS" ]; then
    # the base bumped as well: its version line wins (the bump step recomputes it), the rest of each version file is merged
    for f in $LM_CONFLICTS; do
      lm_resolve_version_file "$f" || { git merge --abort 2>/dev/null || true; return 1; }
    done
    git commit --no-edit || { git merge --abort 2>/dev/null || true; die "merge commit failed"; }
    _lm_base_merge_checked "$base" "$orig"; return
  fi
  git merge --abort 2>/dev/null || true
  return 1
}

# After a merge that made a two-parent HEAD: the merge must be the one review_is_base_merge rebuilds, else it is undone and refused by name.
# Only a merge this run made is judged: when HEAD did not move ("Already up to date", the branch already holds the base, possibly through
# a merge of a person) or is a fast-forward (one parent), nothing is checked. Git support is checked before the merge (lm_merge_base_in).
_lm_base_merge_checked() { # <base> <pre-merge head>
  local base="$1" orig="$2" parents
  [ "$(git rev-parse HEAD)" != "$orig" ] || return 0
  parents="$(git rev-list --parents -n 1 HEAD)" || return 1
  set -- $parents
  [ "$#" -eq 3 ] || return 0
  if review_is_base_merge HEAD "origin/$base"; then return 0; fi
  if git reset --keep "$orig" >/dev/null 2>&1 && [ "$(git rev-parse HEAD)" = "$orig" ]; then
    die "FAIL: base-merge-differs: the merge of origin/$base is not the one the replay rebuilds (causes: a -merge attribute, a file mode, a merge driver, branch.<name>.mergeOptions); HEAD restored; nothing pushed; see docs/consumer-reference.md (base-merge-differs)"
  fi
  die "FAIL: base-merge-differs: the merge of origin/$base is not the one the replay rebuilds (causes: a -merge attribute, a file mode, a merge driver, branch.<name>.mergeOptions); HEAD is NOT restored (git reset --keep failed, local changes in the way): save them, then run: git reset --keep $orig; nothing pushed; see docs/consumer-reference.md (base-merge-differs)"
}

lm_audit_applies() { [ -f scripts/guards.cjs ] && [ -f scripts/audit-baseline.json ]; }

lm_recount_applies() { [ -f scripts/readme-recount.cjs ] && [ -f README.md ]; }

lm_recount_readme() {
  node scripts/readme-recount.cjs || return 1
  if ! git diff --quiet -- README.md; then
    git add -- README.md && git commit -q -m "chore: recount README tests (lead-merge)" -- README.md || return 1
  fi
  return 0
}
