#!/usr/bin/env bash
# Dependency-update pull requests for scripts/lead-merge.sh (#787): sourced, functions only. Bash 3.2 safe.
# A pull request whose author is the Dependabot app account (user type `Bot`, login `dependabot[bot]`, read from the pull request) and
# whose commits are ALL by that account, verified and committed by web-flow has no acceptance block, no review marker and no frozen list:
# lead-merge.sh skips those gates for it, and CI on the pushed head is its proof. Identification reads GitHub's author fields only: never the
# branch name, the title or the body. The commit checks run first, before any base merge, audit, recount or bump; a commit of the script's own
# already on the branch (a resume after a partial stop) is refused: comment @dependabot recreate, then run again. Needs $PR, $REPO, $LM_BASE
# and the `die` of lead-merge.sh.
#   lm_dep_detect              sets LM_DEP=1 for a Dependabot pull request, 0 for any other; a read failure dies
#   lm_dep_commits <pr_head>   local HEAD is the PR head, the tree is clean, every commit is by the account, verified and committed by web-flow, the last listed is the head; sets LM_DEP_HEAD; else refuses
#   lm_dep_before_push         only this run's own commits (base merge, recount, bump) sit between LM_DEP_HEAD and HEAD; rebuilt from their parent and compared by tree id, never read from a diff (#931)
#   lm_dep_rows_green <rows>   rc 0 iff the `gh pr checks` rows (replay status apart) are at least one and all pass or skipping
#   lm_dep_refuse <reason>     prints `FAIL: dependency-update: <reason>` and dies; nothing bumped, nothing merged
# Rule and remedy: docs/consumer-reference.md, entry `dependency-update`.

LM_DEP_LOGIN="dependabot[bot]"
LM_DEP_COMMITTER="web-flow"
LM_DEP_HEAD=""
LM_DEP_RECREATE="comment @dependabot recreate on the PR, then run this script again (the script never posts it)"
export LM_DEP=0

lm_dep_refuse() {
  echo "lead-merge: FAIL: dependency-update: $1; see docs/consumer-reference.md (dependency-update)" >&2
  die "PR #$PR refused as a dependency update; nothing bumped, nothing merged"
}

lm_dep_detect() {
  local who login type
  LM_DEP=0
  who="$(gh api "repos/$REPO/pulls/$PR" --jq '[.user.login,.user.type]|@tsv')" || die "cannot read the author of PR #$PR; nothing bumped, nothing merged"
  login="${who%%$'\t'*}"; type="${who#*$'\t'}"
  if [ "$login" = "$LM_DEP_LOGIN" ] && [ "$type" = "Bot" ]; then LM_DEP=1; fi
  return 0
}

lm_dep_commits() {
  local pr_head="$1" rows verdict head_now dirty
  head_now="$(git rev-parse HEAD)" || lm_dep_refuse "cannot read local HEAD"
  [ "$head_now" = "$pr_head" ] \
    || lm_dep_refuse "local HEAD $(printf '%s' "$head_now" | cut -c1-7) is not the head of PR #$PR ($(printf '%s' "$pr_head" | cut -c1-7))"
  dirty="$(git status --porcelain)" || lm_dep_refuse "cannot read the state of the worktree"
  [ -z "$dirty" ] || lm_dep_refuse "the worktree is not clean (${dirty%%$'\n'*})"
  rows="$(gh api "repos/$REPO/pulls/$PR/commits" --paginate --jq '.[]|[.sha,(.author.login // ""),(.parents|length),(.commit.verification.verified // false),(.committer.login // "")]|@tsv')" \
    || lm_dep_refuse "cannot read the commits of PR #$PR"
  [ -n "$rows" ] || lm_dep_refuse "PR #$PR lists no commit"
  # verdict over ALL rows: `ok`, `foreign <sha>`, `unverified <sha>`, `committer <sha>` (first row at fault), or `head <sha>` (the last
  # listed commit is not the head)
  verdict="$(printf '%s\n' "$rows" | awk -F '\t' -v who="$LM_DEP_LOGIN" -v com="$LM_DEP_COMMITTER" -v head="$pr_head" '
    NF == 0 { next }
    { last = $1 }
    $2 != who { print "foreign " $1; found = 1; exit }
    $4 != "true" { print "unverified " $1; found = 1; exit }
    $5 != com { print "committer " $1; found = 1; exit }
    END { if (found) exit; if (last != head) print "head " last; else print "ok" }')"
  case "$verdict" in
    head*) lm_dep_refuse "the last commit listed for PR #$PR ($(printf '%s' "${verdict#head }" | cut -c1-7)) is not its head" ;;
    foreign*) lm_dep_refuse "commit $(printf '%s' "${verdict#foreign }" | cut -c1-7) is not by $LM_DEP_LOGIN; $LM_DEP_RECREATE" ;;
    unverified*) lm_dep_refuse "commit $(printf '%s' "${verdict#unverified }" | cut -c1-7) by $LM_DEP_LOGIN is not verified (verification.verified is not true)" ;;
    committer*) lm_dep_refuse "commit $(printf '%s' "${verdict#committer }" | cut -c1-7) by $LM_DEP_LOGIN has committer other than $LM_DEP_COMMITTER" ;;
    ok) ;;
    *) lm_dep_refuse "the commits of PR #$PR could not be judged" ;;
  esac
  LM_DEP_HEAD="$pr_head"; export LM_DEP_HEAD
}

# lm_dep_before_push: before the push, every commit between the verified head and HEAD is one this run made (base merge, recount, bump).
lm_dep_before_push() {
  local line sha parents second
  [ -n "${LM_DEP_HEAD:-}" ] && [ -n "${LM_BASE_SHA:-}" ] || lm_dep_refuse "the verified head or the base is not known"
  git merge-base --is-ancestor "$LM_DEP_HEAD" HEAD || lm_dep_refuse "HEAD does not contain the verified head $(printf '%s' "$LM_DEP_HEAD" | cut -c1-7)"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    set -- $line; sha="$1"; shift; parents="$#"; second="${2:-}"
    if [ "$parents" -eq 2 ] && [ "$second" = "$LM_BASE_SHA" ] && review_is_base_merge "$sha" "$LM_BASE_SHA"; then continue; fi
    if [ "$parents" -eq 1 ] && { review_is_bump_commit "$sha" || review_is_recount_commit "$sha"; }; then continue; fi
    lm_dep_refuse "commit $(printf '%s' "$sha" | cut -c1-7) above the verified head is not one this run made"
  done <<EOF2
$(git rev-list --first-parent --parents "$LM_DEP_HEAD..HEAD")
EOF2
}

lm_dep_rows_green() {
  printf '%s\n' "$1" | awk -F '\t' -v name="$REPLAY_STATUS" '
    NF == 0 || $1 == name { next }
    { seen = 1; if ($2 != "pass" && $2 != "skipping") bad = 1 }
    END { exit !(seen && !bad) }'
}
