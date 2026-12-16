#!/usr/bin/env bash
# The cases of tests/scripts/test-proof-replay.sh about the pull request: its comment, its body, its boxes and the refusals.

# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
R2_CONFIG='{"engineRepo": true, "r2Scope": {"issueType": "bug", "paths": ["workflows/"], "fixtureDir": "fixtures/incidents"}}'
r2_text() { # the engine's own text of the fixture box of issue 9
  node -e 'const e = require(process.argv[1]).loadEngine(); process.stdout.write(e.r2ItemTextFor(JSON.parse(process.argv[2]).r2Scope, "bug", 9, ["workflows/x.js"]))' \
    "$ROOT/scripts/lib/list-check.cjs" "$R2_CONFIG"
}
# the stand-in offline runner of main: a workflow carrying " fix" is green, any other is red
FAKE_RUNNER="const fs = require('fs'); process.exit(fs.readFileSync(process.argv[process.argv.indexOf('--fp') + 1], 'utf8').includes(' fix') ? 0 : 1)"
r2_setup() { # <name> <issue-9 labels> <with-fixture 0|1>: an engine repo, a branch changing workflows/, a list ending with the fixture box
  rsetup "$1"; printf '%s\n' "$2" > "$D/issues/9.labels"
  rmain .claude/pipeline.config.json "$R2_CONFIG"; rmain scripts/run-offline.cjs "$FAKE_RUNNER"
  ( cd "$D/work" && echo '// fix' >> workflows/deliver-pipeline.js && git add -A && git commit -qm "fix: engine" && git push -q origin "$LM_BRANCH" ) >/dev/null 2>&1
  [ "$3" = 0 ] || rbranch fixtures/incidents/9-replay.json '{}'
  rlist 'change|0|bash t.sh' "fixture|$(r2_text)"; rbody
}

case_comment() {
  rsetup comment
  LIST_VERSION=2 LIST_EXTRA='{"reasons": [{"id": 2, "reason": "reworded"}], "diff": {"kept": [{"from": 1, "to": 1}], "changed": [{"from": 2, "reason": "reworded", "to": 2}], "added": []}}' \
    rlist 'change|0|bash t.sh' 'non-regression|0|test -f f.txt' 'gate|Alex confirms the wording'
  printf 'open tech-debt\n' > "$D/issues/12.labels"; rbranch f.txt '// DEBT(#12): owed'
  rbody x '- [x] exception: skip the lint pass — needs a config migration — #12'; rrun
  expect_merge "comment: a green replay merges"
  check_that "comment: per box the command, the final code and the old version" said '- ac:1 change: `bash t.sh` expected 0, got 0, old version 127'
  check_that "comment: a non-regression box has no old version" said '- ac:2 non-regression: `test -f f.txt` expected 0, got 0'
  check_that "comment: the list used" said 'List used: issue #9 version 2.'
  check_that "comment: the replayed SHA" said "Replayed SHA: $(head_of "$D")."
  check_that "comment: the human gates" said 'Human gates: ac:3 ticked'
  check_that "comment: the exceptions" said 'Exceptions: - [x] exception: skip the lint pass'
  check_that "comment: the removal reasons" said 'Removed or modified boxes: ac:2: reworded'
  check_that "comment: the diff with the previous list" said 'Diff with the previous list: kept ac:1, changed ac:2, added none'
  check_that "comment: posted before the merge" test "$(grep -n 'POST repos/o/r/issues/7/comments' "$D/log" | head -n 1 | cut -d: -f1)" -lt "$(grep -n 'gh pr merge' "$D/log" | cut -d: -f1)"
  rsetup comment-red; rlist 'change|0|bash t.sh' 'non-regression|3|test -f f.txt'; rbody; rrun
  expect_refusal "comment: a red box refuses" replay-red 1
  check_that "comment: posted on a refusal citing the pushed SHA" said "<!-- pipeline-proof-replay pr=7 sha=$(head_of "$D") "
  check_that "comment: the verdict line names the refusal" said 'REFUSED replay-red'
}

case_fixture() {
  r2_setup fx 'open type:bug' 1; rrun
  expect_merge "fixture: the engine's fixture box is proven by the red/green replay"
  check_that "fixture: the comment names the proof" said 'Fixture box: ac:2 proven by fixtures/incidents/9-replay.json'
  check_that "fixture: the box is ticked" test "$(box_state 2)" = x
  r2_setup fx-unnamed 'open type:bug' 0; printf 'open tech-debt\n' > "$D/issues/12.labels"; rbranch f.txt '// DEBT(#12): owed'
  rbody x '- [x] exception: fixture waived — replay needs a recorded run — #12'; rrun
  check_that "fixture: an exception line not naming the fixture does not skip it" test "$rc" -ne 0
  check_that "fixture: refused on the missing fixture" has 'FAIL: r2-waiver'
  r2_setup fx-label 'open type:feature' 0; rrun
  expect_refusal "fixture: whatever the labels say, a fixture box with no fixture refuses" replay-fixture 1
  r2_setup fx-norunner 'open type:feature' 1
  ( cd "$D/other" && git checkout -q main && git pull -q && git rm -q scripts/run-offline.cjs && git commit -qm "main: no runner" && git push -q origin main ) >/dev/null 2>&1
  rrun
  expect_refusal "fixture: a fixture replay that cannot run (no runner on the base) refuses" replay-fixture 1
  r2_setup fx-named 'open type:bug' 0; printf 'open tech-debt\n' > "$D/issues/12.labels"; rbranch f.txt '// DEBT(#12): owed'
  rbody x '- [x] exception: no fixtures/incidents/9- replay — it needs a recorded run — #12'; rrun
  expect_merge "fixture: an exception line naming the fixture passes"
  check_that "fixture: the comment shows the waiver" said 'Fixture box: ac:2 waived by an exception line, left unticked'
  check_that "fixture: a waived box stays unticked" test "$(box_state 2)" = ' '
  r2_setup fx-waived-extra 'open type:bug' 0; printf 'open tech-debt\n' > "$D/issues/12.labels"; rbranch f.txt '// DEBT(#12): owed'
  rbody x $'- [x] exception: no fixtures/incidents/9- replay — it needs a recorded run — #12\n-  [ ] <!-- ac:9 --> x'; rrun
  expect_refusal "fixture: a waived box does not let another open box through" replay-body 1
}

case_review_stage() {
  r2_setup rs 'open type:bug' 1; rrun
  expect_merge "review-stage: a review-only delivery on an engine bug merges with no manual tick flag"
  check_that "review-stage: the script ticked the fixture box after the replay" test "$(box_state 2)" = x
  check_that "review-stage: and the command box" test "$(box_state 1)" = x
}

case_tick() {
  rsetup tick; rlist 'change|0|bash t.sh' 'gate|Alex confirms the wording'; rbody; rrun
  expect_merge "tick: an open command box is replayed and the pull request merges"
  check_that "tick: the script ticked the command box" test "$(box_state 1)" = x
  rsetup tick-red; rlist 'change|0|bash t.sh' 'non-regression|0|false' 'gate|Alex confirms the wording'; rbody; rrun
  expect_refusal "tick: a red replay refuses" replay-red 1
  check_that "tick: nothing is ticked on a refusal, the passing box included" test "$(box_state 1)$(box_state 2)" = '  '
  check_that "tick: the human gate keeps the person's tick" test "$(box_state 3)" = x
  rsetup tick-ci; rlist 'change|0|bash t.sh'; rbody; run "$D" "$D/pr.md" 1; rc=$?
  check_that "tick: a red CI refuses the merge" test "$rc" -ne 0 -a "$(grep -c 'gh pr merge' "$D/log")" = 0
  check_that "tick: nothing is ticked when CI is red" test "$(box_state 1)" = ' '
  rsetup tick-late; rlist 'change|0|bash t.sh'; rbody
  printf '%s\n' '- [ ] <!-- ac:9 --> **ac:9** [human-gate] added during CI' > "$D/log.append"; rrun
  expect_refusal "tick: a box added during CI refuses the merge" replay-body 1
  check_that "tick: the added box is still in the body" grep -qF 'added during CI' "$D/body.md"
  check_that "tick: and nothing is ticked" test "$(box_state 1)" = ' '
  rsetup tick-late-form; rlist 'change|0|bash t.sh'; rbody
  printf '%s\n' '-  [ ] <!-- ac:9 --> added during CI' > "$D/log.append"; rrun
  expect_refusal "tick: an open box of an unusual form added during CI refuses the merge" replay-body 1
  rsetup tick-idless; rlist 'change|0|bash t.sh'; rbody x '- [ ] a box with no id'; rrun
  check_that "tick: an open box with no id still refuses" has 'acceptance gate failed'
  check_that "tick: before any push" test ! -s "$D/pushes" -a "$rc" -ne 0
}

case_human_gate() {
  rsetup gate; rlist 'change|0|bash t.sh' 'gate|Alex confirms the wording'; rbody ' '; rrun
  check_that "human-gate: an unticked gate refuses with the command boxes open" has 'human gate ac:2 is not ticked'
  check_that "human-gate: nothing pushed, rewritten or ticked" test ! -s "$D/pushes" -a ! -e "$D/log.patch" -a "$rc" -ne 0
  rbody x; rrun
  expect_merge "human-gate: ticked by a person, the replay runs and the merge passes"
  check_that "human-gate: the replay ran" said 'Human gates: ac:2 ticked'
}

case_flags() {
  local flag
  rsetup flags; rlist 'change|0|bash t.sh'; rbody
  for flag in '--tick-ids 1' '--tick-from-review'; do
    RUN_FLAGS="$flag" rrun
    check_that "flags: $flag is an unknown option" has "unknown option: ${flag%% *}"
    check_that "flags: $flag says the manual flags are gone" has 'the manual tick flags are gone'
    check_that "flags: $flag does nothing" test "$rc" -ne 0 -a ! -e "$D/log.patch"
  done
}

# the block of the served body must be the engine's renderChecklist of the list, ticked on <ids>
rendered_equals() { # <ids csv>
  node -e '
const lc = require(process.argv[1]), fs = require("fs")
const ticked = new Set(process.argv[4].split(",").map(Number))
const items = JSON.parse(fs.readFileSync(process.argv[2], "utf8"))
const want = lc.loadEngine().renderChecklist(items).split("\n").map((line, i) => (ticked.has(items[i].id) ? line.replace("- [ ]", "- [x]") : line))
const lines = fs.readFileSync(process.argv[3], "utf8").split("\n")
const got = lines.slice(lines.indexOf("<!-- acceptance:start -->") + 1, lines.indexOf("<!-- acceptance:end -->")).filter((line) => line.startsWith("- ["))
process.exit(JSON.stringify(got) === JSON.stringify(want) ? 0 : 1)
' "$ROOT/scripts/lib/list-check.cjs" "$D/issues/9.comments.items" "$D/body.md" "$1"
}

case_body() {
  rsetup body; rlist 'change|0|bash t.sh' 'non-regression|0|test -f f.txt' 'gate|Alex confirms the wording'
  rbody x 'proof-command ac:1: bash other.sh'
  sed -i.bak -e 's/^- \[ \] <!-- ac:1 --> \*\*ac:1\*\* /- [x] <!-- ac:1 --> /' "$D/pr.md"; rrun
  expect_merge "body: a hand edit of the block changes no replayed command"
  check_that "body: the comment names the list's command" said '`bash t.sh` expected 0, got 0'
  if said 'other.sh'; then bad "body: a command of the body reached the replay"; else ok "body: no command of the body is replayed"; fi
  check_that "body: the block is rewritten with the engine's renderChecklist lines, the gate tick kept" rendered_equals 1,2,3
  rsetup body-red; rlist 'change|0|bash t.sh' 'non-regression|0|false' 'gate|Alex confirms the wording'; rbody
  sed -i.bak -e 's/^- \[ \] <!-- ac:2 -->/- [x] <!-- ac:2 -->/' "$D/pr.md"; rrun
  expect_refusal "body: a box ticked by hand is replayed like any other" replay-red 1
  check_that "body: a command box ticked by hand restarts unticked" test "$(box_state 2)" = ' '
  check_that "body: the human gate ticked by a person keeps its tick" test "$(box_state 3)" = x
  body_stray 'an open unknown gate' '- [ ] <!-- ac:9 --> **ac:9** [human-gate] extra gate'
  body_stray 'an open unknown box' '- [ ] <!-- ac:2 --> **ac:2** extra requirement'
  body_stray 'a ticked unknown gate' '- [x] <!-- ac:9 --> **ac:9** [human-gate] extra ticked gate'
  body_stray 'a ticked unknown box' '- [x] <!-- ac:2 --> **ac:2** extra ticked requirement'
  body_stray 'a second ac:1 line' '- [ ] <!-- ac:1 --> **ac:1** duplicate id other text'
  body_stray 'an edited box text' '' 's/^- \[ \] <!-- ac:1 -->.*/- [x] <!-- ac:1 --> **ac:1** run `bash other.sh` instead/'
  body_open_form 'two spaces after the dash' '-  [ ] <!-- ac:9 --> x'
  body_open_form 'a compact id comment' '- [ ] <!--ac:9--> x'
  body_open_form 'no space after the box' '- [ ]<!-- ac:9 --> x'
  body_open_form 'a tab after the dash' $'-\t[ ] <!-- ac:9 --> x'
}

# <label> <open box line>: an open box the stray check does not read still refuses on the final body
body_open_form() {
  rsetup "body-form-${1// /-}"; rlist 'change|0|bash t.sh'; rbody x "$2"; rrun
  if [ "$rc" -eq 1 ] && has 'lead-merge: REFUSED replay-body:' && not_merged && [ "$(box_state 1)" = ' ' ] && grep -qxF -- "$2" "$D/body.md"; then
    ok "body: an open box with $1 refuses, nothing ticked, the line kept"
  else
    bad "body: an open box with $1 (rc=$rc): $(tail -n 4 "$D/out")"
  fi
}

# <label> <extra body line> [sed script on the body]: an id box that is not a line of the list refuses before any push
body_stray() {
  rsetup "body-stray-${1// /-}"; rlist 'change|0|bash t.sh'; rbody x "$2"
  [ -z "${3:-}" ] || sed -i.bak -e "$3" "$D/pr.md"
  rrun
  expect_refusal "body: $1 refuses" replay-body 1
  check_that "body: $1, nothing pushed or rewritten" test ! -s "$D/pushes" -a ! -e "$D/log.patch"
}

case_linked() {
  rsetup linked-empty; rlist 'change|0|bash t.sh'
  printf 'Closes #9\n\n<!-- acceptance:start -->\n<!-- acceptance:end -->\n' > "$D/pr.md"; rrun
  expect_merge "linked: a body whose block was emptied is still replayed"
  check_that "linked: the list is written back and ticked" test "$(box_state 1)" = x
  rsetup linked-lost; rlist 'change|0|bash t.sh'; printf 'Closes #9\n\nthe block was lost\n' > "$D/pr.md"; rrun
  check_that "linked: a body with no block at all is refused" test "$rc" -ne 0 -a ! -s "$D/pushes"
  rsetup linked-forced custom/x; LIST_EXTRA='{"expectedBranchName": "custom/x"}' rlist 'change|0|bash t.sh'; rbody; rrun
  expect_merge "linked: a forced branch recorded in the list is replayed"
  check_that "linked: its replay comment is posted" said 'List used: issue #9 version 1.'
  linked_references
}

# linked_pr <name> <first body line> [recorded branch]: a forced branch custom/x whose body header is <first body line>
linked_pr() {
  rsetup "$1" custom/x; LIST_EXTRA="{\"expectedBranchName\": \"${3:-custom/x}\"}" rlist 'change|0|bash t.sh'; rbody
  sed -i.bak -e "1s/.*/$2/" "$D/pr.md"
}
tick_all() { sed -i.bak -e 's/^- \[ \]/- [x]/' "$D/pr.md"; }
replayed() { [ "$rc" -eq 0 ] && ! not_merged && said 'List used: issue #9 version 1.'; }
merged_unlinked() { [ "$rc" -eq 0 ] && ! not_merged && [ ! -e "$D/log.comment" ]; }

# the header references of the link rule: closing keywords, `Refs` and `see`
linked_references() {
  local ref number=0 n
  for ref in 'Refs #9' 'Refs: #9' '(see #9)' 'see #9' 'Refs #404, #9'; do
    number=$((number + 1))
    linked_pr "linked-ref-$number" "$ref"; : > "$D/issues/404.404"; rrun
    check_that "linked: '$ref' on a forced branch is replayed" replayed
  done
  linked_pr linked-ref-red 'Refs #9'
  LIST_EXTRA='{"expectedBranchName": "custom/x"}' rlist 'change|0|bash t.sh' 'non-regression|0|false'; rbody
  sed -i.bak -e '1s/.*/Refs #9/' "$D/pr.md"; rrun
  expect_refusal "linked: 'Refs #9' with a red command refuses" replay-red 1
  linked_pr linked-ref-other 'Refs #9' custom/y; tick_all; rrun
  check_that "linked: a list recording another branch leaves it unlinked" merged_unlinked
  linked_pr linked-ref-dep 'Bumps x from 1 to 2.'
  printf 'Release notes: crash in #1234 (#99), #55 and #56.\nCommits: Merge pull request #777\n\n<!-- acceptance:start -->\n- [x] a\n<!-- acceptance:end -->\n' > "$D/pr.md"; rrun
  if merged_unlinked && ! grep -qE 'issues/(1234|99|55|56|777)/comments' "$D/log"; then
    ok "linked: a dependency-update body quoting bare upstream numbers is unlinked and reads none of them"
  else
    bad "linked: dependency-update body (rc=$rc): $(tail -n 4 "$D/out")"
  fi
  ref=''
  for n in $(seq 1001 1040); do ref="$ref see #$n"; done
  linked_pr linked-ref-missing "$ref" custom/y; tick_all
  for n in $(seq 1001 1040); do : > "$D/issues/$n.404"; done
  rrun
  check_that "linked: 40 references that do not exist are skipped and the pull request merges" merged_unlinked
  linked_pr linked-ref-502 'Refs #9'; tick_all; : > "$D/issues/9.comments.fail"; rrun
  if [ "$rc" -ne 0 ] && not_merged && has 'FAIL: list-check:'; then
    ok "linked: a candidate whose comments read answers HTTP 502 refuses"
  else
    bad "linked: HTTP 502 candidate (rc=$rc): $(tail -n 4 "$D/out")"
  fi
}

# <doc> <name>...: every name has one table row `| `name` |` in the document
rows_of() {
  node -e '
const [doc, ...names] = process.argv.slice(1)
const rows = require("fs").readFileSync(doc, "utf8").split("\n")
const missing = names.filter((name) => rows.filter((row) => row.startsWith("| `" + name + "` |")).length !== 1)
if (missing.length) { console.log("no single row for: " + missing.join(", ")); process.exit(1) }
' "$@"
}

case_reference() {
  local keys key
  D="$BASE/reference"; mkdir -p "$D"
  keys="$(node "$ROOT/scripts/lib/proof-replay.cjs" keys 2> "$D/out")"
  check_that "reference: the script names five keys" test "$(printf '%s\n' "$keys" | grep -c .)" = 5
  check_that "reference: each key has one line in docs/consumer-reference.md" rows_of "$ROOT/docs/consumer-reference.md" replayPrepare replayEnv replayTimeout testPaths replayPath
  for key in $keys; do check_that "reference: the key $key the script reads has its line" rows_of "$ROOT/docs/consumer-reference.md" "$key"; done
}

case_refusals() {
  rsetup ref-prepare; rcfg '{"replayPrepare": "exit 4"}'; rlist 'change|0|bash t.sh'; rbody; rrun
  expect_refusal "refusals: a failing preparation is an environment refusal (exit 3)" replay-prepare 3
  check_that "refusals: nothing ticked" test "$(box_state 1)" = ' '
  check_that "refusals: no box run, no retry" said 'expected 0, not run'
  rsetup ref-write; rlist 'change|0|bash t.sh'; rbody
  printf '.pii-patterns\n' >> "$D/work/.git/info/exclude"; printf 'marker :: Alex-secret-marker\n' > "$D/work/.pii-patterns"
  echo 'Alex-secret-marker' >> "$D/pr.md"; rrun
  expect_refusal "refusals: a body refused by the PII guard writes nothing" replay-write 3
  check_that "refusals: the body is never written, nothing merged" test ! -e "$D/log.patch"
  direct '{}' true 0000000000000000000000000000000000000000
  check_that "refusals: an unknown SHA is replay-clone, exit 3" test "$rc" -eq 3 -a "$(cut -f1 "$D/direct.out")" = replay-clone
  ( cd "$D/work" && git remote set-url origin "$D/nowhere.git" ); direct '{}' true deadbeef
  check_that "refusals: an unreachable origin is replay-network, exit 3" test "$rc" -eq 3 -a "$(cut -f1 "$D/direct.out")" = replay-network
  check_that "refusals: each refusal has one entry in docs/consumer-reference.md" rows_of "$ROOT/docs/consumer-reference.md" \
    replay-sandbox replay-config replay-disk replay-network replay-clone replay-prepare replay-write replay-red replay-hollow replay-timeout replay-fixture replay-body base-moved
}

case_comment_codes() {
  rsetup codes; rlist 'change|0|bash t.sh' 'non-regression|0|echo OUTPUT-$((40+2))'; rbody; rrun
  expect_merge "comment-codes: a command with output passes"
  check_that "comment-codes: the comment is posted" said '- ac:2 non-regression:'
  if said 'OUTPUT-42'; then bad "comment-codes: command output reached the comment"; else ok "comment-codes: codes only, never command output"; fi
  node -e '
const { renderComment } = require(process.argv[1])
const items = Array.from({ length: 400 }, (_, i) => ({ id: i + 1, humanGate: false, expectedExit: 0, type: "non-regression", command: "x".repeat(300) }))
const text = renderComment({ pr: "7", issue: "9", verdict: "GREEN", sha: "a", base: "main", "base-sha": "b", exceptionLines: [] }, { version: 1, items }, { boxes: {} })
process.exit(text.length <= 60000 && text.includes("[truncated:") && text.includes("issue #9, version 1") ? 0 : 1)
' "$ROOT/scripts/lib/proof-replay.cjs" > "$D/out" 2>&1
  rc=$?
  check_that "comment-codes: a comment too long is cut with a pointer to the list" test "$rc" -eq 0
}

# No line this pull request adds to the tests searches the source for text: a test proves behaviour. Reads the committed diff.
case_no_text_search() {
  D="$BASE/nts"; mkdir -p "$D"
  git -C "$ROOT" diff origin/main...HEAD -- tests/ templates/test-deliver-pipeline.js > "$D/diff" 2> "$D/out"
  python3 - "$D/diff" > "$D/out" 2>&1 <<'PY'
import re, sys
added = [line[1:] for line in open(sys.argv[1], encoding="utf-8") if line.startswith("+") and not line.startswith("+++")]
if not added:
    print("the diff against origin/main is empty: nothing to judge")
    sys.exit(1)
source = re.compile(r"(\$ROOT|\$REPO_ROOT|\$SRC)/(scripts|workflows|hooks|agents|skills)/|(readFileSync|resolve)\([^)]*['\"](scripts|workflows|hooks|agents|skills)/")
search = re.compile(r"(^|[^\w-])(grep|rg|awk|sed -n)\s|\.(includes|match|indexOf|search)\(")
found = [line for line in added if source.search(line) and search.search(line)]
print("\n".join(found))
sys.exit(1 if found else 0)
PY
  rc=$?
  check_that "no-text-search: no added test line searches the source for text" test "$rc" -eq 0
}
