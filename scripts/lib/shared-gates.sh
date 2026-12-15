#!/usr/bin/env bash
# Steps shared by scripts/lead-merge.sh and scripts/ready-replay.sh (#822): review freshness, bringing the base in, the audit of the
# merged tree. Sourced by both. bash 3.2 safe. Defines functions and one constant; no side effect on source.
#   lm_gate_review_fresh <pr-head>   needs $lm_tmp/comments.json, the globals PR, REPO, LM_BASE and die(), review_* of review-check.sh
#   lm_merge_base_in <base>          merges origin/<base> into HEAD (needs MANIFEST, WORKFLOW, die()). Only the version files in conflict:
#                                    only the base's version line is taken, the rest is merged. Any other conflict: the merge is aborted, rc 1, names in $LM_CONFLICTS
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

# The ERE of the version line of a version file ($WORKFLOW: the BUILD line, $MANIFEST: "version"); rc 1 for any other file.
lm_version_pattern() {
  case "$1" in
    "$WORKFLOW") printf '%s' '^const BUILD = ' ;;
    "$MANIFEST") printf '%s' '^[[:space:]]*"version"[[:space:]]*:' ;;
    *) return 1 ;;
  esac
}

# Resolves one conflicting version file: the version line of the base (stage 3) wins, the rest is a 3-way merge with that line
# masked in the three copies (the first match only: a nested "version" key is code), so an engine edit of either side is kept. rc 1: any conflict left, a missing stage or no version line.
lm_resolve_version_file() {
  local f="$1" pat line tdir rc=0
  pat="$(lm_version_pattern "$f")" || return 1
  tdir="$(mktemp -d "${TMPDIR:-/tmp}/lm-vf.XXXXXX")" || return 1
  {
    git show ":2:$f" > "$tdir/ours" && git show ":1:$f" > "$tdir/base" && git show ":3:$f" > "$tdir/theirs" \
      && line="$(grep -E -m1 -e "$pat" "$tdir/theirs")" && [ -n "$line" ] \
      && LM_VPAT="$pat" awk 'BEGIN { p = ENVIRON["LM_VPAT"] } !d && $0 ~ p { print "@@VERSION-LINE@@"; d = 1; next } { print }' "$tdir/ours" > "$tdir/ours.m" \
      && LM_VPAT="$pat" awk 'BEGIN { p = ENVIRON["LM_VPAT"] } !d && $0 ~ p { print "@@VERSION-LINE@@"; d = 1; next } { print }' "$tdir/base" > "$tdir/base.m" \
      && LM_VPAT="$pat" awk 'BEGIN { p = ENVIRON["LM_VPAT"] } !d && $0 ~ p { print "@@VERSION-LINE@@"; d = 1; next } { print }' "$tdir/theirs" > "$tdir/theirs.m" \
      && git merge-file -p "$tdir/ours.m" "$tdir/base.m" "$tdir/theirs.m" > "$tdir/merged" \
      && LM_VLINE="$line" awk '$0 == "@@VERSION-LINE@@" { print ENVIRON["LM_VLINE"]; next } { print }' "$tdir/merged" > "$f" \
      && git add -- "$f"
  } 2>/dev/null || rc=1
  rm -f "$tdir"/ours "$tdir"/base "$tdir"/theirs "$tdir"/ours.m "$tdir"/base.m "$tdir"/theirs.m "$tdir"/merged
  rmdir "$tdir" 2>/dev/null || true
  return "$rc"
}

lm_merge_base_in() {
  local base="$1" f
  LM_CONFLICTS=""
  if git merge --no-edit "origin/$base"; then return 0; fi
  LM_CONFLICTS="$(git diff --name-only --diff-filter=U)"
  if [ -n "$LM_CONFLICTS" ]; then
    # the base bumped as well: its version line wins (the bump step recomputes it), the rest of each version file is merged
    for f in $LM_CONFLICTS; do
      lm_resolve_version_file "$f" || { git merge --abort 2>/dev/null || true; return 1; }
    done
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
