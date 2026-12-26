#!/usr/bin/env bash
# The cases of tests/scripts/test-ready-replay.sh about the replay the workflow runs (sourced, never executed; #823): the bare
# command and its result line, and what a resumed or unprepared replay may call green. On the helpers of ready-replay-cases.sh
# and ready-replay-session-cases.sh.

# ---- probe-rule ------------------------------------------------------------------------------
# the command the engine builds for pull request 7, from the extractable block of the engine itself
engine_command() { # <worktree> <token>
  node -e '
    const source = require("fs").readFileSync(process.argv[1], "utf8")
    const block = source.slice(source.indexOf("// --- readyReplay:start"), source.indexOf("// --- readyReplay:end"))
    const build = new Function(block.slice(block.indexOf("\n")) + "\nreturn readyReplayCommand")()
    process.stdout.write(build({ pr: 7, repo: "o/r", worktreePath: process.argv[2], token: process.argv[3] }))
  ' "$ROOT/workflows/deliver-pipeline.js" "$1" "$2"
}
bare_call() { # <command>: one call of the bare command, nothing that keeps a Bash call inside the sandbox
  case "$1" in *'&&'*|*';'*|*'|'*|*'>'*|*'<'*|*'$('*|*'
'*) return 1 ;; esac
  case "$1" in "lgtmgate-ready-replay 7 "*) return 0 ;; *) return 1 ;; esac
}
# call_engine <token>: that command, run as the engine writes it, from outside the checkout, on the fake gh of run()
call_engine() {
  printf 'PATH="%s/bin:$PATH"\n%s\n' "$ROOT" "$(engine_command "$D/work" "$1")" > "$D/call.sh"
  RUN_CWD="$BASE" RUN_ENV="TMPDIR=$D/t" SCRIPT="$D/call.sh" run "$D" "$D/pr.md"; rc=$?
}
result_is() { [ "$(cat "$D/work/.pipeline/ready-replay-7" 2>/dev/null)" = "$1" ]; }
# attest <command> <stdout>: what the PostToolUse hook receives from a Bash call of the probe agent
attest() {
  jq -cn --arg c "$1" --arg o "$2" --arg d "$D/work" \
    '{agent_type:"lgtmgate:probe", agent_id:"a1", tool_use_id:"t1", tool_name:"Bash", tool_input:{command:$c}, tool_response:{stdout:$o}, cwd:$d}' \
    | bash "$ROOT/hooks/PostToolUse-probe-attest.sh"
}
attested() { [ -f "$D/work/.pipeline/probe-attest.jsonl" ] && lines_of "$D/work/.pipeline/probe-attest.jsonl" || echo 0; }
only_this_command() { # <file>: the one bare plugin command it names
  [ "$(command grep -oE 'lgtmgate-[a-z-]+' "$1" | sort -u)" = lgtmgate-ready-replay ]
}

probe_reads_result() { # the result read back as the engine reads it: real probe-run, real hooks
  local read_command run_command verify_command line verify stop
  read_command="cat '$D/work/.pipeline/ready-replay-7'"
  run_command="cd '$D/work' && node '$ROOT/scripts/runtime/probe-run.cjs' --label ready-replay --round 1 --out '$D/work/.pipeline/probes/issue-9' --parser lines --model haiku --no-reuse --cmd '$(printf '%s' "$read_command" | sed "s/'/'\\\\''/g")'"
  verify_command="cd '$D/work' && node '$ROOT/scripts/runtime/probe-run.cjs' --verify --label ready-replay --round 1 --out '$D/work/.pipeline/probes/issue-9' --parser lines --attest '$D/work/.pipeline/probe-attest.jsonl'"
  line="$(bash -c "$run_command")"; attest "$run_command" "$line"
  case "$line" in *'"lines":["REPLAY tok.1 0 no 0 -"]'*) ok "probe-rule: probe-run reads the result line" ;; *) bad "probe-rule: probe-run reads the result line: $line" ;; esac
  verify="$(bash -c "$verify_command")"; attest "$verify_command" "$verify"
  case "$verify" in 'VERIFY ok linesha='*) ok "probe-rule: the read is attested" ;; *) bad "probe-rule: the read is attested: $verify" ;; esac
  stop="$(jq -cn --arg d "$D/work" '{agent_type:"lgtmgate:probe", agent_id:"a1", cwd:$d}')"
  check_that "probe-rule: the probe agent may stop" bash -c 'printf "%s" "$1" | bash "$2"' _ "$stop" "$ROOT/hooks/SubagentStop-probe.sh"
}

probe_rule_bare_command() {
  local command before
  command="$(engine_command "$D/work" tok.1)"
  check_that "probe-rule: the engine builds one bare call" bare_call "$command"
  call_engine tok.1
  expect_ready "probe-rule: the bare command runs from the plugin bin folder"
  check_that "probe-rule: it writes the result line" result_is 'REPLAY tok.1 0 no 0 -'
  probe_reads_result
  before="$(attested)"
  attest "$command" 'PROBE name=lines exit=0'
  attest 'some-other-command 7' 'PROBE name=lines exit=0'
  check_that "probe-rule: nothing is attested for a bare command" test "$(attested)" = "$before"
  check_that "probe-rule: the probe agent may run this command and no other" only_this_command "$ROOT/agents/probe.md"
}

probe_rule_result_lines() {
  qsetup pr-red 'non-regression|0|false'; mkdir -p "$D/t" "$D/work/.pipeline"
  echo untouched > "$D/victim"; ln -s "$D/victim" "$D/work/.pipeline/ready-replay-7"
  call_engine tok.2
  check_that "probe-rule: a red run writes its exit and refusal" result_is 'REPLAY tok.2 1 no 0 replay-red 2:0:1:1:-'
  check_that "probe-rule: a link is replaced, its target is not written" test ! -L "$D/work/.pipeline/ready-replay-7" -a "$(cat "$D/victim")" = untouched

  qsetup pr-precheck; mkdir -p "$D/t"; review_at "$D" 0000000000000000000000000000000000000000; : > "$D/comments.keep"
  call_engine tok.3
  check_that "probe-rule: a pre-check that names nothing" result_is 'REPLAY tok.3 1 no 0 -'

  RUN_FLAGS="--token tok.4" qrun
  expect_refused_before "probe-rule: --token without --dir is a usage error" 'usage: scripts/ready-replay.sh' 1
}

case_ready_probe_rule() {
  qsetup pr; mkdir -p "$D/t"
  probe_rule_bare_command
  probe_rule_result_lines
}

# ---- resume ----------------------------------------------------------------------------------
case_ready_resume_sandbox() {
  sl_setup rs-sandbox
  rlist 'change|0|bash t.sh' "$(sl_slow_box)"; rbody
  sandbox_call
  expect_paused "resume-sandbox: a first call in a sandbox pauses"
  check_that "resume-sandbox: the result line says sandbox and the steps done" result_is 'REPLAY tok.1 4 yes 1 -'
  srun
  expect_ready "resume-sandbox: the next call outside a sandbox ends ready"
  check_that "resume-sandbox: the box passed in the sandbox ran again" test "$(lines_of "$D/ran")" = 2
  check_that "resume-sandbox: the record says no sandbox" field_is "$D/log.comment" sandbox=no
}
# a sliced call in a sandbox that also leaves its result line
sandbox_call() {
  RUN_ENV="SANDBOX_RUNTIME=1 TMPDIR=$D/t" RUN_FLAGS="--slice $SLICE --dir $D/work --token tok.1" SCRIPT="$READY" run "$D" "$D/pr.md"; rc=$?
  return "$rc" # rc is also the exit code the expect_* helpers read
}

case_ready_resume_prepare() {
  sl_setup rs-prepare
  rcfg '{"replayPrepare": "echo x > made"}'
  rlist 'change|0|bash t.sh' "$(sl_slow_box)" 'non-regression|1|cat made'; rbody
  srun
  expect_paused "resume-prepare: the cut box pauses"
  srun
  expect_ready_refusal "resume-prepare: a box expecting a failure still sees the files of replayPrepare" \
    'ready-replay: REFUSED replay-red: box ac:3 expected 1, got 0' 1

  sl_setup rs-prepare-slow 'non-regression|0|sleep 60'
  rcfg "{\"replayPrepare\": \"echo ran >> '$D/prepared'\"}"
  srun
  expect_paused "resume-prepare: a box cut after others pauses"
  srun
  expect_ready_refusal "resume-prepare: running replayPrepare again is no progress" 'ready-replay: REFUSED replay-slice: box ac:2' 3
  check_that "resume-prepare: replayPrepare ran at both calls" test "$(lines_of "$D/prepared")" = 2
}

# ---- empty-prepare ---------------------------------------------------------------------------
no_record() { [ ! -e "$D/log.comment" ] && [ "$(status_calls)" = 0 ]; }

case_ready_empty_prepare() {
  qsetup ep; rlist 'non-regression|0|false' 'non-regression|0|test -f nowhere'; rbody; qrun
  expect_ready_refusal "empty-prepare: every box red with nothing prepared" \
    'ready-replay: REFUSED replay-prepare: replayPrepare is empty and every command box is red' 3
  check_that "empty-prepare: no red record" no_record

  qsetup ep-one-green 'non-regression|0|false'; qrun
  expect_ready_refusal "empty-prepare: control, one green box keeps replay-red" 'ready-replay: REFUSED replay-red: box ac:2' 1
  check_that "empty-prepare: control: the red record is posted" field_is "$D/log.comment" verdict=red

  qsetup ep-prepared; rcfg '{"replayPrepare": "true"}'; rlist 'non-regression|0|false'; rbody; qrun
  expect_ready_refusal "empty-prepare: control, a replayPrepare keeps replay-red" 'ready-replay: REFUSED replay-red: box ac:1' 1
}

# ---- base-keys (#1022): the ready replay reads the unset keys on the base of the pull request --
case_ready_base_keys() {
  qsetup base-keys; rlist 'change|0|bash t.sh' 'non-regression|0|test -f prep.txt'; rbody
  git --git-dir="$D/origin.git" branch -q develop main
  rmain .claude/pipeline.config.json '{"replayPrepare": "echo x > prep.txt"}' develop
  RUN_ENV="FAKE_BASE=develop" qrun
  expect_ready "base-keys: replayPrepare of the base runs when the default branch sets none"
  check_that "base-keys: the comment names the key of the base" said 'Replay keys taken from the base branch (unset on the default branch): replayPrepare'
}

# ---- engine-version (#889): the engine tells the script its own version ------------------------
engine_command_versioned() { # <worktree> <token> <engine version>
  node -e '
    const source = require("fs").readFileSync(process.argv[1], "utf8")
    const block = source.slice(source.indexOf("// --- readyReplay:start"), source.indexOf("// --- readyReplay:end"))
    const build = new Function(block.slice(block.indexOf("\n")) + "\nreturn readyReplayCommand")()
    process.stdout.write(build({ pr: 7, repo: "o/r", worktreePath: process.argv[2], token: process.argv[3], engineVersion: process.argv[4] }))
  ' "$ROOT/workflows/deliver-pipeline.js" "$1" "$2" "$3"
}

case_ready_engine_version() {
  local command none
  command="$(engine_command_versioned /w tok.1 1.2.3-test)"
  check_that "engine-version: the command holds the flag after the token" \
    test "$(printf '%s' "$command" | command grep -cF -- "--token 'tok.1' --engine-version '1.2.3-test'" || true)" = 1
  check_that "engine-version: the command stays one bare call" bare_call "$command"
  none="$(engine_command /w tok.1)"
  check_that "engine-version: no version, no flag" test "$(printf '%s' "$none" | command grep -cF -- '--engine-version' || true)" = 0
  check_that "engine-version: the call site passes the build version" command grep -qF 'engineVersion: BUILD.version' "$ROOT/workflows/deliver-pipeline.js"
}

# ---- lead-command (#964): the command text the Lead types carries the loaded version ---------
lead_command() { # <pr> <engine version, or empty>
  node -e '
    const source = require("fs").readFileSync(process.argv[1], "utf8")
    const block = source.slice(source.indexOf("// --- readyReplay:start"), source.indexOf("// --- readyReplay:end"))
    const build = new Function(block.slice(block.indexOf("\n")) + "\nreturn readyReplayLeadCommand")()
    process.stdout.write(build({ pr: Number(process.argv[2]), engineVersion: process.argv[3] }))
  ' "$ROOT/workflows/deliver-pipeline.js" "$1" "$2"
}

case_ready_lead_command() {
  local command current old
  current="$(script_version)"
  command="$(lead_command 7 1.2.3-test)"
  check_that "lead-command: the text holds the flag with the loaded version" test "$command" = "lgtmgate-ready-replay 7 --engine-version '1.2.3-test'"
  check_that "lead-command: the text stays one bare call" bare_call "$command"
  check_that "lead-command: no version, no flag (single install unchanged)" test "$(lead_command 7 '')" = 'lgtmgate-ready-replay 7'
  check_that "lead-command: the leadAction site builds it from the build version" \
    command grep -qF 'readyReplayLeadCommand({ pr, engineVersion: BUILD.version })' "$ROOT/workflows/deliver-pipeline.js"

  # a real older copy (bin/ + scripts/ + a manifest at 0.0.1) first on the PATH, the loaded version behind it
  qsetup lead-old
  old="$D/old"; mkdir -p "$old/.claude-plugin"
  cp -R "$ROOT/bin" "$ROOT/scripts" "$old/"
  printf '{"name":"lgtmgate","version":"0.0.1"}\n' > "$old/.claude-plugin/plugin.json"
  command="$(lead_command 7 "$current")"
  printf 'PATH="%s/bin:%s/bin:$PATH"\n%s\n' "$old" "$ROOT" "$command" > "$D/call.sh"
  SCRIPT="$D/call.sh" run "$D" "$D/pr.md"; rc=$?
  expect_refused_before "lead-command: an older script first on the PATH refuses the Lead's text" 'ready-replay: REFUSED replay-version-mismatch' 3
  check_that "lead-command: the refusal names the older script" has 'the script is lgtmgate 0.0.1'
  check_that "lead-command: the refusal names the loaded version" has "the engine that called it is lgtmgate $current"
  check_that "lead-command: the rerun hint carries the flag" has "then run lgtmgate-ready-replay --engine-version $current 7 again"
}
