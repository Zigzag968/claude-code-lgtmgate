#!/usr/bin/env bash
# The cases of tests/scripts/test-replay-record.sh (sourced, never executed), on the helpers of proof-replay-fixture.sh and
# proof-replay-cases-merge.sh (r2_setup, rows_of). "No box command ran" = the box command, which appends to $D/ran, left no file
# there and no replay comment was posted. Every case starts with a positive control: an untouched valid record merges with no replay.

# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
PR_PY="$ROOT/scripts/lib/proof-replay.cjs"

# rrsetup <name> [spec]...: a linked pull request whose `bash t.sh` box leaves $D/ran; further specs follow it in the list
rrsetup() {
  local name="$1"; shift
  rsetup "$name"; rbranch t.sh "echo ran >> '$D/ran'"
  rlist 'change|0|bash t.sh' "$@"; rbody
}
rready() { # bring the base into the branch and push, so the head is the tree the merge builds
  ( cd "$D/work" && git fetch -q origin && git merge -q --no-edit origin/main && git push -q origin "$LM_BRANCH" ) >/dev/null 2>&1
}
main_config() { git --git-dir="$D/origin.git" show main:.claude/pipeline.config.json 2>/dev/null || echo '{}'; }
base_tip() { git --git-dir="$D/origin.git" rev-parse main; }
tree_of() { git --git-dir="$D/origin.git" rev-parse "$1^{tree}"; }

# rinputs: $D/rec/list.json and settings.json as the merge script builds them from the published list and the default branch
rinputs() {
  local r2
  mkdir -p "$D/rec"
  r2="$(main_config | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin).get("r2Scope")))')"
  node "$ROOT/scripts/lib/list-check.cjs" list 9 "$D/issues/9.comments" "$r2" "$D/rec/rendered.txt" > "$D/rec/list.json"
  main_config | node "$PR_PY" config > "$D/rec/settings.json"
}

# rrender <out>: the replay comment of the current head, rendered by the real `comment` command. Overrides, one per call:
# REC_VERDICT REC_SHA REC_BASE REC_TREE REC_SETTINGS (a config JSON) REC_SANDBOX REC_FIXTURE REC_RED (a JSON list of ids)
rrender() {
  local sha
  rinputs
  sha="${REC_SHA:-$(head_of "$D")}"
  [ -z "${REC_SETTINGS:-}" ] || printf '%s' "$REC_SETTINGS" | node "$PR_PY" config > "$D/rec/settings.json"
  printf '{"boxes":{},"testPaths":[]%s}' "${REC_RED:+,\"red\":$REC_RED}" > "$D/rec/results.json"
  node "$PR_PY" comment --out "$1" --list "$D/rec/list.json" --results "$D/rec/results.json" --verdict "${REC_VERDICT:-GREEN}" \
    --pr 7 --issue 9 --base main --base-sha "${REC_BASE:-$(base_tip)}" --sha "$sha" --tree "${REC_TREE:-$(tree_of "$sha")}" \
    --settings "$D/rec/settings.json" --sandbox "${REC_SANDBOX:-no}" --fixture-state "${REC_FIXTURE:-none}" --fixture none
}

# comments_json <out> <review sha> [<body file>:<login>:<updated|same>]...: the review verdict, then one comment per entry
comments_json() {
  python3 - "$@" <<'PY'
import json, sys
out, review, entries = sys.argv[1], sys.argv[2], sys.argv[3:]
comments = [{"id": 1, "created_at": "2026-01-01T00:00:00Z", "updated_at": "2026-01-01T00:00:00Z", "user": {"login": "lead"}, "author_association": "OWNER",
             "body": "<!-- pipeline-review-round pr=7 sha=%s -->\nLGTM\nevery box proven" % review}]
for number, entry in enumerate(entries, 2):
    path, login, updated = entry.rsplit(":", 2)
    created = "2026-01-02T00:00:%02dZ" % number
    comments.append({"id": number, "created_at": created, "updated_at": created if updated == "same" else "2026-01-03T00:00:00Z",
                     "user": {"login": login}, "author_association": "OWNER", "body": open(path).read()})
json.dump(comments, open(out, "w"))
PY
}

# rrecord: serve the review of the head and one record of it. Overrides: those of rrender, REC_REVIEW, REC_LOGIN, REC_UPDATED
rrecord() {
  rrender "$D/record.md"
  comments_json "$D/comments.json" "${REC_REVIEW:-$(head_of "$D")}" "$D/record.md:${REC_LOGIN:-lead}:${REC_UPDATED:-same}"
  : > "$D/comments.keep"
}
# rserve_posted <review sha>: the comment the last run posted is served back, as GitHub would
rserve_posted() { cp "$D/log.comment" "$D/posted.md"; comments_json "$D/comments.json" "$1" "$D/posted.md:lead:same"; : > "$D/comments.keep"; }

no_replay() { [ ! -e "$D/ran" ] && [ ! -e "$D/log.comment" ]; }
replayed_boxes() { [ -e "$D/ran" ] && said 'Proof replay posted'; }
expect_skip() { # <label>: merged on the record
  expect_merge "$1: merged"
  check_that "$1: no box command ran, no replay comment" no_replay
  check_that "$1: the output names the record" has 'no proof replay: a green replay record proved commit'
}
expect_replay() { # <label> <record refusal name>: the record is not used, the proofs run, the merge goes on
  expect_merge "$1: merged after a replay"
  check_that "$1: the proofs were replayed" replayed_boxes
  check_that "$1: the refusal is named with its pointer" has "see docs/consumer-reference.md ($2)"
}
control() { rrsetup "$1-control"; rrecord; rrun; expect_skip "$1: control, an untouched valid record"; }

# ---- format ----------------------------------------------------------------------------------
# record_fields <comment file>: the fields of its first line, one `key=value` per line
record_fields() { head -n 1 "$1" | sed -e 's/^<!-- pipeline-proof-replay //' -e 's/ -->$//' | tr ' ' '\n'; }
field_is() { record_fields "$1" | grep -qxF -- "$2"; } # <comment file> <key=value>
# read_back <review sha> <body:login:updated>...: the real `record` command on these comments, for the current base and the proved tree
read_back() {
  comments_json "$D/read.json" "$@"
  node "$PR_PY" record 7 "$D/read.json" lead "$D/rec/list.json" "$D/rec/settings.json" "$READ_BASE" "$READ_TREE" no
}

case_format() {
  local sha base digest field verdict
  control format
  rrsetup format-green; base="$(base_tip)"; rrun
  expect_merge "format: a real green run merges"
  sha="$(head_of "$D")"; cp "$D/log.comment" "$D/green.md"
  digest="$(node -e 'const p = require(process.argv[1]); process.stdout.write(p.keysDigest(p.settingsOf({})))' "$PR_PY")"
  for field in pr=7 "sha=$sha" "base=$base" "tree=$(tree_of "$sha")" list=1 "keys=$digest" sandbox=no verdict=green red=none fixture=none; do
    check_that "format: the green line holds $field" field_is "$D/green.md" "$field"
  done
  check_that "format: the plain Replayed SHA line stays" said "Replayed SHA: $sha."
  rinputs; READ_BASE="$base"; READ_TREE="$(tree_of "$sha")"
  check_that "format: the posted comment reads back as a valid record" test "$(read_back "$sha" "$D/green.md:lead:same")" = "$(printf 'valid\t%s\t1' "$sha")"
  REC_VERDICT='REFUSED replay-red' REC_RED='[1]' REC_SHA="$sha" REC_BASE="$base" rrender "$D/red.md"
  verdict="$(read_back "$sha" "$D/green.md:lead:same" "$D/red.md:lead:same" | cut -f1,2)"
  check_that "format: a red after a green gives no valid record" test "$verdict" = "$(printf 'invalid\trecord-red')"
  verdict="$(read_back "$sha" "$D/red.md:lead:same" "$D/green.md:lead:same" | cut -f1)"
  check_that "format: the latest record wins" test "$verdict" = valid
  format_refusals "$sha" "$base"
  check_that "format: each record refusal has one entry in docs/consumer-reference.md" rows_of "$ROOT/docs/consumer-reference.md" \
    record-edited record-account record-unread record-red record-base record-list record-keys record-tree record-sandbox record-fixture
}

# the lines the refusing runs write: red, hollow, and the bare marker of an environment refusal, which cancels no green
format_refusals() { # <green sha> <green base>
  local green="$1" base="$2" keep="$D"
  rrsetup format-red 'non-regression|3|true'; rrun
  expect_refusal "format: a red run refuses" replay-red 1
  check_that "format: the red line reads verdict=red" field_is "$D/log.comment" verdict=red
  check_that "format: the red line names the box" field_is "$D/log.comment" red=2
  rsetup format-hollow; rlist 'change|0|true'; rbody; rrun
  expect_refusal "format: a hollow run refuses" replay-hollow 1
  check_that "format: the hollow line reads verdict=proof-wrong" field_is "$D/log.comment" verdict=proof-wrong
  check_that "format: the hollow line names the box" field_is "$D/log.comment" red=1
  rsetup format-env; rcfg '{"replayPrepare": "exit 4"}'; rlist 'change|0|bash t.sh'; rbody; rrun
  expect_refusal "format: an environment refusal" replay-prepare 3
  check_that "format: its marker stays bare" test "$(record_fields "$D/log.comment" | cut -d= -f1 | tr '\n' ' ')" = 'pr sha '
  cp "$D/log.comment" "$keep/env.md"; D="$keep"; READ_BASE="$base"; READ_TREE="$(tree_of "$green")"
  check_that "format: it does not cancel an earlier green" test "$(read_back "$green" "$D/green.md:lead:same" "$D/env.md:lead:same" | cut -f1)" = valid
}

# ---- valid-merge -----------------------------------------------------------------------------
case_valid_merge() {
  rrsetup vm 'non-regression|0|test -f f.txt' 'gate|Alex confirms the wording'; rrecord; rrun
  expect_skip "valid-merge: command boxes"
  check_that "valid-merge: the command boxes are ticked, the gate kept" test "$(box_state 1)$(box_state 2)$(box_state 3)" = xxx
  r2_setup vm-fixture 'open type:feature' 0; rbranch t.sh "echo ran >> '$D/ran'"; rready; REC_FIXTURE=proven rrecord; rrun
  expect_skip "valid-merge: a fixture proven by the record, no fixture file in the diff"
  check_that "valid-merge: the fixture and command boxes are ticked" test "$(box_state 1)$(box_state 2)" = xx
  r2_setup vm-waived 'open type:bug' 0; printf 'open tech-debt\n' > "$D/issues/12.labels"; rbranch f.txt '// DEBT(#12): owed'
  rbranch t.sh "echo ran >> '$D/ran'"; rready
  rbody x '- [x] exception: no fixtures/incidents/9- replay — it needs a recorded run — #12'; REC_FIXTURE=waived rrecord; rrun
  expect_skip "valid-merge: a waived fixture does not block"
  check_that "valid-merge: the waived box stays open" test "$(box_state 1)$(box_state 2)" = 'x '
  vm_reruns
}

vm_reruns() {
  local reviewed
  rrsetup vm-rerun; rrecord; run "$D" "$D/pr.md" 1; rc=$?
  check_that "valid-merge: a red CI refuses, with no replay" test "$rc" -ne 0 -a ! -e "$D/ran"
  rrun
  expect_skip "valid-merge: the re-run on the bumped head"
  rrsetup vm-consumer
  ( cd "$D/work" && git rm -q -r .claude-plugin && git commit -qm "consumer: no manifest" && git push -q origin "$LM_BRANCH" ) >/dev/null 2>&1
  reviewed="$(head_of "$D")"; run "$D" "$D/pr.md" 1; rc=$?
  check_that "valid-merge: consumer: the first run replays, then CI is red" test "$rc" -ne 0 -a -e "$D/ran"
  rserve_posted "$reviewed"; : > "$D/ran.first"; mv "$D/ran" "$D/ran.first"; rrun
  expect_skip "valid-merge: consumer: the re-run reuses the merge's own record"
  rrsetup vm-plugin; reviewed="$(head_of "$D")"; run "$D" "$D/pr.md" 1
  rserve_posted "$reviewed"; mv "$D/ran" "$D/ran.first"; rrun
  expect_replay "valid-merge: plugin repository: the merge's own record holds the bump, so the re-run replays" record-tree
}

# ---- invalidated -----------------------------------------------------------------------------
case_invalidated() {
  control invalidated
  rrsetup inv-base; rrecord; rmain other.txt moved; rrun
  expect_replay "invalidated: a moved base" record-base
  rrsetup inv-list; rrecord; LIST_VERSION=2 rlist 'change|0|bash t.sh'; rrun
  expect_replay "invalidated: another list version" record-list
  rrsetup inv-keys; REC_SETTINGS='{"replayTimeout": 900}' rrecord; rrun
  expect_replay "invalidated: changed replay keys" record-keys
  inv_merge_commit clean; rrun
  expect_skip "invalidated: control, a clean base merge on the reviewed head"
  inv_merge_commit edited; rrun
  # #931: a base merge carrying a hand edit is no longer lead-merge's own commit, so the review is stale and nothing replays or merges
  expect_no_merge "invalidated: a base merge commit with hand-edited content is refused as review-stale" 'review-stale'
  check_that "invalidated: a base merge commit with hand-edited content: no proof ran" no_replay
}

# inv_merge_commit <clean|edited>: the record proved the clean merge of a moved base into the reviewed head; the pushed merge
# commit holds that merge, or an extra hand edit
inv_merge_commit() {
  local reviewed tree
  rrsetup "inv-merge-$1"; rmain other.txt moved; reviewed="$(head_of "$D")"
  ( cd "$D/work" && git fetch -q origin && git merge -q --no-edit origin/main ) >/dev/null 2>&1
  tree="$(git -C "$D/work" rev-parse 'HEAD^{tree}')"
  if [ "$1" = edited ]; then
    ( cd "$D/work" && echo hand-edit >> f.txt && git add f.txt && git commit -q --amend --no-edit ) >/dev/null 2>&1
  fi
  ( cd "$D/work" && git push -q origin "$LM_BRANCH" ) >/dev/null 2>&1
  REC_SHA="$reviewed" REC_TREE="$tree" REC_REVIEW="$reviewed" rrecord
}

# ---- untrusted -------------------------------------------------------------------------------
case_untrusted() {
  control untrusted
  rrsetup un-edited; REC_UPDATED=later rrecord; rrun
  expect_replay "untrusted: an edited record" record-edited
  check_that "untrusted: the edited record is reported ignored" has 'replay record ignored (record-edited)'
  rrsetup un-account; REC_LOGIN=mallory rrecord; rrun
  expect_replay "untrusted: a record of another account" record-account
  check_that "untrusted: that record is reported ignored" has 'replay record ignored (record-account)'
  rrsetup un-unread; rrecord; FAKE_LOGIN=unreadable rrun
  expect_replay "untrusted: an unreadable login" record-unread
}

# ---- sandbox-negative ------------------------------------------------------------------------
# sandbox_case <name> <sandbox yes|no> <second box spec>
sandbox_case() { rrsetup "sb-$1" "$3"; REC_SANDBOX="$2" rrecord; rrun; }

case_sandbox_negative() {
  sandbox_case control yes 'non-regression|0|test -f f.txt'
  expect_skip "sandbox-negative: control, a sandbox record with no inverted box"
  sandbox_case exit yes 'non-regression|1|test -f nowhere'
  expect_replay "sandbox-negative: a sandbox record with a non-zero expected exit" record-sandbox
  sandbox_case bang yes 'non-regression|0|! false'
  expect_replay "sandbox-negative: a sandbox record with a negated command" record-sandbox
  sandbox_case quoted yes "non-regression|0|bash -c '! false'"
  expect_replay "sandbox-negative: a negation inside quotes" record-sandbox
  sandbox_case differs yes 'non-regression|0|test a != b'
  expect_skip "sandbox-negative: != is not a negation"
  sandbox_case outside no 'non-regression|1|test -f nowhere'
  expect_skip "sandbox-negative: outside a sandbox a non-zero expected exit is accepted"
}

# ---- ci-status -------------------------------------------------------------------------------
STATUS_ONLY='[{"__typename":"StatusContext","context":"lgtmgate/proof-replay","state":"SUCCESS"}]'
WITH_CI='[{"__typename":"StatusContext","context":"lgtmgate/proof-replay","state":"FAILURE"},{"__typename":"CheckRun","name":"ci","status":"COMPLETED","conclusion":"SUCCESS"}]'

ci_run() { rrsetup "ci-$1"; rrecord; rrun; } # <name>; the FAKE_* variables are given by the caller
expect_no_merge() { # <label> <line of the output>
  if [ "$rc" -ne 0 ] && has "$2" && not_merged; then ok "$1"; else bad "$1 (rc=$rc): $(tail -n 4 "$D/out")"; fi
}

case_ci_status() {
  control ci
  FAKE_ROLLUP="$STATUS_ONLY" LEAD_MERGE_POLL_MAX=3 ci_run rollup
  expect_no_merge "ci-status: a head whose only status is the replay status never reports checks" 'never reported checks'
  FAKE_ROLLUP="$WITH_CI" ci_run rollup-ci
  expect_merge "ci-status: a real check beside it counts"
  FAKE_PROTECTION=replayonly ci_run protection
  expect_merge "ci-status: protection requiring only the status"
  check_that "ci-status: that takes the no-required-checks mode" has 'mode: no-required-checks'
  FAKE_PROTECTION=rulesetreplay ci_run ruleset
  check_that "ci-status: a ruleset requiring only the status takes it too" has 'mode: no-required-checks'
  FAKE_PROTECTION=replayonly FAKE_CHECKS_JSON='[{"name":"lgtmgate/proof-replay","bucket":"pass"}]' LEAD_MERGE_POLL_MAX=3 ci_run rows
  expect_no_merge "ci-status: the head's checks holding only the status are none" 'never reported its checks'
  FAKE_PROTECTION=replayonly FAKE_CHECKS_JSON='[{"name":"lgtmgate/proof-replay","bucket":"fail"},{"name":"ci","bucket":"pass"}]' ci_run rows-ci
  expect_merge "ci-status: the status is not judged beside a real check"
  FAKE_REQUIRED_ROW='lgtmgate/proof-replay\tpass\t0\thttps://example.invalid' LEAD_MERGE_POLL_MAX=3 ci_run required
  expect_no_merge "ci-status: required rows holding only the status keep polling" 'never reported its required checks'
  FAKE_REQUIRED_ROW='lgtmgate/proof-replay\tpass\t0\tu\nci\tpass\t1s\tu' ci_run required-ci
  expect_merge "ci-status: a required check beside it ends the poll"
  ci_engine
}

# the engine's CI reading: scripts/runtime/pr-state.sh with a gh that serves one rollup
ci_engine() {
  local out
  D="$BASE/ci-engine"; mkdir -p "$D/bin"; : > "$D/out"
  printf '#!/bin/sh\nprintf %s "$ROLLUP_VIEW"\n' "'%s'" > "$D/bin/gh"; chmod +x "$D/bin/gh"
  out="$(ROLLUP_VIEW="{\"statusCheckRollup\":$STATUS_ONLY}" PATH="$D/bin:$PATH" bash "$ROOT/scripts/runtime/pr-state.sh" --pr 7)"
  printf '%s\n' "$out" > "$D/out"
  check_that "ci-status: the engine reads ciState none and no check" test "$(printf '%s' "$out" | jq -c '[.ciState, .ciChecks]')" = '["none",{}]'
  out="$(ROLLUP_VIEW="{\"statusCheckRollup\":$WITH_CI}" PATH="$D/bin:$PATH" bash "$ROOT/scripts/runtime/pr-state.sh" --pr 7)"
  printf '%s\n' "$out" > "$D/out"
  check_that "ci-status: with a real check beside it the engine reads green" test "$(printf '%s' "$out" | jq -c '[.ciState, .ciChecks]')" = '["green",{"ci":"green"}]'
}
