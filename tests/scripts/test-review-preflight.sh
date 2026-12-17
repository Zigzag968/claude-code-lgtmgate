#!/usr/bin/env bash
# Regression test for the `review` mode of scripts/runtime/preflight.sh (#613): the checks that stand before Morgan, run by a
# script instead of a haiku agent call. `gh` is a stub first on PATH (RECONSTRUCTED answers: the FAILURE and PENDING states and
# the exit code 8 of `gh pr checks` were not captured from a real run; only the SUCCESS payload shape was), the suites are
# scratch commands of a scratch worktree; nothing reaches the network.
# Prints `PASS: <name>` per case and a last line `[review-preflight-test] passed=<n> failed=<m>`.
set -uo pipefail

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq missing"; exit 0; }

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$REPO_DIR/scripts/runtime/preflight.sh"
PROBE="$REPO_DIR/scripts/runtime/probe-run.cjs"
ENGINE="$REPO_DIR/workflows/deliver-pipeline.js"

TMP_BASE="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$(mktemp -d "$TMP_BASE/review-preflight-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

pass_count=0
fail_count=0
check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then pass_count=$((pass_count + 1)); echo "PASS: $1"; else fail_count=$((fail_count + 1)); echo "FAIL: $1 (expected '$2', got '$3')"; fi
}
contains() { # contains <name> <needle> <haystack>
  case "$3" in *"$2"*) pass_count=$((pass_count + 1)); echo "PASS: $1" ;; *) fail_count=$((fail_count + 1)); echo "FAIL: $1 (missing '$2' in '$3')" ;; esac
}
lacks() { # lacks <name> <needle> <haystack>
  case "$3" in *"$2"*) fail_count=$((fail_count + 1)); echo "FAIL: $1 (found '$2' in '$3')" ;; *) pass_count=$((pass_count + 1)); echo "PASS: $1" ;; esac
}

# The stub gh. `gh api .../pulls/N` -> main; `gh api .../contents/...` -> the worktree config; `gh pr view` -> $FIX/body.txt;
# `gh pr checks` -> $FIX/checks.json with the exit code of $FIX/checks.rc; `gh run view` -> $FIX/runlog.txt.
# GH_STUB_FAIL=tls makes `gh pr view`, `gh pr checks` and `gh run view` fail with a TLS stderr (api calls stay green).
BIN="$WORK/bin"; mkdir -p "$BIN"
cat > "$BIN/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FIX/argv.log"
case "$1" in
  api)
    case "$*" in
      *pulls/*) echo main ;;
      *contents/*) cat "$WT/.claude/pipeline.config.json" ;;
      *) exit 1 ;;
    esac
    exit 0 ;;
  pr|run)
    if [ "${GH_STUB_FAIL:-}" = "tls" ]; then echo "tls: failed to verify certificate: x509: OSStatus -26276" >&2; exit 1; fi
    case "$1 $2" in
      "pr view") cat "$FIX/body.txt" ;;
      "pr checks") cat "$FIX/checks.json"; exit "$(cat "$FIX/checks.rc")" ;;
      "run view") cat "$FIX/runlog.txt" ;;
    esac
    exit 0 ;;
esac
exit 1
STUB
chmod +x "$BIN/gh"

# A scratch worktree: a repo with origin/main, a PR branch commit, and a config the cases rewrite.
WT="$WORK/wt"; export WT
git init -q -b main "$WT"
git -C "$WT" commit -q --allow-empty -m init
git -C "$WT" update-ref refs/remotes/origin/main HEAD
git -C "$WT" checkout -q -b feat/issue-613
mkdir -p "$WT/.claude"
echo "new test file" > "$WT/added_test.py"
git -C "$WT" add added_test.py; git -C "$WT" commit -q -m "add a test file"
ln -s /dev/null "$WT/.env"

new_fix() {
  FIX="$(mktemp -d "$WORK/fx.XXXXXX")"; export FIX
  : > "$FIX/argv.log"; printf 'clean body' > "$FIX/body.txt"; printf '[]' > "$FIX/checks.json"; printf '0' > "$FIX/checks.rc"; : > "$FIX/runlog.txt"
  printf '0' > "$FIX/suite.rc"; : > "$FIX/suite.out"; : > "$FIX/base.out"
  config 'cat "$FIX/suite.out"; exit "$(cat "$FIX/suite.rc")"' ''
}
# config <test command> <baseline command>
config() {
  jq -nc --arg t "$1" --arg b "$2" '{commands:{test:$t}} + (if $b == "" then {} else {regressionGuard:{baselineCmd:$b}} end)' > "$WT/.claude/pipeline.config.json"
}
suite() { printf '%s' "$2" > "$FIX/suite.out"; printf '%s' "$1" > "$FIX/suite.rc"; }
baseline_out() { printf '%s' "$1" > "$FIX/base.out"; }
run() { PATH="$BIN:$PATH" bash "$SCRIPT" review --worktree "$WT" --pr 957 --issue 613 --base main ${REPO_ARG:+--repo "$REPO_ARG"} "$@" 2>/dev/null; }
field() { printf '%s' "$1" | jq -r "$2"; }

# 0. the header documents the mode and the mode prints one line the parser reads as review
check "header-documents-review-mode" "1" "$(grep -c -F 'bash preflight.sh review' "$SCRIPT")"
new_fix
out="$(PATH="$BIN:$PATH" bash "$SCRIPT" review --worktree /nonexistent-review-worktree 2>/dev/null)"
check "unjudgeable-input-is-checkfailed" '{"mode":"review","checkFailed":true,"error":"other"}' "$out"

# 1. a green run
out="$(run)"
check "green-run-passes" 'true|pass|false' "$(field "$out" '[.pass,.check3,.checkFailed]|map(tostring)|join("|")')"
check "one-line-exit-0" '1|0' "$(printf '%s\n' "$out" | wc -l | tr -d ' ')|$(PATH="$BIN:$PATH" bash "$SCRIPT" review --worktree "$WT" --pr 957 --base main >/dev/null 2>&1; echo $?)"
check "check3seconds-present" 'true' "$(field "$out" '(.check3Seconds|type) == "number"')"
contains "test-and-baseline-logs-under-pipeline" "preflight-review-test.out" "$(ls "$WT/.pipeline")"

# 2. env symlink: required / forbidden / ignore
rm -f "$WT/.env"
out="$(run --env-symlink required)"
check "env-required-missing-fails" 'false' "$(field "$out" '.pass|tostring')"
contains "env-required-missing-issue" ".env is not a symlink" "$out"
check "env-ignore-passes-without-env" 'true' "$(field "$(run --env-symlink ignore)" '.pass|tostring')"
check "env-forbidden-absent-passes" 'true' "$(field "$(run --env-symlink forbidden)" '.pass|tostring')"
ln -s /dev/null "$WT/.env"
check "env-forbidden-present-fails" 'false' "$(field "$(run --env-symlink forbidden)" '.pass|tostring')"
check "env-required-present-passes" 'true' "$(field "$(run --env-symlink required)" '.pass|tostring')"
check "bad-env-enum-is-checkfailed" 'true' "$(field "$(run --env-symlink sometimes)" '.checkFailed|tostring')"

# 3. a stray staged file
echo x > "$WT/stray.txt"; git -C "$WT" add stray.txt
out="$(run)"
check "staged-file-fails" 'false' "$(field "$out" '.pass|tostring')"
contains "staged-file-issue" "staged-files: stray.txt" "$out"
git -C "$WT" reset -q stray.txt; : > "$WT/stray.txt"; unlink "$WT/stray.txt"

# 4. a red suite
new_fix; suite 1 $'FAIL test_alpha\n'
out="$(run)"
check "red-without-baseline-fails" 'false|red' "$(field "$out" '[.pass,.check3]|map(tostring)|join("|")')"
contains "red-without-baseline-issue" "no regression baseline is configured" "$out"

new_fix; config 'cat "$FIX/suite.out"; exit "$(cat "$FIX/suite.rc")"' 'cat "$FIX/base.out"'
suite 1 $'FAIL test_alpha (3 ms)\nFAIL test_beta\n'; baseline_out $'FAIL test_alpha (7 ms)\nFAIL test_beta\nok test_gamma\n'
out="$(run)"
check "red-with-only-baseline-failures-passes" 'true|pre-existing' "$(field "$out" '[.pass,.check3]|map(tostring)|join("|")')"
contains "pre-existing-advisory-line" "pre-existing failure: FAIL test_alpha (N ms)" "$out"

suite 1 $'FAIL test_alpha\nFAIL test_new\n'; baseline_out $'FAIL test_alpha\n'
out="$(run)"
check "red-with-a-new-failure-fails" 'false|red' "$(field "$out" '[.pass,.check3]|map(tostring)|join("|")')"
contains "unattributable-wording-says-could-not-be-matched" "could not be matched to the base" "$out"
lacks "unattributable-wording-never-says-regressed" "regress" "$out"

suite 1 $'FAIL added_test.py::test_x\n'; baseline_out $'FAIL added_test.py::test_x\n'
check "red-naming-a-pr-added-file-fails" 'false|red' "$(field "$(run)" '[.pass,.check3]|map(tostring)|join("|")')"

suite 1 $'something exploded badly\n'; baseline_out $'something exploded badly\n'
check "red-with-no-extractable-failure-fails" 'false|red' "$(field "$(run)" '[.pass,.check3]|map(tostring)|join("|")')"

# 4b. review round: the failure match is case-insensitive, normalises isolated numbers only, counts lines, reads a baseline log file
new_fix; config 'cat "$FIX/suite.out"; exit "$(cat "$FIX/suite.rc")"' 'cat "$FIX/base.out"'
# B1: a runner that prints lower-case `failed` lines (xcodebuild style): a new red test must not be hidden by the shared `** TEST FAILED **`
suite 1 $'Test Case \'-[A testOld]\' failed (0.1 seconds).\nTest Case \'-[A testNew]\' failed (0.2 seconds).\n** TEST FAILED **\n'
baseline_out $'Test Case \'-[A testOld]\' failed (0.3 seconds).\n** TEST FAILED **\n'
check "B1-lowercase-new-failure-fails" 'false|red' "$(field "$(run)" '[.pass,.check3]|map(tostring)|join("|")')"
suite 1 $'Test Case \'-[A testOld]\' failed (0.1 seconds).\n** TEST FAILED **\n'
check "B1-lowercase-same-failure-passes" 'true|pre-existing' "$(field "$(run)" '[.pass,.check3]|map(tostring)|join("|")')"
# B2: a digit glued to a name is part of the name
suite 1 $'FAIL case_1\nFAIL case_2\n'; baseline_out $'FAIL case_1\n'
check "B2-glued-digit-new-failure-fails" 'false|red' "$(field "$(run)" '[.pass,.check3]|map(tostring)|join("|")')"
suite 1 $'FAIL test[1]\nFAIL test[2]\n'; baseline_out $'FAIL test[1]\n'
check "B2-bracket-digit-new-failure-fails" 'false|red' "$(field "$(run)" '[.pass,.check3]|map(tostring)|join("|")')"
# B2: the same normalised line twice in the head, once in the base
suite 1 $'FAIL test_a (3 ms)\nFAIL test_a (4 ms)\n'; baseline_out $'FAIL test_a (9 ms)\n'
check "B2-line-count-more-in-head-fails" 'false|red' "$(field "$(run)" '[.pass,.check3]|map(tostring)|join("|")')"
suite 1 $'FAIL test_a (3 ms)\nFAIL test_a (4 ms)\n'; baseline_out $'FAIL test_a (9 ms)\nFAIL test_a (1 ms)\n'
check "B2-line-count-equal-passes" 'true|pre-existing' "$(field "$(run)" '[.pass,.check3]|map(tostring)|join("|")')"
# I3: a baseline command that only writes its log under .pipeline/ (prints nothing)
new_fix; config 'cat "$FIX/suite.out"; exit "$(cat "$FIX/suite.rc")"' 'mkdir -p "$WORKTREE/.pipeline"; cp "$FIX/base.out" "$WORKTREE/.pipeline/baseline-run.log"'
suite 1 $'FAIL test_alpha (3 ms)\n'; baseline_out $'FAIL test_alpha (7 ms)\n'
check "I3-file-only-baseline-is-read" 'true|pre-existing' "$(field "$(run)" '[.pass,.check3]|map(tostring)|join("|")')"
suite 1 $'FAIL test_alpha (3 ms)\nFAIL test_new\n'
check "I3-file-only-baseline-new-failure-fails" 'false|red' "$(field "$(run)" '[.pass,.check3]|map(tostring)|join("|")')"
# an old file (written before the baseline command) is never read: the baseline command writes nothing now
config 'cat "$FIX/suite.out"; exit "$(cat "$FIX/suite.rc")"' 'true'
suite 1 $'FAIL test_alpha (3 ms)\n'
check "I3-old-log-file-is-refused-as-today" 'false|red' "$(field "$(run)" '[.pass,.check3]|map(tostring)|join("|")')"
unlink "$WT/.pipeline/baseline-run.log"

# 5. refusals
new_fix; config 'build the thing with the MCP tool' ''
out="$(run)"
check "instruction-refusal-is-check-3-not-run" 'false|not-run' "$(field "$out" '[.pass,.check3]|map(tostring)|join("|")')"
contains "refusal-names-the-instruction" "check-3-not-run: run-configured: refused: test is an instruction, not a runnable command" "$out"
contains "refusal-carries-the-instruction-text" "run-configured: instruction: build the thing with the MCP tool" "$out"
printf '{"commands":{}}' > "$WT/.claude/pipeline.config.json"
check "missing-test-command-is-check-3-not-run" 'not-run' "$(field "$(run)" '.check3')"

# 6. TLS plus a missing module -> sandbox-tls-deps-missing; equals the fixture answer
new_fix; suite 1 $'pip install failed: SSLCertVerificationError(OSStatus -26276)\nModuleNotFoundError: No module named \'ci_no_such_module\'\n'
out="$(run)"
check "tls-plus-missing-module-signature" 'false|tls-deps' "$(field "$out" '[.pass,.check3]|map(tostring)|join("|")')"
contains "tls-issue-prefix" "sandbox-tls-deps-missing:" "$out"
suite 1 $'ModuleNotFoundError: No module named \'x\'\n'
check "missing-module-without-tls-is-plain-red" 'red' "$(field "$(run)" '.check3')"
suite 1 $'x509: certificate signed by unknown authority\nFAIL test_a\n'
check "tls-without-missing-module-is-plain-red" 'red' "$(field "$(run)" '.check3')"
FIXTURE="$REPO_DIR/fixtures/incidents/613-review-preflight-sandbox-tls.json"
suite 1 $'pip install failed: SSLCertVerificationError(OSStatus -26276)\nModuleNotFoundError: No module named \'ci_no_such_module\'\n'
want="$(run | jq -c '.check3Seconds = 0')"
if [ -f "$FIXTURE" ]; then
  got="$(node -e 'const f=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const c=f.calls[Object.keys(f.calls).find(k=>k.includes("-preflight-review-"))];const i=c.line.indexOf(" json=");process.stdout.write(i<0?"no-match":c.line.slice(i+6))' "$FIXTURE" 2>/dev/null)"
  check "fixture-613-answer-equals-the-script-answer" "$want" "$got"
else
  check "fixture-613-present" "present" "absent"
fi

# 7. the shared deadline
new_fix; config 'sleep 5' ''
out="$(run --deadline 1)"
check "timeout-is-check-3-timeout-and-never-a-pass" 'false|timeout' "$(field "$out" '[.pass,.check3]|map(tostring)|join("|")')"
contains "timeout-issue-prefix" "check-3-timeout: test exceeded 1s" "$out"
new_fix; config 'sleep 2; exit 1' 'sleep 5'
out="$(run --deadline 3)"
check "baseline-shares-the-deadline" 'timeout' "$(field "$out" '.check3')"
contains "baseline-timeout-names-baseline" "check-3-timeout: baseline" "$out"

# 8. banned strings
new_fix; printf 'A Secret thing' > "$FIX/body.txt"
out="$(run --ban 'secret' --ban 'other')"
check "ban-hit-fails-case-insensitive-literal" 'false' "$(field "$out" '.pass|tostring')"
contains "ban-hit-issue" "banned string in the PR body: secret" "$out"
printf 'a.b' > "$FIX/body.txt"
check "ban-literal-is-not-a-regex" 'true' "$(field "$(run --ban 'a.c')" '.pass|tostring')"
new_fix
out="$(GH_STUB_FAIL=tls run --ban secret)"
check "ban-gh-failure-is-skipped-pass-unaffected" 'true' "$(field "$out" '.pass|tostring')"
contains "ban-gh-failure-named-by-class" "gh PR body check skipped (tls)" "$out"

# 9. CI checks: FAILURE with the pending exit code 8 (RECONSTRUCTED payload)
new_fix
printf '[{"link":"https://github.com/o/r/actions/runs/123/job/1","name":"guards","state":"FAILURE"},{"link":"","name":"slow","state":"PENDING"},{"link":"","name":"lgtmgate/proof-replay","state":"SUCCESS"}]' > "$FIX/checks.json"; printf '8' > "$FIX/checks.rc"
printf 'guards\tRun tests\tline1\nguards\tRun tests\tline2\n' > "$FIX/runlog.txt"
out="$(run)"
check "failed-check-with-exit-8-fails" 'false' "$(field "$out" '.pass|tostring')"
contains "failed-check-issue" "check 'guards' is in FAILURE state" "$out"
check "failed-check-entry" 'guards|Run tests' "$(field "$out" '.failedChecks[0]|[.name,.step]|join("|")')"
contains "failed-check-log-tail" "line2" "$(field "$out" '.failedChecks[0].logTail')"
contains "run-id-from-the-link" "run view 123" "$(cat "$FIX/argv.log")"
# M4: past the cutoff (here 1 s, the suite sleeps 2 s) no CI log is downloaded; the check name stays and the run is still judged
new_fix; config 'sleep 2' ''
printf '[{"link":"https://github.com/o/r/actions/runs/123/job/1","name":"guards","state":"FAILURE"}]' > "$FIX/checks.json"; printf '8' > "$FIX/checks.rc"
out="$(PREFLIGHT_REVIEW_CI_LOG_CUTOFF=1 run)"
check "M4-no-ci-log-download-past-the-cutoff" '0' "$(grep -c 'run view' "$FIX/argv.log" | tr -d ' ')"
check "M4-check-name-kept-without-log" 'false|guards|' "$(field "$out" '[.pass, .failedChecks[0].name, .failedChecks[0].logTail]|map(tostring)|join("|")')"
contains "M4-issue-says-the-log-was-skipped" "not downloaded" "$out"
new_fix; printf '[{"link":"https://github.com/o/r/runs/9","name":"CodeQL","state":"FAILURE"}]' > "$FIX/checks.json"
out="$(run)"
check "failed-check-without-run-id-keeps-the-name" 'false|CodeQL||' "$(field "$out" '[.pass, .failedChecks[0].name, .failedChecks[0].step, .failedChecks[0].logTail]|map(tostring)|join("|")')"
new_fix; printf '[{"link":"","name":"a","state":"SUCCESS"}]' > "$FIX/checks.json"
check "all-green-checks-pass" 'true' "$(field "$(run)" '.pass|tostring')"
new_fix
out="$(GH_STUB_FAIL=tls run)"
check "checks-gh-failure-is-skipped-pass-unaffected" 'true' "$(field "$out" '.pass|tostring')"
contains "checks-gh-failure-named-by-class" "gh checks skipped (tls)" "$out"
new_fix
REPO_ARG=acme/widgets run >/dev/null
contains "repo-flag-reaches-gh" "-R acme/widgets" "$(cat "$FIX/argv.log")"

# 10. the parser keeps the shapes and normalises malformed fields to non-accepting values
shapes="$(node -e '
const {PARSERS}=require(process.argv[1])
const ok=PARSERS.preflight(JSON.stringify({mode:"review",checkFailed:false,pass:true,issues:["a"],failedChecks:[{name:"n",step:"s",logTail:"t"},{name:1},"x"],check3:"pass",check3Seconds:7}))
const bad=PARSERS.preflight(JSON.stringify({mode:"review",checkFailed:true,error:"tls"}))
const worse=PARSERS.preflight(JSON.stringify({mode:"review",checkFailed:true,error:"secret text"}))
const mal=PARSERS.preflight(JSON.stringify({mode:"review",pass:"true",issues:"x",failedChecks:5,check3:"weird",check3Seconds:-1}))
process.stdout.write([ok,bad,worse,mal].map(JSON.stringify).join("\n"))' "$PROBE")"
check "parser-shapes-and-malformed-normalisation" '{"mode":"review","checkFailed":false,"pass":true,"issues":["a"],"failedChecks":[{"name":"n","step":"s","logTail":"t"}],"check3":"pass","check3Seconds":7}
{"mode":"review","checkFailed":true,"error":"tls"}
{"mode":"review","checkFailed":true}
{"mode":"review","checkFailed":false,"pass":false,"issues":[],"failedChecks":[],"check3":null,"check3Seconds":null}' "$shapes"

# 11. parity: script output -> parser -> the engine's own fold (extracted by its markers)
new_fix
printf '[{"link":"https://github.com/o/r/actions/runs/123/job/1","name":"guards","state":"FAILURE"}]' > "$FIX/checks.json"; printf '8' > "$FIX/checks.rc"
printf 'guards\tRun tests\tboom\n' > "$FIX/runlog.txt"
folded="$(run | node -e '
const fs=require("fs")
const {PARSERS}=require(process.argv[1])
const src=fs.readFileSync(process.argv[2],"utf8")
const at=src.indexOf("const foldFailedChecks")
const block=src.slice(src.lastIndexOf("// guards:parser-begin",at),src.indexOf("// guards:parser-end",at))
const fold=new Function(block+"\nreturn foldFailedChecks")()
const pf=PARSERS.preflight(fs.readFileSync(0,"utf8"))
process.stdout.write(JSON.stringify(fold(pf)))' "$PROBE" "$ENGINE")"
contains "parity-engine-fold-names-the-failing-step" "check 'guards' failing step 'Run tests'" "$folded"

echo "[review-preflight-test] passed=${pass_count} failed=${fail_count}"
[ "$fail_count" -eq 0 ]
