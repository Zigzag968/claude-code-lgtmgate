#!/usr/bin/env bash
# Steps shared by scripts/lead-merge.sh and scripts/ready-replay.sh (#822): review freshness, bringing the base in, the audit of the
# merged tree. Sourced by both. bash 3.2 safe. Defines functions and one constant; no side effect on source.
#   lm_gate_review_fresh <pr-head>   needs $lm_tmp/comments.json, the globals PR, REPO, LM_BASE and die(), review_* of review-check.sh
#   lm_merge_base_in <base>          merges origin/<base> into HEAD (needs MANIFEST, WORKFLOW, die()). Only the version files in conflict:
#                                    the base's copy is taken. Any other conflict: the merge is aborted, rc 1, names in $LM_CONFLICTS
#   lm_audit_applies                 rc 0 when the tree of the current folder holds the audit
#   lm_recount_applies               rc 0 when the tree holds scripts/readme-recount.cjs and README.md (engine repo only)
#   lm_recount_readme                rewrites the README test counts (node scripts/readme-recount.cjs); commits README.md alone as
#                                    `chore: recount README tests (lead-merge)` when it changed, no commit otherwise. rc 1: recount failed
#   LM_AUDIT_COMMAND                 the audit CI runs

export LM_AUDIT_COMMAND='GUARDS_ONLY=audit node scripts/guards.cjs'
LM_CONFLICTS=""
lm_tmp="${lm_tmp:-}" # set by the caller before the first function runs

# The latest review verdict must name the PR head as it is NOW (before any script commit).
lm_gate_review_fresh() {
  local pr_head="$1" rf reviewed hb
  rf="$(review_fresh_state "$PR" "$pr_head" < "$lm_tmp/comments.json")" || die "cannot parse the comments of PR #$PR"
  case "$rf" in
    ok*) ;;
    none) die "FAIL: review-stale: PR #$PR has no review marker carrying a head sha (first line '<!-- pipeline-review-round pr=$PR sha=<40hex> -->'); re-run the review; nothing bumped, nothing merged" ;;
    *) reviewed="${rf#stale }"
       # a re-run after a partial run: the head may hold the merge script's own bump/merge commits on top of the reviewed sha
       hb="$(gh pr view "$PR" -R "$REPO" --json headRefName -q .headRefName)" || die "cannot read PR #$PR head branch"
       git fetch origin "+refs/heads/$hb:refs/remotes/origin/$hb" >/dev/null 2>&1 || true
       review_own_commits_only "$reviewed" "$pr_head" "origin/$LM_BASE" \
         || die "FAIL: review-stale: the latest review was made on $reviewed but the PR head is $pr_head; re-review first; nothing bumped, nothing merged"
       echo "${LM_PREFIX:-lead-merge}: head $pr_head only adds lead-merge's own commits to the reviewed $reviewed (a re-run)" ;;
  esac
}

lm_merge_base_in() {
  local base="$1" other f
  LM_CONFLICTS=""
  if git merge --no-edit "origin/$base"; then return 0; fi
  LM_CONFLICTS="$(git diff --name-only --diff-filter=U)"
  other="$(printf '%s\n' "$LM_CONFLICTS" | grep -vxF -e "$MANIFEST" -e "$WORKFLOW" | grep -v '^$' || true)"
  if [ -n "$LM_CONFLICTS" ] && [ -z "$other" ]; then
    # the base bumped as well: take its copy (stage 3) of the version files; the bump step recomputes them
    for f in $LM_CONFLICTS; do git show ":3:$f" > "$f" && git add -- "$f" || { git merge --abort 2>/dev/null || true; die "cannot resolve the version-file conflict in $f"; }; done
    git commit --no-edit || { git merge --abort 2>/dev/null || true; die "merge commit failed"; }
    return 0
  fi
  git merge --abort 2>/dev/null || true
  return 1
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
