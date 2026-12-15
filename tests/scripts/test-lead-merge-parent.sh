#!/usr/bin/env bash
# Regression test for lm_gate_parent_close of scripts/lib/merge-gates.sh (#656): the real lead-merge.sh against a throwaway repo and the
# fake `gh` of lib/lead-merge-fixture.sh, which serves the sub-issues of issue <n> from $d/issues/<n>.children. Offline.
# Cases: a closing keyword on a parent with another open child is refused (body or commit message); a `Refs` parent, the last open child,
# a parent with no open child and a parent whose only open child is its own pipeline follow-up merge; an unreadable list refuses, a 404
# is skipped. Plus (review round 1): a closing keyword outside the header on a non-default base is not counted as an exemption (the
# parent still refuses); an already-closed named issue is never refused even with an open sub-issue; a closing keyword outside the
# header on a non-default base closes nothing, so it is not gated at all (no wrongful refusal). Plus (review #817, finding 1): on a
# non-default base, an `owner/repo#N` (or full URL) header reference must not count as a real close either — step 8 itself only
# recognises `#N` there — so it neither exempts a named child nor is itself gated.
set -uo pipefail
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/lead-merge-parent-test.XXXXXX")"
# shellcheck source=lib/lead-merge-fixture.sh
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"   # fake gh and claude on $BASE/bin, setup/run (defines SCRIPT)
export CLAUDE_CONFIG_DIR="$BASE/userclaude"; mkdir -p "$CLAUDE_CONFIG_DIR"

# body <file> <first line>: a PR body whose acceptance block is fully checked
body() { printf '%s\n<!-- acceptance:start -->\n- [x] a\n<!-- acceptance:end -->\n' "$2" > "$1"; }
# kid <number> <state> [<body>]: one object of the sub-issues payload
kid() { printf '{"number":%s,"state":"%s","body":"%s"}' "$1" "$2" "${3:-}"; }
# repo <name>: a fixture repo with an issues folder; sets D
repo() { D="$(setup "$1")"; mkdir -p "$D/issues"; }
merged() { grep -q 'pr merge 7 -R o/r --merge' "$D/log"; }
refused() { # <rc> <text of the refusal>
  [ "$1" -ne 0 ] && grep -qF "FAIL: parent-close: $2" "$D/out" && ! merged && [ ! -s "$D/pushes" ]
}
closed() { grep -qF "api -X PATCH repos/o/r/issues/$1 " "$D/log"; }

body "$BASE/parent.md" 'Closes #11, Closes #10'
body "$BASE/child.md" 'Closes #11, Refs #10'
body "$BASE/only-child.md" 'Closes #11'
body "$BASE/only-parent.md" 'Closes #10'
# a closing keyword outside the header ("Fixes #N also") on a non-default base: GitHub never auto-closes it there (only the default
# branch triggers that) and the script itself only closes header refs, so it must count neither as a real close nor as an exemption.
printf 'Closes #10\n\n## What this ships\n- Fixes #11 as well\n<!-- acceptance:start -->\n- [x] a\n<!-- acceptance:end -->\n' \
  > "$BASE/nondefault-parent.md"
printf 'Refs #10\n\n## What this ships\n- Fixes #20 also\n<!-- acceptance:start -->\n- [x] a\n<!-- acceptance:end -->\n' \
  > "$BASE/nondefault-refs-only.md"
# an issue named with a closing keyword that is already closed: nothing would close it, so an open sub-issue of its own must not
# refuse the PR either.
printf 'Closes #11, Refs #10\n\n## What this ships\n- Also fixes #5 regression\n<!-- acceptance:start -->\n- [x] a\n<!-- acceptance:end -->\n' \
  > "$BASE/already-closed.md"
# review #817, finding 1: an `owner/repo#N` reference in the header, on a non-default base. GitHub never auto-closes it there (the
# default branch is required for any auto-close) and step 8 itself only recognises bare `#N`, so it must count neither as a real
# close (it must not exempt a named sibling) nor be gated itself (naming a parent nothing would really close).
body "$BASE/nondefault-url-covers.md" 'Closes #10, Closes o/r#11'
body "$BASE/nondefault-url-named.md" 'Closes #11, Closes o/r#10'
# non-default base: develop pushed from the same initial commit as main, so lead-merge.sh can fetch and merge it like any base.
push_develop() { ( cd "$D/work" && git push -q origin main:develop ) >/dev/null 2>&1; }

# a. a closing keyword on a parent that still has another open child
repo other-open
printf '[%s,%s]\n' "$(kid 11 open)" "$(kid 12 open)" > "$D/issues/10.children"
run "$D" "$BASE/parent.md"; rc=$?
refused "$rc" 'PR #7 closes #10, which still has open sub-issues: #12; write Refs #10 instead' \
  && ok "closing keyword on a parent with another open child: refused, nothing pushed or merged" || bad "parent with open child (rc=$rc): $(tail -4 "$D/out")"

# b. the child closed, the parent named Refs
repo refs-parent
printf '[%s,%s]\n' "$(kid 11 open)" "$(kid 12 open)" > "$D/issues/10.children"
run "$D" "$BASE/child.md"; rc=$?
[ "$rc" -eq 0 ] && merged && closed 11 && ! closed 10 \
  && ok "child closed, parent Refs: merges, no close call on the parent" || bad "Refs parent (rc=$rc): $(tail -4 "$D/out")"

# c. the last open child: the PR closes the child and the parent
repo last-child
printf '[%s,%s]\n' "$(kid 11 open)" "$(kid 12 closed)" > "$D/issues/10.children"
run "$D" "$BASE/parent.md"; rc=$?
[ "$rc" -eq 0 ] && merged && closed 10 && closed 11 \
  && ok "last open child: closing child and parent merges" || bad "last open child (rc=$rc): $(tail -4 "$D/out")"

# d. a parent with no open child
repo no-open-child
printf '[%s]\n' "$(kid 12 closed)" > "$D/issues/10.children"
run "$D" "$BASE/only-parent.md"; rc=$?
[ "$rc" -eq 0 ] && merged && ok "parent with no open child: merges" || bad "no open child (rc=$rc): $(tail -4 "$D/out")"

# e. the only open child is the parent's own pipeline follow-up
repo own-followup
printf '[%s]\n' "$(kid 12 open '<!-- pipeline-followup:issue-10:abc -->')" > "$D/issues/10.children"
run "$D" "$BASE/only-parent.md"; rc=$?
[ "$rc" -eq 0 ] && merged && ok "only open child is the parent's own pipeline follow-up: merges" || bad "own follow-up (rc=$rc): $(tail -4 "$D/out")"

# f. the closing keyword sits in a commit message of the PR, not in the body
repo commit-message
( cd "$D/work" && git commit -q --allow-empty -m 'chore: note' -m 'Closes #10' && git push -q origin feat/x ) >/dev/null 2>&1
printf '[%s]\n' "$(kid 12 open)" > "$D/issues/10.children"
run "$D" "$BASE/only-child.md"; rc=$?
refused "$rc" 'PR #7 closes #10, which still has open sub-issues: #12' \
  && ok "closing keyword on the parent in a commit message: refused" || bad "commit message (rc=$rc): $(tail -4 "$D/out")"

# g. the sub-issues cannot be read: refused; a number that does not exist is skipped
repo unreadable
: > "$D/issues/10.children.fail"
run "$D" "$BASE/only-parent.md"; rc=$?
refused "$rc" 'cannot read the sub-issues of #10' && ok "sub-issues read error (502): refused" || bad "502 (rc=$rc): $(tail -4 "$D/out")"
repo not-found
: > "$D/issues/10.children.404"
run "$D" "$BASE/only-parent.md"; rc=$?
[ "$rc" -eq 0 ] && merged && ok "no such issue (404): skipped, merges" || bad "404 (rc=$rc): $(tail -4 "$D/out")"

# h. a closing keyword outside the header, on a non-default base, must not exempt the parent it does not really close (review #817,
# finding 1): the parent still has an open child once the fictitious exemption is discounted
repo nondefault-exempt
push_develop
printf '[%s,%s]\n' "$(kid 11 open)" "$(kid 12 closed)" > "$D/issues/10.children"
RUN_ENV="FAKE_BASE=develop" run "$D" "$BASE/nondefault-parent.md"; rc=$?
refused "$rc" 'PR #7 closes #10, which still has open sub-issues: #11; write Refs #10 instead' \
  && ok "non-default base: a non-header keyword does not exempt the parent, still refused" \
  || bad "non-default base exemption (rc=$rc): $(tail -4 "$D/out")"

# i. an already-closed named issue is never refused, even with an open sub-issue of its own (review #817, finding 2)
repo already-closed
printf 'closed\n' > "$D/issues/5"
printf '[%s]\n' "$(kid 6 open)" > "$D/issues/5.children"
run "$D" "$BASE/already-closed.md"; rc=$?
[ "$rc" -eq 0 ] && merged && closed 11 && ok "already-closed named issue: never refused" \
  || bad "already-closed issue (rc=$rc): $(tail -4 "$D/out")"

# j. a closing keyword outside the header, on a non-default base, closes nothing there, so it is not gated at all: no wrongful
# refusal, and its sub-issues are never even read (a read failure there would refuse if the gate still checked it)
repo nondefault-no-close
push_develop
: > "$D/issues/20.children.fail"
RUN_ENV="FAKE_BASE=develop" run "$D" "$BASE/nondefault-refs-only.md"; rc=$?
[ "$rc" -eq 0 ] && merged && ok "non-default base: a non-header keyword closes nothing, not gated" \
  || bad "non-default base no-close (rc=$rc): $(tail -4 "$D/out")"

# k. on a non-default base, an `owner/repo#N` header reference must not count as a real close (review #817, finding 1): the parent
# named by the bare `#N` form stays uncovered and the PR is still refused
repo nondefault-url-covers
push_develop
printf '[%s]\n' "$(kid 11 open)" > "$D/issues/10.children"
RUN_ENV="FAKE_BASE=develop" run "$D" "$BASE/nondefault-url-covers.md"; rc=$?
refused "$rc" 'PR #7 closes #10, which still has open sub-issues: #11; write Refs #10 instead' \
  && ok "non-default base: owner/repo#N in the header does not exempt the parent, still refused" \
  || bad "non-default base url-form exemption (rc=$rc): $(tail -4 "$D/out")"

# l. mirror of k: the owner/repo#N form names a parent that nothing would really close there, so it must not be gated either; #10's
# own sub-issues are made unreadable to prove they are never even queried (a read failure there would otherwise refuse)
repo nondefault-url-named
push_develop
: > "$D/issues/10.children.fail"
RUN_ENV="FAKE_BASE=develop" run "$D" "$BASE/nondefault-url-named.md"; rc=$?
[ "$rc" -eq 0 ] && merged && ok "non-default base: owner/repo#N names a parent that is not gated, merges" \
  || bad "non-default base url-form mirror (rc=$rc): $(tail -4 "$D/out")"

echo "[lead-merge-parent test] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
