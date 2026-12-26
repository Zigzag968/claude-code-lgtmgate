#!/usr/bin/env bash
# The proof replay of scripts/lead-merge.sh for a pull request linked to an issue (#756; docs/proof-replay.md). Sourced by it.
# bash 3.2 safe. Defines functions only; no side effect on source.
#   lm_open_boxes_replayable      rc 0 when every open box of the body is an id box of the block (the replay can settle it)
#   lm_replay_preflight           before any push: sandbox and configuration checks, the frozen list read, the body id boxes against it
#   lm_replay <pushed> <base-sha> <pre-bump tree>   after the push: block rewritten unticked, then either a valid green replay record
#                                 stands for the run (#821: no command runs, no comment is posted) or the commands and the fixture
#                                 are replayed and the comment posted
#   lm_replay_tick                just before the merge: the proven boxes ticked, only when the ticked body holds no open box
#                                 (lm_replay_final_gate: the merge gate again, the waived fixture line apart)
#   lm_replay_base_moved          just before the merge: the base tip must still be the one merged into the head
# They read the globals PR, REPO, SCRIPT_DIR, WORKFLOW, LM_ISSUE, LM_BASE, LM_DEFAULT, lm_tmp, exc_lines and use die(),
# lm_config_value (list-gates.sh), r2_scope_read, r2_fixtures_of, r2_replay_tip (merge-gates.sh), acceptance_* (acceptance-check.sh).
# Every refusal is one `lead-merge: REFUSED <name>:` line: exit 3 for the environment, exit 1 for a proof or for a body box the list
# does not hold (replay-body). Nothing is ticked on one.

LM_REPLAY_SHA=""
LM_BASE_SHA=""
LM_FIXTURE=""
LM_FIXTURE_STATE="unproven" # the record field of the fixture box: none | waived | proven | unproven
LM_TICK_IDS=""
LM_WAIVED_ID="" # the id of a fixture box waived by an exception line: it stays open on a green merge
lm_tmp="${lm_tmp:-}" # set by the caller before the first function runs
# Set by scripts/ready-replay.sh only (#822), empty for the merge: a refusal posts no comment; where .pii-patterns is looked up (a
# clone never holds it); the tree the record names when it is not the tree of LM_REPLAY_SHA; the human gates left unticked.
LM_NO_POST=""
LM_PII_DIR=""
LM_RECORD_TREE=""
LM_GATES_OPEN=""
# Set by scripts/ready-replay.sh only (#830): it runs inside a harness sandbox. Emptied here, so an inherited variable never opens the merge.
LM_SANDBOX_ACCEPTED=""
# Set by scripts/ready-replay.sh --token only (#823): the file its result line is built from. Emptied here, like the one above.
LM_REPLAY_NAMES=""

lm_replay_remedy() {
  case "$1" in
    replay-sandbox) echo "run it outside the harness sandbox: from a terminal, or from a Bash call the maintainer lets run outside the sandbox" ;;
    replay-config) echo "fix the key in .claude/pipeline.config.json on the default branch, or on the base branch when the line above names it" ;;
    replay-disk) echo "free at least 2 GiB where TMPDIR points" ;;
    replay-network)
      if [ -n "${SANDBOX_RUNTIME:-}" ]; then
        echo "the harness sandbox hides the SSH keys, so an SSH origin is read over HTTPS with the GitHub CLI: check gh auth status and that the sandbox allows the GitHub host, or run it outside the sandbox"
      else
        echo "check the network and the git credentials for origin"
      fi ;;
    replay-version-mismatch) echo "put the bin/ of the engine's plugin version first on the PATH, or call that version's scripts/ready-replay.sh by its absolute path, or restart the session that holds the old PATH" ;;
    replay-clone) echo "check that origin can be cloned and holds the pushed SHA" ;;
    replay-prepare) echo "make replayPrepare succeed in a fresh clone" ;;
    replay-write) echo "check the gh token permissions and .pii-patterns" ;;
    replay-red) echo "fix the code, or the command through a new plan" ;;
    replay-hollow) echo "give the box a command that fails without the change, through a new plan" ;;
    replay-timeout) echo "make the command faster or raise replayTimeout on the default branch" ;;
    replay-fixture) echo "add a fixture red on the base and green on the branch, or declare an exception line naming it" ;;
    replay-proof-wrong) echo "publish a new list through a new plan" ;;
    replay-proof-wrong-twice) echo "a person decides: fix the branch and relaunch the review, or close the pull request and plan again" ;;
    base-moved) echo "nothing to fix, the next run merges the new base" ;;
    mergeable-conflicting) echo "merge the base into the branch, resolve, push and get it reviewed" ;;
    ready-closed) echo "reopen the pull request" ;;
    ready-unlinked) echo "name the branch <branchPrefix>issue-<N> or publish the list of its issue" ;;
    ready-audit) echo "fix the audit findings in the branch, never raise the baseline" ;;
    ready-head-moved) echo "get the new head reviewed" ;;
    replay-body) echo "or put the acceptance block back to the lines of the list" ;;
    replay-draft) echo "relaunch the review (entryStage:\"review\"), which takes the pull request out of draft" ;;
    replay-slice) echo "make the step shorter than the slice, or run without --slice from a call with no 10 minute cap" ;;
    replay-lock) echo "wait for the other replay to end, or remove the folder it names when no replay runs" ;;
  esac
}

# lm_replay_say <name> <cause>: the one refusal line
lm_replay_say() {
  [ -z "$LM_REPLAY_NAMES" ] || printf '%s\n' "$1" >> "$LM_REPLAY_NAMES"
  # The refusal of a replayPath folder missing on the old version carries its own remedy: the generic one would contradict it (#974).
  local remedy
  remedy="; $(lm_replay_remedy "$1")"
  case "$2" in *'is missing on the old version;'*) remedy="" ;; esac
  echo "${LM_PREFIX:-lead-merge}: REFUSED $1: $2$remedy, then run ${LM_RERUN:-scripts/lead-merge.sh} $PR again; see docs/consumer-reference.md ($1)" >&2
}

# lm_replay_refuse <name> <cause> <exit code>: print the refusal, post the comment when a pushed SHA exists, exit
lm_replay_refuse() {
  lm_replay_say "$1" "$2"
  if [ -n "$LM_REPLAY_SHA" ] && [ -z "$LM_NO_POST" ] && [ "$1" != replay-write ]; then lm_replay_post "REFUSED $1"; fi
  exit "$3"
}

lm_open_boxes_replayable() { # <body>
  local all ids
  all="$(printf '%s\n' "$1" | _acc_gate_lines | grep -cE "${_acc_open_re:?}" || true)"
  ids="$(printf '%s\n' "$1" | { acceptance_extract_block || true; } | grep -cE '^[[:space:]]*-[[:space:]]*\[ \][[:space:]]*<!--[[:space:]]*ac:[[:space:]]*[0-9]+[[:space:]]*-->' || true)"
  [ "$all" -eq "$ids" ]
}

# lm_replay_stray <body>: refuse a body id box the frozen list does not hold, since the block rewrite would erase it
lm_replay_stray() {
  local out rc=0
  out="$(printf '%s' "$1" | node "$SCRIPT_DIR/lib/list-check.cjs" stray "$lm_tmp/list.json")" || rc=$?
  case "$rc" in
    0) ;;
    1) lm_replay_refuse replay-body "$out" 1 ;;
    *) die "the body boxes cannot be compared with the frozen list of issue #$LM_ISSUE; nothing merged" ;;
  esac
}

lm_replay_preflight() {
  local r2
  [ -z "${SANDBOX_RUNTIME:-}" ] || [ -n "$LM_SANDBOX_ACCEPTED" ] || lm_replay_refuse replay-sandbox "SANDBOX_RUNTIME is set, so this run is inside the harness sandbox" 3
  git show "origin/$LM_DEFAULT:.claude/pipeline.config.json" > "$lm_tmp/default-config.json" 2>/dev/null || echo '{}' > "$lm_tmp/default-config.json"
  node "$SCRIPT_DIR/lib/proof-replay.cjs" config < "$lm_tmp/default-config.json" > "$lm_tmp/settings.json" 2> "$lm_tmp/settings.err" \
    || lm_replay_refuse replay-config "$(head -n 1 "$lm_tmp/settings.err") (origin/$LM_DEFAULT)" 3
  r2="$(lm_config_value "origin/$LM_DEFAULT" 'print(json.dumps(cfg.get("r2Scope")))')"; [ -n "$r2" ] || r2=null
  node "$SCRIPT_DIR/lib/list-check.cjs" list "$LM_ISSUE" "$lm_tmp/issue-$LM_ISSUE.json" "$r2" "$lm_tmp/rendered.txt" > "$lm_tmp/list.json" \
    || die "the frozen list of issue #$LM_ISSUE cannot be read for the replay; nothing bumped, nothing merged"
  lm_replay_stray "$body" # the PR body read by the caller (step 1)
}

# lm_replay_base_keys (#1022): after LM_BASE_SHA is set, before any push. The keys the default branch leaves unset, among
# replayPrepare and testPaths, come from the base commit of the pull request (replay-base-keys.cjs), never from its branch.
lm_replay_base_keys() {
  [ "$LM_BASE" != "$LM_DEFAULT" ] || return 0
  git show "$LM_BASE_SHA:.claude/pipeline.config.json" > "$lm_tmp/base-keys.json" 2>/dev/null || return 0
  node "$SCRIPT_DIR/lib/proof-replay.cjs" config "$lm_tmp/base-keys.json" < "$lm_tmp/default-config.json" > "$lm_tmp/settings.json" 2> "$lm_tmp/settings.err" \
    || lm_replay_refuse replay-config "$(head -n 1 "$lm_tmp/settings.err") (origin/$LM_BASE)" 3 # the default branch passed the preflight
  cat "$lm_tmp/settings.err" >&2
}

# the merge gate on the ticked body: no box may stay open, the one rendered line of a waived fixture box apart
lm_replay_final_gate() {
  local waived=""
  if [ -n "$LM_WAIVED_ID" ]; then
    waived="$(grep -m 1 -F "<!-- ac:$LM_WAIVED_ID -->" "$lm_tmp/rendered.txt")" || die "cannot read the waived fixture line; nothing merged"
  fi
  LM_WAIVED_LINE="$waived" awk '{ line = $0; sub(/\r$/, "", line) } !skipped && line == ENVIRON["LM_WAIVED_LINE"] && line != "" { skipped = 1; next } { print }' \
    "$lm_tmp/newbody.txt" | acceptance_check_body \
    || lm_replay_refuse replay-body "the body still holds an open box (listed above); a person ticks an open human gate, any other line goes with a newly published list" 1
}

# lm_replay_body <csv of ids to tick> [final]: the acceptance block rewritten from the list; a human gate keeps what the body shows
lm_replay_body() {
  local keep body="" # acceptance_read_pr_body sets it
  acceptance_read_pr_body "$PR" "$REPO" || lm_replay_refuse replay-write "the PR body cannot be read" 3
  lm_replay_stray "$body"
  printf '%s' "$body" > "$lm_tmp/body.txt"
  keep="$(node "$SCRIPT_DIR/lib/proof-replay.cjs" ids "$lm_tmp/list.json" gates)" || die "cannot read the gates of the list"
  node "$SCRIPT_DIR/runtime/pr-body-splice.cjs" tick "$lm_tmp/body.txt" "$lm_tmp/rendered.txt" "$lm_tmp/newbody.txt" "$1" "$keep" \
    || lm_replay_refuse replay-write "the acceptance block cannot be rewritten (markers missing)" 3
  [ "${2:-}" != final ] || lm_replay_final_gate
  if cmp -s "$lm_tmp/body.txt" "$lm_tmp/newbody.txt"; then return 0; fi
  bash "$SCRIPT_DIR/runtime/pii-guard.sh" check ${LM_PII_DIR:+--dir "$LM_PII_DIR"} < "$lm_tmp/newbody.txt" > "$lm_tmp/pii.txt" 2>/dev/null \
    || lm_replay_refuse replay-write "pii-guard refused the PR body ($(sed 's/^pii-refused://' "$lm_tmp/pii.txt"))" 3
  gh api -X PATCH "repos/$REPO/pulls/$PR" -F "body=@$lm_tmp/newbody.txt" >/dev/null || lm_replay_refuse replay-write "the PR body cannot be written" 3
}

# lm_replay_post <verdict>: the replay comment (codes only), checked by pii-guard, posted over REST
lm_replay_post() {
  local sandbox=no
  [ -z "${SANDBOX_RUNTIME:-}" ] || sandbox=yes
  printf '%s\n' "${exc_lines-}" | cut -f3- | sed '/^$/d' > "$lm_tmp/exceptions.txt"
  node "$SCRIPT_DIR/lib/proof-replay.cjs" comment --out "$lm_tmp/comment.md" --list "$lm_tmp/list.json" --results "$lm_tmp/results.json" --verdict "$1" \
    --pr "$PR" --issue "$LM_ISSUE" --base "$LM_BASE" --base-sha "$LM_BASE_SHA" --sha "$LM_REPLAY_SHA" --fixture "$LM_FIXTURE" --exceptions "$lm_tmp/exceptions.txt" \
    --tree "${LM_RECORD_TREE:-$(git rev-parse --verify --quiet "$LM_REPLAY_SHA^{tree}" || true)}" --settings "$lm_tmp/settings.json" --sandbox "$sandbox" --fixture-state "$LM_FIXTURE_STATE" \
    --by "${LM_RERUN:-scripts/lead-merge.sh}" --gates-open "$LM_GATES_OPEN" \
    || lm_replay_refuse replay-write "the replay comment cannot be rendered" 3
  bash "$SCRIPT_DIR/runtime/pii-guard.sh" check ${LM_PII_DIR:+--dir "$LM_PII_DIR"} < "$lm_tmp/comment.md" > "$lm_tmp/pii.txt" 2>/dev/null \
    || lm_replay_refuse replay-write "pii-guard refused the replay comment ($(sed 's/^pii-refused://' "$lm_tmp/pii.txt"))" 3
  gh api -X POST "repos/$REPO/issues/$PR/comments" -F "body=@$lm_tmp/comment.md" >/dev/null || lm_replay_refuse replay-write "the replay comment cannot be posted" 3
}

# lm_set_proof_status <sha>: the commit status a repository may require; returns gh's code
lm_set_proof_status() {
  gh api -X POST "repos/$REPO/statuses/$1" -f state=success -f context=lgtmgate/proof-replay \
    -f "description=proof replay of the frozen acceptance list green" >/dev/null
}

# lm_replay_r2_dir: sets r2_dir from the r2Scope of the default branch; rc 1 when it is missing or invalid
lm_replay_r2_dir() {
  local scope
  scope="$(r2_scope_read "$lm_tmp/default-config.json")" || return 1
  r2_dir="$(printf '%s\n' "$scope" | sed -n 2p)"
}

# lm_fixture_refuse <cause>: the refusal of the fixture box; scripts/ready-replay.sh redefines it (a red record, #824)
lm_fixture_refuse() { lm_replay_refuse replay-fixture "$1" 1; }

# The engine's fixture box (list-check.cjs flags it): proven by the red/green replay of a fixture of the linked issue, or waived by an
# exception line naming that fixture. Sets LM_FIXTURE; LM_FIXTURE_ID is the id to tick ('' = none).
lm_replay_fixture() {
  local id fx found=""
  LM_FIXTURE_ID=""
  id="$(node "$SCRIPT_DIR/lib/proof-replay.cjs" ids "$lm_tmp/list.json" fixture)" || die "cannot read the fixture box of the list"
  [ -n "$id" ] || { LM_FIXTURE="none"; LM_FIXTURE_STATE="none"; return 0; }
  LM_FIXTURE="ac:$id refused"
  lm_replay_r2_dir || lm_replay_refuse replay-config "r2Scope is missing or invalid on origin/$LM_DEFAULT" 3
  if lm_r2_waived "$LM_ISSUE"; then
    LM_FIXTURE="ac:$id waived by an exception line, left unticked"; LM_FIXTURE_STATE="waived"; LM_WAIVED_ID="$id"; return 0
  fi
  r2_fixtures_of "$LM_REPLAY_SHA" "$LM_ISSUE" > "$lm_tmp/fixtures.list" || die "cannot diff the PR against origin/$LM_BASE"
  while IFS= read -r -d '' fx; do
    if git show "$LM_REPLAY_SHA:$fx" 2>/dev/null | python3 -c 'import json,sys; json.load(sys.stdin)' >/dev/null 2>&1; then found="$fx"; break; fi
  done < "$lm_tmp/fixtures.list"
  [ -n "$found" ] || lm_fixture_refuse "box ac:$id has no valid $r2_dir/$LM_ISSUE-*.json in the diff and no exception line naming it"
  (r2_replay_tip "$LM_REPLAY_SHA" "$found" "$lm_tmp") 2> "$lm_tmp/fixture.err" \
    || lm_fixture_refuse "$(grep -m 1 '^FAIL:' "$lm_tmp/fixture.err" || tail -n 1 "$lm_tmp/fixture.err")"
  LM_FIXTURE="ac:$id proven by $found"
  LM_FIXTURE_ID="$id"
  LM_FIXTURE_STATE="proven"
}

# lm_replay_record <pre-bump tree> (both replay scripts, #831): rc 0 when a valid green replay record stands for the replay (sets LM_TICK_IDS, LM_WAIVED_ID).
# The comments are read again here, so a red posted since step 1a counts. Any read or parse failure is rc 1: the proofs are replayed.
lm_replay_record() {
  local fixture waived=no login out kind first second proved="" ids=""
  fixture="$(node "$SCRIPT_DIR/lib/proof-replay.cjs" ids "$lm_tmp/list.json" fixture)" || return 1
  if [ -n "$fixture" ] && lm_replay_r2_dir && lm_r2_waived "$LM_ISSUE"; then waived=yes; fi
  gh api "repos/$REPO/issues/$PR/comments" --paginate > "$lm_tmp/record-comments.json" || return 1
  login="$(gh api user --jq .login)" || login=""
  out="$(node "$SCRIPT_DIR/lib/proof-replay.cjs" record "$PR" "$lm_tmp/record-comments.json" "$login" "$lm_tmp/list.json" "$lm_tmp/settings.json" "$LM_BASE_SHA" "$1" "$waived")" || return 1
  while IFS=$'\t' read -r kind first second; do
    case "$kind" in
      ignored) echo "${LM_PREFIX:-lead-merge}: replay record ignored ($first): $second; see docs/consumer-reference.md ($first)" ;;
      invalid) echo "${LM_PREFIX:-lead-merge}: replay record not used ($first): $second; the proofs are replayed; see docs/consumer-reference.md ($first)" ;;
      valid) proved="$first"; ids="$second" ;;
    esac
  done <<EOF
$out
EOF
  [ -n "$proved" ] || return 1
  LM_TICK_IDS="$ids"
  [ "$waived" = no ] || LM_WAIVED_ID="$fixture"
  echo "${LM_PREFIX:-lead-merge}: no proof replay: a green replay record proved commit $proved"
}

lm_replay() { # <pushed-sha> <sha of the base merged into it> <tree of the head before the version bump>
  local out rc=0 proven
  LM_REPLAY_SHA="$1"; LM_BASE_SHA="$2"
  lm_replay_body ""
  # no replay runs on the record path, so a later refusal posts no replay comment
  if lm_replay_record "$3"; then LM_REPLAY_SHA=""; return 0; fi
  out="$(node "$SCRIPT_DIR/lib/proof-replay.cjs" run "$lm_tmp/list.json" "$lm_tmp/settings.json" "$LM_BASE" "$LM_BASE_SHA" "$LM_REPLAY_SHA" "$lm_tmp/results.json")" || rc=$?
  case "$rc" in
    0) ;;
    1|3) lm_replay_refuse "${out%%	*}" "${out#*	}" "$rc" ;;
    *) die "the proof replay did not finish (exit $rc); nothing ticked, nothing merged" ;;
  esac
  lm_replay_fixture
  lm_replay_post GREEN
  proven="$(node "$SCRIPT_DIR/lib/proof-replay.cjs" ids "$lm_tmp/list.json" proven "$lm_tmp/results.json")" || die "cannot read the replay results"
  LM_TICK_IDS="$proven${LM_FIXTURE_ID:+,$LM_FIXTURE_ID}"
  echo "lead-merge: proof replay green on $LM_REPLAY_SHA (list of issue #$LM_ISSUE)"
}

lm_replay_tick() { lm_replay_body "$LM_TICK_IDS" final; }

lm_replay_base_moved() {
  local now
  now="$(git ls-remote origin "refs/heads/$LM_BASE" | cut -f1)" || now=""
  [ -n "$now" ] || lm_replay_refuse replay-network "the tip of $LM_BASE cannot be read just before the merge" 3
  [ "$now" = "$LM_BASE_SHA" ] || lm_replay_refuse base-moved "$LM_BASE moved from $LM_BASE_SHA to $now after it was merged into the head" 1
}
