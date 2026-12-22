#!/usr/bin/env bash
# Merge preconditions of scripts/lead-merge.sh (#755): the verdict on the head, the link of a pull request to its issue, the frozen
# acceptance list. Every case runs the real script (scripts/lib/list-gates.sh, scripts/lib/list-check.cjs) against the fake gh of
# tests/scripts/lib/lead-merge-fixture.sh; the list comments are served per issue ($D/issues/<n>.comments).
# Usage: bash tests/scripts/test-lead-merge-list.sh [section]   sections: verdict verdict-not-ready verdict-attribution contract edited-newer absent
#   link-forced link-rule prefix-rule exception own-copy replay-keys carry fixture-box hollow-only slice build-line one-source published-branch engine-list. With a section name only that section runs, and the
#   run FAILS when the name matches no section (a typo can never read as green). Offline, bash 3.2 compatible.
# Trailer: [test-lead-merge-list] passed=<n> failed=<n>
set -u
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/lead-merge-list.XXXXXX")"
trap 'rm -rf "$BASE"' EXIT
export ROOT
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"
# shellcheck source=lib/lead-merge-fixture.sh
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"
export LM_BRANCH="" # the head branch of the fixture's pull request (tests/scripts/lib/lead-merge-fixture.sh): empty = feat/x
SEL="${1:-}"; RAN=0
sect() { [ -z "$SEL" ] || [ "$SEL" = "$1" ] || return 1; RAN=1; return 0; }

LC="$ROOT/scripts/lib/list-check.cjs"
GOOD_ITEMS='[{"id":1,"text":"the tests pass","humanGate":false,"expectedExit":0,"type":"change","command":"bash t.sh"},{"id":2,"text":"Alex confirms the wording","humanGate":true}]'
BAD_ITEMS='[{"id":1,"text":"the tests pass","humanGate":false,"expectedExit":0,"type":"change"},{"id":2,"text":"Alex confirms the wording","humanGate":true}]'
BOX1='- [x] <!-- ac:1 --> **ac:1** the tests pass'
BOX2='- [x] <!-- ac:2 --> **ac:2** [human-gate] Alex confirms the wording'

mklist() { # <out> <issue> <version> <items-json> [expectedBranchName|-] [created_at] [updated_at]: one page holding one list comment
  python3 - "$@" <<'PY'
import json, sys
out, issue, version, items = sys.argv[1], sys.argv[2], sys.argv[3], json.loads(sys.argv[4])
branch = sys.argv[5] if len(sys.argv) > 5 and sys.argv[5] != "-" else None
created = sys.argv[6] if len(sys.argv) > 6 else "2025-12-31T00:00:00Z"
updated = sys.argv[7] if len(sys.argv) > 7 else created
data = {"version": int(version)}
if branch:
    data["expectedBranchName"] = branch
data.update({"items": items, "reasons": [], "diff": {"kept": [], "changed": [], "added": []}})
body = "<!-- pipeline-frozen-list:issue-%s v=%s -->\nAgent note: the list.\n\n```json\n%s\n```\n" % (issue, version, json.dumps(data))
json.dump([{"id": int(version) * 100, "created_at": created, "updated_at": updated, "author_association": "OWNER", "body": body}], open(out, "w"))
PY
}
mkbody() { # <file> <closes-issue|-> <box-line>...: a PR body with an acceptance block
  local f="$1" cl="$2"; shift 2
  { [ "$cl" = - ] || printf 'Closes #%s\n\n' "$cl"; printf '## Acceptance checklist\n<!-- acceptance:start -->\n'; printf '%s\n' "$@"; printf '<!-- acceptance:end -->\n'; } > "$f"
}
# lrun <name> <branch> <body-file> [<issue-9 comments file>]: a PR from <branch> through the real script; sets D and rc
lrun() {
  LM_BRANCH="$2"; D="$(setup "$1")"; mkdir -p "$D/issues"
  # the command of the list's `change` box (#756): present on the branch, absent from main
  ( cd "$D/work" && echo 'exit 0' > t.sh && git add -A && git commit -qm "test: t.sh" && git push -q origin "${LM_BRANCH:-feat/x}" ) >/dev/null 2>&1
  [ -z "${4:-}" ] || cp "$4" "$D/issues/9.comments"
  run "$D" "$3"; rc=$?
  LM_BRANCH=""
}
refused() { # <label> <reason-substring>: the run refused with a `FAIL: list-check` line, before any push, check or merge, no body rewrite
  [ "$rc" -ne 0 ] && grep -qF 'FAIL: list-check' "$D/out" && grep -qF -- "$2" "$D/out" && [ ! -s "$D/pushes" ] \
    && ! grep -qE 'pr merge|pr checks|PATCH repos/o/r/pulls' "$D/log" && ok "$1" || bad "$1 (rc=$rc): $(tail -4 "$D/out")"
}
merged() { # <label>
  [ "$rc" -eq 0 ] && grep -q 'pr merge' "$D/log" && ok "$1" || bad "$1 (rc=$rc): $(tail -4 "$D/out")"
}
mkbody "$BASE/plain.md" - '- [x] a'
mkbody "$BASE/linked.md" 9 "$BOX1" "$BOX2"
mklist "$BASE/good1.json" 9 1 "$GOOD_ITEMS"
mklist "$BASE/bad1.json" 9 1 "$BAD_ITEMS"

if sect verdict; then
  LM_BRANCH=""; D="$(setup v-changes)"; H="$(head_of "$D")"
  printf '[{"id":1,"created_at":"2026-01-01T00:00:00Z","author_association":"OWNER","body":"<!-- pipeline-review-round pr=7 sha=%s -->\\nLGTM\\nok"}][{"id":2,"created_at":"2026-01-02T00:00:00Z","author_association":"OWNER","body":"<!-- pipeline-review-round pr=7 sha=%s -->\\nREQUIRED_CHANGES\\nfix it"}]\n' "$H" "$H" > "$D/comments.json"; : > "$D/comments.keep"
  run "$D" "$BASE/plain.md"; rc=$?
  refused "verdict: REQUIRED_CHANGES posted after an older LGTM refuses" "'changes', not LGTM"
  D="$(setup v-regression)"; H="$(head_of "$D")"
  printf '[{"id":1,"created_at":"2026-01-01T00:00:00Z","author_association":"OWNER","body":"<!-- pipeline-review-round pr=7 sha=%s -->\\nREGRESSION_DETECTED\\nboom"}]\n' "$H" > "$D/comments.json"; : > "$D/comments.keep"
  run "$D" "$BASE/plain.md"; rc=$?
  refused "verdict: REGRESSION_DETECTED refuses" "'regression', not LGTM"
  D="$(setup v-unknown)"; H="$(head_of "$D")"
  printf '[{"id":1,"created_at":"2026-01-01T00:00:00Z","author_association":"OWNER","body":"<!-- pipeline-review-round pr=7 sha=%s -->\\nlooks fine to me\\nok"}]\n' "$H" > "$D/comments.json"; : > "$D/comments.keep"
  run "$D" "$BASE/plain.md"; rc=$?
  refused "verdict: a first line that names no verdict refuses" "'unknown', not LGTM"
  D="$(setup v-lgtm)"; run "$D" "$BASE/plain.md"; rc=$?
  merged "verdict: a fresh LGTM on the head passes"
  D="$(setup v-ready)"; H="$(head_of "$D")"
  printf '[{"id":1,"created_at":"2026-01-01T00:00:00Z","author_association":"OWNER","body":"<!-- pipeline-review-round pr=7 sha=%s -->\\n\\n✅ **Ready to merge** (re-attested on the squashed head)\\nsame tree"}]\n' "$H" > "$D/comments.json"; : > "$D/comments.keep"
  run "$D" "$BASE/plain.md"; rc=$?
  merged "verdict: the squash note first line (Ready to merge) reads as LGTM"
  # the tick state of the body never enters the verdict: a comments list with LGTM reads lgtm whatever the body holds
  # shellcheck source=../../scripts/lib/review-check.sh
  . "$ROOT/scripts/lib/review-check.sh"
  review_at "$BASE" "$(head_of "$D")"; got="$(review_verdict_state 7 < "$BASE/comments.json" 2>&1)"
  case "$got" in "lgtm "*) ok "review_verdict_state prints lgtm for an LGTM whatever the body ticks" ;; *) bad "review_verdict_state ($got)" ;; esac
fi

if sect verdict-not-ready; then
  vcase() { # <name> <first line of the review>: a review whose first line is <first line>, run through the real script
    D="$(setup "$1")"; H="$(head_of "$D")"
    python3 - "$D/comments.json" "$H" "$2" <<'PY'
import json, sys
body = "<!-- pipeline-review-round pr=7 sha=%s -->\n%s\nok" % (sys.argv[2], sys.argv[3])
json.dump([{"id": 1, "created_at": "2026-01-01T00:00:00Z", "author_association": "OWNER", "body": body}], open(sys.argv[1], "w"))
PY
    : > "$D/comments.keep"; run "$D" "$BASE/plain.md"; rc=$?
  }
  LM_BRANCH=""
  vcase vn-notready "Not ready to merge"
  refused "verdict-not-ready: 'Not ready to merge' refuses as unknown" "'unknown', not LGTM"
  vcase vn-notlgtm "Not LGTM"
  refused "verdict-not-ready: 'Not LGTM' refuses as unknown" "'unknown', not LGTM"
  vcase vn-notready2 "Not ready to merge: fix the tests"
  refused "verdict-not-ready: 'Not ready to merge: fix the tests' refuses as unknown" "'unknown', not LGTM"
  vcase vn-control "**Ready to merge** (re-attested)"
  merged "verdict-not-ready: control, '**Ready to merge** (re-attested)' still merges"
fi

if sect verdict-attribution; then
  acase() { # <name> <line>...: a review whose lines after the marker are <line>..., run through the real script
    local name="$1"; shift
    D="$(setup "$name")"; H="$(head_of "$D")"
    python3 - "$D/comments.json" "$H" "$@" <<'PY'
import json, sys
body = "\n".join(["<!-- pipeline-review-round pr=7 sha=%s -->" % sys.argv[2]] + sys.argv[3:])
json.dump([{"id": 1, "created_at": "2026-01-01T00:00:00Z", "author_association": "OWNER", "body": body}], open(sys.argv[1], "w"))
PY
    : > "$D/comments.keep"; run "$D" "$BASE/plain.md"; rc=$?
  }
  LM_BRANCH=""
  NOTE='Agent note (not decided by the owner): review stage of the delivery pipeline.'
  SHORT='Agent note (not decided by the owner)'
  READY='✅ **Ready to merge**'
  CHANGES='⚠️ **Changes requested**'
  acase va-issue "$NOTE" "" "$READY"
  merged "verdict-attribution: the attribution layout of the issue merges"
  acase va-short "$SHORT" "" "$READY"
  merged "verdict-attribution: the short attribution layout merges"
  acase va-decorated '> **Lead note** (not decided by the owner)' '_Agent note_: x' '### Agent note' '- Lead note: y' '`agent note` z' "" "$READY"
  merged "verdict-attribution: several decorated attribution lines are skipped"
  acase va-changes "$NOTE" "" "$CHANGES"
  refused "verdict-attribution: an attributed 'Changes requested' refuses" "'changes', not LGTM"
  acase va-note-changes 'Agent note: changes requested' "" 'LGTM'
  refused "verdict-attribution: 'changes requested' in a skipped line blocks a later LGTM" "'changes', not LGTM"
  acase va-note-required 'Lead note: required_changes' "" 'Ready to merge'
  refused "verdict-attribution: 'required_changes' in a skipped line blocks a later Ready to merge" "'changes', not LGTM"
  acase va-note-regression "$SHORT" 'Lead note: regression_detected' "" 'LGTM'
  refused "verdict-attribution: 'regression_detected' in a second note blocks a later LGTM" "'regression', not LGTM"
  acase va-alone "$SHORT"
  refused "verdict-attribution: a note alone refuses as unknown" "'unknown', not LGTM"
  acase va-inside 'Agent note: ready to merge, LGTM'
  refused "verdict-attribution: an LGTM inside an attribution line never counts" "'unknown', not LGTM"
  acase va-notes 'Agent notes: x' "" 'LGTM'
  refused "verdict-attribution: 'Agent notes' is not an attribution line" "'unknown', not LGTM"
  acase va-notready "$SHORT" "" 'Not ready to merge'
  refused "verdict-attribution: a note then 'Not ready to merge' refuses" "'unknown', not LGTM"
  # the latest marker decides: an older LGTM never outlives a newer attributed refusal
  D="$(setup va-latest)"; H="$(head_of "$D")"
  python3 - "$D/comments.json" "$H" "$SHORT" "$CHANGES" <<'PY'
import json, sys
marker = "<!-- pipeline-review-round pr=7 sha=%s -->" % sys.argv[2]
bodies = [marker + "\nLGTM", "\n".join([marker, sys.argv[3], "", sys.argv[4]])]
json.dump([{"id": i, "created_at": "2026-01-0%dT00:00:00Z" % i, "author_association": "OWNER", "body": b} for i, b in enumerate(bodies, 1)], open(sys.argv[1], "w"))
PY
  : > "$D/comments.keep"; run "$D" "$BASE/plain.md"; rc=$?
  refused "verdict-attribution: a newer attributed 'Changes requested' wins over an older LGTM" "'changes', not LGTM"
  # the marker must stay the first line: a note above it makes the comment no review at all
  # shellcheck source=../../scripts/lib/review-check.sh
  . "$ROOT/scripts/lib/review-check.sh"
  got="$(printf '[{"author_association":"OWNER","body":"%s\\n<!-- pipeline-review-round pr=7 sha=%s -->\\nLGTM"}]\n' "$SHORT" "$H" | review_verdict_state 7 2>&1)"
  [ "$got" = none ] && ok "verdict-attribution: a note above the marker reads none" || bad "verdict-attribution: note above the marker ($got)"
fi

if sect contract; then
  # contract_case <name> <items-json> <reason-substring>
  contract_case() {
    mklist "$BASE/c-$1.json" 9 1 "$2"
    lrun "c-$1" features/issue-9 "$BASE/linked.md" "$BASE/c-$1.json"
    refused "contract: $1" "$3"
  }
  contract_case no-command '[{"id":1,"text":"the tests pass","humanGate":false,"expectedExit":0,"type":"change"},{"id":2,"text":"Alex confirms the wording","humanGate":true}]' "item 1: lacks a command"
  contract_case no-exit '[{"id":1,"text":"the tests pass","humanGate":false,"type":"change","command":"bash t.sh"},{"id":2,"text":"Alex confirms the wording","humanGate":true}]' "item 1: lacks a written expected exit code"
  contract_case no-type '[{"id":1,"text":"the tests pass","humanGate":false,"expectedExit":0,"command":"bash t.sh"},{"id":2,"text":"Alex confirms the wording","humanGate":true}]' "item 1: lacks a type"
  contract_case hidden-exit '[{"id":1,"text":"the tests pass","humanGate":false,"expectedExit":0,"type":"change","command":"bash t.sh; exit 0"},{"id":2,"text":"Alex confirms the wording","humanGate":true}]' "item 1: the command hides its exit code"
  contract_case placeholder '[{"id":1,"text":"the tests pass","humanGate":false,"expectedExit":0,"type":"change","command":"bash <test-file>"},{"id":2,"text":"Alex confirms the wording","humanGate":true}]' "item 1: the command is not literal"
  contract_case pipe-nonzero '[{"id":1,"text":"the tests pass","humanGate":false,"expectedExit":2,"type":"change","command":"(echo x; exit 2) 2>&1 | command grep -F x"},{"id":2,"text":"Alex confirms the wording","humanGate":true}]' "item 1: the command pipes into another command and expects a non-zero exit"
  contract_case mktemp-bare '[{"id":1,"text":"the tests pass","humanGate":false,"expectedExit":0,"type":"change","command":"f=$(mktemp) && test -n \"$f\""},{"id":2,"text":"Alex confirms the wording","humanGate":true}]' "item 1: the command calls mktemp with no path under \$TMPDIR"
  # a resumed run: a list published before the contract fields existed (text and gate only) is refused, each box named
  contract_case resumed '[{"id":1,"text":"the tests pass","humanGate":false},{"id":2,"text":"the guards pass","humanGate":false},{"id":3,"text":"Alex confirms the wording","humanGate":true}]' "item 2: lacks a command"
  lrun c-good features/issue-9 "$BASE/linked.md" "$BASE/good1.json"
  merged "contract: a conforming list passes"
fi

if sect edited-newer; then
  mklist "$BASE/e-edited.json" 9 1 "$GOOD_ITEMS" - 2025-12-31T00:00:00Z 2025-12-31T05:00:00Z
  lrun e-edited features/issue-9 "$BASE/linked.md" "$BASE/e-edited.json"
  refused "edited-newer: a list edited after its publication refuses" "edited after its publication"
  mklist "$BASE/e-newer.json" 9 1 "$GOOD_ITEMS" - 2026-02-01T00:00:00Z
  lrun e-newer features/issue-9 "$BASE/linked.md" "$BASE/e-newer.json"
  refused "edited-newer: a list newer than the last LGTM refuses" "newer than the last LGTM"
  [ ! -s "$D/pushes" ] && ! grep -qE 'pr checks|pr merge' "$D/log" && ok "edited-newer: before any push or check call" || bad "edited-newer: a push or a check call happened"
fi

if sect absent; then
  lrun a-none features/issue-9 "$BASE/linked.md"
  refused "absent: a linked pull request with no list refuses" "no published frozen acceptance list"
  mklist "$BASE/a-v1.json" 9 1 "$BAD_ITEMS"; mklist "$BASE/a-v2.json" 9 2 "$GOOD_ITEMS"
  cat "$BASE/a-v1.json" "$BASE/a-v2.json" > "$BASE/a-both.json"
  lrun a-v2 features/issue-9 "$BASE/linked.md" "$BASE/a-both.json"
  merged "absent: the highest version wins (v2 conforming over a non-conforming v1)"
  cat "$BASE/a-v2.json" "$BASE/a-v1.json" > "$BASE/a-both-rev.json"
  lrun a-v2-first features/issue-9 "$BASE/linked.md" "$BASE/a-both-rev.json"
  merged "absent: the highest version wins whatever the comment order"
  mklist "$BASE/a-v3.json" 9 3 "$BAD_ITEMS"
  cat "$BASE/a-both.json" "$BASE/a-v3.json" > "$BASE/a-v3-last.json"
  lrun a-v3 features/issue-9 "$BASE/linked.md" "$BASE/a-v3-last.json"
  refused "absent: a newer non-conforming v3 wins over a conforming v2" "item 1: lacks a command"
  mklist "$BASE/a-dup2.json" 9 1 "$GOOD_ITEMS" - 2025-12-31T00:00:01Z
  cat "$BASE/good1.json" "$BASE/a-dup2.json" > "$BASE/a-dup.json"
  lrun a-dup features/issue-9 "$BASE/linked.md" "$BASE/a-dup.json"
  refused "absent: two comments at the highest version refuse" "two frozen-list comments"
fi

if sect link-forced; then
  mklist "$BASE/f-bad.json" 9 1 "$BAD_ITEMS" custom/x
  lrun f-forced custom/x "$BASE/linked.md" "$BASE/f-bad.json"
  refused "link-forced: a forced branch recorded in the list links, so the list check applies" "item 1: lacks a command"
  mklist "$BASE/f-good.json" 9 1 "$GOOD_ITEMS" custom/x
  lrun f-forced-ok custom/x "$BASE/linked.md" "$BASE/f-good.json"
  merged "link-forced: a forced branch with a conforming list merges"
  # the verdict applies to it as it does to every pull request
  LM_BRANCH=custom/x; D="$(setup f-verdict)"; mkdir -p "$D/issues"; cp "$BASE/f-good.json" "$D/issues/9.comments"; H="$(head_of "$D")"
  printf '[{"id":1,"created_at":"2026-01-01T00:00:00Z","author_association":"OWNER","body":"<!-- pipeline-review-round pr=7 sha=%s -->\\nREQUIRED_CHANGES\\nfix it"}]\n' "$H" > "$D/comments.json"; : > "$D/comments.keep"
  run "$D" "$BASE/linked.md"; rc=$?; LM_BRANCH=""
  refused "link-forced: the verdict applies to a forced-branch pull request" "'changes', not LGTM"
  mklist "$BASE/f-other.json" 9 1 "$BAD_ITEMS" other/y
  lrun f-other custom/x "$BASE/linked.md" "$BASE/f-other.json"
  merged "link-forced: a list recording another branch does not link: the pull request merges as before"
  # a branch such as issue-75 is the canonical branch of issue 75, never of issue 755
  got="$(node "$LC" link features/issue-75 features/)"; [ "$got" = "linked 75" ] && ok "link-forced: features/issue-75 links to 75" || bad "link-forced: issue-75 ($got)"
  got="$(node "$LC" link features/issue-755 features/)"; [ "$got" = "linked 755" ] && ok "link-forced: features/issue-755 links to 755" || bad "link-forced: issue-755 ($got)"
  lrun f-75 features/issue-75 "$BASE/linked.md"
  refused "link-forced: a PR from issue-75 naming #755 is judged on issue 75" "issue #75 has no published"
  ! grep -qF 'issue #755' "$D/out" && ok "link-forced: issue 755 is never read for it" || bad "link-forced: issue 755 named"
fi

if sect link-rule; then
  for b in features/issue-755-x features/issue-0755 features/Issue-755 feature/issue-755 features/issue-; do
    got="$(node "$LC" link "$b" features/)"; [ "$got" = unlinked ] && ok "link-rule: $b is not linked" || bad "link-rule: $b ($got)"
  done
  lrun r-canon features/issue-9 "$BASE/linked.md"
  refused "link-rule: features/issue-9 with no valid list refuses" "no published frozen acceptance list"
  printf 'Closes #9\n\nthe block was lost\n' > "$BASE/noblock.md"
  lrun r-noblock features/issue-9 "$BASE/noblock.md"
  [ "$rc" -ne 0 ] && ! grep -qE 'pr merge|pr checks' "$D/log" && [ ! -s "$D/pushes" ] && ok "link-rule: a linked PR whose body lost its block is refused" || bad "link-rule: no block (rc=$rc)"
  lrun r-unlinked feat/x "$BASE/linked.md" "$BASE/bad1.json"
  merged "link-rule: an unlinked branch merges as before, even naming an issue whose list is bad"
  lrun r-blockalone custom/x "$BASE/linked.md" "$BASE/bad1.json"
  merged "link-rule: a block alone (no recorded branch) does not link"
fi

if sect prefix-rule; then
  # prun <name> <head branch> <base: main|dev> <config on main|-> <config on dev|-> (#862): the branch prefixes of lm_prefixes. The fake remote
  # gets the config files on the branches named; the base of the pull request is <base>.
  prun() {
    LM_BRANCH="$2"; D="$(setup "$1")"; mkdir -p "$D/issues"
    ( cd "$D/work" && echo 'exit 0' > t.sh && git add -A && git commit -qm "test: t.sh" && git push -q origin "$2" \
      && git checkout -q main && mkdir -p .claude \
      && { [ "$4" = - ] || { printf '%s\n' "$4" > .claude/pipeline.config.json && git add -A && git commit -qm "chore: main config" && git push -q origin main; }; } \
      && git checkout -q -b dev main \
      && { [ "$5" = - ] || { printf '%s\n' "$5" > .claude/pipeline.config.json && git add -A && git commit -qm "chore: dev config"; }; } \
      && git push -q origin dev && git checkout -q "$2" ) >/dev/null 2>&1
    RUN_ENV="FAKE_BASE=$3" run "$D" "$BASE/linked.md"; rc=$?
    LM_BRANCH=""
  }
  XCFG='{"branchPrefix":"x/"}'
  prun p-dev-x x/issue-9 dev - "$XCFG"
  refused "prefix-rule: config only on a non-default base: its prefix x/issue-9 links" "no published frozen acceptance list"
  prun p-dev-feat features/issue-9 dev - "$XCFG"
  refused "prefix-rule: config only on a non-default base: features/issue-9 still links (default prefix)" "no published frozen acceptance list"
  prun p-dev-other other/issue-9 dev - "$XCFG"
  merged "prefix-rule: config only on a non-default base: other/issue-9 stays unlinked"
  prun p-main-feat features/issue-9 main - -
  refused "prefix-rule: no config on either branch: features/issue-9 links" "no published frozen acceptance list"
  prun p-main-x x/issue-9 main - -
  merged "prefix-rule: no config on either branch: x/issue-9 merges unlinked"
  prun p-noprefix features/issue-9 main '{"x":1}' -
  refused "prefix-rule: a config with no branchPrefix links features/issue-9" "no published frozen acceptance list"
  prun p-both-x x/issue-9 dev '{"branchPrefix":"d/"}' "$XCFG"
  refused "prefix-rule: config on both branches: the base prefix links" "no published frozen acceptance list"
  prun p-both-d d/issue-9 dev '{"branchPrefix":"d/"}' "$XCFG"
  refused "prefix-rule: config on both branches: the default prefix links" "no published frozen acceptance list"
fi

if sect exception; then
  mkbody "$BASE/exc.md" 9 "$BOX1" "$BOX2" '- [x] exception: skip the lint pass — needs a config migration — #9'
  lrun x-none features/issue-9 "$BASE/exc.md"
  refused "exception: an exception line on a linked PR with no list still refuses" "no published frozen acceptance list"
  lrun x-bad features/issue-9 "$BASE/exc.md" "$BASE/bad1.json"
  refused "exception: an exception line does not dispense a non-conforming list" "item 1: lacks a command"
fi

if sect own-copy; then
  lrun o-ok features/issue-9 "$BASE/linked.md" "$BASE/good1.json"
  merged "own-copy: a linked PR with a published list, a fresh LGTM and every box ticked reaches the merge"
  grep -q 'PATCH repos/o/r/pulls' "$D/log" && grep -qF 'proof replay green' "$D/out" && grep -qF 'pipeline-proof-replay pr=7' "$D/log.comment" \
    && ok "own-copy: the linked PR is replayed, its block rewritten and the replay comment posted before the merge" || bad "own-copy: no body PATCH, replay or comment: $(tail -4 "$D/out")"
  mkbody "$BASE/gate-open.md" 9 "$BOX1" '- [ ] <!-- ac:2 --> **ac:2** [human-gate] Alex confirms the wording'
  lrun o-gate features/issue-9 "$BASE/gate-open.md" "$BASE/good1.json"
  [ "$rc" -ne 0 ] && ! grep -q 'pr merge' "$D/log" && ok "own-copy: an unticked human gate refuses" || bad "own-copy: unticked gate (rc=$rc)"
  mkbody "$BASE/gate-text.md" 9 "$BOX1" '- [x] <!-- ac:2 --> **ac:2** [human-gate] Alex confirms something else'
  lrun o-gate-text features/issue-9 "$BASE/gate-text.md" "$BASE/good1.json"
  refused "own-copy: a ticked gate whose text differs from the list counts as unticked" "human gate ac:2 is not ticked"
fi

if sect replay-keys; then
  CFG="$ROOT/.claude/pipeline.config.json"
  node -e '
const c = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))
const errors = []
if (typeof c.replayPrepare !== "string" || !c.replayPrepare.includes("npm ci") || !c.replayPrepare.includes("ruff==")) errors.push("replayPrepare")
if (!Array.isArray(c.testPaths) || c.testPaths.length === 0 || !c.testPaths.every((p) => typeof p === "string" && p !== "")) errors.push("testPaths")
if (!Number.isInteger(c.replayTimeout) || c.replayTimeout < 600) errors.push("replayTimeout")
if (errors.length) { console.log("bad keys: " + errors.join(", ")); process.exit(1) }
' "$CFG" > "$BASE/rk.out" 2>&1 && ok "replay-keys: replayPrepare (npm ci, pinned ruff), testPaths and replayTimeout >= 600 are set" || bad "replay-keys: $(cat "$BASE/rk.out")"
fi

if sect carry; then
  cat > "$BASE/carry.js" <<'JS'
const lc = require(process.argv[2])
const e = lc.loadEngine()
const base = { id: 1, text: 'a', humanGate: false, expectedExit: 0, type: 'change', command: 'c' }
const variants = { id: { ...base, id: 2 }, text: { ...base, text: 'b' }, command: { ...base, command: 'd' }, expectedExit: { ...base, expectedExit: 1 }, type: { ...base, type: 'non-regression' }, humanGate: { ...base, humanGate: true } }
const errors = []
const same = e.diffFrozenList({ version: 1, items: [base] }, [{ ...base }], [])
if (same.kept.length !== 1 || same.changed.length !== 0) errors.push('an identical box must be kept')
for (const [field, item] of Object.entries(variants)) {
  const d = e.diffFrozenList({ version: 1, items: [base] }, [item], [])
  if (d.changed.length !== 1 || d.kept.length !== 0) errors.push(`a change of ${field} must count as a modified box`)
}
const list = { items: [{ id: 1, text: 'g', humanGate: true }, { id: 2, text: 'h', humanGate: true }] }
const box = (id, text, ticked) => ({ id, text, humanGate: true, ticked })
const missed = (boxes) => lc.humanGateCarry(list, boxes).join(',')
if (missed([box(1, 'g', true), box(2, 'h', true)]) !== '') errors.push('equal id and text, ticked: carried')
if (missed([box(1, 'g', true), box(2, 'h', false)]) !== '2') errors.push('unticked: not carried')
if (missed([box(1, 'g', true), box(2, 'other', true)]) !== '2') errors.push('same id, other text: not carried')
if (missed([box(1, 'g', true), box(3, 'h', true)]) !== '2') errors.push('same text, other id: not carried')
if (errors.length) { console.log(errors.join('; ')); process.exit(1) }
JS
  node "$BASE/carry.js" "$LC" > "$BASE/carry.out" 2>&1 && ok "carry: id, text, command, expected exit, type and gate each change a box; a gate tick needs the same id and text" || bad "carry: $(cat "$BASE/carry.out")"
fi

if sect fixture-box; then
  mkdir -p "$BASE/fx"
  R2='{"issueType":"bug","paths":["workflows/"],"fixtureDir":"fixtures/incidents"}'
  FXTEXT="$(node -e 'const e=require(process.argv[1]).loadEngine();process.stdout.write(e.r2ItemTextFor(JSON.parse(process.argv[2]),"bug",9,["workflows/x.js"]))' "$LC" "$R2")"
  FXITEMS="$(python3 -c 'import json,sys; print(json.dumps([{"id":1,"text":"the tests pass","humanGate":False,"expectedExit":0,"type":"change","command":"bash t.sh"},{"id":2,"text":sys.argv[1],"humanGate":False,"expectedExit":0,"type":"change"}]))' "$FXTEXT")"
  mklist "$BASE/fx/list.json" 9 1 "$FXITEMS"
  printf '%s\n' "$BOX1" "- [x] <!-- ac:2 --> **ac:2** $FXTEXT" > "$BASE/fx/block.txt"
  node "$LC" verify 9 "$BASE/fx/list.json" 2026-01-01T00:00:00Z "$BASE/fx/block.txt" "$R2" > "$BASE/fx/out" 2>&1; rc=$?
  [ "$rc" -eq 0 ] && ok "fixture-box: the last box with no command and the r2 text is exempt" || bad "fixture-box exempt (rc=$rc): $(cat "$BASE/fx/out")"
  node "$LC" verify 9 "$BASE/fx/list.json" 2026-01-01T00:00:00Z "$BASE/fx/block.txt" null > "$BASE/fx/out" 2>&1; rc=$?
  [ "$rc" -eq 1 ] && grep -qF 'item 2: lacks a command' "$BASE/fx/out" && ok "fixture-box: without an r2 scope the same box is refused" || bad "fixture-box no scope (rc=$rc): $(cat "$BASE/fx/out")"
  mklist "$BASE/fx/other.json" 9 1 '[{"id":1,"text":"the tests pass","humanGate":false,"expectedExit":0,"type":"change","command":"bash t.sh"},{"id":2,"text":"some other box","humanGate":false,"expectedExit":0,"type":"change"}]'
  printf '%s\n' "$BOX1" '- [x] <!-- ac:2 --> **ac:2** some other box' > "$BASE/fx/block2.txt"
  node "$LC" verify 9 "$BASE/fx/other.json" 2026-01-01T00:00:00Z "$BASE/fx/block2.txt" "$R2" > "$BASE/fx/out" 2>&1; rc=$?
  [ "$rc" -eq 1 ] && grep -qF 'item 2: lacks a command' "$BASE/fx/out" && ok "fixture-box: any other command-less box is refused" || bad "fixture-box other (rc=$rc): $(cat "$BASE/fx/out")"
  mklist "$BASE/fx/first.json" 9 1 "$(python3 -c 'import json,sys; print(json.dumps([{"id":1,"text":sys.argv[1],"humanGate":False,"expectedExit":0,"type":"change"},{"id":2,"text":"the tests pass","humanGate":False,"expectedExit":0,"type":"change","command":"bash t.sh"}]))' "$FXTEXT")"
  printf '%s\n' "- [x] <!-- ac:1 --> **ac:1** $FXTEXT" '- [x] <!-- ac:2 --> **ac:2** the tests pass' > "$BASE/fx/block3.txt"
  node "$LC" verify 9 "$BASE/fx/first.json" 2026-01-01T00:00:00Z "$BASE/fx/block3.txt" "$R2" > "$BASE/fx/out" 2>&1; rc=$?
  [ "$rc" -eq 1 ] && ok "fixture-box: the exemption belongs to the LAST box only" || bad "fixture-box first (rc=$rc): $(cat "$BASE/fx/out")"
fi

# #1001 C1: `verify ... hollow-only` (before the first review, no LGTM yet) skips the LGTM date and the human gates only
if sect hollow-only; then
  mkdir -p "$BASE/ho"
  : > "$BASE/ho/block.txt"
  mklist "$BASE/ho/good.json" 9 1 "$GOOD_ITEMS"
  node "$LC" verify 9 "$BASE/ho/good.json" "" "$BASE/ho/block.txt" null hollow-only > "$BASE/ho/out" 2>&1; rc=$?
  [ "$rc" -eq 0 ] && ok "hollow-only: a clean list passes with no LGTM date and no gate ticked" || bad "hollow-only clean (rc=$rc): $(cat "$BASE/ho/out")"
  node "$LC" verify 9 "$BASE/ho/good.json" "" "$BASE/ho/block.txt" null gates-open > "$BASE/ho/out" 2>&1; rc=$?
  [ "$rc" -eq 1 ] && grep -qF 'newer than the last LGTM' "$BASE/ho/out" && ok "hollow-only: control, gates-open still needs the LGTM date" || bad "hollow-only control (rc=$rc): $(cat "$BASE/ho/out")"
  mklist "$BASE/ho/edited.json" 9 1 "$GOOD_ITEMS" - 2025-12-31T00:00:00Z 2026-01-02T00:00:00Z
  node "$LC" verify 9 "$BASE/ho/edited.json" "" "$BASE/ho/block.txt" null hollow-only > "$BASE/ho/out" 2>&1; rc=$?
  [ "$rc" -eq 1 ] && grep -qF 'edited after its publication' "$BASE/ho/out" && ok "hollow-only: an edited list is refused" || bad "hollow-only edited (rc=$rc): $(cat "$BASE/ho/out")"
  python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); t=dict(c[0]); t["id"]+=1; json.dump(c+[t], open(sys.argv[2],"w"))' "$BASE/ho/good.json" "$BASE/ho/dup.json"
  node "$LC" verify 9 "$BASE/ho/dup.json" "" "$BASE/ho/block.txt" null hollow-only > "$BASE/ho/out" 2>&1; rc=$?
  [ "$rc" -eq 1 ] && grep -qF 'two frozen-list comments at the highest version' "$BASE/ho/out" && ok "hollow-only: two lists at the highest version are refused" || bad "hollow-only dup (rc=$rc): $(cat "$BASE/ho/out")"
  mklist "$BASE/ho/bad.json" 9 1 "$BAD_ITEMS"
  node "$LC" verify 9 "$BASE/ho/bad.json" "" "$BASE/ho/block.txt" null hollow-only > "$BASE/ho/out" 2>&1; rc=$?
  [ "$rc" -eq 1 ] && grep -qF 'is not conforming' "$BASE/ho/out" && ok "hollow-only: a non-conforming list is refused" || bad "hollow-only bad (rc=$rc): $(cat "$BASE/ho/out")"
fi

# #866: a one-box frozen list whose box holds <command> (type <type>) through the real `verify`; sets rc and $BASE/$1/out
one_box() { # <dir> <command> <type> <r2-json|null>
  mkdir -p "$BASE/$1"
  mklist "$BASE/$1/list.json" 9 1 "$(python3 -c 'import json,sys; print(json.dumps([{"id":1,"text":"the tests pass","humanGate":False,"expectedExit":0,"type":sys.argv[2],"command":sys.argv[1]}]))' "$2" "$3")"
  printf '%s\n' "$BOX1" > "$BASE/$1/block.txt"
  node "$LC" verify 9 "$BASE/$1/list.json" 2026-01-01T00:00:00Z "$BASE/$1/block.txt" "$4" > "$BASE/$1/out" 2>&1; rc=$?
}

if sect slice; then
  one_box sl1 'bash tests/a.sh && bash tests/b.sh && bash tests/c.sh' change null
  [ "$rc" -eq 1 ] && grep -qF 'more than 2 chained program runs' "$BASE/sl1/out" && grep -qF 'replay-slice' "$BASE/sl1/out" && ok "slice: a box chaining three program runs is refused" || bad "slice three (rc=$rc): $(cat "$BASE/sl1/out")"
  one_box sl2 'bash tests/a.sh && bash tests/b.sh' change null
  [ "$rc" -eq 0 ] && ok "slice: a two-run box passes" || bad "slice two (rc=$rc): $(cat "$BASE/sl2/out")"
  one_box sl3 'cd tests && git status && echo ok; bash a.sh; bash b.sh' change null
  [ "$rc" -eq 0 ] && ok "slice: quick words (cd, git, echo) are not counted as runs" || bad "slice quick (rc=$rc): $(cat "$BASE/sl3/out")"
  one_box sl4 'bash -c "bash a.sh && bash b.sh && bash c.sh"' change null
  [ "$rc" -eq 0 ] && ok "slice: a chain inside quotes is one run" || bad "slice quoted (rc=$rc): $(cat "$BASE/sl4/out")"
  one_box sl5 '! command grep -F x a && ! command grep -F y a && ! command grep -F z a' change null
  [ "$rc" -eq 0 ] && ok "slice: three negated quick checks are no runs (the word ! is skipped)" || bad "slice bang (rc=$rc): $(cat "$BASE/sl5/out")"
  one_box sl6 'D=$(mktemp -d "$TMPDIR/x.XXXX") && cp a "$D" && bash tests/a.sh "$D"' change null
  [ "$rc" -eq 0 ] && ok "slice: an assignment of a mktemp and a cp are quick, the suite is one run" || bad "slice assign (rc=$rc): $(cat "$BASE/sl6/out")"
  one_box sl7 'for f in a b; do bash tests/x.sh "$f"; done' change null
  [ "$rc" -eq 0 ] && ok "slice: a for loop is not a run of its own" || bad "slice for (rc=$rc): $(cat "$BASE/sl7/out")"
  one_box sl8 'if test -f a; then bash tests/a.sh; else bash tests/b.sh; fi' change null
  [ "$rc" -eq 0 ] && ok "slice: if, then, else, fi are skipped, two suites pass" || bad "slice if (rc=$rc): $(cat "$BASE/sl8/out")"
  one_box sl9 'env X=1 bash tests/a.sh >o 2>&1 && bash tests/b.sh </dev/null && bash tests/c.sh' change null
  [ "$rc" -eq 1 ] && grep -qF 'more than 2 chained program runs' "$BASE/sl9/out" && ok "slice: three runs with redirections and an env prefix are refused" || bad "slice env (rc=$rc): $(cat "$BASE/sl9/out")"
  one_box sl10 'D=$(bash tests/a.sh && bash tests/b.sh) && bash tests/c.sh' change null
  [ "$rc" -eq 1 ] && grep -qF 'more than 2 chained program runs' "$BASE/sl10/out" && ok "slice: suites run inside an assignment count as runs" || bad "slice inner (rc=$rc): $(cat "$BASE/sl10/out")"
fi

if sect build-line; then
  R2='{"issueType":"bug","paths":["workflows/"],"fixtureDir":"fixtures/incidents"}'
  W='git diff --quiet origin/main...HEAD -- workflows'
  one_box bl1 "$W" non-regression "$R2"
  [ "$rc" -eq 1 ] && grep -qF 'const BUILD' "$BASE/bl1/out" && ok "build-line: a no-change git diff over workflows is refused when r2Scope covers it" || bad "build-line refused (rc=$rc): $(cat "$BASE/bl1/out")"
  one_box bl2 "$W" non-regression null
  [ "$rc" -eq 0 ] && ok "build-line: the same box passes without an r2 scope" || bad "build-line no scope (rc=$rc): $(cat "$BASE/bl2/out")"
  one_box bl3 "$W :(exclude)workflows/deliver-pipeline.js" non-regression "$R2"
  [ "$rc" -eq 0 ] && ok "build-line: the exclude pathspec passes" || bad "build-line exclude (rc=$rc): $(cat "$BASE/bl3/out")"
  one_box bl4 'git diff --quiet origin/main...HEAD -- scripts' non-regression "$R2"
  [ "$rc" -eq 0 ] && ok "build-line: another path passes" || bad "build-line other (rc=$rc): $(cat "$BASE/bl4/out")"
fi

if sect one-source; then
  T="$BASE/os"; mkdir -p "$T/scripts/lib" "$T/templates" "$T/workflows"
  cp "$ROOT/scripts/lib/list-check.cjs" "$T/scripts/lib/list-check.cjs"
  cp "$ROOT/templates/frozen-list.cjs" "$T/templates/frozen-list.cjs"
  sed "s/; see docs\/consumer-reference.md (plan-not-conforming)/; ONE-SOURCE-CHANGED/" "$ROOT/workflows/deliver-pipeline.js" > "$T/workflows/deliver-pipeline.js"
  mklist "$T/list.json" 9 1 "$BAD_ITEMS"
  printf '%s\n' "$BOX1" "$BOX2" > "$T/block.txt"
  node "$T/scripts/lib/list-check.cjs" verify 9 "$T/list.json" 2026-01-01T00:00:00Z "$T/block.txt" null > "$T/out" 2>&1; rc=$?
  [ "$rc" -eq 1 ] && grep -qF 'ONE-SOURCE-CHANGED' "$T/out" && ok "one-source: a changed engine rule text changes the merge refusal (no duplicated rule)" || bad "one-source (rc=$rc): $(cat "$T/out")"
  node "$LC" verify 9 "$T/list.json" 2026-01-01T00:00:00Z "$T/block.txt" null > "$T/out2" 2>&1
  grep -qF 'plan-not-conforming' "$T/out2" && ! grep -qF 'ONE-SOURCE-CHANGED' "$T/out2" && ok "one-source: the real tree keeps the engine's own text" || bad "one-source control: $(cat "$T/out2")"
fi

if sect published-branch; then
  cat > "$BASE/pub.js" <<'JS'
const fs = require('fs')
const source = fs.readFileSync(process.argv[2] + '/workflows/deliver-pipeline.js', 'utf8')
const from = source.indexOf('// --- frozenList:start ---')
const to = source.indexOf('// --- frozenList:end ---')
const e = new Function(source.slice(from, to) + '\nreturn { renderFrozenList, diffFrozenList, latestFrozenList }')()
const items = [{ id: 1, text: 'a', humanGate: false, expectedExit: 0, type: 'change', command: 'c' }]
const diff = e.diffFrozenList(null, items, [])
const withBranch = e.renderFrozenList({ issue: 9, version: 1, items, reasons: [], diff, expectedBranchName: 'custom/x' })
const without = e.renderFrozenList({ issue: 9, version: 1, items, reasons: [], diff })
fs.writeFileSync(process.argv[3] + '/with.txt', withBranch)
fs.writeFileSync(process.argv[3] + '/without.txt', without)
const errors = []
const jsonOf = (body) => JSON.parse(body.split('\n').slice(body.split('\n').indexOf('```json') + 1, body.split('\n').indexOf('```', body.split('\n').indexOf('```json') + 1)).join('\n'))
if (jsonOf(withBranch).expectedBranchName !== 'custom/x') errors.push('the published json lacks expectedBranchName')
if (Object.keys(jsonOf(withBranch))[1] !== 'expectedBranchName') errors.push('expectedBranchName is not right after version')
if ('expectedBranchName' in jsonOf(without)) errors.push('a list rendered without a branch must not carry the field')
const rt = e.latestFrozenList([JSON.stringify(jsonOf(withBranch))])
if (!rt.list || rt.list.expectedBranchName !== 'custom/x') errors.push('latestFrozenList drops expectedBranchName')
const old = e.latestFrozenList([JSON.stringify(jsonOf(without))])
if (!old.list || 'expectedBranchName' in old.list) errors.push('a list published before this change must read as having none')
if (errors.length) { console.log(errors.join('; ')); process.exit(1) }
JS
  mkdir -p "$BASE/pub"
  node "$BASE/pub.js" "$ROOT" "$BASE/pub" > "$BASE/pub.out" 2>&1 && ok "published-branch: renderFrozenList writes expectedBranchName and latestFrozenList keeps it; an old list has none" || bad "published-branch: $(cat "$BASE/pub.out")"
  # the read script, against a fake gh that serves the rendered comment
  mkdir -p "$BASE/pub/bin"
  cat > "$BASE/pub/bin/gh" <<'FAKE'
#!/usr/bin/env bash
node -e 'process.stdout.write(JSON.stringify({ author_association: "OWNER", body: require("fs").readFileSync(process.env.PUB_BODY, "utf8") }) + "\n")'
FAKE
  chmod +x "$BASE/pub/bin/gh"
  PATH="$BASE/pub/bin:$PATH" PUB_BODY="$BASE/pub/with.txt" node "$ROOT/templates/frozen-list.cjs" read 9 > "$BASE/pub/read-with.out" 2>&1
  [ "$(jq -r '.expectedBranchName' "$BASE/pub/read-with.out")" = custom/x ] && [ "$(jq -r '.version' "$BASE/pub/read-with.out")" = 1 ] && ok "published-branch: the read script prints expectedBranchName" || bad "published-branch read: $(cat "$BASE/pub/read-with.out")"
  PATH="$BASE/pub/bin:$PATH" PUB_BODY="$BASE/pub/without.txt" node "$ROOT/templates/frozen-list.cjs" read 9 > "$BASE/pub/read-without.out" 2>&1
  [ "$(jq -r 'has("expectedBranchName")' "$BASE/pub/read-without.out")" = false ] && ok "published-branch: a list published before this change reads as having none" || bad "published-branch old read: $(cat "$BASE/pub/read-without.out")"
fi

if sect engine-list; then
  # #809: the list the real renderer publishes with a fixture folder and the block the engine writes for the same plan hold the same boxes
  E="$BASE/el"; mkdir -p "$E/bin" "$E/wt/.pipeline/plans"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$E/bin/gh"; chmod +x "$E/bin/gh"
  printf '{"acceptanceItems":[{"text":"the tests pass","humanGate":false,"expectedExit":0,"type":"change","command":"bash t.sh"}],"listChangeReasons":[]}\n' > "$E/wt/.pipeline/plans/issue-9-items.json"
  printf 'proof-command ac:1: bash t.sh\n' > "$E/wt/.pipeline/plans/issue-9-sam.md"
  render() { ( cd "$E/wt" && PATH="$E/bin:$PATH" node "$ROOT/templates/frozen-list.cjs" render 9 1 "$E/$1" feat/issue-9 "${@:2}" ); }
  # engine.js <root> <out dir>: prints the digest of the list the engine computes; writes the PR body and the ticked block it renders
  cat > "$E/engine.js" <<'JS'
const fs = require('fs')
const crypto = require('crypto')
const [, , root, out] = process.argv
const source = fs.readFileSync(`${root}/workflows/deliver-pipeline.js`, 'utf8')
const region = (name) => source.slice(source.indexOf(`// --- ${name}:start ---`), source.indexOf(`// --- ${name}:end ---`))
const e = new Function(`${region('acceptanceItems')}\n${region('frozenList')}\nreturn { numberItems, withContract, bindCommands, withR2Item, fixtureItemText, diffFrozenList, renderFrozenList, renderChecklist }`)()
const data = JSON.parse(fs.readFileSync(`${out}/wt/.pipeline/plans/issue-9-items.json`, 'utf8'))
const plan = fs.readFileSync(`${out}/wt/.pipeline/plans/issue-9-sam.md`, 'utf8')
const text = e.fixtureItemText('fixtures/incidents', 9)
const items = e.withR2Item(e.bindCommands(e.withContract(e.numberItems(data.acceptanceItems), data.acceptanceItems), data.acceptanceItems, plan), text)
const body = e.renderFrozenList({ issue: 9, version: 1, items, reasons: [], diff: e.diffFrozenList(null, items, []), expectedBranchName: 'feat/issue-9' })
const block = e.renderChecklist(items)
fs.writeFileSync(`${out}/block.txt`, `${block.split('- [ ]').join('- [x]')}\n`)
fs.writeFileSync(`${out}/pr.md`, `Closes #9\n\n<!-- acceptance:start -->\n${block}\n<!-- acceptance:end -->\n`)
fs.writeFileSync(`${out}/text.txt`, text)
process.stdout.write(crypto.createHash('sha256').update(body.trimEnd(), 'utf8').digest('hex'))
JS
  WANT="$(node "$E/engine.js" "$ROOT" "$E")"
  R2='{"issueType":"bug","paths":["workflows/"],"fixtureDir":"fixtures/incidents"}'
  comments_of() { # <rendered> <out>: one page holding the rendered comment
    node -e 'const fs=require("fs");fs.writeFileSync(process.argv[2],JSON.stringify([{id:1,created_at:"2025-12-31T00:00:00Z",updated_at:"2025-12-31T00:00:00Z",author_association:"OWNER",body:fs.readFileSync(process.argv[1],"utf8")}]))' "$1" "$2"
  }
  render with.md '' fixtures/incidents && render without.md || bad "engine-list: the renderer failed"
  comments_of "$E/with.md" "$E/with.json"; comments_of "$E/without.md" "$E/without.json"
  node "$LC" list 9 "$E/with.json" "$R2" "$E/with.rendered" > "$E/with.list" 2>&1
  [ "$(jq -r --rawfile t "$E/text.txt" '(.items | length) == 2 and .items[-1].text == $t and (.items[-1] | has("command") | not) and .items[-1].fixture' "$E/with.list")" = true ] \
    && ok "engine-list: the published list ends with the fixture item, without a command" || bad "engine-list: published items ($(cat "$E/with.list"))"
  [ "$(node "$ROOT/templates/frozen-list.cjs" digest "$E/with.md")" = "$WANT" ] && ok "engine-list: the published body has the digest the engine computes" || bad "engine-list: digest differs from the engine's"
  node "$LC" stray "$E/with.list" < "$E/pr.md" > "$E/stray.out" 2>&1; rc=$?
  [ "$rc" -eq 0 ] && ok "engine-list: the block the engine writes holds no stray box (no replay-body refusal)" || bad "engine-list stray (rc=$rc): $(cat "$E/stray.out")"
  node "$LC" verify 9 "$E/with.json" 2026-01-01T00:00:00Z "$E/block.txt" "$R2" > "$E/verify.out" 2>&1; rc=$?
  [ "$rc" -eq 0 ] && ok "engine-list: the list check passes with that block ticked" || bad "engine-list verify (rc=$rc): $(cat "$E/verify.out")"
  node "$LC" list 9 "$E/without.json" "$R2" "$E/without.rendered" > "$E/without.list" 2>&1
  node "$LC" stray "$E/without.list" < "$E/pr.md" > "$E/stray2.out" 2>&1; rc=$?
  [ "$rc" -eq 1 ] && grep -qF 'ac:2' "$E/stray2.out" && ok "engine-list: control, a list rendered without the folder refuses the same body on ac:2" || bad "engine-list control (rc=$rc): $(cat "$E/stray2.out")"
fi

if [ -n "$SEL" ] && [ "$RAN" -eq 0 ]; then bad "no section named '$SEL'"; fi
echo "[test-lead-merge-list] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
