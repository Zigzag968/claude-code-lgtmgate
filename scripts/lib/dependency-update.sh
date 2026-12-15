#!/usr/bin/env bash
# Dependency-update pull requests for scripts/lead-merge.sh (#787): sourced, functions only. Bash 3.2 safe.
# A pull request whose author is the Dependabot app account (user type `Bot`, login `dependabot[bot]`, read from the pull request) and
# whose commits are all authored by that account (the script's own bump, recount and base-merge commits aside) has no acceptance block,
# no review marker and no frozen list: lead-merge.sh skips those gates for it, and CI on the pushed head is its proof. Identification
# reads GitHub's author fields only: never the branch name, the title or the body; the committer is read as the login `web-flow`
# (GitHub's own account), never as a name. Needs $PR, $REPO, $LM_BASE and the `die` of lead-merge.sh.
#   lm_dep_detect              sets LM_DEP=1 for a Dependabot pull request, 0 for any other; a read failure dies
#   lm_dep_commits <pr_head>   every commit up to the last by the account is by it, verified (verification.verified) and committed by web-flow, and the last listed commit is the head; sets LM_DEP_LAST; else refuses
#   lm_dep_content             ONE check of local HEAD against git merge-tree of LM_DEP_LAST and origin/base: only the lines the script writes may differ
#   lm_dep_rows_green <rows>   rc 0 iff the `gh pr checks` rows (replay status apart) are at least one and all pass or skipping
#   lm_dep_refuse <reason>     prints `FAIL: dependency-update: <reason>` and dies; nothing bumped, nothing merged
# Rule and remedy: docs/consumer-reference.md, entry `dependency-update`.

LM_DEP_LOGIN="dependabot[bot]"
LM_DEP_COMMITTER="web-flow"
LM_DEP_LAST=""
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
  local pr_head="$1" rows verdict
  rows="$(gh api "repos/$REPO/pulls/$PR/commits" --paginate --jq '.[]|[.sha,(.author.login // ""),(.parents|length),(.commit.verification.verified // false),(.committer.login // "")]|@tsv')" \
    || lm_dep_refuse "cannot read the commits of PR #$PR"
  [ -n "$rows" ] || lm_dep_refuse "PR #$PR lists no commit"
  # verdict: `ok <last dependabot sha>`, `none`, `head <sha>` (the last listed commit is not the head), `foreign <sha>` (a commit up to the last
  # one not by the account), `unverified <sha>` or `committer <sha>` (a commit up to the last one whose committer is not web-flow)
  verdict="$(printf '%s\n' "$rows" | awk -F '\t' -v who="$LM_DEP_LOGIN" -v com="$LM_DEP_COMMITTER" -v head="$pr_head" '
    NF == 0 { next }
    { n++; sha[n] = $1; login[n] = $2; ver[n] = $4; cm[n] = $5; if ($2 == who) last = n }
    END {
      if (!last) { print "none"; exit }
      if (sha[n] != head) { print "head " sha[n]; exit }
      for (i = 1; i <= last; i++) {
        if (login[i] != who) { print "foreign " sha[i]; exit }
        if (ver[i] != "true") { print "unverified " sha[i]; exit }
        if (cm[i] != com) { print "committer " sha[i]; exit }
      }
      print "ok " sha[last]
    }')"
  case "$verdict" in
    none) lm_dep_refuse "no commit by $LM_DEP_LOGIN" ;;
    head*) lm_dep_refuse "the last commit listed for PR #$PR ($(printf '%s' "${verdict#head }" | cut -c1-7)) is not its head" ;;
    foreign*) lm_dep_refuse "commit ${verdict#foreign } is not by $LM_DEP_LOGIN" ;;
    unverified*) lm_dep_refuse "commit ${verdict#unverified } by $LM_DEP_LOGIN is not verified (verification.verified is not true)" ;;
    committer*) lm_dep_refuse "commit ${verdict#committer } by $LM_DEP_LOGIN has committer other than $LM_DEP_COMMITTER" ;;
  esac
  LM_DEP_LAST="${verdict#ok }"; export LM_DEP_LAST
}

# lm_dep_content: ONE content check of local HEAD, before any push. HEAD may differ from the merge of the last Dependabot commit and the
# base already merged in only by the lines this script writes (bump version, BUILD line, README recount). Covers unpushed local commits,
# fake bump commits and a base merge carrying an extra file.
lm_dep_content() {
  local tree files bad="" f
  tree="$(git merge-tree --write-tree "origin/$LM_BASE" "$LM_DEP_LAST" 2>/dev/null)" \
    || lm_dep_refuse "cannot recompute the merge of $(printf '%s' "$LM_DEP_LAST" | cut -c1-7) and origin/$LM_BASE (conflict, or git older than 2.38)"
  tree="${tree%%$'\n'*}"
  files="$(git diff --no-renames --name-only "$tree" HEAD)" || die "git diff of the recomputed merge failed"
  [ -n "$files" ] || return 0
  for f in $files; do
    case "$f" in
      .claude-plugin/plugin.json|workflows/deliver-pipeline.js|README.md) ;;
      *) bad="$bad $f" ;;
    esac
  done
  bad="$bad $(git diff --no-renames -U0 --no-color "$tree" HEAD | awk '
    /^diff --git / { file = $4; sub(/^b\//, "", file); next }
    /^(---|\+\+\+) / { next }
    /^[-+]/ {
      ok = (file == ".claude-plugin/plugin.json" && index($0, "\"version\"")) || (file == "workflows/deliver-pipeline.js" && index($0, "const BUILD = ")) || (file == "README.md" && index($0, "offline test cases across"))
      if (!ok && !(file in seen)) { seen[file] = 1; printf "%s ", file }
    }')"
  bad="$(printf '%s\n' $bad | sort -u | tr '\n' ' ')"
  [ -z "${bad// /}" ] || lm_dep_refuse "HEAD differs from the merge of the last $LM_DEP_LOGIN commit and origin/$LM_BASE beyond the lines this script writes: $bad"
}

lm_dep_rows_green() {
  printf '%s\n' "$1" | awk -F '\t' -v name="$REPLAY_STATUS" '
    NF == 0 || $1 == name { next }
    { seen = 1; if ($2 != "pass" && $2 != "skipping") bad = 1 }
    END { exit !(seen && !bad) }'
}
