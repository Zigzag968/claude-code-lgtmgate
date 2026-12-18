#!/usr/bin/env bash
# The cases of tests/scripts/test-ready-replay.sh (sourced, never executed), on the helpers of proof-replay-fixture.sh,
# proof-replay-cases-merge.sh (r2_setup, rows_of) and replay-record-cases.sh (rrsetup, rrecord, rserve_posted, expect_skip).
# The `bash t.sh` box appends to $D/ran, so a missing $D/ran means no box command ran.

# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
READY="$ROOT/scripts/ready-replay.sh"

qsetup() { rrsetup "ready-$1" "${@:2}"; } # <name> [further list specs]
qrun() { SCRIPT="$READY" run "$D" "$D/pr.md"; rc=$?; }
qverdict() { # <first line of the review>: serve that verdict on the current head
  review_at "$D" "$(head_of "$D")"
  sed "s/LGTM/$1/" "$D/comments.json" > "$D/comments.tmp" && mv "$D/comments.tmp" "$D/comments.json"
  : > "$D/comments.keep"
}

called() { grep -q -- "$1" "$D/log"; }
status_calls() { grep -c 'POST repos/o/r/statuses/' "$D/log" || true; }
line_of() { grep -n -- "$1" "$D/log" | head -n 1 | cut -d: -f1; }
still_draft() { [ ! -e "$D/log.ready" ]; }
nothing_written() { [ ! -e "$D/log.comment" ] && [ ! -e "$D/log.patch" ] && [ "$(status_calls)" = 0 ] && ! called 'gh pr ready' && [ ! -s "$D/pushes" ]; }
boxes() { local id out=""; for id in "$@"; do out="${out}[$(box_state "$id")]"; done; printf '%s' "$out"; }

expect_ready() { # <label>: green and out of draft
  if [ "$rc" -eq 0 ] && has 'pull request #7 is ready for review' && [ -e "$D/log.ready" ]; then ok "$1"; else bad "$1 (rc=$rc): $(tail -n 6 "$D/out")"; fi
}
expect_ready_refusal() { # <label> <text of the output> <exit code>: refused, still in draft
  if [ "$rc" -eq "$3" ] && has "$2" && still_draft; then ok "$1"; else bad "$1 (rc=$rc): $(tail -n 6 "$D/out")"; fi
}
expect_refused_before() { # <label> <text of the output> <exit code>: refused before any box ran, nothing written
  expect_ready_refusal "$1" "$2" "$3"
  check_that "$1: no box command ran" test ! -e "$D/ran"
  check_that "$1: nothing written" nothing_written
}

# ---- green -----------------------------------------------------------------------------------
case_ready_green() {
  local head base before_head before_state before_refs
  qsetup green 'non-regression|0|test -f base.txt' 'gate|Alex confirms the wording'
  rmain base.txt moved
  head="$(head_of "$D")"; base="$(base_tip)"
  before_head="$(cd "$D/work" && git rev-parse HEAD)"; before_state="$(cd "$D/work" && git status --porcelain)"
  before_refs="$(git --git-dir="$D/origin.git" show-ref)"
  qrun
  expect_ready "green: a box needing a base file passes, so the clone merged the moved base"
  check_that "green: the first line names the head and the base" has "ready-replay: proof replay green on $head (list of issue #9), head merged with main at $base"
  check_that "green: the second line" has 'ready-replay: record posted, 2 boxes ticked, status lgtmgate/proof-replay set, pull request #7 is ready for review'
  check_that "green: nothing pushed" test ! -s "$D/pushes" -a "$(git --git-dir="$D/origin.git" show-ref)" = "$before_refs"
  check_that "green: the record before the ticks" test "$(line_of 'POST repos/o/r/issues/7/comments')" -lt "$(line_of 'PATCH repos/o/r/pulls/7')"
  check_that "green: the ticks before the status" test "$(line_of 'PATCH repos/o/r/pulls/7')" -lt "$(line_of 'POST repos/o/r/statuses/')"
  check_that "green: the status before the undraft" test "$(line_of 'POST repos/o/r/statuses/')" -lt "$(line_of 'gh pr ready')"
  check_that "green: the command boxes ticked, the gate untouched" test "$(boxes 1 2 3)" = '[x][x][x]'
  check_that "green: the comment names the script" said 'Proof replay posted by lgtmgate-ready-replay: GREEN'
  check_that "green: the comment names the PR head" said "Replayed SHA: $head."
  check_that "green: the record holds the base tip" field_is "$D/log.comment" "base=$base"
  check_that "green: the user checkout is not written" test "$(cd "$D/work" && git rev-parse HEAD)" = "$before_head" -a "$(cd "$D/work" && git status --porcelain)" = "$before_state"
  rserve_posted "$head"; mv "$D/ran" "$D/ran.ready"; rrun
  expect_skip "green: the merge that follows uses the record"

  green_origin_refs
  green_git_environment
}

# The boxes see the branches of the real origin, not those of the local clone: base `rel`, default `main`.
ref_setup() { # <name> <box spec>: a branch `rel` for the base, then a file that only `main` holds
  qsetup "$1" "$2"
  git --git-dir="$D/origin.git" branch rel main
  rmain mainonly.txt x
}

green_origin_refs() {
  ref_setup refs-control 'non-regression|0|git cat-file -e origin/main:mainonly.txt'
  FAKE_BASE=rel qrun
  expect_ready "green: a box reads the default branch of origin when the base is another branch"
  ref_setup refs-red 'non-regression|0|! git cat-file -e origin/main:mainonly.txt'
  FAKE_BASE=rel qrun
  expect_ready_refusal "green: a box refuting a file of origin/main is red" 'ready-replay: REFUSED replay-red: box ac:2' 1
  qsetup refs-prune 'non-regression|1|git rev-parse --verify --quiet refs/remotes/origin/local-only'
  ( cd "$D/work" && git checkout -q -b local-only ) >/dev/null 2>&1
  qrun
  expect_ready "green: a branch only the checkout holds is not an origin branch"
  green_clone_refs
}

# The other refs a box may read are those of a clone of origin too: the local default branch, origin/HEAD and the tags.
green_clone_refs() {
  qsetup refs-default 'non-regression|0|! git diff --name-only main...HEAD | grep -qF f.txt'; rmain base.txt moved; qrun
  expect_ready_refusal "green: the bare default branch name resolves, so a box refuting the change is red" 'ready-replay: REFUSED replay-red: box ac:2' 1
  qsetup refs-origin-head 'non-regression|0|git diff --quiet origin/HEAD -- f.txt'; qrun
  expect_ready_refusal "green: origin/HEAD is the default branch, not the pull request head" 'ready-replay: REFUSED replay-red: box ac:2' 1
  qsetup refs-local-tag 'non-regression|1|git rev-parse --verify --quiet refs/tags/local-only'
  ( cd "$D/work" && git tag local-only ) >/dev/null 2>&1
  qrun
  expect_ready "green: a tag only the checkout holds is absent"
  qsetup refs-origin-tag 'non-regression|0|git rev-parse --verify --quiet refs/tags/origin-only'
  git --git-dir="$D/origin.git" tag origin-only main
  qrun
  expect_ready "green: a tag only origin holds is present"
}

# git exports GIT_DIR and its family to hooks and aliases; the script must not act on that repository.
green_git_environment() {
  local before_head before_config
  qsetup git-env
  before_head="$(cd "$D/work" && git symbolic-ref HEAD)"; before_config="$(cat "$D/work/.git/config")"
  RUN_ENV="GIT_DIR=$D/work/.git GIT_INDEX_FILE=$D/work/.git/index" qrun
  expect_ready "green: an inherited GIT_DIR does not stop the run"
  check_that "green: inherited GIT_DIR: the checkout HEAD is unchanged" test "$(cd "$D/work" && git symbolic-ref HEAD 2>/dev/null)" = "$before_head"
  check_that "green: inherited GIT_DIR: the checkout config is unchanged" test "$(cat "$D/work/.git/config")" = "$before_config"
}

# ---- write-failure ---------------------------------------------------------------------------
case_ready_write_failure() {
  qsetup wf-control; qrun
  expect_ready "write-failure: control, an untouched run is ready"

  qsetup wf-moved; rbranch t.sh "git --git-dir='$D/origin.git' update-ref 'refs/heads/$LM_BRANCH' refs/heads/main"; qrun
  expect_ready_refusal "write-failure: a head moved during the replay" 'ready-replay: REFUSED ready-head-moved:' 1
  check_that "write-failure: moved head: nothing written" nothing_written

  qsetup wf-comment; FAKE_COMMENT_FAIL=1 qrun
  expect_ready_refusal "write-failure: the record cannot be posted" 'REFUSED replay-write: the replay comment cannot be posted' 3
  check_that "write-failure: no record, so no tick, no status" test ! -e "$D/log.patch" -a "$(status_calls)" = 0

  qsetup wf-patch; FAKE_PATCH_FAIL=1 qrun
  expect_ready_refusal "write-failure: the ticks cannot be written" 'REFUSED replay-write: the PR body cannot be written' 3
  check_that "write-failure: no tick, so no status" test "$(status_calls)" = 0

  qsetup wf-status; FAKE_STATUS_FAIL=1 qrun
  expect_ready_refusal "write-failure: the status cannot be set" 'REFUSED replay-write: the commit status lgtmgate/proof-replay cannot be set' 3
  check_that "write-failure: no undraft after a failed status" test "$(grep -c 'gh pr ready' "$D/log" || true)" = 0

  qsetup wf-ready; FAKE_READY_RC=1 qrun
  expect_ready_refusal "write-failure: the undraft fails" 'REFUSED replay-write: pull request #7 cannot be taken out of draft' 3
  qsetup wf-noop; FAKE_READY_NOOP=1 qrun
  expect_ready_refusal "write-failure: the pull request still reads as draft" 'REFUSED replay-write: pull request #7 does not read as ready' 3

  qsetup wf-pii; printf 'poster :: Proof replay posted\n' > "$D/work/.pii-patterns"; qrun
  expect_ready_refusal "write-failure: the .pii-patterns of the local repository applies to the clone" 'pii-guard refused the replay comment (poster)' 3
  check_that "write-failure: pii: nothing written" nothing_written

  qsetup wf-open
  rbranch t.sh "awk '\$0 == \"<!-- acceptance:end -->\" { print \"- [ ] added during the replay\" } { print }' '$D/body.md' > '$D/body.tmp' && mv '$D/body.tmp' '$D/body.md'"
  qrun
  expect_ready_refusal "write-failure: a box opened during the replay" 'ready-replay: REFUSED replay-body:' 1
  check_that "write-failure: open box: no tick, no status, no undraft" test ! -e "$D/log.patch" -a "$(status_calls)" = 0 -a "$(grep -c 'gh pr ready' "$D/log" || true)" = 0
}

# ---- all-reds --------------------------------------------------------------------------------
case_ready_all_reds() {
  qsetup ar-control 'non-regression|0|test -f f.txt'; qrun
  expect_ready "all-reds: control, a green list is ready"

  qsetup ar 'non-regression|0|test -f nowhere' "change|0|bash -c 'exit 2'" 'change|0|true'
  sed 's/^- \[ \]/- [x]/' "$D/pr.md" > "$D/pr.tmp" && mv "$D/pr.tmp" "$D/pr.md" # stale ticks, which the run must remove
  qrun
  expect_ready_refusal "all-reds: a red list refuses" 'ready-replay: REFUSED replay-red: box ac:2 expected 0, got 1 then 1 (retry)' 1
  check_that "all-reds: the second red box is returned too" has 'ready-replay: REFUSED replay-red: box ac:3 expected 0, got 2 then 2 (retry)'
  check_that "all-reds: a hollow box is returned beside them" has 'ready-replay: REFUSED replay-hollow: change box ac:4'
  check_that "all-reds: the refusal names the script to run again" has 'then run lgtmgate-ready-replay 7 again; see docs/consumer-reference.md (replay-red)'
  check_that "all-reds: one record" test "$(grep -c '^<!-- pipeline-proof-replay ' "$D/log.comment")" = 1
  check_that "all-reds: the record verdict: a hollow box is a wrong proof" field_is "$D/log.comment" verdict=proof-wrong
  check_that "all-reds: the record names every refused box" field_is "$D/log.comment" red=2,3,4
  check_that "all-reds: a red box does not run on the old version" said "- ac:3 change: \`bash -c 'exit 2'\` expected 0, got 2 then 2 (retry), old version not run"
  check_that "all-reds: the command boxes are unticked" test "$(boxes 1 2 3 4)" = '[ ][ ][ ][ ]'
  check_that "all-reds: no status, no undraft" test "$(status_calls)" = 0 -a "$(grep -c 'gh pr ready' "$D/log" || true)" = 0
}

# ---- prechecks -------------------------------------------------------------------------------
case_ready_prechecks() {
  qsetup pc-control; qrun
  expect_ready "prechecks: control, nothing to refuse"
  check_that "prechecks: control: the box ran" test -e "$D/ran"

  qsetup pc-stale; review_at "$D" 0000000000000000000000000000000000000000; : > "$D/comments.keep"; qrun
  expect_refused_before "prechecks: a stale review" 'FAIL: review-stale' 1
  qsetup pc-list; rm "$D/issues/9.comments"; qrun
  expect_refused_before "prechecks: a missing list" 'ready-replay: FAIL: list-check: issue #9 has no published frozen acceptance list' 1

  r2_setup ready-pc-fx-control 'open type:feature' 1; rbranch t.sh "echo ran >> '$D/ran'"; qrun
  expect_ready "prechecks: control, a fixture proven"
  r2_setup ready-pc-fx 'open type:feature' 0; rbranch t.sh "echo ran >> '$D/ran'"; qrun
  expect_ready_refusal "prechecks: a missing fixture" 'ready-replay: REFUSED replay-fixture:' 1
  check_that "prechecks: a missing fixture: no box command ran" test ! -e "$D/ran"
  check_that "prechecks: a missing fixture: one record" test "$(grep -c '^<!-- pipeline-proof-replay ' "$D/log.comment")" = 1
  check_that "prechecks: a missing fixture: no tick, status or undraft" test ! -e "$D/log.patch" -a "$(status_calls)" = 0 -a "$(grep -c 'gh pr ready' "$D/log" || true)" = 0

  # #851 / #747: the merge gate's own R2 code judges the pull request at ready, from the labels and the real diff (no issueType
  # anywhere in the script): a type:bug pull request that changes workflows/ without a fixture, or with one the base runner finds red.
  r2_setup ready-pc-bug-ok 'open type:bug' 1; rbranch t.sh "echo ran >> '$D/ran'"; qrun
  expect_ready "prechecks: control, a type:bug pull request with its fixture"
  r2_setup ready-pc-bug 'open type:bug' 0; rbranch t.sh "echo ran >> '$D/ran'"; qrun
  expect_refused_before "prechecks: a type:bug pull request with no fixture" 'FAIL: r2-waiver' 1
  r2_setup ready-pc-fx-red 'open type:bug' 1; rmain scripts/run-offline.cjs 'process.exit(1)'; rbranch t.sh "echo ran >> '$D/ran'"; qrun
  expect_refused_before "prechecks: a fixture that is red with the base runner" 'r2-replay: fixture is not green on the branch' 1

  pc_refusals
  pc_merge
  pc_gates_open
}

pc_refusals() {
  qsetup pc-verdict; qverdict REQUIRED_CHANGES; qrun
  expect_refused_before "prechecks: a verdict that is not LGTM" "the latest review verdict of PR #7 is 'changes', not LGTM" 1
  qsetup pc-closed; FAKE_OPEN_STATE=closed qrun
  expect_refused_before "prechecks: a closed pull request" 'ready-replay: REFUSED ready-closed:' 1
  qsetup pc-idless; rbody x '- [ ] a box without id'; qrun
  expect_refused_before "prechecks: an open box without id" 'acceptance gate failed (an open box without id)' 1
  rsetup ready-pc-unlinked feat/x; rbranch t.sh "echo ran >> '$D/ran'"
  printf '<!-- acceptance:start -->\n- [x] done\n<!-- acceptance:end -->\n' > "$D/pr.md"; qrun
  expect_refused_before "prechecks: an unlinked pull request" 'ready-replay: REFUSED ready-unlinked:' 1
}

pc_merge() {
  qsetup pc-conflict; rmain f.txt other; qrun
  expect_refused_before "prechecks: a base conflict" 'ready-replay: REFUSED mergeable-conflicting:' 1
  qsetup pc-version
  ( cd "$D/work" && sed 's/0\.8\.80/0.8.90/' .claude-plugin/plugin.json > p.tmp && mv p.tmp .claude-plugin/plugin.json \
    && git commit -qam "branch: version" && git push -q origin "$LM_BRANCH" ) >/dev/null 2>&1
  main_commit "$D" 1 g.txt g; qrun
  expect_ready "prechecks: a conflict on the version files only is accepted"

  qsetup pc-audit-control; rbranch scripts/audit-baseline.json '{}'; rbranch scripts/guards.cjs 'process.exit(0)'; qrun
  expect_ready "prechecks: control, a passing audit"
  qsetup pc-audit; rbranch scripts/audit-baseline.json '{}'; rbranch scripts/guards.cjs 'process.exit(1)'; qrun
  expect_ready_refusal "prechecks: a failing audit of the merged tree" 'ready-replay: REFUSED ready-audit:' 1
  check_that "prechecks: audit: refused before the first box" test ! -e "$D/ran"
  check_that "prechecks: audit: no record, no status" test ! -e "$D/log.comment" -a "$(status_calls)" = 0
}

pc_gates_open() {
  qsetup pc-gate 'gate|Alex confirms the wording'; rbody ' '; qverdict REQUIRED_CHANGES; qrun
  expect_ready_refusal "prechecks: with only a human gate open the verdict is not checked" 'pull request #7 stays in draft: human gates ac:2 not ticked' 0
  check_that "prechecks: open gate: the replay ran" test -e "$D/ran"
  check_that "prechecks: open gate: the command ticked, the gate left open" test "$(boxes 1 2)" = '[x][ ]'
  check_that "prechecks: open gate: the status is set" test "$(status_calls)" = 1
  check_that "prechecks: open gate: no undraft" test "$(grep -c 'gh pr ready' "$D/log" || true)" = 0
  check_that "prechecks: open gate: the comment says so" said 'Human gates: ac:2; not ticked: ac:2'
}

# ---- status ----------------------------------------------------------------------------------
# status_on <label> <sha>: exactly one status call, a success of the context, on <sha>
status_on() {
  check_that "$1" test "$(status_calls)" = 1 -a "$(grep -c "POST repos/o/r/statuses/$2 -f state=success -f context=lgtmgate/proof-replay " "$D/log" || true)" = 1
}

case_ready_status() {
  local head
  qsetup st; head="$(head_of "$D")"; rmain base.txt moved; qrun
  expect_ready "status: a green ready replay"
  status_on "status: set once, on the proved PR head" "$head"
  qsetup st-red 'non-regression|3|true'; qrun
  check_that "status: none on a red" test "$rc" = 1 -a "$(status_calls)" = 0

  rrsetup ready-st-record; rrecord; rrun
  expect_skip "status: a merge on a record"
  status_on "status: the merge sets it on the commit it pushes (record path)" "$(head_of "$D")"
  rrsetup ready-st-replay; head="$(head_of "$D")"; rrun
  expect_merge "status: a merge that replays"
  check_that "status: it pushed a new commit" test "$(head_of "$D")" != "$head"
  status_on "status: the merge sets it on the commit it pushes (replay path)" "$(head_of "$D")"
  rrsetup ready-st-warn; FAKE_STATUS_FAIL=1 rrun
  expect_merge "status: a failed status write does not stop the merge"
  check_that "status: the failure warns with its name" has 'lead-merge: replay-status: the commit status lgtmgate/proof-replay was not set'

  # `mergeable-conflicting` is also a run reason, so the names of the script are looked up in their own section
  awk '/^## /{ mine = ($0 == "## Ready replay") } mine' "$ROOT/docs/consumer-reference.md" > "$BASE/ready-section.md"
  check_that "status: each name of the script has one entry under Ready replay" rows_of "$BASE/ready-section.md" \
    mergeable-conflicting ready-closed ready-unlinked ready-audit ready-head-moved
  check_that "status: replay-status has one entry in docs/consumer-reference.md" rows_of "$ROOT/docs/consumer-reference.md" replay-status
}

# ---- hollow-first (#1001): the hollow check before the review, --hollow-only --------------------
# hf_serve: a pull request that was never reviewed (no LGTM): the check needs none
hf_serve() { echo '[]' > "$D/comments.json"; : > "$D/comments.keep"; mkdir -p "$D/work/.pipeline" "$D/t"; }
hf_run() { RUN_FLAGS="--hollow-only --dir $D/work --token t.h ${HF_FLAGS:-}" RUN_ENV="TMPDIR=$D/t ${HF_ENV:-}" qrun; }
hf_line() { [ "$(cat "$D/work/.pipeline/ready-replay-7")" = "$1" ]; }
# hf_list <edit|dup>: change the published list comment (#1001 C1: --hollow-only still checks the list before it runs a box command)
hf_list() {
  python3 - "$D/issues/9.comments" "$1" <<'PY'
import json, sys
path, mode = sys.argv[1:3]
comments = json.load(open(path))
if mode == "edit":
    comments[0]["updated_at"] = "2026-01-02T00:00:00Z"
else:
    twin = dict(comments[0]); twin["id"] = comments[0]["id"] + 1
    comments.append(twin)
json.dump(comments, open(path, "w"))
PY
}

case_ready_hollow_first() {
  qsetup hf-hollow 'change|0|true'; hf_serve; hf_run
  expect_ready_refusal "hollow-first: a change box passing on the old version is refused" 'ready-replay: REFUSED replay-hollow: change box ac:2 already gives its expected code 0 on the old version' 1
  check_that "hollow-first: no box ran on the final tree" test ! -e "$D/ran"
  check_that "hollow-first: nothing is posted, ticked, set as a status or undrafted" nothing_written
  check_that "hollow-first: the boxes stay open" test "$(boxes 1 2)" = '[ ][ ]'
  check_that "hollow-first: the result line names the box" hf_line 'REPLAY t.h 1 no 0 replay-hollow 2:0:-:-:0'

  qsetup hf-ok 'change|0|false'; hf_serve; hf_run
  check_that "hollow-first: every change box failing on the old version is exit 0" test "$rc" -eq 0 && has 'ready-replay: hollow check green'
  check_that "hollow-first: green: nothing written, still a draft" nothing_written
  check_that "hollow-first: green: no box ran on the final tree" test ! -e "$D/ran"
  check_that "hollow-first: green: the result line" hf_line 'REPLAY t.h 0 no 0 -'

  qsetup hf-expect1 'change|1|false'; hf_serve; hf_run
  check_that "hollow-first: outside a sandbox a box expecting 1 is judged, and hollow" test "$rc" -eq 1 && has 'REFUSED replay-hollow: change box ac:2 already gives its expected code 1'

  qsetup hf-sandbox 'change|0|true' 'change|1|false'; hf_serve; HF_ENV="SANDBOX_RUNTIME=1" hf_run
  check_that "hollow-first: in a sandbox a box expecting 0 is judged and refused" test "$rc" -eq 1 && has 'REFUSED replay-hollow: change box ac:2'
  check_that "hollow-first: in a sandbox the box expecting 1 is not judged" test "$(grep -c 'ac:3' "$D/out" || true)" = 0
  check_that "hollow-first: sandbox: the result line names the hollow box only" hf_line 'REPLAY t.h 1 yes 0 replay-hollow 2:0:-:-:0'

  qsetup hf-unjudged 'change|1|false'; hf_serve; HF_ENV="SANDBOX_RUNTIME=1" hf_run
  check_that "hollow-first: only a not judged box is exit 0" test "$rc" -eq 0 && has 'not judged in a sandbox: 2:1:-:-:-'
  check_that "hollow-first: sandbox: the box is in the result line" hf_line 'REPLAY t.h 0 yes 0 - 2:1:-:-:-'
  check_that "hollow-first: sandbox: nothing written" nothing_written

  qsetup hf-unlinked 'change|0|true'; hf_serve; rm -f "$D/issues/9.comments"; hf_run
  check_that "hollow-first: a pull request with no frozen list is refused as unlinked" test "$rc" -ne 0
  check_that "hollow-first: unlinked: nothing written" nothing_written

  # #1001 C1: the list is checked as for any linked pull request (all but the LGTM date and the human gates), and no box command runs
  qsetup hf-edited "change|0|echo ran >> '$D/ran'"; hf_list edit; hf_serve; hf_run
  check_that "hollow-first: a list edited after its publication is refused" test "$rc" -ne 0 && has 'was edited after its publication'
  check_that "hollow-first: edited list: no box command ran" test ! -e "$D/ran"
  qsetup hf-dup "change|0|echo ran >> '$D/ran'"; hf_list dup; hf_serve; hf_run
  check_that "hollow-first: two lists at the highest version are refused" test "$rc" -ne 0 && has 'two frozen-list comments at the highest version'
  check_that "hollow-first: duplicate list: no box command ran" test ! -e "$D/ran"
  qsetup hf-badlist "change|0|echo ran >> '$D/ran'; true"; hf_serve; hf_run
  check_that "hollow-first: a non-conforming list is refused" test "$rc" -ne 0 && has 'is not conforming'
  check_that "hollow-first: non-conforming list: no box command ran" test ! -e "$D/ran"
  qsetup hf-nolgtm 'change|0|false'; hf_serve; hf_run
  check_that "hollow-first: a clean list passes with no LGTM" test "$rc" -eq 0

  qsetup hf-slice 'change|0|true'; hf_serve; mkdir -p "$D/t/ready-replay-slice.o.r.7"; echo mine > "$D/t/ready-replay-slice.o.r.7/marker"
  HF_FLAGS="--slice 540" hf_run
  check_that "hollow-first: a sliced check ends like an unsliced one" test "$rc" -eq 1 && has 'REFUSED replay-hollow: change box ac:2'
  check_that "hollow-first: a sliced check leaves the slice folder of the final replay alone" test "$(cat "$D/t/ready-replay-slice.o.r.7/marker" 2>/dev/null)" = mine
}
