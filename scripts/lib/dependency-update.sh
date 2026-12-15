#!/usr/bin/env bash
# Dependency-update pull requests for scripts/lead-merge.sh (#787): sourced, functions only. Bash 3.2 safe.
# A pull request whose author is the Dependabot app account (user type `Bot`, login `dependabot[bot]`, read from the pull request) and
# whose commits are all authored by that account (the script's own bump, recount and base-merge commits aside) has no acceptance block,
# no review marker and no frozen list: lead-merge.sh skips those gates for it, and CI on the pushed head is its proof. Identification
# reads GitHub's author fields only: never the branch name, the title, the body or the committer (Dependabot commits show the committer
# `GitHub`). Needs $PR, $REPO, $LM_BASE and the `die` of lead-merge.sh.
#   lm_dep_detect              sets LM_DEP=1 for a Dependabot pull request, 0 for any other; a read failure dies
#   lm_dep_commits <pr_head>   every commit of the pull request up to the last by the account is by it and verified (verification.verified), or lead-merge's own after the last one; else refuses
#   lm_dep_rows_green <rows>   rc 0 iff the `gh pr checks` rows (replay status apart) are at least one and all pass or skipping
#   lm_dep_refuse <reason>     prints `FAIL: dependency-update: <reason>` and dies; nothing bumped, nothing merged
# Rule and remedy: docs/consumer-reference.md, entry `dependency-update`.

LM_DEP_LOGIN="dependabot[bot]"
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
  local pr_head="$1" rows verdict hb last first_after
  rows="$(gh api "repos/$REPO/pulls/$PR/commits" --paginate --jq '.[]|[.sha,(.author.login // ""),(.parents|length),(.commit.verification.verified // false)]|@tsv')" \
    || lm_dep_refuse "cannot read the commits of PR #$PR"
  [ -n "$rows" ] || lm_dep_refuse "PR #$PR lists no commit"
  # verdict: `ok <last dependabot sha> <first sha after it or ->`, `none`, `foreign <sha>` (a commit up to the last one not by the account) or `unverified <sha>`
  verdict="$(printf '%s\n' "$rows" | awk -F '\t' -v who="$LM_DEP_LOGIN" '
    NF == 0 { next }
    { n++; sha[n] = $1; login[n] = $2; ver[n] = $4; if ($2 == who) last = n }
    END {
      if (!last) { print "none"; exit }
      for (i = 1; i <= last; i++) {
        if (login[i] != who) { print "foreign " sha[i]; exit }
        if (ver[i] != "true") { print "unverified " sha[i]; exit }
      }
      print "ok " sha[last] " " (last < n ? sha[last + 1] : "-")
    }')"
  case "$verdict" in
    none) lm_dep_refuse "no commit by $LM_DEP_LOGIN" ;;
    foreign*) lm_dep_refuse "commit ${verdict#foreign } is not by $LM_DEP_LOGIN" ;;
    unverified*) lm_dep_refuse "commit ${verdict#unverified } by $LM_DEP_LOGIN is not verified (verification.verified is not true)" ;;
  esac
  last="$(printf '%s' "$verdict" | awk '{print $2}')"; first_after="$(printf '%s' "$verdict" | awk '{print $3}')"
  [ "$first_after" != "-" ] || return 0
  # commits after the last Dependabot one (a re-run after a partial run) must be lead-merge's own: bump, recount, base merge
  hb="$(gh api "repos/$REPO/pulls/$PR" --jq .head.ref)" || die "cannot read the head branch of PR #$PR"
  git fetch origin "+refs/heads/$hb:refs/remotes/origin/$hb" >/dev/null 2>&1 || die "git fetch origin $hb failed"
  review_own_commits_only "$last" "$pr_head" "origin/$LM_BASE" \
    || lm_dep_refuse "commit $(printf '%s' "$first_after" | cut -c1-7) and the commits after the last dependabot commit are not lead-merge's own"
}

lm_dep_rows_green() {
  printf '%s\n' "$1" | awk -F '\t' -v name="$REPLAY_STATUS" '
    NF == 0 || $1 == name { next }
    { seen = 1; if ($2 != "pass" && $2 != "skipping") bad = 1 }
    END { exit !(seen && !bad) }'
}
