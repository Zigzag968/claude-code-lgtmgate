#!/usr/bin/env bash
# The cases of tests/scripts/test-proof-replay.sh about the replay itself: what is run, where, and how a result is judged.
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
rc="${rc:-0}" # set by rrun and direct

case_frozen() {
  rsetup frozen; rmain g.txt 'from main'
  rlist 'change|0|bash t.sh' 'non-regression|0|test -f g.txt' 'change|0|grep -q 0.8.81 .claude-plugin/plugin.json'
  rbody x 'proof-command ac:1: bash evil.sh'; rrun # a command of the body outside the id boxes (an edited box refuses: case body)
  expect_merge "frozen: the list's commands pass on the branch merged with the base and bumped"
  check_that "frozen: the comment names the list's command, not the body's" said '`bash t.sh` expected 0, got 0'
  if said 'evil.sh'; then bad "frozen: a command of the body reached the replay"; else ok "frozen: no command of the body is replayed"; fi
  check_that "frozen: the merge pins the replayed head" grep -qF -- "--match-head-commit $(head_of "$D")" "$D/log"
  check_that "frozen: the replayed SHA is the pushed head" said "Replayed SHA: $(head_of "$D")."
}

case_base() {
  rsetup base
  rother; ( cd "$D/other" && git config user.email t@t && git config user.name t && git checkout -q -b release origin/main && git push -q origin release ) >/dev/null 2>&1
  rmain r.txt 'only on release' release; rmain mainonly.txt 'only on main'
  rlist 'change|0|bash t.sh' 'non-regression|0|test -f r.txt' 'non-regression|0|test ! -e mainonly.txt'
  rbody; FAKE_BASE=release rrun
  expect_merge "base: a pull request on another base is replayed on the merge with that base"
  check_that "base: the comment names that base and its tip" said "Base: release at $(git --git-dir="$D/origin.git" rev-parse release)"
  check_that "base: the pushed head holds the base" git --git-dir="$D/origin.git" merge-base --is-ancestor release "$LM_BRANCH"
}

case_base_moved() {
  local moved first
  rsetup moved; rlist 'change|0|bash t.sh'; rbody
  first="$(head_of "$D")"
  rother; ( cd "$D/other" && git config user.email t@t && git config user.name t && git checkout -q -b side origin/main && echo moved > moved.txt \
    && git add -A && git commit -qm moved && git push -q origin side ) >/dev/null 2>&1
  moved="$(git --git-dir="$D/origin.git" rev-parse side)"
  FAKE_BASE_MOVES="$moved" rrun
  expect_refusal "base-moved: a base that moved during the replay refuses the merge" base-moved 1
  check_that "base-moved: the refusal is posted" said 'REFUSED base-moved'
  check_that "base-moved: nothing is ticked on that refusal" test "$(box_state 1)" = ' '
  review_at "$D" "$first"; : > "$D/comments.keep"; rrun
  expect_merge "base-moved: the next run merges the new base, no human step"
}

case_config() {
  local defaults
  rsetup config; rcfg '{"replayPrepare": "echo main-prep > prep.txt"}'
  rbranch .claude/pipeline.config.json '{"replayPrepare": "exit 1", "replayTimeout": "x"}'
  rmain .claude/pipeline.config.json '{"replayPrepare": "echo main-prep > prep.txt" }'
  ( cd "$D/work" && git fetch -q origin && git merge -q -X theirs --no-edit origin/main; git push -q origin "$LM_BRANCH" ) >/dev/null 2>&1
  rbranch .claude/pipeline.config.json '{"replayPrepare": "exit 1", "replayTimeout": "x"}'
  rlist 'change|0|bash t.sh' 'non-regression|0|test -f prep.txt'; rbody; rrun
  expect_merge "config: the settings are those of the default branch, a branch-only value is ignored"
  defaults="$(printf '{}' | node "$ROOT/scripts/lib/proof-replay.cjs" config 2>/dev/null)"
  check_that "config: a missing key takes its default" test "$defaults" = '{"replayPrepare":"","replayEnv":[],"replayTimeout":600,"testPaths":[],"replayPath":[]}'
  rsetup config-bad; rcfg '{"replayTimeout": "soon"}'; rlist 'change|0|bash t.sh'; rbody; rrun
  expect_refusal "config: a wrong type refuses before any push" replay-config 3
  check_that "config: nothing pushed" test ! -s "$D/pushes"
}

# base_config <name> <default json> <develop json>: a pull request whose base is develop, both configurations set
base_config() {
  rsetup "$1"; rcfg "$2"
  git --git-dir="$D/origin.git" branch -q develop main
  rmain .claude/pipeline.config.json "$3" develop
}

case_config_base() {
  local on_develop='{"replayPrepare": "echo base-prep > prep.txt", "testPaths": ["tests/"], "replayEnv": ["BASE_SECRET"]}' out
  base_config config-base '{"replayPrepare": "", "testPaths": []}' "$on_develop"
  rlist 'change|0|bash t.sh' 'non-regression|0|test "$(cat prep.txt)" = base-prep' 'non-regression|0|test -z "${BASE_SECRET:-}"'; rbody
  RUN_ENV="FAKE_BASE=develop BASE_SECRET=1" rrun
  expect_merge "config-base: the keys the default branch leaves unset come from the base, replayEnv does not"
  check_that "config-base: the comment names the keys of the base" said 'Replay keys taken from the base branch (unset on the default branch): replayPrepare, testPaths'
  check_that "config-base: testPaths of the base overlays the old version" said 'Old version: base overlaid with testPaths (tests/)'
  base_config config-default-wins '{"replayPrepare": "echo main-prep > prep.txt"}' '{"replayPrepare": "exit 4"}'
  rlist 'change|0|bash t.sh' 'non-regression|0|test "$(cat prep.txt)" = main-prep'; rbody
  RUN_ENV="FAKE_BASE=develop" rrun
  expect_merge "config-base: the default branch wins over the base"
  check_that "config-base: the comment names the ignored key" said 'Replay keys of the base branch ignored (the default branch sets them): replayPrepare'
  base_config config-base-type '{}' '{"replayPrepare": 4}'
  rlist 'change|0|bash t.sh'; rbody
  RUN_ENV="FAKE_BASE=develop" rrun
  expect_refusal "config-base: a wrong type on the base refuses before any push" replay-config 3
  check_that "config-base: the refusal gives the cause and names the base only" has 'REFUSED replay-config: replayPrepare must be a string (origin/develop)'
  check_that "config-base: nothing pushed" test ! -s "$D/pushes"
  rsetup config-branch; rcfg '{}'
  ( cd "$D/work" && git fetch -q origin && git merge -q --no-edit origin/main ) >/dev/null 2>&1
  rbranch .claude/pipeline.config.json '{"replayPrepare": "exit 4"}'
  git --git-dir="$D/origin.git" branch -q develop main
  rlist 'change|0|bash t.sh'; rbody
  RUN_ENV="FAKE_BASE=develop" rrun
  expect_merge "config-base: a value set only on the pull request branch is ignored"
  printf 'not json' > "$D/broken.json"
  printf '{}' | node "$ROOT/scripts/lib/proof-replay.cjs" config "$D/broken.json" > /dev/null 2>&1; rc=$?
  check_that "config-base: an unreadable base refuses when a key would come from it" test "$rc" -eq 1
  out="$(printf '{"replayPrepare": "true", "testPaths": ["t"]}' | node "$ROOT/scripts/lib/proof-replay.cjs" config "$D/broken.json" 2>/dev/null)"; rc=$?
  check_that "config-base: an unreadable base is not read when the default sets both keys" test "$rc:$out" = '0:{"replayPrepare":"true","replayEnv":[],"replayTimeout":600,"testPaths":["t"],"replayPath":[]}'
}

case_hollow() {
  local count
  rsetup hollow; count="$D/count"
  rlist 'change|0|test -d .' "non-regression|0|echo run >> $count"; rbody; rrun
  expect_refusal "hollow: a change box passing on the old version refuses" replay-hollow 1
  check_that "hollow: the refusal names the box and the code" has 'change box ac:1 already gives its expected code 0 on the old version'
  rsetup hollow-ok; count="$D/count"
  rlist 'change|0|bash t.sh' "non-regression|0|echo run >> $count"; rbody; rrun
  expect_merge "hollow: a change box failing on the old version merges"
  check_that "hollow: a non-regression box runs on the final tree only" test "$(wc -l < "$count" | tr -d ' ')" = 1
}

# hollow_only <sandbox yes|no> <settings json> <type|expected|command>...: the replay engine alone with --hollow-only (#1001), base main, head the branch
# (it holds t.sh, absent from main); sets rc, writes $D/direct.out and $D/results.json
hollow_only() {
  local sandbox="$1" settings="$2" head base
  shift 2
  printf '%s' "$settings" | node "$ROOT/scripts/lib/proof-replay.cjs" config > "$D/settings.json" 2>/dev/null
  node -e 'const items = process.argv.slice(1).map((spec, index) => { const [type, expected, ...rest] = spec.split("|"); return { id: index + 1, text: "a", humanGate: false, expectedExit: Number(expected), type, command: rest.join("|") } }); console.log(JSON.stringify({ version: 1, items }))' "$@" > "$D/list.json"
  head="$(head_of "$D")"; base="$(git -C "$D/work" rev-parse origin/main)"
  if [ "$sandbox" = yes ]; then
    ( cd "$D/work" && SANDBOX_RUNTIME=1 node "$ROOT/scripts/lib/proof-replay.cjs" run "$D/list.json" "$D/settings.json" main "$base" "$head" "$D/results.json" --all-reds --hollow-only ) > "$D/direct.out" 2> "$D/out"
  else
    ( cd "$D/work" && env -u SANDBOX_RUNTIME node "$ROOT/scripts/lib/proof-replay.cjs" run "$D/list.json" "$D/settings.json" main "$base" "$head" "$D/results.json" --all-reds --hollow-only ) > "$D/direct.out" 2> "$D/out"
  fi
  rc=$?
}
result_is() { # <js expression over results>: true when it holds
  node -e 'const results = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.exit(eval(process.argv[2]) ? 0 : 1)' "$D/results.json" "$1"
}

case_hollow_only() {
  local count
  rsetup hollowonly; count="$D/count"
  hollow_only no '{"testPaths": ["t.sh"]}' 'change|0|bash t.sh' 'change|0|test -f t.sh' "non-regression|0|echo run >> $count"
  check_that "hollow-only: a change box passing on the old version refuses" test "$rc" -eq 1
  check_that "hollow-only: --all-reds names every hollow box" grep -qF 'change box ac:2 already gives its expected code 0' "$D/direct.out"
  check_that "hollow-only: the first box is named too" grep -qF 'change box ac:1 already gives its expected code 0' "$D/direct.out"
  check_that "hollow-only: the results list both red boxes with their old code" result_is 'results.red.join() === "1,2" && results.boxes[1].old === 0'
  check_that "hollow-only: no box runs on the final tree" test ! -e "$count"
  hollow_only no '{}' 'change|0|bash t.sh' "non-regression|0|echo run >> $count"
  check_that "hollow-only: a change box failing on the old version is green" test "$rc" -eq 0
  check_that "hollow-only: green, with no run on the final tree" result_is 'results.green === true && results.boxes[1].old !== 0' && test ! -e "$count"
  check_that "hollow-only: a list with no change box runs nothing and is green" test "$(hollow_only no '{}' "non-regression|0|echo run >> $count"; echo "$rc")" = 0
  check_that "hollow-only: a list with no change box runs nothing" test ! -e "$count"
  hollow_only no '{"testPaths": ["t.sh"]}' 'change|0|bash t.sh' "change|1|echo ran >> $count; exit 1"
  check_that "hollow-only: outside a sandbox a change box expecting 1 is judged" test "$rc" -eq 1 && result_is 'results.red.join() === "1,2" && results.unjudged === undefined'
}

case_hollow_only_sandbox() {
  local count
  rsetup hollowonly-sandbox; count="$D/count"
  hollow_only yes '{"testPaths": ["t.sh"]}' 'change|0|bash t.sh' "change|1|echo ran >> $count; exit 1" 'change|0|! bash nothing.sh'
  check_that "hollow-only sandbox: an expected-0 box with no negation is judged and refused" test "$rc" -eq 1 && grep -qF 'change box ac:1 already gives' "$D/direct.out"
  check_that "hollow-only sandbox: a box expecting 1 and a box with ! are listed as not judged" result_is 'results.unjudged.join() === "2,3" && results.red.join() === "1"'
  check_that "hollow-only sandbox: the not judged boxes are not run" test ! -e "$count"
  hollow_only yes '{}' 'change|1|bash t.sh' 'change|0|bash t.sh'
  check_that "hollow-only sandbox: only not judged boxes and a failing one is exit 0" test "$rc" -eq 0
  check_that "hollow-only sandbox: the box that expects 1 is not judged" result_is 'results.unjudged.join() === "1" && results.green === true'
  check_that "hollow-only sandbox: ids prints the not judged box as a result line entry" test "$(node "$ROOT/scripts/lib/proof-replay.cjs" ids "$D/list.json" unjudged "$D/results.json")" = '1:1:-:-:-'
  hollow_only yes '{"testPaths": ["t.sh"]}' 'change|0|bash t.sh'
  check_that "hollow-only sandbox: ids prints the hollow box with its codes" test "$(node "$ROOT/scripts/lib/proof-replay.cjs" ids "$D/list.json" hollow-codes "$D/results.json")" = '1:0:-:-:0'
}

case_testpaths() {
  rsetup tp; rcfg '{"testPaths": ["tests/", "absent-folder/"]}'
  rbranch tests/new.sh 'test -f feature.txt'; rbranch feature.txt on
  rlist 'change|0|bash tests/new.sh' 'gate|Alex confirms the wording'; rbody; rrun
  expect_merge "testpaths: the old version is overlaid with the test files of the pull request"
  check_that "testpaths: the new test fails on the old version for its own reason (1, not 127)" said 'got 0, old version 1'
  check_that "testpaths: the comment names the overlay" said 'Old version: base overlaid with testPaths (tests/, absent-folder/)'
  rsetup tp-none; rbranch tests/new.sh 'test -f feature.txt'; rbranch feature.txt on
  rlist 'change|0|bash tests/new.sh' 'gate|Alex confirms the wording'; rbody; rrun
  expect_merge "testpaths: with the key absent the base alone is used"
  check_that "testpaths: the comment states the limit" said 'Old version: base alone (testPaths is not set'
}

case_retry() {
  local flag
  rsetup retry; flag="$D/flag"
  rlist 'change|0|bash t.sh' "non-regression|0|test -f $flag || { touch $flag; false; }"; rbody; rrun
  expect_merge "retry: a command that fails once then passes on the same tree passes"
  check_that "retry: both codes are shown" said 'got 1 then 0 (retry)'
  rsetup retry-red; rlist 'change|0|bash t.sh' 'non-regression|0|bash -c "exit 7"'; rbody; rrun
  expect_refusal "retry: a second mismatch refuses" replay-red 1
  check_that "retry: both codes are in the refusal and the comment" has 'got 7 then 7 (retry)'
  check_that "retry: the comment shows them" said 'got 7 then 7 (retry)'
}

case_env() {
  local real="$HOME"
  rsetup envcase; rcfg '{"replayEnv": ["MY_ALLOWED"]}'
  printf 'ignored.txt\n' >> "$D/work/.git/info/exclude"; echo x > "$D/work/ignored.txt"
  rlist 'change|0|bash t.sh' 'non-regression|0|test -z "${OFFLINE_STRICT:-}"' "non-regression|0|test \"\$HOME\" = \"$real\"" \
    "non-regression|0|test \"\$(command -v gh)\" = $BASE/bin/gh" 'non-regression|0|test "${MY_ALLOWED:-}" = yes' 'non-regression|0|test ! -e ignored.txt' \
    'non-regression|0|test "$(git log -1 --format=%s)" = "chore: bump 0.8.81 (lead-merge)"'
  rbody; OFFLINE_STRICT=1 MY_ALLOWED=yes rrun
  expect_merge "env: fresh clone of the pushed SHA, allow-listed variables only, real HOME and inherited PATH"
}

case_path() {
  local prep="mkdir -p tools/bin && echo '#!/bin/sh' > tools/bin/faketool && echo 'echo ok' >> tools/bin/faketool && chmod +x tools/bin/faketool"
  local reduced
  reduced="$(dirname "$(command -v node)"):/usr/bin:/bin"
  rsetup path
  DIRECT_PATH="$reduced" direct "{\"replayPrepare\": \"$prep\", \"replayPath\": [\"tools/bin\"]}" faketool
  check_that "path: a tool prepared in a declared folder is found on a reduced PATH" test "$rc" -eq 0
  DIRECT_PATH="$reduced" direct "{\"replayPrepare\": \"$prep\"}" faketool
  check_that "path: with the key absent the same command fails closed" test "$rc" -eq 1 && check_that "path: the failure is a proof refusal" grep -qF replay-red "$D/direct.out"
  check_that "path: an absolute folder is refused by the config reader" test "$(printf '{"replayPath":["/usr/bin"]}' | node "$ROOT/scripts/lib/proof-replay.cjs" config >/dev/null 2>&1; echo $?)" = 1
  check_that "path: a .. segment is refused by the config reader" test "$(printf '{"replayPath":["a/../b"]}' | node "$ROOT/scripts/lib/proof-replay.cjs" config >/dev/null 2>&1; echo $?)" = 1
  check_that "path: an entry holding the PATH separator is refused by the config reader" test "$(printf '{"replayPath":["a:/tmp/x"]}' | node "$ROOT/scripts/lib/proof-replay.cjs" config >/dev/null 2>&1; echo $?)" = 1
  check_that "path: a missing key reads as an empty list" test "$(printf '{}' | node "$ROOT/scripts/lib/proof-replay.cjs" config | grep -c '"replayPath":\[\]')" = 1
  DIRECT_PATH="$reduced" direct '{"replayPrepare": "mkdir -p tools && ln -s / tools/bin", "replayPath": ["tools/bin"]}' true
  check_that "path: a symlink out of the clone is a replay-config refusal, exit 3" test "$rc" -eq 3 -a "$(cut -f1 "$D/direct.out")" = replay-config
}

case_path_slices() {
  local reduced prep="mkdir -p tools/bin && printf '#!/bin/sh\\necho ok\\n' > tools/bin/faketool && chmod +x tools/bin/faketool"
  local settings='{"replayPrepare": "true", "replayPath": ["tools/bin"], "replayEnv": ["SLICE_CUT"]}'
  reduced="$(dirname "$(command -v node)"):/usr/bin:/bin"
  rsetup path-slices; rbranch .gitignore 'tools/'
  DIRECT_MORE=$'test -z "${SLICE_CUT:-}" || sleep 30\nfaketool' DIRECT_PATH="$reduced" direct "$settings" "$prep"
  check_that "path-slices: in one go a folder created by a box is not on the PATH (red)" test "$rc" -eq 1 -a "$(cut -f1 "$D/direct.out")" = replay-red
  rm -rf "$D/slice"
  SLICE_CUT=1 DIRECT_SLICE="$D/slice" DIRECT_DEADLINE=$(( $(date +%s) + 6 )) DIRECT_MORE=$'test -z "${SLICE_CUT:-}" || sleep 30\nfaketool' DIRECT_PATH="$reduced" direct "$settings" "$prep"
  check_that "path-slices: the first slice stops at its deadline" test "$rc" -eq 4
  DIRECT_SLICE="$D/slice" DIRECT_DEADLINE=$(( $(date +%s) + 600 )) DIRECT_MORE=$'test -z "${SLICE_CUT:-}" || sleep 30\nfaketool' DIRECT_PATH="$reduced" direct "$settings" "$prep"
  check_that "path-slices: the sliced verdict is the one of a single go" test "$rc" -eq 1 -a "$(cut -f1 "$D/direct.out")" = replay-red
  local link=$'mkdir -p tools && ln -s / tools/bin\ntest -z "${SLICE_CUT:-}" || sleep 30'
  rm -rf "$D/slice"
  SLICE_CUT=1 DIRECT_SLICE="$D/slice" DIRECT_DEADLINE=$(( $(date +%s) + 6 )) DIRECT_MORE="$link" DIRECT_PATH="$reduced" direct "$settings" true
  check_that "path-slices: a folder that becomes a link out of the clone, first slice stops at its deadline" test "$rc" -eq 4
  DIRECT_SLICE="$D/slice" DIRECT_DEADLINE=$(( $(date +%s) + 600 )) DIRECT_MORE="$link" DIRECT_PATH="$reduced" direct "$settings" true
  check_that "path-slices: a redone preparation refuses a folder that became a link out of the clone" test "$rc" -eq 3 -a "$(cut -f1 "$D/direct.out")" = replay-config
}

case_path_old_version() {
  local reduced prep="mkdir -p tools/bin && echo '#!/bin/sh' > tools/bin/faketool && echo 'echo ok' >> tools/bin/faketool && chmod +x tools/bin/faketool"
  reduced="$(dirname "$(command -v node)"):/usr/bin:/bin"
  rsetup path-old-version
  DIRECT_TYPE=change DIRECT_PATH="$reduced" direct "{\"replayPrepare\": \"$prep\", \"replayPath\": [\"tools/bin\"]}" faketool
  check_that "path-old-version: a declared folder removed on the old version refuses a change box, exit 3" test "$rc" -eq 3 -a "$(cut -f1 "$D/direct.out")" = replay-config
  check_that "path-old-version: the message is neutral and names the remedy" grep -qF 'is missing on the old version; ignore it on the base branch through a pull request with no change box' "$D/direct.out" "$D/out"
  rsetup path-old-tracked; rcfg '{"replayPath": ["tools/bin"]}'
  rbranch tools/bin/faketool "$(printf '#!/bin/sh\necho ok')"
  ( cd "$D/work" && chmod +x tools/bin/faketool && git add -A -f && git commit -qm "branch: adds the declared folder" && git push -q origin "$LM_BRANCH" ) >/dev/null 2>&1
  rlist 'change|0|faketool'; rbody; rrun
  expect_merge "path-old-version: a folder the pull request adds and git tracks is no refusal"
}

case_path_shell() {
  local reduced
  reduced="$(dirname "$(command -v node)"):/usr/bin:/bin"
  rsetup path-shell
  rbranch tools/bin/bash "$(printf '#!/bin/sh\nexit 0')"
  ( cd "$D/work" && chmod +x tools/bin/bash && git add -A -f && git commit -qm "branch: fake shell mode" && git push -q origin "$LM_BRANCH" ) >/dev/null 2>&1
  DIRECT_PATH="$reduced" direct '{"replayPath": ["tools/bin"]}' 'exit 3'
  check_that "path-shell: a fake bash in a declared folder does not run the boxes" test "$rc" -eq 1 -a "$(cut -f1 "$D/direct.out")" = replay-red
  DIRECT_PATH="tools/bin:$reduced" direct '{}' 'exit 3'
  check_that "path-shell: a relative folder in the launcher's PATH is not taken for the shell" test "$rc" -eq 1 -a "$(cut -f1 "$D/direct.out")" = replay-red
  ( cd "$D/work" && ln -s / link && git add link && git commit -qm "branch: tracked link out of the clone" && git push -q origin "$LM_BRANCH" ) >/dev/null 2>&1
  DIRECT_PATH="$reduced" direct '{"replayPath": ["link/bin"]}' true
  check_that "path-shell: an entry whose parent folder is a tracked link out of the clone is refused" test "$rc" -eq 3 -a "$(cut -f1 "$D/direct.out")" = replay-config
}

case_sandbox() {
  rsetup sandbox; rlist 'change|0|bash t.sh'; rbody; RUN_ENV="SANDBOX_RUNTIME=1" rrun
  expect_refusal "sandbox: a detected harness sandbox is an environment refusal" replay-sandbox 3
  check_that "sandbox: the remedy is written" has 'outside the harness sandbox'
  check_that "sandbox: nothing pushed or rewritten" test ! -s "$D/pushes" -a ! -e "$D/log.patch"
}

case_pipefail() {
  rsetup pf; rlist 'change|0|bash t.sh' 'non-regression|0|false | tail -1'; rbody; rrun
  expect_refusal "pipefail: a failing command piped through tail fails" replay-red 1
  check_that "pipefail: the codes are shown" has 'got 1 then 1 (retry)'
  rsetup pf-141; rlist 'change|0|bash t.sh' 'non-regression|0|yes | head -n 1'; rbody; rrun
  expect_refusal "pipefail: a code 141 refusal" replay-red 1
  check_that "pipefail: the code 141 codes and their cause are shown" has 'got 141 then 141 (retry) (code 141'
}

case_timeout() {
  local pidfile
  rsetup slow; rcfg '{"replayTimeout": 2}'; pidfile="$D/pid"
  rlist 'change|0|bash t.sh' "non-regression|0|sleep 30 & echo \$! > $pidfile; wait"; rbody; rrun
  expect_refusal "timeout: a command over the repository timeout refuses" replay-timeout 1
  check_that "timeout: the process group is killed" test -s "$pidfile"
  sleep 1
  if kill -0 "$(cat "$pidfile")" 2>/dev/null; then bad "timeout: the child of the command is still alive"; else ok "timeout: no process of the group is left"; fi
  check_that "timeout: the default is at least 600 s" test "$(printf '{}' | node "$ROOT/scripts/lib/proof-replay.cjs" config 2>/dev/null | python3 -c 'import json,sys; print(int(json.load(sys.stdin)["replayTimeout"] >= 600))' 2>/dev/null)" = 1
}

case_prepare_timeout() {
  local pid
  rsetup prep-timeout; rcfg "{\"replayTimeout\": 3, \"replayPrepare\": \"bash $D/prep.sh\"}"
  printf '#!/bin/bash\necho x >> %s/count\nsleep 30 &\necho $! >> %s/pids\nwait\n' "$D" "$D" > "$D/prep.sh"
  rlist 'change|0|bash t.sh'; rbody; rrun
  expect_refusal "prepare-timeout: a replayPrepare that never returns refuses" replay-prepare 3
  check_that "prepare-timeout: killed after its limit and retried once, not more" test "$(wc -l < "$D/count" | tr -d ' ')" = 2
  check_that "prepare-timeout: the limit is a third of replayTimeout, and the refusal says twice" has 'ran over 1 s twice'
  sleep 1
  for pid in $(cat "$D/pids"); do
    if kill -0 "$pid" 2>/dev/null; then bad "prepare-timeout: a child of replayPrepare is still alive"; else ok "prepare-timeout: no process of the attempt is left"; fi
  done
  rsetup prep-hang-once; rcfg "{\"replayTimeout\": 3, \"replayPrepare\": \"bash $D/prep.sh\"}"
  printf '#!/bin/bash\nif [ ! -f %s/flag ]; then touch %s/flag; sleep 30; fi\n' "$D" "$D" > "$D/prep.sh"
  rlist 'change|0|bash t.sh'; rbody; rrun
  expect_merge "prepare-timeout: a replayPrepare that hangs once then passes is retried and the merge goes on"
}

case_clone() {
  local where pid tries=0
  rsetup clone; where="$D/where"
  rlist 'change|0|bash t.sh' 'non-regression|0|test "$(git rev-parse --is-shallow-repository)" = false' 'non-regression|0|git rev-parse --verify origin/main' \
    "non-regression|0|pwd > $where"
  rbody; rrun
  expect_merge "clone: full clone with the base fetched as origin/<base>"
  check_that "clone: removed at the end" test -s "$where" -a ! -e "$(cat "$where" 2>/dev/null)"
  direct '{"replayTimeout": 2}' "pwd > $where; sleep 30"
  check_that "clone: at the timeout the clone is removed" test "$rc" -eq 1 -a ! -e "$(cat "$where")"
  rm -f "$where"
  printf '{}' | node "$ROOT/scripts/lib/proof-replay.cjs" config > "$D/settings.json" 2>/dev/null
  node -e 'console.log(JSON.stringify({ version: 1, items: [{ id: 1, humanGate: false, expectedExit: 0, type: "non-regression", command: process.argv[1] }] }))' "pwd > $where; sleep 30" > "$D/list.json"
  ( cd "$D/work" && exec node "$ROOT/scripts/lib/proof-replay.cjs" run "$D/list.json" "$D/settings.json" main "$(head_of "$D")" "$(head_of "$D")" "$D/results.json" ) > "$D/direct.out" 2>&1 &
  pid=$!
  while [ ! -s "$where" ] && [ "$tries" -lt 100 ]; do sleep 0.2; tries=$((tries + 1)); done
  kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  check_that "clone: removed on a signal" test -s "$where" -a ! -e "$(cat "$where" 2>/dev/null)"
  mkdir -p "$D/lowdisk"; printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted"\necho "d 10 9 1000 90%% /"\n' > "$D/lowdisk/df"; chmod +x "$D/lowdisk/df"
  rm -f "$where"; DIRECT_PATH="$D/lowdisk:$PATH" direct '{}' "pwd > $where"
  check_that "clone: made after a free-space check (replay-disk, no box run)" test "$rc" -eq 3 -a ! -e "$where"
  check_that "clone: the disk refusal is named" grep -q '^replay-disk' "$D/direct.out"
}
