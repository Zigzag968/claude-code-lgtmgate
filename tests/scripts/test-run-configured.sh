#!/usr/bin/env bash
# Test of scripts/runtime/run-configured.cjs (issue #867): check 3 of the review preflight runs the commands of the
# repository configuration through this script, as written, instead of a model typing them. Each case runs the
# script for real against a scratch worktree that holds its own .claude/pipeline.config.json.
# bash 3.2 compatible. Trailer: [test-run-configured] passed=<n> failed=<n>
set -u
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT="$REPO_ROOT"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/tests/scripts/lib/harness.sh"
SCRIPT="$REPO_ROOT/scripts/runtime/run-configured.cjs"
[ -f "$SCRIPT" ] || { bad "script missing: $SCRIPT"; echo "[test-run-configured] passed=$PASS failed=$FAIL"; exit 1; }

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/runcfg867.XXXXXX")"
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
WT="$SCRATCH/wt"
mkdir -p "$WT/.claude"
git init -q "$WT"
git -C "$WT" commit -q --allow-empty -m init

# write_config <json text>
write_config() { printf '%s' "$1" > "$WT/.claude/pipeline.config.json"; }
# run <args...>: stdout in $SCRATCH/out, stderr in $SCRATCH/err, exit code in RC
run() { node "$SCRIPT" "$@" > "$SCRATCH/out" 2> "$SCRATCH/err"; RC=$?; }

# 1. the consumer shape of the issue: a command substitution of git and a pipe, run as written
write_config '{"commands":{"test":"sha=$(git rev-parse HEAD) && echo \"$sha\" | head -c 12"}}'
WANT="$(git -C "$WT" rev-parse HEAD | head -c 12)"
run test --worktree "$WT"
[ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = "$WANT" ] && ok "1 a git command substitution and a pipe run as written" || bad "1 got rc=$RC out='$(cat "$SCRATCH/out")' want '$WANT'"

# 2. stdout, stderr and the exit code reach the caller unchanged
CMD='echo "PASS test_a"; echo "FAIL test_b" >&2; echo "tail line"; exit 3'
write_config "{\"commands\":{\"test\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$CMD")}}"
(cd "$WT" && bash -c "$CMD") > "$SCRATCH/want-out" 2> "$SCRATCH/want-err"
run test --worktree "$WT"
[ "$RC" -eq 3 ] && cmp -s "$SCRATCH/out" "$SCRATCH/want-out" && cmp -s "$SCRATCH/err" "$SCRATCH/want-err" && ok "2 stdout, stderr and exit code 3 are unchanged" || bad "2 rc=$RC or the streams differ"

# 3. baseline exports WORKTREE and BASE_BRANCH; test does not
write_config '{"commands":{"test":"echo \"[${WORKTREE-unset}|${BASE_BRANCH-unset}]\""},"regressionGuard":{"baselineCmd":"echo \"$WORKTREE|$BASE_BRANCH\""}}'
run baseline --worktree "$WT" --base release/1.x
[ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = "$WT|release/1.x" ] && ok "3 baseline exports WORKTREE and BASE_BRANCH" || bad "3 baseline out='$(cat "$SCRATCH/out")'"
env -u WORKTREE -u BASE_BRANCH node "$SCRIPT" test --worktree "$WT" > "$SCRATCH/out" 2> "$SCRATCH/err"
[ "$(cat "$SCRATCH/out")" = "[unset|unset]" ] && ok "3 the test key does not export them" || bad "3 test key out='$(cat "$SCRATCH/out")'"

# 3b. a baseline command that writes a file and prints nothing: the script shows the command on one stderr line
write_config '{"regressionGuard":{"baselineCmd":"echo \"FAIL test_x\" > baseline.log"}}'
run baseline --worktree "$WT" --base main
WANT='run-configured: baseline command (information only, do not run it): echo "FAIL test_x" > baseline.log'
[ "$RC" -eq 0 ] && [ ! -s "$SCRATCH/out" ] && [ "$(cat "$SCRATCH/err")" = "$WANT" ] && [ "$(cat "$WT/baseline.log")" = "FAIL test_x" ] && ok "3b baseline shows on stderr the command that writes its log" || bad "3b rc=$RC out='$(cat "$SCRATCH/out")' err='$(cat "$SCRATCH/err")'"
write_config '{"regressionGuard":{"baselineCmd":"true\ntrue"}}'
run baseline --worktree "$WT" --base main
[ "$RC" -eq 0 ] && [ "$(wc -l < "$SCRATCH/err" | tr -d ' ')" = 1 ] && ok "3b a multi-line command is shown on one line" || bad "3b multi-line err='$(cat "$SCRATCH/err")'"

# 3c. any branch name git accepts reaches the command as BASE_BRANCH
write_config '{"regressionGuard":{"baselineCmd":"echo \"$BASE_BRANCH\""}}'
run baseline --worktree "$WT" --base 'release/1.x+hotfix@2'
[ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = 'release/1.x+hotfix@2' ] && ok "3c a base branch with + and @ is accepted" || bad "3c rc=$RC out='$(cat "$SCRATCH/out")'"

# 3d. build runs commands.build of the worktree configuration (#869)
write_config '{"commands":{"build":"echo built-$(git rev-parse --abbrev-ref HEAD | head -c 3)"}}'
run build --worktree "$WT"
[ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = "built-$(git -C "$WT" rev-parse --abbrev-ref HEAD | head -c 3)" ] && ok "3d build runs commands.build" || bad "3d build rc=$RC out='$(cat "$SCRATCH/out")'"

# 3e. format receives each --file as a positional parameter: a name with a space and a ; stays one argument, nothing else runs
write_config '{"commands":{"format":"printf \"%s|\""}}'
touch "$WT/a.txt" "$WT/we ird;touch marker.txt"
run format --worktree "$WT" --file a.txt --file 'we ird;touch marker.txt'
[ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = 'a.txt|we ird;touch marker.txt|' ] && [ ! -e "$WT/marker.txt" ] && ok "3e format files are positional arguments, one each" || bad "3e format rc=$RC out='$(cat "$SCRATCH/out")'"
write_config '{"commands":{"format":"echo formatted-all"}}'
run format --worktree "$WT"
[ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = "formatted-all" ] && ok "3e format with no --file runs as written" || bad "3e format no file rc=$RC out='$(cat "$SCRATCH/out")'"

# 4. refusals: exit 125, first stderr line `run-configured: refused`, and the marker file is never created
write_config '{"commands":{"test":"touch marker","build":"touch marker","format":"touch marker"},"regressionGuard":{"baselineCmd":"touch marker"}}'
refused() { # <label> <args...>
  local label="$1"; shift
  run "$@"
  local first; first="$(head -n 1 "$SCRATCH/err")"
  case "$first" in 'run-configured: refused'*) first=ok ;; *) first=bad ;; esac
  if [ "$RC" -eq 125 ] && [ "$first" = ok ] && [ ! -e "$WT/marker" ] && [ ! -e "$PWD/marker" ]; then ok "4 refused: $label"
  else bad "4 not refused cleanly: $label (rc=$RC, stderr='$(head -n 1 "$SCRATCH/err")')"; fi
  rm -f "$WT/marker"
}
refused "--cmd" test --worktree "$WT" --cmd 'touch marker'
refused "-c" test --worktree "$WT" -c 'touch marker'
refused "--expect" test --worktree "$WT" --expect aaaa
refused "unknown key deploy" deploy --worktree "$WT"
refused "--file on test" test --worktree "$WT" --file a.txt
refused "--file on build" build --worktree "$WT" --file a.txt
refused "--file without a value" format --worktree "$WT" --file
refused "--file absolute" format --worktree "$WT" --file "$WT/a.txt"
refused "--file with .. segment" format --worktree "$WT" --file ../wt/a.txt
refused "--file leading dash" format --worktree "$WT" --file -a.txt
refused "--file empty" format --worktree "$WT" --file ''
refused "--file missing" format --worktree "$WT" --file nope.txt
refused "no key" --worktree "$WT"
refused "extra positional" test extra --worktree "$WT"
refused "relative worktree" test --worktree wt
refused "missing worktree" test --worktree "$SCRATCH/absent"
refused "no worktree flag" test
refused "--base on test" test --worktree "$WT" --base main
refused "--base missing" baseline --worktree "$WT"
refused "--base without a value" baseline --worktree "$WT" --base

mkdir -p "$SCRATCH/noconf"
refused "missing config" test --worktree "$SCRATCH/noconf"
write_config '{not json'
refused "invalid JSON config" test --worktree "$WT"
write_config '{"commands":{"test":""}}'
refused "empty command" test --worktree "$WT"
write_config '{"commands":{"test":"   "}}'
refused "blank command" test --worktree "$WT"
write_config '{"commands":{"test":["touch","marker"]}}'
refused "non-string command" test --worktree "$WT"
write_config '{"commands":{}}'
refused "missing command" test --worktree "$WT"
write_config '{"commands":{"test":"true"}}'
refused "baseline not configured" baseline --worktree "$WT" --base main

# 7. an INSTRUCTION in a configured key is not run (#869): bash -n refuses it, or its first word is no program
# json_config <key> <section> <text>: writes the config with that text, JSON-escaped by node
json_config() { printf '%s' "$(node -e 'const [s,k,t]=process.argv.slice(1);process.stdout.write(JSON.stringify({[s]:{[k]:t}}))' "$2" "$1" "$3")" > "$WT/.claude/pipeline.config.json"; }
instruction() { # <label> <key> <section> <name> <text>
  rm -f "$WT/marker"
  json_config "$4" "$3" "$5"
  if [ "$2" = baseline ]; then run baseline --worktree "$WT" --base main; else run "$2" --worktree "$WT"; fi
  [ "$RC" -eq 125 ] && [ ! -e "$WT/marker" ] && [ ! -s "$SCRATCH/out" ] \
    && [ "$(sed -n 1p "$SCRATCH/err")" = "run-configured: refused: $2 is an instruction, not a runnable command" ] \
    && sed -n 2p "$SCRATCH/err" | command grep -qF 'run-configured: instruction: ' \
    && sed -n 3p "$SCRATCH/err" | command grep -qF 'its program is missing' \
    && ok "7 instruction: $1" || bad "7 instruction: $1 rc=$RC err='$(cat "$SCRATCH/err")'"
}
instruction "build sentence with an apostrophe" build commands build "build via the project's MCP build tool (never the raw command)"
instruction "format sentence with backticks and \$(touch)" format commands format 'format each modified file via `tool --flag <file>` $(touch marker) (never the whole tree)'
instruction "N/A sentence" build commands build 'N/A — no build step, restart the service to reload'
instruction "test sentence with parentheses and backticks" test commands test 'run UNIT tests only (A + B) via the test tool; on timeout fall back to `touch marker`'
instruction "a missing program" test commands test 'definitely-not-a-program-869 --run'
instruction "baseline sentence" baseline regressionGuard baselineCmd 'capture the baseline by hand'
json_config test commands 'run the tests (never `touch marker`)'
run test --worktree "$WT"
[ "$(sed -n 2p "$SCRATCH/err")" = 'run-configured: instruction: run the tests (never `touch marker`)' ] && ok "7 the instruction text is printed on one line" || bad "7 line 2='$(sed -n 2p "$SCRATCH/err")'"
json_config test commands 'make sure
the tests (pass'
run test --worktree "$WT"
[ "$(sed -n 2p "$SCRATCH/err")" = 'run-configured: instruction: make sure\nthe tests (pass' ] && ok "7 a newline is shown as \\n" || bad "7 newline line 2='$(sed -n 2p "$SCRATCH/err")'"

# 7b. real commands stay commands
mkdir -p "$WT/.venv/bin"
printf '#!/bin/sh\necho ruff-ran "$@"\n' > "$WT/.venv/bin/ruff"; chmod +x "$WT/.venv/bin/ruff"
runs() { # <label> <text>: the value is launched (any rc but 125, no instruction line)
  json_config test commands "$2"
  run test --worktree "$WT"
  [ "$RC" -ne 125 ] && ! command grep -qF 'is an instruction' "$SCRATCH/err" && ok "7b command: $1" || bad "7b command: $1 rc=$RC err='$(cat "$SCRATCH/err")'"
}
runs "venv program and a chain" '.venv/bin/ruff format . && echo done'
runs "an assignment before the program" 'VAR=/x env true'
runs "an assignment-only head" 'sha=$(git rev-parse HEAD) && echo "$sha"'
runs "export PATH then a program" 'export PATH=$PWD/.venv/bin:$PATH && ruff --version'
runs "echo with a quoted text" "echo 'no build step (nothing to compile)'"
runs "a pipe to xargs" 'git ls-files -m | xargs echo'
runs "a non-literal first word" '$SHELL -c true'
runs "a sub-shell" '(cd . && true)'
json_config test commands 'VAR=/x env printf ok'
run test --worktree "$WT"
[ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = ok ] && ok "7b a command still runs as written" || bad "7b rc=$RC out='$(cat "$SCRATCH/out")'"

# 8. --pr (#879): the command comes from the pull request's base ref, read over REST; a gh shim answers, never the network.
# The shim prints $SCRATCH/base-ref for pulls/<n> and $SCRATCH/base-config.json for contents/..., exits 1 when $SCRATCH/gh-fail exists.
mkdir -p "$SCRATCH/bin"
cat > "$SCRATCH/bin/gh" <<'SHIM'
#!/bin/sh
[ -e "$SHIM_DIR/gh-fail" ] && { echo "gh: HTTP 503 (shim)" >&2; exit 1; }
for last; do :; done
case "$last" in
  repos/\{owner\}/\{repo\}/pulls/*) cat "$SHIM_DIR/base-ref" ;;
  repos/\{owner\}/\{repo\}/contents/*) cat "$SHIM_DIR/base-config.json" ;;
  *) echo "gh shim: unexpected $last" >&2; exit 2 ;;
esac
SHIM
chmod +x "$SCRATCH/bin/gh"
ORIG_PATH="$PATH"
export SHIM_DIR="$SCRATCH"
PATH="$SCRATCH/bin:$PATH"
printf 'main\n' > "$SCRATCH/base-ref"
BASE_JSON='{"commands":{"test":"touch marker-base; echo base-suite; exit 7"},"regressionGuard":{"baselineCmd":"touch marker-base; echo \"$BASE_BRANCH\""}}'
printf '%s' "$BASE_JSON" > "$SCRATCH/base-config.json"
pr_refused() { # <label> <expected first stderr line> <args...>: refused, exact first line, no marker
  local label="$1" want="$2"; shift 2
  rm -f "$WT/marker" "$WT/marker-base"
  run "$@"
  if [ "$RC" -eq 125 ] && [ "$(head -n 1 "$SCRATCH/err")" = "run-configured: refused: $want" ] && [ ! -e "$WT/marker-base" ] && [ ! -s "$SCRATCH/out" ]; then ok "8 refused: $label"
  else bad "8 not refused as expected: $label (rc=$RC, stderr='$(head -n 1 "$SCRATCH/err")')"; fi
}

# 8a. positive control: the worktree equals the base, the command runs and its exit code is the command's
write_config "$BASE_JSON"
rm -f "$WT/marker-base"
run test --worktree "$WT" --pr 957
[ "$RC" -eq 7 ] && [ "$(cat "$SCRATCH/out")" = base-suite ] && [ -e "$WT/marker-base" ] && ok "8a an unedited command runs with --pr, exit code 7 is the command's" || bad "8a rc=$RC out='$(cat "$SCRATCH/out")' err='$(cat "$SCRATCH/err")'"
rm -f "$WT/marker-base"
run baseline --worktree "$WT" --base main --pr 957
[ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/out")" = main ] && ok "8a baseline with --pr exports the base ref as BASE_BRANCH" || bad "8a baseline rc=$RC out='$(cat "$SCRATCH/out")' err='$(cat "$SCRATCH/err")'"

# 8b. the PR edits commands.test (to something that would run)
write_config '{"commands":{"test":"touch marker; exit 0"},"regressionGuard":{"baselineCmd":"touch marker-base; echo \"$BASE_BRANCH\""}}'
pr_refused "edited commands.test" 'commands.test of the worktree differs from the base ref main of pull request #957; land the edit on main first, then relaunch' test --worktree "$WT" --pr 957

# 8c. the PR edits regressionGuard.baselineCmd
write_config '{"commands":{"test":"touch marker-base; echo base-suite; exit 7"},"regressionGuard":{"baselineCmd":"touch marker; true"}}'
pr_refused "edited regressionGuard.baselineCmd" 'regressionGuard.baselineCmd of the worktree differs from the base ref main of pull request #957; land the edit on main first, then relaunch' baseline --worktree "$WT" --base main --pr 957

# 8d. the base branch named by the caller (or by an edited baseBranch) is not the PR's
write_config "$BASE_JSON"
pr_refused "--base evil while the base ref is main" '--base evil differs from the base ref main of pull request #957' baseline --worktree "$WT" --base evil --pr 957
write_config '{"baseBranch":"evil","commands":{"test":"touch marker-base; echo base-suite; exit 7"}}'
printf '%s' '{"baseBranch":"main","commands":{"test":"touch marker-base; echo base-suite; exit 7"}}' > "$SCRATCH/base-config.json"
run test --worktree "$WT" --pr 957
[ "$RC" -eq 7 ] && [ "$(cat "$SCRATCH/out")" = base-suite ] && ok "8d an edited baseBranch changes nothing for test: the base command runs" || bad "8d rc=$RC err='$(cat "$SCRATCH/err")'"
printf '%s' "$BASE_JSON" > "$SCRATCH/base-config.json"

# 8e. the edit is committed in the worktree; the PR base (the shim) still holds the old text, as after a push by name or by URL
write_config '{"commands":{"test":"touch marker; exit 0"}}'
git -C "$WT" add -A >/dev/null 2>&1; git -C "$WT" commit -q -m "edit commands.test"
pr_refused "a committed edit" 'commands.test of the worktree differs from the base ref main of pull request #957; land the edit on main first, then relaunch' test --worktree "$WT" --pr 957

# 8f. a relaunch is a second call: refused again, still nothing runs
pr_refused "relaunch, second call" 'commands.test of the worktree differs from the base ref main of pull request #957; land the edit on main first, then relaunch' test --worktree "$WT" --pr 957

# 8g. gh failing, an invalid base config, a key missing at the base: refused
write_config "$BASE_JSON"
: > "$SCRATCH/gh-fail"
pr_refused "gh failing" 'cannot read the base ref of pull request #957: gh: HTTP 503 (shim)' test --worktree "$WT" --pr 957
rm -f "$SCRATCH/gh-fail"
printf '{not json' > "$SCRATCH/base-config.json"
pr_refused "invalid JSON at the base" 'cannot read .claude/pipeline.config.json at the base ref main of pull request #957: invalid JSON' test --worktree "$WT" --pr 957
printf '%s' '{"commands":{}}' > "$SCRATCH/base-config.json"
pr_refused "key missing at the base" 'cannot read .claude/pipeline.config.json at the base ref main of pull request #957: commands.test is missing, not a string or blank' test --worktree "$WT" --pr 957
printf '%s' "$BASE_JSON" > "$SCRATCH/base-config.json"

# 8h. flag misuse
pr_refused "--pr on build" '--pr is only for test or baseline' build --worktree "$WT" --pr 957
pr_refused "--pr on format" '--pr is only for test or baseline' format --worktree "$WT" --pr 957
pr_refused "--pr not numeric" '--pr must be a positive integer' test --worktree "$WT" --pr abc
pr_refused "--pr zero" '--pr must be a positive integer' test --worktree "$WT" --pr 0
pr_refused "--pr without a value" '--pr needs a value' test --worktree "$WT" --pr

# 9. --timeout (#613): a command over the limit is killed and named; a fast one is unchanged; misuse is refused
write_config '{"commands":{"test":"echo started; sleep 20","build":"true"},"regressionGuard":{"baselineCmd":"sleep 20"}}'
run test --worktree "$WT" --timeout 1
[ "$RC" -eq 124 ] && grep -qF 'run-configured: timeout: test exceeded 1s' "$SCRATCH/err" && ok "9 test over --timeout exits 124 and is named" || bad "9 rc=$RC err='$(cat "$SCRATCH/err")'"
run baseline --worktree "$WT" --base main --timeout 1
[ "$RC" -eq 124 ] && grep -qF 'run-configured: timeout: baseline exceeded 1s' "$SCRATCH/err" && ok "9 baseline over --timeout exits 124 and is named" || bad "9 baseline rc=$RC"
write_config '{"commands":{"test":"echo quick; exit 4","build":"true"}}'
run test --worktree "$WT" --timeout 30
[ "$RC" -eq 4 ] && [ "$(cat "$SCRATCH/out")" = "quick" ] && ok "9 a command under --timeout keeps its own exit code" || bad "9 rc=$RC"
run build --worktree "$WT" --timeout 30
[ "$RC" -eq 125 ] && grep -qF 'refused: --timeout is only for test or baseline' "$SCRATCH/err" && ok "9 --timeout on build is refused" || bad "9 build rc=$RC"
run test --worktree "$WT" --timeout abc
[ "$RC" -eq 125 ] && grep -qF 'refused: --timeout must be a positive integer' "$SCRATCH/err" && ok "9 --timeout not numeric is refused" || bad "9 abc rc=$RC"

PATH="$ORIG_PATH"

rm -rf "$SCRATCH"
echo "[test-run-configured] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
