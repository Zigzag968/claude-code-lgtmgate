#!/usr/bin/env bash
# Regression test for the dependency-update path of scripts/lead-merge.sh (#787, scripts/lib/dependency-update.sh): the real lead-merge.sh
# against a throwaway repo and the fake `gh` of lib/lead-merge-fixture.sh, which serves the author of the pull request (FAKE_AUTHOR,
# FAKE_AUTHOR_TYPE) and its commits ($d/issues/commits.tsv). Offline.
# Usage: test-lead-merge-dependency.sh [<case>]   (merges, red, pending, missing, not-dependabot, foreign-commit, unverified, committer, local-commit, fake-bump, merge-extra, last-commit, no-close, rerun; exit 2 on another name)
# Cases: a Dependabot pull request with no acceptance block and no review merges with green checks and is refused with a red, pending or
# missing required check; a pull request that is not the Dependabot account (any other author, another bot, another type) is refused by the
# acceptance gate whatever its branch name, after the script read the author account from GitHub; a Dependabot branch carrying another author's commit is refused, as is a Dependabot commit whose signature GitHub does not verify; a re-run after the script's own
# bump commit still merges. Four holes are closed by one case each: a Dependabot commit whose committer is not web-flow (committer), HEAD content beyond
# the lines the script writes (local-commit, fake-bump, merge-extra: one content check before any push), a last listed commit that is not the head
# (last-commit), and a closing keyword in the Dependabot body that closes nothing (no-close).
set -uo pipefail
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ONLY="${1:-}"
case "$ONLY" in
  ''|merges|red|pending|missing|not-dependabot|foreign-commit|unverified|committer|local-commit|fake-bump|merge-extra|last-commit|no-close|rerun) ;;
  *) echo "unknown case: $ONLY (merges, red, pending, missing, not-dependabot, foreign-commit, unverified, committer, local-commit, fake-bump, merge-extra, last-commit, no-close, rerun)" >&2; exit 2 ;;
esac
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/lead-merge-dependency-test.XXXXXX")"
# shellcheck source=lib/lead-merge-fixture.sh
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"   # fake gh and claude on $BASE/bin, setup/run (defines SCRIPT)
export CLAUDE_CONFIG_DIR="$BASE/userclaude"; mkdir -p "$CLAUDE_CONFIG_DIR"

want() { [ -z "$ONLY" ] || [ "$ONLY" = "$1" ]; }
# a Dependabot style body: no acceptance markers at all
printf 'Bumps eslint from 9.1.0 to 9.2.0.\n\n- release notes\n' > "$BASE/dep.md"
DEP_ENV="FAKE_AUTHOR=dependabot[bot] FAKE_AUTHOR_TYPE=Bot"
# repo <name>: a fixture repo with no review comment on it; sets D
repo() { D="$(setup "$1")"; mkdir -p "$D/issues"; : > "$D/comments.keep"; echo '[]' > "$D/comments.json"; }
# commits <login>...: commits.tsv, one row per commit of the branch (oldest first) with the given authors
commits() {
  local d="$D" sha login out="" i=0
  for sha in $(git --git-dir="$d/origin.git" rev-list --reverse "main..${LM_BRANCH:-feat/x}"); do
    i=$((i + 1)); login="$(printf '%s\n' "$@" | sed -n "${i}p")"; login="${login:-dev}"
    out="$out$sha	$login	1	true	web-flow
"
  done
  printf '%s' "$out" > "$d/issues/commits.tsv"
}
merged() { grep -q 'pr merge 7 -R o/r --merge' "$D/log"; }
pushed() { [ -s "$D/pushes" ]; }
refused_dep() { [ "$1" -ne 0 ] && grep -qF "FAIL: dependency-update" "$D/out" && ! merged; }

if want merges; then
  repo merges; commits 'dependabot[bot]'
  RUN_ENV="$DEP_ENV" run "$D" "$BASE/dep.md"; rc=$?
  [ "$rc" -eq 0 ] && merged && [ "$(wc -l < "$D/pushes" | tr -d ' ')" -eq 1 ] && [ ! -e "$D/log.comment" ] && ! grep -qF 'issues/7/comments' "$D/log" \
    && ok "merges: Dependabot, no block, no review, green checks: merged, one push, no replay comment" || bad "merges (rc=$rc): $(tail -6 "$D/out")"
fi

if want red; then
  repo red; commits 'dependabot[bot]'
  RUN_ENV="$DEP_ENV" run "$D" "$BASE/dep.md" 1; rc=$?
  [ "$rc" -ne 0 ] && ! merged && grep -qF 'CI checks failed' "$D/out" \
    && ok "red: a red required check refuses, not merged" || bad "red (rc=$rc): $(tail -6 "$D/out")"
fi

if want pending; then
  repo pending; commits 'dependabot[bot]'
  RUN_ENV="$DEP_ENV FAKE_REQUIRED_ROW=ci\tpending\t1s\tu" run "$D" "$BASE/dep.md"; rc=$?
  refused_dep "$rc" && grep -qF 'not all green' "$D/out" \
    && ok "pending: a pending required check refuses, not merged" || bad "pending (rc=$rc): $(tail -6 "$D/out")"
fi

if want missing; then
  repo missing; commits 'dependabot[bot]'
  RUN_ENV="$DEP_ENV FAKE_PROTECTION=classic2 LEAD_MERGE_REQUIRED_POLL_MAX=2" run "$D" "$BASE/dep.md"; rc=$?
  [ "$rc" -ne 0 ] && ! merged && grep -qF 'never reported' "$D/out" \
    && ok "missing: a required check never listed refuses, not merged" || bad "missing (rc=$rc): $(tail -6 "$D/out")"
fi

if want not-dependabot; then
  LM_BRANCH="dependabot/npm/x"
  n=0
  for who in "dev|User" "renovate[bot]|Bot" "dependabot[bot]|User"; do
    n=$((n + 1)); repo "not-dep-$n"; commits "${who%%|*}"
    RUN_ENV="FAKE_AUTHOR=${who%%|*} FAKE_AUTHOR_TYPE=${who##*|}" run "$D" "$BASE/dep.md"; rc=$?
    [ "$rc" -ne 0 ] && grep -qF 'acceptance gate failed (rc=3)' "$D/out" && ! grep -qF 'dependency-update' "$D/out" && ! merged && ! pushed && grep -qF 'user.login' "$D/log" \
      && ok "not-dependabot: ${who%%|*} (${who##*|}) on a dependabot/ branch: refused by the acceptance gate after reading the author account, nothing pushed or merged" \
      || bad "not-dependabot $who (rc=$rc): $(tail -4 "$D/out")"
  done
  unset LM_BRANCH
fi

if want foreign-commit; then
  repo foreign-commit
  ( cd "$D/work" && echo more > g.txt && git add -A && git commit -qm 'feat: human edit' && git push -q origin feat/x ) >/dev/null 2>&1
  commits 'someone-else' 'dependabot[bot]'
  RUN_ENV="$DEP_ENV" run "$D" "$BASE/dep.md"; rc=$?
  first="$(sed -n 1p "$D/issues/commits.tsv" | cut -c1-7)"
  refused_dep "$rc" && grep -qF "$first" "$D/out" && ! pushed \
    && ok "foreign-commit: a commit by another author before the last Dependabot one refused, naming it; nothing pushed or merged" || bad "foreign-commit (rc=$rc): $(tail -6 "$D/out")"
fi

if want unverified; then
  repo unverified; commits 'dependabot[bot]'
  sed -i.bak '1s/true\(.\)web-flow$/false\1web-flow/' "$D/issues/commits.tsv"; rm -f "$D/issues/commits.tsv.bak"
  RUN_ENV="$DEP_ENV" run "$D" "$BASE/dep.md"; rc=$?
  first="$(sed -n 1p "$D/issues/commits.tsv" | cut -c1-7)"
  refused_dep "$rc" && grep -qF "$first" "$D/out" && grep -qF 'not verified' "$D/out" && ! pushed \
    && ok "unverified: a Dependabot commit with verification.verified false refused, naming it; nothing pushed or merged" || bad "unverified (rc=$rc): $(tail -6 "$D/out")"
fi

if want committer; then
  repo committer; commits 'dependabot[bot]'
  sed -i.bak '1s/web-flow$/mallory/' "$D/issues/commits.tsv"; rm -f "$D/issues/commits.tsv.bak"
  RUN_ENV="$DEP_ENV" run "$D" "$BASE/dep.md"; rc=$?
  first="$(sed -n 1p "$D/issues/commits.tsv" | cut -c1-7)"
  refused_dep "$rc" && grep -qF "$first" "$D/out" && grep -qF 'committer' "$D/out" && ! pushed \
    && ok "committer: a Dependabot commit whose committer is not web-flow refused, naming it; nothing pushed or merged" || bad "committer (rc=$rc): $(tail -6 "$D/out")"
fi

if want local-commit; then
  repo local-commit; commits 'dependabot[bot]'
  ( cd "$D/work" && echo more > g.txt && git add -A && git commit -qm 'feat: local only' ) >/dev/null 2>&1
  RUN_ENV="$DEP_ENV" run "$D" "$BASE/dep.md"; rc=$?
  refused_dep "$rc" && grep -qF 'g.txt' "$D/out" && ! pushed \
    && ok "local-commit: an unpushed local commit refused by the content check before any push, naming the file" || bad "local-commit (rc=$rc): $(tail -6 "$D/out")"
fi

if want fake-bump; then
  repo fake-bump
  ( cd "$D/work" && sed -i.bak 's/"version": "0.8.80"/"version": "0.8.81"/' .claude-plugin/plugin.json && rm -f .claude-plugin/*.bak \
      && echo "// sneaked" >> workflows/deliver-pipeline.js \
      && git add -A && git commit -qm 'chore: bump 0.8.81 (lead-merge)' && git push -q origin feat/x ) >/dev/null 2>&1
  commits 'dependabot[bot]' 'dev'
  RUN_ENV="$DEP_ENV" run "$D" "$BASE/dep.md"; rc=$?
  refused_dep "$rc" && grep -qF 'workflows/deliver-pipeline.js' "$D/out" && ! pushed \
    && ok "fake-bump: a bump commit changing more than the version lines refused, naming the file" || bad "fake-bump (rc=$rc): $(tail -6 "$D/out")"
fi

if want merge-extra; then
  repo merge-extra
  main_commit "$D" 0 base.txt x
  ( cd "$D/work" && git fetch -q origin && git merge -q --no-ff --no-commit origin/main && echo extra > x.txt && git add -A \
      && git commit -qm "Merge remote-tracking branch 'origin/main' into feat/x" && git push -q origin feat/x ) >/dev/null 2>&1
  commits 'dependabot[bot]' 'dev'
  RUN_ENV="$DEP_ENV" run "$D" "$BASE/dep.md"; rc=$?
  refused_dep "$rc" && grep -qF 'x.txt' "$D/out" && ! pushed \
    && ok "merge-extra: a base merge commit carrying an extra file refused, naming the file" || bad "merge-extra (rc=$rc): $(tail -6 "$D/out")"
fi

if want last-commit; then
  repo last-commit
  ( cd "$D/work" && echo more > g.txt && git add -A && git commit -qm 'feat: second' && git push -q origin feat/x ) >/dev/null 2>&1
  commits 'dependabot[bot]' 'dependabot[bot]'
  sed -i.bak '$d' "$D/issues/commits.tsv"; rm -f "$D/issues/commits.tsv.bak"
  RUN_ENV="$DEP_ENV" run "$D" "$BASE/dep.md"; rc=$?
  refused_dep "$rc" && grep -qF 'not its head' "$D/out" && ! pushed \
    && ok "last-commit: a last listed commit that is not the head refused; nothing pushed or merged" || bad "last-commit (rc=$rc): $(tail -6 "$D/out")"
fi

if want no-close; then
  repo no-close; commits 'dependabot[bot]'
  printf 'Closes #5\n\nBumps eslint from 9.1.0 to 9.2.0.\n' > "$BASE/dep-close.md"
  RUN_ENV="$DEP_ENV" run "$D" "$BASE/dep-close.md"; rc=$?
  [ "$rc" -eq 0 ] && merged && ! grep -qF 'issues/5' "$D/log" \
    && ok "no-close: a Dependabot body with a closing keyword merges and closes no issue" || bad "no-close (rc=$rc): $(tail -6 "$D/out")"
fi

if want rerun; then
  repo rerun
  ( cd "$D/work" && sed -i.bak 's/"version": "0.8.80"/"version": "0.8.81"/' .claude-plugin/plugin.json \
      && sed -i.bak "s/version: '0.8.80'/version: '0.8.81'/" workflows/deliver-pipeline.js && rm -f .claude-plugin/*.bak workflows/*.bak \
      && git add -A && git commit -qm 'chore: bump 0.8.81 (lead-merge)' && git push -q origin feat/x ) >/dev/null 2>&1
  commits 'dependabot[bot]' 'dev'
  RUN_ENV="$DEP_ENV" run "$D" "$BASE/dep.md"; rc=$?
  [ "$rc" -eq 0 ] && merged && ! pushed \
    && ok "rerun: the script's own bump commit after the Dependabot commit still merges" || bad "rerun (rc=$rc): $(tail -6 "$D/out")"
fi

echo "[lead-merge-dependency test] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
