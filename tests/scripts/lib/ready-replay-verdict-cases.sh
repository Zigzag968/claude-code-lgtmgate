#!/usr/bin/env bash
# The cases of tests/scripts/test-ready-replay.sh about what a red replay means (sourced, never executed; #824): the `proof-wrong`
# record, the standing record the branch preflight reports, and the leftovers of #831. On the helpers of ready-replay-cases.sh,
# ready-replay-session-cases.sh and of test-ready-replay.sh (rdsetup, rdraft, rdlist).

# pw_serve <posted comment file>...: these records, oldest first, with an LGTM on the current head
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
pw_serve() {
  local file entries=()
  for file in "$@"; do entries+=("$file:lead:same"); done
  comments_json "$D/comments.json" "$(head_of "$D")" "${entries[@]}"
  : > "$D/comments.keep"
}
# pw_first <name>: a first run whose box ac:2 is red; its record is kept in $D/first.md
pw_first() {
  qsetup "pw-$1" 'non-regression|0|false'; qrun
  cp "$D/log.comment" "$D/first.md"
}
reads_red() { # <label>: refused as a plain red, no wrong proof
  expect_ready_refusal "$1" 'ready-replay: REFUSED replay-red: box ac:2' 1
  check_that "$1: the record reads red" field_is "$D/log.comment" verdict=red
  check_that "$1: no wrong proof is named" bash -c '! grep -q "replay-proof-wrong" "$1"' _ "$D/out"
}

pw_hollow() {
  qsetup pw-hollow 'change|0|true'; mkdir -p "$D/work/.pipeline"
  RUN_FLAGS="--dir $D/work --token t.1" qrun
  expect_ready_refusal "proof-wrong: a hollow box" \
    'ready-replay: REFUSED replay-proof-wrong: change box ac:2 already passes on the old version; publish a new list through a new plan, then run lgtmgate-ready-replay 7 again' 1
  check_that "proof-wrong: hollow: the record verdict" field_is "$D/log.comment" verdict=proof-wrong
  check_that "proof-wrong: hollow: the record holds the codes" field_is "$D/log.comment" codes=2:0:0:0:0
  check_that "proof-wrong: hollow: the result line" test "$(cat "$D/work/.pipeline/ready-replay-7")" = 'REPLAY t.1 1 no 0 replay-hollow,replay-proof-wrong 2:0:0:0:0'
}

pw_two_heads() {
  pw_first heads
  check_that "proof-wrong: control, a first red reads red" field_is "$D/first.md" verdict=red
  check_that "proof-wrong: control: the record holds the codes" field_is "$D/first.md" codes=2:0:1:1:-
  rbranch more.txt x; pw_serve "$D/first.md"; qrun
  expect_ready_refusal "proof-wrong: the same box red on two heads" 'ready-replay: REFUSED replay-proof-wrong: box ac:2 is red on two heads of list version 1' 1
  check_that "proof-wrong: two heads: the record verdict" field_is "$D/log.comment" verdict=proof-wrong
  cp "$D/log.comment" "$D/second.md"
  rbranch again.txt x; pw_serve "$D/first.md" "$D/second.md"; qrun
  expect_ready_refusal "proof-wrong: a second wrong proof is named" 'ready-replay: REFUSED replay-proof-wrong-twice: box ac:2' 1
  check_that "proof-wrong: twice: the record verdict" field_is "$D/log.comment" verdict=proof-wrong
}

pw_no_change() {
  pw_first no-change; pw_serve "$D/first.md"; RUN_FLAGS="--after-no-change" qrun
  expect_ready_refusal "proof-wrong: still red after a fix round that changed nothing" \
    'ready-replay: REFUSED replay-proof-wrong: box ac:2 is still red after a fix round that changed nothing (list version 1)' 1
  check_that "proof-wrong: no change: the record verdict" field_is "$D/log.comment" verdict=proof-wrong
}

pw_controls() {
  pw_first same-head; pw_serve "$D/first.md"; qrun
  reads_red "proof-wrong: control, the same head twice"

  pw_first version
  LIST_VERSION=2 rlist 'change|0|bash t.sh' 'non-regression|0|false'; rbody; rbranch more.txt x; pw_serve "$D/first.md"; qrun
  reads_red "proof-wrong: control, a red of another list version"

  pw_first sandbox; rbranch more.txt x; pw_serve "$D/first.md"; RUN_ENV="SANDBOX_RUNTIME=1" qrun
  reads_red "proof-wrong: control, a replay inside a sandbox"
  cp "$D/log.comment" "$D/sandbox.md"; rbranch again.txt x; pw_serve "$D/sandbox.md"; qrun
  reads_red "proof-wrong: control, an earlier record made in a sandbox"

  qsetup pw-other-box 'non-regression|0|test -f one' 'non-regression|0|test -f two'; rbranch two x; qrun
  cp "$D/log.comment" "$D/first.md"; ( cd "$D/work" && git rm -q two && git commit -qm drop ) >/dev/null 2>&1; rbranch one x
  pw_serve "$D/first.md"; qrun
  expect_ready_refusal "proof-wrong: control, another box red on another head" 'ready-replay: REFUSED replay-red: box ac:3' 1
  check_that "proof-wrong: control, another box: the record reads red" field_is "$D/log.comment" verdict=red

  pw_first unread; rbranch more.txt x; pw_serve "$D/first.md"; FAKE_LOGIN=unreadable qrun
  expect_ready_refusal "proof-wrong: a login that cannot be read" 'ready-replay: REFUSED replay-write: the login of the gh account cannot be read' 3
  check_that "proof-wrong: unreadable login: nothing posted" test ! -e "$D/log.comment"
}

pw_fixture() {
  r2_setup ready-pw-fx 'open type:feature' 0; rbranch t.sh "echo ran >> '$D/ran'"; qrun
  expect_ready_refusal "proof-wrong: a missing fixture refuses" 'ready-replay: REFUSED replay-fixture:' 1
  check_that "proof-wrong: missing fixture: one record" test "$(grep -c '^<!-- pipeline-proof-replay ' "$D/log.comment")" = 1
  check_that "proof-wrong: missing fixture: the record reads red" field_is "$D/log.comment" verdict=red
  check_that "proof-wrong: missing fixture: the record names the box" field_is "$D/log.comment" red=2
  check_that "proof-wrong: missing fixture: its codes" field_is "$D/log.comment" codes=2:0:-:-:-
  cp "$D/log.comment" "$D/first.md"; pw_serve "$D/first.md"; RUN_FLAGS="--after-no-change" qrun
  expect_ready_refusal "proof-wrong: a missing fixture after a round that changed nothing" 'ready-replay: REFUSED replay-proof-wrong: box ac:2' 1
  check_that "proof-wrong: missing fixture, no change: the record still names the box" field_is "$D/log.comment" red=2

  r2_setup ready-pw-fx-only 'open type:feature' 0; RUN_FLAGS="--record-only" qrun
  expect_refused_before "proof-wrong: --record-only on a missing fixture" 'ready-replay: REFUSED replay-fixture:' 1
}

case_ready_proof_wrong() {
  pw_hollow
  pw_two_heads
  pw_no_change
  pw_controls
  pw_fixture
}

# ---- standing --------------------------------------------------------------------------------
# the real branch preflight on the fake gh, read through the real preflight parser of probe-run
standing() {
  local command
  command="bash '$ROOT/scripts/runtime/preflight.sh' branch --worktree '$D/work' --pr 7 --repo o/r"
  ( cd "$D/work" && PATH="$BASE/bin:$PATH" FAKE_LOG="$D/log" FAKE_BODY="$D/body.md" FAKE_BRANCH="$LM_BRANCH" FAKE_REMOTE="$D/origin.git" \
      FAKE_ISSUES="$D/issues" FAKE_COMMENTS="$D/comments.json" \
      node "$ROOT/scripts/runtime/probe-run.cjs" --label standing --round 0 --out "$D/probes" --parser preflight --no-reuse --cmd "$command" ) \
    | sed -n 's/^.* json=//p' | jq -c '.replay // "none"'
}
red_record() { REC_VERDICT='REFUSED replay-red' REC_RED='[1]' rrecord; }

case_ready_standing() {
  qsetup st; red_record
  check_that "standing: a red record of the current head" test "$(standing)" = '{"verdict":"red","current":true,"list":1,"boxes":"1:0:-:-:-","proofWrong":0}'
  rbranch more.txt x
  check_that "standing: a record of another head" test "$(standing | jq -r .current)" = false

  qsetup st-wrong; REC_VERDICT='REFUSED replay-proof-wrong' REC_RED='[1]' rrecord
  check_that "standing: a proof-wrong record is counted" test "$(standing | jq -r '.verdict + " " + (.proofWrong | tostring)')" = 'proof-wrong 1'
  qsetup st-sandbox; REC_SANDBOX=yes red_record
  check_that "standing: a record made in a sandbox does not stand" test "$(standing)" = '"none"'
  qsetup st-edited; REC_UPDATED=edited red_record
  check_that "standing: an edited record does not stand" test "$(standing)" = '"none"'
  qsetup st-green; rrecord
  check_that "standing: a green record" test "$(standing)" = '"none"'
}

# ---- leftovers of #831 -----------------------------------------------------------------------
case_ready_stale_slice() {
  local first
  sl_resume_setup stale; rready
  first="$(base_tip)"; srun
  expect_paused "stale-slice: control, a first call pauses"
  REC_BASE="$first" rrecord; rmain base.txt moved; srun
  expect_ready "stale-slice: the resumed call ends ready"
  check_that "stale-slice: the record of the older base is refused" has 'replay record not used (record-base)'
  check_that "stale-slice: the proofs were replayed" has 'ready-replay: record posted'
}

case_ready_redraft_unreadable() {
  local answer name
  for name in empty not-json; do
    answer=""; [ "$name" = empty ] || answer="not json"
    rdsetup "unreadable-$name"; rdlist
    mkdir -p "$D/shim"
    # the answer of the redraft is the one jq call that carries `no-pr`; every other call is the real jq
    printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = no-pr ] && { printf "%%s" "%s"; exit 0; }; done\nexec "%s" "$@"\n' "$answer" "$(command -v jq)" > "$D/shim/jq"
    chmod +x "$D/shim/jq"
    check_that "redraft-unreadable: an $name answer stops the publication" test "$(PATH="$D/shim:$PATH" FAKE_OPEN_PRS=none rdraft "${RDLIST[@]}")" = 'failed/redraft-failed'
    check_that "redraft-unreadable: $name: no comment on the issue" test "$(grep -c 'gh issue comment' "$D/log" || true)" = 0
    check_that "redraft-unreadable: $name: control, a readable answer publishes" test "$(FAKE_OPEN_PRS=none rdraft "${RDLIST[@]}")" = 'written/'
  done
}

# ---- hollow-verdict (#1001): what the engine makes of the result line of --hollow-only ------------
hollow_js() { # <js expression over the extracted readyReplay block, printing JSON>
  node -e '
    const source = require("fs").readFileSync(process.argv[1], "utf8")
    const block = source.slice(source.indexOf("// --- readyReplay:start"), source.indexOf("// --- readyReplay:end"))
    const run = new Function(block.slice(block.indexOf("\n")) + "\nreturn (" + process.argv[2] + ")")
    process.stdout.write(JSON.stringify(run()))
  ' "$ROOT/workflows/deliver-pipeline.js" "$1"
}
hollow_check() { # <result line after the token> -> the verdict JSON
  hollow_js "hollowCheckVerdict(readyReplayResult(['REPLAY t.1 $1'], 't.1'))"
}

case_ready_hollow_verdict() {
  check_that "hollow-verdict: no line is a check that did not run" test "$(hollow_js 'hollowCheckVerdict(null)')" = '{"check":"not-run","refusal":null,"cause":"no-result-line","sandbox":null}'
  check_that "hollow-verdict: exit 0 with no box is clean" test "$(hollow_check '0 no 0 -')" = '{"check":"clean","sandbox":"no"}'
  check_that "hollow-verdict: exit 0 with boxes is not judged" test "$(hollow_check '0 yes 0 - 2:1:-:-:-')" = '{"check":"unjudged","boxCodes":"2:1:-:-:-","sandbox":"yes"}'
  check_that "hollow-verdict: exit 1 naming replay-hollow is hollow" test "$(hollow_check '1 no 0 replay-hollow 2:0:-:-:0')" = '{"check":"hollow","boxCodes":"2:0:-:-:0","sandbox":"no"}'
  check_that "hollow-verdict: exit 1 on a timeout is a check that did not run" test "$(hollow_check '1 no 0 replay-timeout')" = '{"check":"not-run","refusal":"replay-timeout","cause":"replay-timeout","sandbox":"no"}'
  check_that "hollow-verdict: exit 3 names the last refusal" test "$(hollow_check '3 yes 0 replay-network')" = '{"check":"not-run","refusal":"replay-network","cause":"replay-network","sandbox":"yes"}'
  check_that "hollow-verdict: exit 4 is a check that did not run" test "$(hollow_check '4 no 2 replay-resume')" = '{"check":"not-run","refusal":"replay-resume","cause":"replay-resume","sandbox":"no"}'
  check_that "hollow-verdict: a line that names no refusal is unnamed-refusal, not no-result-line" test "$(hollow_check '3 yes 0 -')" = '{"check":"not-run","refusal":null,"cause":"unnamed-refusal","sandbox":"yes"}'
  check_that "hollow-verdict: a line of another token is not a verdict" test "$(hollow_js "hollowCheckVerdict(readyReplayResult(['REPLAY x.1 0 no 0 -'], 't.1'))")" = '{"check":"not-run","refusal":null,"cause":"no-result-line","sandbox":null}'
  check_that "hollow-verdict: the ids of box codes" test "$(hollow_js "hollowBoxIds('2:1:-:-:-,4:0:-:-:0')")" = '"2,4"'
  check_that "hollow-verdict: the command carries --hollow-only after the version" \
    test "$(hollow_js "readyReplayCommand({ pr: 7, repo: 'o/r', worktreePath: '/w', token: 't.1h', hollowOnly: true, engineVersion: '1.2.3' })")" = "\"lgtmgate-ready-replay 7 -R 'o/r' --dir '/w' --slice 540 --token 't.1h' --engine-version '1.2.3' --hollow-only\""
  check_that "hollow-verdict: without the option the command is unchanged" \
    test "$(hollow_js "readyReplayCommand({ pr: 7, repo: 'o/r', worktreePath: '/w', token: 't.1' })")" = "\"lgtmgate-ready-replay 7 -R 'o/r' --dir '/w' --slice 540 --token 't.1'\""
}
