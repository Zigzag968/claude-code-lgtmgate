#!/usr/bin/env bash
# Regression test for the README recount of scripts/lead-merge.sh (#677). Offline: the real lead-merge.sh runs on a throwaway repo whose
# main holds the real scripts/readme-recount.cjs (counts come from the GUARDS_TEST_COUNTS seam file, never from the real suites).
# Cases: (a) the README counts follow the counts file, in a recount commit before the bump touching README.md only; (b) review_own_commits_only
# accepts that commit from the reviewed head; (c) a README edit under another subject is refused; (d) a re-run adds no second recount
# commit; (e) a tree without scripts/readme-recount.cjs gets no recount commit and still merges.
set -uo pipefail
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/lead-merge-recount-test.XXXXXX")"
# shellcheck source=lib/lead-merge-fixture.sh
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"
. "$ROOT/scripts/lib/review-check.sh"

printf 'Closes #1\n<!-- acceptance:start -->\n- [x] a\n<!-- acceptance:end -->\n' > "$BASE/good.md"
LABELS=(scripts/run-flow-suite.cjs plugins/backlog/tests/ tests/templates/test-blocked-by-check.sh tests/hooks/test-Stop-supervise-runs.sh tests/hooks/test-deny-destructive-git.sh)
NEW=(10 20 3 4 5) # the counts the suites "report" now (total 42)
OLD=(10 19 3 4 5) # what the README states (total 41): main gained one case

readme_text() { # <counts...>
  local t=0 n; for n in "$@"; do t=$((t + n)); done
  printf '# T\n\n- %s offline test cases across 5 suites: `%s` (%s pipeline cases), `%s` (%s unit tests), `%s` (%s), `%s` (%s), `%s` (%s). Reproduce.\n' \
    "$t" "${LABELS[0]}" "$1" "${LABELS[1]}" "$2" "${LABELS[2]}" "$3" "${LABELS[3]}" "$4" "${LABELS[4]}" "$5"
}

fixture() { # <name> <with-script 0|1>: main gains README (stale counts) and, when asked, the recount script
  local d f
  d="$(setup "$1")"
  main_commit "$d" 0 g0.txt seed
  if [ "$2" = 1 ]; then
    mkdir -p "$d/other/scripts/lib"
    for f in scripts/readme-recount.cjs scripts/lib/count-tests.cjs scripts/lib/git-env.cjs; do cp "$ROOT/$f" "$d/other/$f"; done
    ( cd "$d/other" && git add -A && git commit -qm "main: recount script" && git push -q origin main ) >/dev/null 2>&1
  fi
  main_commit "$d" 0 README.md "$(readme_text "${OLD[@]}")"
  { printf '{'; local i sep=""; for i in 0 1 2 3 4; do printf '%s"%s":%s' "$sep" "${LABELS[$i]}" "${NEW[$i]}"; sep=","; done; printf '}\n'; } > "$d/counts.json"
  echo "$d"
}
subjects() { git --git-dir="$1/origin.git" log --first-parent --format=%s "$(head_of "$1")" | head -4; }

# (a) + (b) + (c)
D="$(fixture recount 1)"
PRE="$(head_of "$D")"; : > "$D/comments.keep"; review_at "$D" "$PRE"
RUN_ENV="GUARDS_TEST_COUNTS=$D/counts.json" run "$D" "$BASE/good.md"; rc=$?
NEWHEAD="$(head_of "$D")"
W="$BASE/inspect"; git clone -q "$D/origin.git" "$W" 2>/dev/null; git -C "$W" checkout -q "$NEWHEAD" 2>/dev/null
want="$(readme_text "${NEW[@]}")"
[ "$rc" -eq 0 ] && [ "$(cat "$W/README.md")" = "$want" ] && ok "a: README counts equal the counts file after the merge (total = sum)" || bad "a counts (rc=$rc): $(cat "$W/README.md") :: $(tail -5 "$D/out")"
[ "$(git -C "$W" log -1 --format=%s)" = "chore: bump 0.8.81 (lead-merge)" ] || [ "$(git -C "$W" log -1 --format=%s | cut -c1-12)" = "chore: bump " ] \
  && [ "$(git -C "$W" log -2 --format=%s | tail -1)" = "chore: recount README tests (lead-merge)" ] \
  && [ "$(git -C "$W" diff --name-only HEAD~2 HEAD~1)" = "README.md" ] \
  && ok "a: the bump is the head, the recount commit before it touches README.md only" || bad "a commits: $(git -C "$W" log -3 --format=%s)"
( cd "$W" && git fetch -q origin main 2>/dev/null; review_own_commits_only "$PRE" "$NEWHEAD" origin/main ); r=$?
[ "$r" -eq 0 ] && ok "b: review_own_commits_only accepts the recount commit from the reviewed head" || bad "b: rc=$r"

# (c) the same README edit under another subject is refused
( cd "$W" && export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t && git checkout -q -b other "$PRE" && git merge -q --no-edit origin/main >/dev/null 2>&1; printf '%s\n' "$want" > README.md && git add README.md && git commit -qm "docs: edit README" )
( cd "$W" && review_own_commits_only "$PRE" "$(git rev-parse HEAD)" origin/main ); r=$?
[ "$r" -eq 1 ] && ok "c: a README edit under another subject is refused" || bad "c: rc=$r"

# (d) a second run on the merged state adds no second recount commit
n1="$(git --git-dir="$D/origin.git" log --format=%s "$NEWHEAD" | grep -cxF 'chore: recount README tests (lead-merge)')"
RUN_ENV="GUARDS_TEST_COUNTS=$D/counts.json" run "$D" "$BASE/good.md"
n2="$(git --git-dir="$D/origin.git" log --format=%s "$(head_of "$D")" | grep -cxF 'chore: recount README tests (lead-merge)')"
[ "$n1" = 1 ] && [ "$n2" = 1 ] && ok "d: a re-run adds no second recount commit" || bad "d: before=$n1 after=$n2 :: $(tail -5 "$D/out")"

# (e) no recount script in the tree: no recount commit, the merge goes
D="$(fixture norecount 0)"
RUN_ENV="GUARDS_TEST_COUNTS=$D/counts.json" run "$D" "$BASE/good.md"; rc=$?
[ "$rc" -eq 0 ] && ! git --git-dir="$D/origin.git" log --format=%s "$(head_of "$D")" | grep -qF 'recount README' && grep -q 'pr merge 7 -R o/r --merge' "$D/log" \
  && ok "e: without scripts/readme-recount.cjs no recount commit and the merge goes" || bad "e (rc=$rc): $(tail -5 "$D/out")"

echo "[lead-merge-recount test] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
