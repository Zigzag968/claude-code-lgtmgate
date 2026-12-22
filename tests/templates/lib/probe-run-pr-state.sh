#!/usr/bin/env bash
# pr-state.sh end to end, case (j) (sourced by tests/templates/test-probe-run.sh, never executed).
# (j) pr-state.sh end to end (#84): stub gh first on PATH. No network.
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
PS="$ROOT/scripts/runtime/pr-state.sh"
if command -v jq >/dev/null 2>&1; then
  PSD="$WORK/ps"; mkdir -p "$PSD/bin" "$PSD/wt"
  cat > "$PSD/bin/gh" <<'GHEOF'
#!/usr/bin/env bash
[ -n "${GH_FAIL:-}" ] && exit 1
case "$*" in
  *"pr view"*)
    if [ -n "${GH_ACC:-}" ]; then
      jq -nc --arg b "$GH_ACC" '{headRefName:"feat/issue-84",headRefOid:"abc123",body:$b,commits:[],comments:[]}'
      exit 0
    fi
    if [ -n "${GH_CI:-}" ]; then
      # [184] the statusCheckRollup served for the ciState cases: failing, pending, empty or absent (the field not returned)
      case "$GH_CI" in
        failing) ROLL='[{"__typename":"CheckRun","conclusion":"SUCCESS","name":"a","status":"COMPLETED"},{"__typename":"CheckRun","conclusion":"FAILURE","name":"b","status":"COMPLETED"}]' ;;
        pending) ROLL='[{"__typename":"CheckRun","conclusion":"SUCCESS","name":"a","status":"COMPLETED"},{"__typename":"CheckRun","conclusion":"","name":"b","status":"IN_PROGRESS"}]' ;;
        context-failing) ROLL='[{"__typename":"StatusContext","context":"ci","state":"FAILURE"}]' ;;
        context-pending) ROLL='[{"__typename":"StatusContext","context":"ci","state":"PENDING"}]' ;;
        cancelled) ROLL='[{"__typename":"CheckRun","conclusion":"CANCELLED","name":"a","status":"COMPLETED"}]' ;;
        timed-out) ROLL='[{"__typename":"CheckRun","conclusion":"TIMED_OUT","name":"a","status":"COMPLETED"}]' ;;
        mixed) ROLL='[{"__typename":"CheckRun","conclusion":"SUCCESS","name":"guards","status":"COMPLETED"},{"__typename":"CheckRun","conclusion":"NEUTRAL","name":"neutral","status":"COMPLETED"},{"__typename":"CheckRun","conclusion":"","name":"CodeQL","status":"IN_PROGRESS"},{"__typename":"StatusContext","context":"legacy/ci","state":"FAILURE"},{"__typename":"StatusContext","context":"legacy/wait","state":"PENDING"},{"__typename":"CheckRun","conclusion":"FAILURE","name":"dup","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"__typename":"CheckRun","conclusion":"SUCCESS","name":"dup","status":"COMPLETED","startedAt":"2026-01-01T00:05:00Z"}]' ;;
        # [184] a superseded run stays in the rollup: only the LATEST entry per (name, workflowName) counts (startedAt; an entry
        # with none, or the zero date of a queued run, is the newest attempt); a StatusContext keeps its latest per context
        dup-cancel-then-ok) ROLL='[{"__typename":"CheckRun","conclusion":"CANCELLED","name":"guards","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z","workflowName":"ci"},{"__typename":"CheckRun","conclusion":"SUCCESS","name":"guards","status":"COMPLETED","startedAt":"2026-01-01T00:05:00Z","workflowName":"ci"}]' ;;
        dup-cancel-then-ok-rev) ROLL='[{"__typename":"CheckRun","conclusion":"SUCCESS","name":"guards","status":"COMPLETED","startedAt":"2026-01-01T00:05:00Z","workflowName":"ci"},{"__typename":"CheckRun","conclusion":"CANCELLED","name":"guards","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z","workflowName":"ci"}]' ;;
        dup-ok-then-fail) ROLL='[{"__typename":"CheckRun","conclusion":"SUCCESS","name":"guards","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z","workflowName":"ci"},{"__typename":"CheckRun","conclusion":"FAILURE","name":"guards","status":"COMPLETED","startedAt":"2026-01-01T00:05:00Z","workflowName":"ci"}]' ;;
        dup-two-workflows) ROLL='[{"__typename":"CheckRun","conclusion":"SUCCESS","name":"build","status":"COMPLETED","startedAt":"2026-01-01T00:05:00Z","workflowName":"a"},{"__typename":"CheckRun","conclusion":"FAILURE","name":"build","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z","workflowName":"b"}]' ;;
        dup-two-workflows-ok) ROLL='[{"__typename":"CheckRun","conclusion":"CANCELLED","name":"build","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z","workflowName":"a"},{"__typename":"CheckRun","conclusion":"SUCCESS","name":"build","status":"COMPLETED","startedAt":"2026-01-01T00:05:00Z","workflowName":"a"},{"__typename":"CheckRun","conclusion":"SUCCESS","name":"build","status":"COMPLETED","startedAt":"2026-01-01T00:01:00Z","workflowName":"b"}]' ;;
        dup-newer-no-start) ROLL='[{"__typename":"CheckRun","conclusion":"SUCCESS","name":"guards","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z","workflowName":"ci"},{"__typename":"CheckRun","conclusion":"","name":"guards","status":"QUEUED","workflowName":"ci"}]' ;;
        dup-newer-no-start-first) ROLL='[{"__typename":"CheckRun","conclusion":"","name":"guards","status":"QUEUED","workflowName":"ci"},{"__typename":"CheckRun","conclusion":"FAILURE","name":"guards","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z","workflowName":"ci"}]' ;;
        dup-newer-zero-start) ROLL='[{"__typename":"CheckRun","conclusion":"FAILURE","name":"guards","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z","workflowName":"ci"},{"__typename":"CheckRun","conclusion":"","name":"guards","status":"QUEUED","startedAt":"0001-01-01T00:00:00Z","workflowName":"ci"}]' ;;
        dup-context-cancel-ok) ROLL='[{"__typename":"StatusContext","context":"ci","state":"FAILURE","createdAt":"2026-01-01T00:00:00Z"},{"__typename":"StatusContext","context":"ci","state":"SUCCESS","createdAt":"2026-01-01T00:05:00Z"}]' ;;
        dup-context-ok-fail) ROLL='[{"__typename":"StatusContext","context":"ci","state":"SUCCESS","createdAt":"2026-01-01T00:00:00Z"},{"__typename":"StatusContext","context":"ci","state":"FAILURE","createdAt":"2026-01-01T00:05:00Z"}]' ;;
        dup-context-no-date) ROLL='[{"__typename":"StatusContext","context":"ci","state":"FAILURE"},{"__typename":"StatusContext","context":"ci","state":"SUCCESS"}]' ;;
        none) ROLL='[]' ;;
        *) ROLL='' ;;
      esac
      if [ -n "$ROLL" ]; then
        jq -nc --argjson r "$ROLL" '{headRefName:"feat/issue-84",headRefOid:"abc123",body:"hello body",commits:[],comments:[],statusCheckRollup:$r}'
      else
        jq -nc '{headRefName:"feat/issue-84",headRefOid:"abc123",body:"hello body",commits:[],comments:[]}'
      fi
      exit 0
    fi
    if [ -n "${GH_MARKER:-}" ]; then
      # [965] comments shaped like the observed payload (id, node_id, created_at, body): a bare push-note, an old marker, then the marker under test
      SHA1=1111111111111111111111111111111111111111
      SHA2=2222222222222222222222222222222222222222
      case "$GH_MARKER" in
        bare) CM='[]' ;;
        two) CM="[{\"id\":\"IC_a\",\"node_id\":\"n1\",\"created_at\":\"2026-01-01T00:10:00Z\",\"authorAssociation\":\"OWNER\",\"body\":\"<!-- pipeline-review-round pr=7 sha=$SHA1 -->\\nREQUIRED_CHANGES\"},{\"id\":\"IC_b\",\"node_id\":\"n2\",\"created_at\":\"2026-01-01T00:20:00Z\",\"authorAssociation\":\"OWNER\",\"body\":\"<!-- pipeline-review-round 1 -->\\nnote\"},{\"id\":\"IC_c\",\"node_id\":\"n3\",\"created_at\":\"2026-01-01T00:30:00Z\",\"authorAssociation\":\"OWNER\",\"body\":\"<!-- pipeline-review-round pr=7 sha=$SHA2 -->\\nLGTM\"}]" ;;
        other-pr) CM="[{\"id\":\"IC_d\",\"node_id\":\"n4\",\"created_at\":\"2026-01-01T00:30:00Z\",\"authorAssociation\":\"OWNER\",\"body\":\"<!-- pipeline-review-round pr=8 sha=$SHA2 -->\\nLGTM\"}]" ;;
        badsha) CM='[{"id":"IC_e","node_id":"n5","created_at":"2026-01-01T00:30:00Z","authorAssociation":"OWNER","body":"<!-- pipeline-review-round pr=7 sha=ZZZZ -->\nLGTM"}]' ;;
        nocomments) jq -nc '{headRefName:"feat/issue-84",headRefOid:"abc123",body:"hello body",commits:[]}'; exit 0 ;;
      esac
      jq -nc --argjson c "$CM" '{headRefName:"feat/issue-84",headRefOid:"abc123",body:"hello body",commits:[],comments:$c}'
      exit 0
    fi
    if [ -n "${GH_FILES:-}" ]; then
      # [229] 100 changed files, the length at which gh's cap makes a list indistinguishable from a truncated one
      jq -nc '{headRefName:"feat/issue-84",headRefOid:"abc123",body:"hello body",commits:[],comments:[],files:[range(0;100) | {path:("f\(.).md"),additions:1,deletions:0,changeType:"ADDED"}]}'
      exit 0
    fi
    cat <<'JSON'
{"headRefName":"feat/issue-84","headRefOid":"abc123","body":"hello body","mergeable":"MERGEABLE","mergeStateStatus":"CLEAN",
 "files":[{"path":"a.md","additions":1,"deletions":1,"changeType":"MODIFIED"},{"path":"dir/b.md","additions":2,"deletions":0,"changeType":"ADDED"}],
 "statusCheckRollup":[{"__typename":"CheckRun","conclusion":"SUCCESS","name":"guards","status":"COMPLETED","workflowName":"guards"},{"__typename":"CheckRun","conclusion":"SKIPPED","name":"extra","status":"COMPLETED"}],
 "commits":[{"committedDate":"2026-01-01T00:10:00Z"},{"committedDate":"2026-01-01T00:20:00Z"}],
 "comments":[{"id":"IC_1","isMinimized":false,"authorAssociation":"OWNER","body":"<!-- pipeline-review-round 1 -->\nverdict"},
             {"id":"IC_2","isMinimized":true,"authorAssociation":"OWNER","body":"<!-- pipeline-review-round 0 -->\nold"},
             {"id":"IC_3","isMinimized":false,"body":"unrelated comment"}]}
JSON
    ;;
  *"issue list"*)
    if [ -n "${GH_MANY:-}" ]; then
      jq -nc '[range(0;1000) | {number:., createdAt:"2026-01-01T00:40:00Z", url:"u"}]'
    else
      echo '[{"number":90,"createdAt":"2026-01-01T00:40:00Z","url":"https://github.com/o/r/issues/90","title":"x"},{"number":91,"createdAt":"2026-01-01T00:50:00Z","url":"https://github.com/o/r/issues/91"}]'
    fi
    ;;
  *) exit 1 ;;
esac
GHEOF
  chmod +x "$PSD/bin/gh"

  OUT="$(PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r)"; RC=$?
  ok=0
  [ "$RC" -eq 0 ] && [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = "1" ] && ok=1
  check "pr-state.sh: exit 0 and exactly one line" "$ok"
  ok=0
  [ "$(printf '%s' "$OUT" | jq -c '[.headRefName, .headRefOid, .mergeable, .mergeStateStatus, .lastCommitDate, .commitCount]')" = '["feat/issue-84","abc123","MERGEABLE","CLEAN","2026-01-01T00:20:00Z",2]' ] && ok=1
  check "pr-state.sh: head, mergeability, last commit date and commit count from one gh call" "$ok"
  ok=0
  [ "$(printf '%s' "$OUT" | jq -c '.reviewCommentIds')" = '["IC_1"]' ] && ok=1
  check "pr-state.sh: reviewCommentIds keeps only un-minimized pipeline-review-round comments" "$ok"
  ok=0
  printf '%s' "$OUT" | jq -e '(.bodyDigest | test("^[0-9a-f]{12}$")) and (.now | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"))' >/dev/null 2>&1 && ok=1
  check "pr-state.sh: 12-hex bodyDigest and an ISO now" "$ok"
  ok=0
  [ "$(printf '%s' "$OUT" | jq -c '[.openIssues, .openIssuesTruncated]')" = '[null,false]' ] && ok=1
  check "pr-state.sh: openIssues is null without --since" "$ok"

  OUT2="$(PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r --since 2026-01-01T00:00:00Z)"
  ok=0
  [ "$(printf '%s' "$OUT2" | jq -c '[(.openIssues | map(.number)), .openIssuesTruncated]')" = '[[90,91],false]' ] && ok=1
  check "pr-state.sh: --since lists the open issues created in the window (number, createdAt, url only)" "$ok"
  ok=0
  [ "$(printf '%s' "$OUT" | jq -r .bodyDigest)" = "$(printf '%s' "$OUT2" | jq -r .bodyDigest)" ] && ok=1
  check "pr-state.sh: bodyDigest is stable for an unchanged body" "$ok"

  OUT3="$(GH_MANY=1 PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --since 2026-01-01T00:00:00Z)"
  ok=0
  [ "$(printf '%s' "$OUT3" | jq -c '[.openIssues, .openIssuesTruncated]')" = '[null,true]' ] && ok=1
  check "pr-state.sh: exactly the scan limit (1000) issues -> openIssues null, openIssuesTruncated true" "$ok"

  OUT4="$(GH_FAIL=1 PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --since 2026-01-01T00:00:00Z)"; RC=$?
  ok=0
  [ "$RC" -eq 0 ] && [ "$(printf '%s\n' "$OUT4" | wc -l | tr -d ' ')" = "1" ] \
    && [ "$(printf '%s' "$OUT4" | jq -c '[.headRefOid, .bodyDigest, .commitCount, .reviewCommentIds, .openIssues]')" = '[null,null,null,null,null]' ] \
    && printf '%s' "$OUT4" | jq -e '.now | length > 0' >/dev/null 2>&1 && ok=1
  check "pr-state.sh: failing gh -> nulls but now still set, exit 0, one line" "$ok"

  # [965] reviewMarker: the sha of the latest sha-bearing marker of the PR, "none", or null when unreadable
  rm_of() { GH_MARKER="$1" PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r | jq -c '.reviewMarker'; }
  ok=0
  [ "$(rm_of two)" = '"2222222222222222222222222222222222222222"' ] && [ "$(rm_of bare)" = '"none"' ] \
    && [ "$(rm_of other-pr)" = '"none"' ] && [ "$(printf '%s' "$OUT" | jq -c '.reviewMarker')" = '"none"' ] && ok=1
  check "[965] pr-state.sh: reviewMarker is the latest sha-bearing marker of this PR, none for a bare push-note or another PR's marker" "$ok"
  ok=0
  [ "$(rm_of badsha)" = '"none"' ] && [ "$(rm_of nocomments)" = 'null' ] && [ "$(printf '%s' "$OUT4" | jq -c '.reviewMarker')" = 'null' ] && ok=1
  check "[965] pr-state.sh: reviewMarker is none for a marker with a malformed sha, null with no comments field or a failing gh" "$ok"
  ok=0
  out_marker="$(node -e '
    const { PARSERS } = require(process.argv[1])
    const p = (o) => PARSERS["pr-state"](JSON.stringify(o), "", 0)
    const h = "0123456789abcdef0123456789abcdef01234567"
    const has = (v) => Object.prototype.hasOwnProperty.call(v, "reviewMarker")
    const good = p({ reviewMarker: h }).reviewMarker === h && p({ reviewMarker: "none" }).reviewMarker === "none"
    const nulled = [p({ reviewMarker: null }), p({ reviewMarker: "ABC" }), p({ reviewMarker: h.toUpperCase() }), p({ reviewMarker: h + "0" }), p({ reviewMarker: 5 })].every((v) => has(v) && v.reviewMarker === null)
    process.stdout.write(good && nulled && !has(p({})) ? "OK" : "BAD")
  ' "$PR")"
  [ "$out_marker" = "OK" ] && ok=1
  check "[965] pr-state parser keeps reviewMarker (none or 40 lowercase hex), null for any other value, absent when absent" "$ok"

  # [229, 990] files: the changed paths are no longer in the line (templates/pr-files.cjs reads them, tests/scripts/test-pr-files.sh); with
  # 100 files from gh or a failing gh the key stays absent
  ok=0
  [ "$(printf '%s' "$OUT" | jq -c 'has("files")')" = 'false' ] && ok=1
  check "pr-state.sh: the line carries no files key (the changed paths travel by pr-files.cjs)" "$ok"
  OUT9="$(GH_FILES=many PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r)"
  ok=0
  [ "$(printf '%s' "$OUT9" | jq -c 'has("files")')" = 'false' ] && ok=1
  check "pr-state.sh: 100 files from gh -> still no files key" "$ok"
  ok=0
  [ "$(printf '%s' "$OUT4" | jq -c 'has("files")')" = 'false' ] && ok=1
  check "pr-state.sh: failing gh -> no files key" "$ok"
  ok=0
  out_files="$(node -e '
    const { PARSERS } = require(process.argv[1])
    const p = (o) => PARSERS["pr-state"](JSON.stringify(o), "", 0)
    const has = (v) => Object.prototype.hasOwnProperty.call(v, "files")
    const kept = p({ files: ["a.md", "b/c.md"] })
    const dropped = [p({ files: null }), p({ files: "a.md" }), p({ files: ["a.md", 3] }), p({})]
    process.stdout.write(JSON.stringify(kept.files) === "[\"a.md\",\"b/c.md\"]" && dropped.every((v) => !v.error && !has(v)) ? "OK" : "BAD")
  ' "$PR")"
  [ "$out_files" = "OK" ] && ok=1
  check "pr-state parser keeps files of an old recorded line (a list of strings), drops it otherwise" "$ok"

  # [183] acceptanceChecked: the ids ticked in the body's acceptance block (the fence-aware reader of the tick), [] without a block
  ok=0
  [ "$(printf '%s' "$OUT" | jq -c '.acceptanceChecked')" = '[]' ] && ok=1
  check "[183] pr-state.sh: acceptanceChecked is [] for a body without an acceptance block" "$ok"
  ACC_BODY='x
<!-- acceptance:start -->
- [x] <!-- ac:3 --> c
- [ ] <!-- ac:2 --> b
- [x] <!-- ac:1 --> a
- [x] ticked line without an id
<!-- acceptance:end -->
```
<!-- acceptance:start -->
- [x] <!-- ac:9 --> an example
<!-- acceptance:end -->
```'
  OUT6="$(GH_ACC="$ACC_BODY" PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r)"
  ok=0
  [ "$(printf '%s' "$OUT6" | jq -c '.acceptanceChecked')" = '[1,3]' ] && ok=1
  check "[183] pr-state.sh: acceptanceChecked lists the ticked ids of the real block, ascending, not the fenced example's" "$ok"
  ok=0
  [ "$(printf '%s' "$OUT4" | jq -c '.acceptanceChecked')" = 'null' ] && ok=1
  check "[183] pr-state.sh: failing gh -> acceptanceChecked null" "$ok"
  ok=0
  out6="$(printf '%s\n' "$OUT6" | node -e '
    const { PARSERS } = require(process.argv[1])
    const v = PARSERS["pr-state"](require("fs").readFileSync(0, "utf8"), "", 0)
    process.stdout.write(v.error ? "ERR" : JSON.stringify(v.acceptanceChecked))
  ' "$PR")"
  [ "$out6" = "[1,3]" ] && ok=1
  check "[183] pr-state parser keeps acceptanceChecked (a list of positive integers, else null)" "$ok"

  # [405] acceptanceOpen: the open boxes of the real block (id-less ones included; ticked lines and the fenced example not)
  ok=0
  OUT10="$(GH_ACC="$(printf 'x\n<!-- acceptance:start -->\n- [ ] first\n- [ ] second\n- [x] done\n<!-- acceptance:end -->')" PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r)"
  [ "$(printf '%s' "$OUT6" | jq -c '.acceptanceOpen')" = '1' ] && [ "$(printf '%s' "$OUT10" | jq -c '.acceptanceOpen')" = '2' ] && ok=1
  check "[405] pr-state.sh: acceptanceOpen counts the open boxes of the real block (id-less included, ticked and fenced not)" "$ok"
  ok=0
  [ "$(printf '%s' "$OUT4" | jq -c '.acceptanceOpen')" = 'null' ] && ok=1
  check "[405] pr-state.sh: failing gh -> acceptanceOpen null" "$ok"
  ok=0
  out_open="$(node -e '
    const { PARSERS } = require(process.argv[1])
    const p = (o) => PARSERS["pr-state"](JSON.stringify(o), "", 0)
    const has = (v) => Object.prototype.hasOwnProperty.call(v, "acceptanceOpen")
    const kept = [p({ acceptanceOpen: 2 }), p({ acceptanceOpen: 0 })]
    const dropped = [p({ acceptanceOpen: null }), p({ acceptanceOpen: "2" }), p({ acceptanceOpen: -1 }), p({ acceptanceOpen: 1.5 }), p({})]
    process.stdout.write(kept[0].acceptanceOpen === 2 && kept[1].acceptanceOpen === 0 && dropped.every((v) => !v.error && !has(v)) ? "OK" : "BAD")
  ' "$PR")"
  [ "$out_open" = "OK" ] && ok=1
  check "[405] pr-state parser keeps acceptanceOpen (an integer >= 0), drops the key otherwise" "$ok"

  # [786] strayFiles (#789): the untracked or modified paths of the worktree outside .pipeline/, with no pull request and no network
  mkdir -p "$PSD/wtg/.pipeline"; git -C "$PSD/wtg" init -q 2>/dev/null
  ok=0
  [ "$(bash "$PS" --worktree "$PSD/wtg" | jq -c '.strayFiles')" = '[]' ] && ok=1
  check "[786] pr-state.sh: a clean git worktree with no --pr -> strayFiles []" "$ok"
  : > "$PSD/wtg/stray.tmp"; : > "$PSD/wtg/.pipeline/nick-pr-body-issue-1.md"; mkdir -p "$PSD/wtg/sub"; : > "$PSD/wtg/sub/b.txt"
  ok=0
  [ "$(bash "$PS" --worktree "$PSD/wtg" | jq -c '.strayFiles | sort')" = '["stray.tmp","sub/b.txt"]' ] && ok=1
  check "[786] pr-state.sh: untracked files are listed one by one, .pipeline/ is not" "$ok"
  ok=0
  [ "$(bash "$PS" --worktree "$PSD/wt" | jq -c '.strayFiles')" = 'null' ] && [ "$(PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --repo o/r | jq -c 'has("strayFiles")')" = 'false' ] && ok=1
  check "[786] pr-state.sh: a directory that is no git work tree -> strayFiles null; no --worktree -> no strayFiles key" "$ok"
  # [786] bodyFirstLine and bodyHasAcceptance: from the body of the same gh call
  OUT11="$(GH_ACC="$(printf 'Closes #5, Refs #9\r\nx\n<!-- acceptance:start -->\n- [ ] a\n<!-- acceptance:end -->')" PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r)"
  OUT12="$(GH_ACC="$(printf 'Closes #5\nno block here')" PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r)"
  ok=0
  [ "$(printf '%s' "$OUT11" | jq -c '[.bodyFirstLine, .bodyHasAcceptance]')" = '["Closes #5, Refs #9",true]' ] \
    && [ "$(printf '%s' "$OUT12" | jq -c '[.bodyFirstLine, .bodyHasAcceptance]')" = '["Closes #5",false]' ] && ok=1
  check "[786] pr-state.sh: bodyFirstLine is the first line (CR stripped), bodyHasAcceptance needs both markers" "$ok"
  ok=0
  [ "$(printf '%s' "$OUT4" | jq -c '[.bodyFirstLine, .bodyHasAcceptance]')" = '[null,null]' ] && ok=1
  check "[786] pr-state.sh: failing gh -> bodyFirstLine and bodyHasAcceptance null" "$ok"
  ok=0
  out_786="$(node -e '
    const { PARSERS } = require(process.argv[1])
    const p = (o) => PARSERS["pr-state"](JSON.stringify(o), "", 0)
    const kept = p({ strayFiles: ["a"], bodyFirstLine: "x", bodyHasAcceptance: false })
    const dropped = p({ strayFiles: [1], bodyFirstLine: 3, bodyHasAcceptance: "yes" })
    const none = p({ strayFiles: null, bodyFirstLine: null, bodyHasAcceptance: null })
    const has = (v) => ["strayFiles", "bodyFirstLine", "bodyHasAcceptance"].filter((k) => k in v).length
    process.stdout.write(kept.strayFiles[0] === "a" && kept.bodyFirstLine === "x" && kept.bodyHasAcceptance === false && has(dropped) === 0 && has(none) === 0 ? "OK" : "BAD")
  ' "$PR")"
  [ "$out_786" = "OK" ] && ok=1
  check "[786] pr-state parser keeps strayFiles, bodyFirstLine and bodyHasAcceptance only when well formed" "$ok"

  # [184] ciState: the state of every check on the head, derived from the statusCheckRollup of the same gh call
  ci_of() { PATH="$PSD/bin:$PATH" GH_CI="$1" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r | jq -r '.ciState'; }
  ok=0
  [ "$(printf '%s' "$OUT" | jq -r '.ciState')" = 'green' ] \
    && [ "$(ci_of failing)" = 'failing' ] && [ "$(ci_of pending)" = 'pending' ] && [ "$(ci_of none)" = 'none' ] \
    && [ "$(ci_of context-failing)" = 'failing' ] && [ "$(ci_of context-pending)" = 'pending' ] \
    && [ "$(ci_of cancelled)" = 'failing' ] && [ "$(ci_of timed-out)" = 'failing' ] \
    && [ "$(ci_of absent)" = 'null' ] && [ "$(printf '%s' "$OUT4" | jq -r '.ciState')" = 'null' ] && ok=1
  check "[184] pr-state.sh: ciState is green|failing|pending|none for the rollups (CheckRun and StatusContext entries) and null when gh fails or the field is absent" "$ok"
  ok=0
  cip="$(for j in '{"ciState":"green"}' '{"ciState":"failing"}' '{"ciState":"pending"}' '{"ciState":"none"}' '{"ciState":"weird"}' '{"ciState":true}' '{}'; do
    printf '%s\n' "$j" | node -e '
      const { PARSERS } = require(process.argv[1])
      const v = PARSERS["pr-state"](require("fs").readFileSync(0, "utf8"), "", 0)
      process.stdout.write(v.error ? "ERR;" : JSON.stringify(v.ciState) + ";")
    ' "$PR"
  done)"
  [ "$cip" = '"green";"failing";"pending";"none";null;null;null;' ] && ok=1
  check "[184] pr-state parser keeps ciState from {green,failing,pending,none}, else null" "$ok"
  # [184] ciChecks: the per-check map {name: green|failing|pending} from the SAME per-entry classification (CheckRun .name,
  # StatusContext .context; SKIPPED/NEUTRAL green; two entries of one (name, workflowName): the LATEST by startedAt wins; two workflows: the worst of the two); null when the rollup is absent
  cc_of() { PATH="$PSD/bin:$PATH" GH_CI="$1" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r | jq -cS '.ciChecks'; }
  ok=0
  [ "$(printf '%s' "$OUT" | jq -cS '.ciChecks')" = '{"extra":"green","guards":"green"}' ] \
    && [ "$(cc_of mixed)" = '{"CodeQL":"pending","dup":"green","guards":"green","legacy/ci":"failing","legacy/wait":"pending","neutral":"green"}' ] \
    && [ "$(cc_of failing)" = '{"a":"green","b":"failing"}' ] && [ "$(cc_of pending)" = '{"a":"green","b":"pending"}' ] \
    && [ "$(cc_of cancelled)" = '{"a":"failing"}' ] && [ "$(cc_of none)" = '{}' ] \
    && [ "$(cc_of absent)" = 'null' ] && [ "$(printf '%s' "$OUT4" | jq -c '.ciChecks')" = 'null' ] && ok=1
  check "[184] pr-state.sh: ciChecks maps each check name to green|failing|pending (CheckRun name, StatusContext context), {} for an empty rollup, null when gh fails or the field is absent" "$ok"
  # [184] a superseded run (a concurrency cancel) never outvotes the latest one, in ciState and in ciChecks alike
  ok=0
  [ "$(ci_of dup-cancel-then-ok)" = 'green' ] && [ "$(cc_of dup-cancel-then-ok)" = '{"guards":"green"}' ] \
    && [ "$(ci_of dup-cancel-then-ok-rev)" = 'green' ] && [ "$(cc_of dup-cancel-then-ok-rev)" = '{"guards":"green"}' ] \
    && [ "$(ci_of dup-ok-then-fail)" = 'failing' ] && [ "$(cc_of dup-ok-then-fail)" = '{"guards":"failing"}' ] \
    && [ "$(ci_of dup-two-workflows)" = 'failing' ] && [ "$(cc_of dup-two-workflows)" = '{"build":"failing"}' ] \
    && [ "$(ci_of dup-two-workflows-ok)" = 'green' ] && [ "$(cc_of dup-two-workflows-ok)" = '{"build":"green"}' ] \
    && [ "$(ci_of dup-newer-no-start)" = 'pending' ] && [ "$(cc_of dup-newer-no-start)" = '{"guards":"pending"}' ] \
    && [ "$(ci_of dup-newer-no-start-first)" = 'pending' ] && [ "$(cc_of dup-newer-no-start-first)" = '{"guards":"pending"}' ] \
    && [ "$(ci_of dup-newer-zero-start)" = 'pending' ] && [ "$(cc_of dup-newer-zero-start)" = '{"guards":"pending"}' ] \
    && [ "$(ci_of dup-context-cancel-ok)" = 'green' ] && [ "$(cc_of dup-context-cancel-ok)" = '{"ci":"green"}' ] \
    && [ "$(ci_of dup-context-ok-fail)" = 'failing' ] && [ "$(cc_of dup-context-ok-fail)" = '{"ci":"failing"}' ] \
    && [ "$(ci_of dup-context-no-date)" = 'green' ] && [ "$(cc_of dup-context-no-date)" = '{"ci":"green"}' ] && ok=1
  check "[184] pr-state.sh: of two entries with one check name only the LATEST counts (startedAt; none or the zero date = newest; StatusContext by createdAt, else the last occurrence), per workflowName, in ciState and ciChecks" "$ok"
  ok=0
  ccp="$(for j in '{"ciChecks":{"guards":"green","CodeQL":"pending","x":"failing"}}' '{"ciChecks":{}}' '{"ciChecks":{"a":"green","b":"weird"}}' '{"ciChecks":{"a":1}}' '{"ciChecks":{"a":null}}' '{"ciChecks":["a"]}' '{"ciChecks":"green"}' '{"ciChecks":null}' '{}' '{"ciChecks":{"__proto__":"green","constructor":"green","ok":"green"}}'; do
    printf '%s\n' "$j" | node -e '
      const { PARSERS } = require(process.argv[1])
      const v = PARSERS["pr-state"](require("fs").readFileSync(0, "utf8"), "", 0)
      const c = v.ciChecks
      const plain = c !== null && typeof c === "object" && Object.getPrototypeOf(c) === Object.prototype
      process.stdout.write(v.error ? "ERR;" : JSON.stringify(c === null ? null : Object.keys(c).sort().map((k) => [k, c[k]])) + (c === null || plain ? "" : "!") + ";")
    ' "$PR"
  done)"
  [ "$ccp" = '[["CodeQL","pending"],["guards","green"],["x","failing"]];[];[["a","green"]];[];[];null;null;null;null;[["ok","green"]];' ] && ok=1
  check "[184] pr-state parser keeps ciChecks only as a plain object of green|failing|pending entries, else null (a bogus value drops its entry; a non-object gives null; __proto__ and constructor keys are dropped)" "$ok"

  # [164] decisionLog: the round lines of the real decision-log block (trimmed, heading dropped), [] without a block, null when gh fails
  DL_BODY='Closes #164
<!-- decision-log:start -->
## Decision log
- round 0 — REQUIRED_CHANGES (1 blocker)
- round 1 — LGTM
<!-- decision-log:end -->'
  OUT7="$(GH_ACC="$DL_BODY" PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r)"
  ok=0
  [ "$(printf '%s' "$OUT7" | jq -c '.decisionLog')" = '["- round 0 — REQUIRED_CHANGES (1 blocker)","- round 1 — LGTM"]' ] \
    && [ "$(printf '%s' "$OUT" | jq -c '.decisionLog')" = '[]' ] \
    && [ "$(printf '%s' "$OUT4" | jq -c '.decisionLog')" = 'null' ] && ok=1
  check "[164] pr-state.sh: decisionLog lists the round lines of the real block (trimmed, heading dropped), [] for a body without a block, null when gh fails" "$ok"
  ok=0
  dlp="$(for j in '{"decisionLog":["- round 0 — LGTM"]}' '{"decisionLog":"x"}' '{"decisionLog":["a",1]}' '{}'; do
    printf '%s\n' "$j" | node -e '
      const { PARSERS } = require(process.argv[1])
      const v = PARSERS["pr-state"](require("fs").readFileSync(0, "utf8"), "", 0)
      process.stdout.write(v.error ? "ERR;" : JSON.stringify(v.decisionLog) + ";")
    ' "$PR"
  done)"
  [ "$dlp" = '["- round 0 — LGTM"];null;null;null;' ] && ok=1
  check "[164] pr-state parser keeps decisionLog (a list of strings, else null)" "$ok"

  # [164] pr-body-splice.cjs: a block whose end marker is indented stays ONE block; the entries mode reads the real block
  SPL="$ROOT/scripts/runtime/pr-body-splice.cjs"
  printf 'Closes #146\n\n<!-- decision-log:start -->\n  ## Decision log\n  - round 0 — REQUIRED_CHANGES (1 blocker)\n  <!-- decision-log:end -->\n' > "$WORK/dl-pre.md"
  printf '<!-- decision-log:start -->\n## Decision log\n- round 0 — a\n- round 1 — b\n<!-- decision-log:end -->\n' > "$WORK/dl-text.md"
  ok=0
  node "$SPL" splice decision-log "$WORK/dl-pre.md" "$WORK/dl-text.md" "$WORK/dl-out.md" \
    && [ "$(grep -c 'decision-log:start' "$WORK/dl-out.md")" = "1" ] && [ "$(grep -c 'decision-log:end' "$WORK/dl-out.md")" = "1" ] \
    && grep -q -- '- round 1 — b' "$WORK/dl-out.md" && ! grep -q 'REQUIRED_CHANGES' "$WORK/dl-out.md" && ok=1
  check "[164] pr-body-splice.cjs splice decision-log replaces a block whose end marker is indented: one start marker" "$ok"
  ok=0
  [ "$(node "$SPL" entries "$WORK/dl-out.md")" = '["- round 0 — a","- round 1 — b"]' ] \
    && [ "$(printf 'no block here\n' | node "$SPL" entries -)" = '[]' ] && ok=1
  check "[164] pr-body-splice.cjs entries prints the round lines of the real block as a JSON array ([] with no block)" "$ok"

  # [164] a legacy body with 3 decision-log blocks (PR #146 shape: indented end markers): one pair after a splice, every round kept
  # in body order, the text outside the blocks untouched; pr-state.sh lists the rounds of all the blocks
  printf 'Closes #146\n\n<!-- decision-log:start -->\n  ## Decision log\n  - round 0 — a\n  <!-- decision-log:end -->\n\nmiddle\n\n<!-- decision-log:start -->\n  ## Decision log\n  - round 1 — b\n  <!-- decision-log:end -->\n\n<!-- acceptance:start -->\n- [ ] <!-- ac:1 --> x\n<!-- acceptance:end -->\n\n<!-- decision-log:start -->\n  ## Decision log\n  - round 2 — c\n  <!-- decision-log:end -->\n' > "$WORK/dl3-pre.md"
  printf '<!-- decision-log:start -->\n## Decision log\n- round 0 — a\n- round 1 — b\n- round 2 — c\n- round 3 — d\n<!-- decision-log:end -->\n' > "$WORK/dl3-text.md"
  printf 'Closes #146\n\n\nmiddle\n\n\n<!-- acceptance:start -->\n- [ ] <!-- ac:1 --> x\n<!-- acceptance:end -->\n\n<!-- decision-log:start -->\n## Decision log\n- round 0 — a\n- round 1 — b\n- round 2 — c\n- round 3 — d\n<!-- decision-log:end -->\n' > "$WORK/dl3-want.md"
  ok=0
  [ "$(node "$SPL" entries "$WORK/dl3-pre.md")" = '["- round 0 — a","- round 1 — b","- round 2 — c"]' ] \
    && node "$SPL" splice decision-log "$WORK/dl3-pre.md" "$WORK/dl3-text.md" "$WORK/dl3-out.md" \
    && [ "$(grep -c 'decision-log:start' "$WORK/dl3-out.md")" = "1" ] && [ "$(grep -c 'decision-log:end' "$WORK/dl3-out.md")" = "1" ] \
    && cmp -s "$WORK/dl3-out.md" "$WORK/dl3-want.md" && ok=1
  check "[164] pr-body-splice.cjs: 3 decision-log blocks (indented end markers) -> entries lists every round in order; splice leaves one pair, the text outside byte-identical" "$ok"
  OUT8="$(GH_ACC="$(cat "$WORK/dl3-pre.md")" PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r)"
  ok=0
  [ "$(printf '%s' "$OUT8" | jq -c '.decisionLog')" = '["- round 0 — a","- round 1 — b","- round 2 — c"]' ] && ok=1
  check "[164] pr-state.sh: decisionLog lists the rounds of ALL the decision-log blocks of the body, in body order" "$ok"

  ok=0
  out5="$(PATH="$PSD/bin:$PATH" bash "$PS" --pr 7 --worktree "$PSD/wt" --repo o/r | node -e '
    const { PARSERS } = require(process.argv[1])
    const v = PARSERS["pr-state"](require("fs").readFileSync(0, "utf8"), "", 0)
    process.stdout.write(v.error ? "ERR" : v.headRefOid + ":" + v.commitCount)
  ' "$PR")"
  [ "$out5" = "abc123:2" ] && ok=1
  check "pr-state.sh output round-trips through the pr-state parser" "$ok"

  # [631] review attestation: --mint-nonce writes the nonce and tries one empty record file; --nonce reads the keys back.
  psx() { PATH="$PSD/bin:$PATH" CLAUDE_CODE_PLUGIN_CACHE_DIR="$PLUG" bash "$PS" --pr 7 --repo o/r "$@"; }
  PLUG="$WORK/plug631"; mkdir -p "$PLUG/data/lgtmgate-x" "$PLUG/data/other-y" "$PSD/wt631"
  N631="0123456789abcdef"
  out="$(psx --worktree "$PSD/wt631")"
  [ "$(printf '%s' "$out" | jq -c 'has("nonce") or has("forgeable") or has("reviewKeys")')" = "false" ] && ok=1 || ok=0
  check "[631] pr-state.sh: no flag, no nonce / forgeable / reviewKeys key" "$ok"
  out="$(psx --worktree "$PSD/wt631" --mint-nonce 1)"
  M="$(printf '%s' "$out" | jq -r '.nonce')"
  ok=0
  case "$M" in *[!0-9a-f]*|'') ;; *) [ ${#M} -eq 16 ] && [ "$(cat "$PSD/wt631/.pipeline/review-nonce")" = "$M" ] && [ "$(printf '%s' "$out" | jq -r '.forgeable')" = "true" ] && ok=1 ;; esac
  check "[631] pr-state.sh: --mint-nonce writes .pipeline/review-nonce, prints nonce and forgeable true for a writable lgtmgate-* directory" "$ok"
  [ -f "$PLUG/data/lgtmgate-x/review-attest-$M.jsonl" ] && [ ! -s "$PLUG/data/lgtmgate-x/review-attest-$M.jsonl" ] && [ -z "$(find "$PSD/wt631" -name 'review-attest*')" ] && [ ! -e "$PLUG/data/other-y/review-attest-$M.jsonl" ] && ok=1 || ok=0
  check "[631] pr-state.sh: the forgeable test leaves one EMPTY record file in the lgtmgate-* directory, nothing in the worktree or another directory" "$ok"
  PLUG2="$WORK/plug631b"; mkdir -p "$PLUG2/data/other-y"
  out="$(PATH="$PSD/bin:$PATH" CLAUDE_CODE_PLUGIN_CACHE_DIR="$PLUG2" bash "$PS" --pr 7 --repo o/r --worktree "$PSD/wt631" --mint-nonce 1)"
  [ "$(printf '%s' "$out" | jq -r '.forgeable')" = "false" ] && ok=1 || ok=0
  check "[631] pr-state.sh: forgeable false with no lgtmgate-* directory (a directory not named lgtmgate-* does not count)" "$ok"
  if [ "$(id -u)" = "0" ]; then echo "SKIP - [631] mode-555 record directory (root)"; else
    PLUG3="$WORK/plug631c"; mkdir -p "$PLUG3/data/lgtmgate-ro"; chmod 555 "$PLUG3/data/lgtmgate-ro"
    out="$(PATH="$PSD/bin:$PATH" CLAUDE_CODE_PLUGIN_CACHE_DIR="$PLUG3" bash "$PS" --pr 7 --repo o/r --worktree "$PSD/wt631" --mint-nonce 1)"
    chmod 755 "$PLUG3/data/lgtmgate-ro"
    [ "$(printf '%s' "$out" | jq -r '.forgeable')" = "false" ] && ok=1 || ok=0
    check "[631] pr-state.sh: forgeable false for a mode-555 record directory" "$ok"
  fi
  printf '%s\n' '{"nonce":"0123456789abcdef","key":"aaaaaaaaaaaaaaaa"}' '{"nonce":"0123456789abcdef","key":"bbbbbbbbbbbbbbbb"}' 'not json' '{"nonce":"0123456789abcdef","key":"aaaaaaaaaaaaaaaa"}' '{"nonce":"fedcba9876543210","key":"cccccccccccccccc"}' '{"nonce":"0123456789abcdef","key":"short"}' > "$PLUG/data/lgtmgate-x/review-attest-$N631.jsonl"
  mkdir -p "$PSD/wt631/.pipeline"; printf '%s\n' '{"nonce":"0123456789abcdef","key":"dddddddddddddddd"}' > "$PSD/wt631/.pipeline/review-attest-$N631.jsonl"
  printf '%s\n' '{"nonce":"0123456789abcdef","key":"eeeeeeeeeeeeeeee"}' > "$PLUG/data/other-y/review-attest-$N631.jsonl"
  out="$(psx --worktree "$PSD/wt631" --nonce "$N631")"
  [ "$(printf '%s' "$out" | jq -c '.reviewKeys')" = '["aaaaaaaaaaaaaaaa","bbbbbbbbbbbbbbbb"]' ] && ok=1 || ok=0
  check "[631] pr-state.sh: --nonce lists the distinct keys of that nonce only (another nonce, a bad line, a short key, a planted worktree record and a directory not named lgtmgate-* are ignored)" "$ok"
  out="$(psx --worktree "$PSD/wt631" --nonce 1111111111111111)"
  [ "$(printf '%s' "$out" | jq -c '.reviewKeys')" = '[]' ] && ok=1 || ok=0
  check "[631] pr-state.sh: --nonce of a window with no record gives []" "$ok"
  # [678] a retried window start runs --mint-nonce twice: one nonce stays on disk and the window end that carries it reads its keys.
  out="$(psx --worktree "$PSD/wt631" --mint-nonce 1)"; M1="$(printf '%s' "$out" | jq -r '.nonce')"
  out="$(psx --worktree "$PSD/wt631" --mint-nonce 1)"; M2="$(printf '%s' "$out" | jq -r '.nonce')"
  printf '%s\n' "{\"nonce\":\"$M2\",\"key\":\"aaaaaaaaaaaaaaaa\"}" > "$PLUG/data/lgtmgate-x/review-attest-$M2.jsonl"
  ok=0
  if [ -n "$M1" ] && [ "$M1" != "$M2" ] && [ "$(cat "$PSD/wt631/.pipeline/review-nonce")" = "$M2" ] \
    && [ "$(find "$PSD/wt631/.pipeline" -name 'review-nonce*' | wc -l | tr -d ' ')" = "1" ] \
    && [ "$(psx --worktree "$PSD/wt631" --nonce "$M2" | jq -c '.reviewKeys')" = '["aaaaaaaaaaaaaaaa"]' ] \
    && [ "$(psx --worktree "$PSD/wt631" --nonce "$M1" | jq -c '.reviewKeys')" = '[]' ]; then ok=1; fi
  check "[678] pr-state.sh: two --mint-nonce runs leave one nonce on disk (the window end that carries the kept nonce reads its record)" "$ok"
  ok=1
  for bad in "../x" "0123456789ABCDEF" "short" "0123456789abcdef0" "a/b"; do
    out="$(psx --worktree "$PSD/wt631" --nonce "$bad")"
    [ "$(printf '%s' "$out" | jq -c '.reviewKeys')" = '[]' ] || ok=0
  done
  check "[631] pr-state.sh: a --nonce that is not 16 lowercase hex (also one holding / or ..) gives []" "$ok"
  ok=0
  out6="$(printf '%s' '{"pr":{},"nonce":"0123456789abcdef","forgeable":false,"reviewKeys":["aaaaaaaaaaaaaaaa"]}' | node -e '
    const { PARSERS } = require(process.argv[1])
    const v = PARSERS["pr-state"](require("fs").readFileSync(0, "utf8"), "", 0)
    const w = PARSERS["pr-state"](JSON.stringify({ nonce: "xyz", forgeable: "yes", reviewKeys: ["bad"] }), "", 0)
    process.stdout.write(JSON.stringify([v.nonce, v.forgeable, v.reviewKeys, "nonce" in w, "forgeable" in w, "reviewKeys" in w]))
  ' "$PR")"
  [ "$out6" = '["0123456789abcdef",false,["aaaaaaaaaaaaaaaa"],false,false,false]' ] && ok=1
  check "[631] pr-state parser keeps nonce, forgeable and reviewKeys only when well formed" "$ok"
else
  echo "SKIP - pr-state.sh e2e needs jq"
fi

