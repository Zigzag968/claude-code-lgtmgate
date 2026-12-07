#!/usr/bin/env bash
# Regression test for lm_gate_parent_close of scripts/lib/merge-gates.sh (#656): the real lead-merge.sh against a throwaway repo and the
# fake `gh` of lib/lead-merge-fixture.sh, which serves the sub-issues of issue <n> from $d/issues/<n>.children. Offline.
# Cases: a closing keyword on a parent with another open child is refused (body or commit message); a `Refs` parent, the last open child,
# a parent with no open child and a parent whose only open child is its own pipeline follow-up merge; an unreadable list refuses, a 404
# is skipped.
set -uo pipefail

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

echo "[lead-merge-parent test] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
