#!/usr/bin/env bash
# The ready replay, scripts/ready-replay.sh (#822): the real script on a real bare origin, the fake gh of lib/lead-merge-fixture.sh.
# Usage: bash tests/scripts/test-ready-replay.sh [case]. With no argument every case runs. An unknown case fails.
# Offline, bash 3.2 compatible. Trailer: [test-ready-replay] passed=<n> failed=<n>
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/ready-replay-test.XXXXXX")"
BASE="$(cd "$BASE" && pwd -P)"
trap 'rm -rf "$BASE"' EXIT
export ROOT
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"
# shellcheck source=lib/lead-merge-fixture.sh
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"
# shellcheck source=lib/proof-replay-fixture.sh
. "$ROOT/tests/scripts/lib/proof-replay-fixture.sh"
# shellcheck source=lib/proof-replay-cases-merge.sh
. "$ROOT/tests/scripts/lib/proof-replay-cases-merge.sh"
# shellcheck source=lib/replay-record-cases.sh
. "$ROOT/tests/scripts/lib/replay-record-cases.sh"
# shellcheck source=lib/ready-replay-cases.sh
. "$ROOT/tests/scripts/lib/ready-replay-cases.sh"
# shellcheck source=lib/ready-replay-session-cases.sh
. "$ROOT/tests/scripts/lib/ready-replay-session-cases.sh"
# shellcheck source=lib/ready-replay-workflow-cases.sh
. "$ROOT/tests/scripts/lib/ready-replay-workflow-cases.sh"
# shellcheck source=lib/ready-replay-verdict-cases.sh
. "$ROOT/tests/scripts/lib/ready-replay-verdict-cases.sh"

# ---- draft-refusal (#831): the merge script and the draft state of a pull request ------------
case_ready_draft_refusal() {
  rrsetup ready-dr-control; rrun
  expect_merge "draft-refusal: control, a ready pull request with a list merges"

  rrsetup ready-dr; FAKE_DRAFT=1 rrun
  expect_refusal "draft-refusal: a draft with a list" replay-draft 1
  check_that "draft-refusal: draft: no box command ran" test ! -e "$D/ran"
  check_that "draft-refusal: draft: nothing written" nothing_written
  check_that "draft-refusal: the remedy is to relaunch the review" has 'relaunch the review (entryStage:"review")'

  rrsetup ready-dr-unread; FAKE_DRAFT=unreadable rrun
  expect_refusal "draft-refusal: a draft state that cannot be read" replay-draft 1
  check_that "draft-refusal: unreadable: nothing written" nothing_written

  rsetup ready-dr-unlinked feat/x
  printf '<!-- acceptance:start -->\n- [x] done\n<!-- acceptance:end -->\n' > "$D/pr.md"; FAKE_DRAFT=1 rrun
  expect_merge "draft-refusal: a draft without a list is treated as before"
}

# ---- record-reuse (#831): a valid green record stands for the boxes ---------------------------
case_ready_record_reuse() {
  local head
  qsetup reuse; head="$(head_of "$D")"; qrun
  expect_ready "record-reuse: control, the first run replays"
  rserve_posted "$head"; mv "$D/ran" "$D/ran.first"; qrun
  expect_ready "record-reuse: the second run is ready on the record"
  check_that "record-reuse: no box command ran, no comment posted" no_replay
  check_that "record-reuse: the box is ticked" test "$(boxes 1)" = '[x]'
  status_on "record-reuse: the status is set on the head" "$head"
  check_that "record-reuse: the output says so" has 'ready-replay: record reused, 1 boxes ticked, status lgtmgate/proof-replay set, pull request #7 is ready for review'

  qsetup reuse-gate 'gate|Alex confirms the wording'; rbody ' '; rrecord; FAKE_DRAFT=1 qrun
  expect_ready_refusal "record-reuse: an open gate keeps the draft" 'pull request #7 stays in draft: human gates ac:2 not ticked' 0
  check_that "record-reuse: open gate: no box command ran, no comment" no_replay
  check_that "record-reuse: open gate: the command ticked, the gate left open" test "$(boxes 1 2)" = '[x][ ]'
  check_that "record-reuse: open gate: no undraft" test "$(grep -c 'gh pr ready' "$D/log" || true)" = 0

  qsetup reuse-only; rrecord; RUN_FLAGS="--record-only --dir $D/work --token t.0" qrun
  expect_ready "record-reuse: --record-only on a valid record"
  check_that "record-reuse: --record-only: no box command ran" no_replay
  check_that "record-reuse: --record-only: the result line is green" test "$(cat "$D/work/.pipeline/ready-replay-7")" = 'REPLAY t.0 0 no 0 -'

  qsetup reuse-none; RUN_FLAGS="--record-only --dir $D/work --token t.0" qrun
  expect_refused_before "record-reuse: --record-only without a record" 'ready-replay: no replay record stands for' 1
  check_that "record-reuse: no record: the result line names no refusal" test "$(cat "$D/work/.pipeline/ready-replay-7")" = 'REPLAY t.0 1 no 0 -'
}

# ---- redraft (#831): the writes of scripts/runtime/pr-write.sh before a pull request changes ---
rdraft() { # <pr-write op and args>: the real script against the fake gh; prints `result/reason`
  ( cd "$D/work" && PATH="$BASE/bin:$PATH" FAKE_LOG="$D/log" FAKE_BODY="$D/body.md" FAKE_ISSUES="$D/issues" \
      bash "$ROOT/scripts/runtime/pr-write.sh" "$@" --repo o/r ) | jq -r '.result + "/" + (.reason // "")'
}
rdsetup() { # <name>: a ready pull request whose command box and human gate are both ticked
  qsetup "redraft-$1" 'gate|Alex confirms the wording'
  sed 's/^- \[ \]/- [x]/' "$D/pr.md" > "$D/body.md"; : > "$D/log"
}
undos() { grep -c 'gh pr ready 7 --undo' "$D/log" || true; }

rdlist() { # an approved plan whose list is not published yet: RDLIST holds the frozen-list call that publishes it
  local version_file="$D/version.md" digest
  rm "$D/issues/9.comments"
  mkdir -p "$D/work/.pipeline/plans"
  printf '%s\n' '{"acceptanceItems":[{"text":"the tests pass","humanGate":false,"expectedExit":0,"type":"change","command":"bash t.sh"}],"listChangeReasons":[]}' > "$D/work/.pipeline/plans/issue-9-items.json"
  printf 'proof-command ac:1: bash t.sh\n' > "$D/work/.pipeline/plans/issue-9-sam.md"
  ( cd "$D/work" && PATH="$BASE/bin:$PATH" FAKE_LOG="$D/log" FAKE_ISSUES="$D/issues" node "$ROOT/templates/frozen-list.cjs" render 9 1 "$version_file" features/issue-9 o/r "" ) >/dev/null 2>&1
  digest="$(node "$ROOT/templates/frozen-list.cjs" digest "$version_file")"
  RDLIST=(frozen-list --number 9 --version 1 --digest "$digest" --branch features/issue-9)
}

case_ready_redraft() {
  rdsetup ok
  check_that "redraft: a ready ticked pull request, found by its branch" test "$(rdraft redraft --branch features/issue-9)" = 'written/'
  check_that "redraft: it is a draft again" test "$(undos)" = 1
  check_that "redraft: the command box unticked, the human gate kept" test "$(boxes 1 2)" = '[ ][x]'
  check_that "redraft: a second call changes nothing" test "$(rdraft redraft --branch features/issue-9)" = 'skipped/unchanged'
  check_that "redraft: no second undo" test "$(undos)" = 1

  rdsetup nopr
  check_that "redraft: a branch with no open pull request" test "$(FAKE_OPEN_PRS=none rdraft redraft --branch features/issue-9)" = 'skipped/no-pr'
  check_that "redraft: no pull request: nothing written" test "$(undos)" = 0 -a "$(boxes 1 2)" = '[x][x]'
  check_that "redraft: a failed read" test "$(FAKE_OPEN_PRS=unreadable rdraft redraft --branch features/issue-9)" = 'failed/read-failed'
  check_that "redraft: failed read: nothing written" test "$(undos)" = 0 -a "$(boxes 1 2)" = '[x][x]'
  check_that "redraft: a failed undo" test "$(FAKE_READY_RC=1 rdraft redraft --branch features/issue-9)" = 'failed/write-failed'
  check_that "redraft: failed undo: the ticks are kept" test "$(boxes 1 2)" = '[x][x]'

  rdsetup list; rdlist
  set -- "${RDLIST[@]}"
  check_that "redraft: a new list is not posted when the redraft fails" test "$(FAKE_READY_RC=1 rdraft "$@")" = 'failed/redraft-failed'
  check_that "redraft: failed redraft: no comment on the issue" test "$(grep -c 'gh issue comment' "$D/log" || true)" = 0
  check_that "redraft: a new list is published" test "$(rdraft "$@")" = 'written/'
  check_that "redraft: the pull request is redrafted before the post" test "$(line_of 'gh pr ready 7 --undo')" -lt "$(line_of 'gh issue comment 9')"
}

ALL="green hollow-first hollow-verdict write-failure all-reds prechecks status slices sandbox ssh-origin network-remedy probe-rule resume-sandbox resume-prepare empty-prepare base-keys draft-refusal record-reuse redraft proof-wrong standing stale-slice redraft-unreadable version-mismatch version-printed version-match engine-version lead-command relay relay-refused"
SELECTED="${1:-$ALL}"
for name in $SELECTED; do
  case " $ALL " in
    *" $name "*) "case_ready_$(printf '%s' "$name" | tr '-' '_')" ;;
    *) bad "no case named '$name'" ;;
  esac
done

echo "[test-ready-replay] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
