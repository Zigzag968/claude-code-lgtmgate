#!/usr/bin/env bash
# The cases of tests/scripts/test-ready-replay.sh about the calling session (sourced, never executed; #830): a call that must end
# before the replay does (--slice), and a harness
# sandbox. On the helpers of ready-replay-cases.sh. RUN_ENV is word-split by run(): its values hold no space.

# ---- slices ----------------------------------------------------------------------------------
SLICE=15

# sl_setup <name> [further list specs]: a linked pull request whose slice folder lands in $D/t
sl_setup() {
  qsetup "sl-$1" "${@:2}"
  mkdir -p "$D/t"
  SL_FOLDER="$D/t/ready-replay-slice.o.r.7"
}
srun() { RUN_FLAGS="--slice $SLICE" RUN_ENV="TMPDIR=$D/t" SCRIPT="$READY" run "$D" "$D/pr.md"; rc=$?; }
lines_of() { wc -l < "$1" | tr -d ' '; }
no_slice_folder() { [ ! -e "$SL_FOLDER" ]; }
expect_paused() { # <label>: exit 4, nothing posted, ticked or set, still in draft
  if [ "$rc" -eq 4 ] && has 'ready-replay: PAUSED replay-resume:' && has "run lgtmgate-ready-replay 7 --slice $SLICE again" \
    && has 'see docs/consumer-reference.md (replay-resume)'; then ok "$1"; else bad "$1 (rc=$rc): $(tail -n 6 "$D/out")"; fi
  check_that "$1: nothing written, still in draft" nothing_written
  check_that "$1: the folder is kept" test -d "$SL_FOLDER"
}
# a box that outlasts the first slice, then proves it was run again on a clean tree
sl_slow_box() { printf "non-regression|0|bash -c \"if [ -e '%s/slow' ]; then test ! -e partial; else touch '%s/slow' partial; sleep 60; fi\"" "$D" "$D"; }
sl_resume_setup() { # <name>: replayPrepare and the `bash t.sh` box count their runs, a second box is slow once
  sl_setup "$1"
  rcfg "{\"replayPrepare\": \"echo ran >> '$D/prepared'\"}"
  rlist 'change|0|bash t.sh' "$(sl_slow_box)"; rbody
}

slices_resume() {
  local first
  sl_resume_setup resume
  first="$(base_tip)"; srun
  expect_paused "slices: a replay longer than the slice pauses"
  rmain base.txt moved; srun
  expect_ready "slices: the next call resumes and ends ready"
  check_that "slices: replayPrepare ran once, then again after the cut step" test "$(lines_of "$D/prepared")" = 2
  check_that "slices: the finished box did not run again on the final tree" test "$(lines_of "$D/ran")" = 1
  check_that "slices: the record names the base the replay started with" field_is "$D/log.comment" "base=$first"
  check_that "slices: no folder left after a conclusion" no_slice_folder

  sl_resume_setup new-head
  srun
  expect_paused "slices: control before a new head"
  rbranch more.txt x; srun
  expect_ready "slices: a head pushed between two calls ends ready"
  check_that "slices: a new head restarts from zero" test "$(lines_of "$D/prepared")" = 2
}

slices_whole_slice() {
  sl_setup whole 'non-regression|0|sleep 60'
  srun
  expect_paused "slices: a step cut after others pauses"
  srun
  expect_ready_refusal "slices: a step that fills a whole slice" \
    'ready-replay: REFUSED replay-slice: box ac:2 on the final tree started at the beginning of the slice and did not finish before its end' 3
  check_that "slices: replay-slice: no folder left" no_slice_folder
  check_that "slices: replay-slice: nothing written" nothing_written
}

slices_lock() {
  local gone
  sl_setup lock-live
  mkdir -p "$SL_FOLDER"; echo "$$" > "$SL_FOLDER/lock.1"; srun
  expect_refused_before "slices: a live lock" "ready-replay: REFUSED replay-lock: process $$ is replaying in $SL_FOLDER" 3
  check_that "slices: a live lock: the folder is kept" test -e "$SL_FOLDER/lock.1"
  sl_setup lock-dead
  mkdir -p "$SL_FOLDER"; sleep 0 & gone=$!; wait "$gone"; echo "$gone" > "$SL_FOLDER/lock.1"; srun
  expect_ready "slices: the lock of an exited process is ignored"
}

case_ready_slices() {
  slices_resume
  slices_whole_slice
  slices_lock

  sl_setup unsliced
  RUN_ENV="TMPDIR=$D/t" qrun
  expect_ready "slices: without --slice the replay runs to the end"
  check_that "slices: unsliced: no slice folder" no_slice_folder
  rm "$D/ran"
  RUN_FLAGS="--slice 600" qrun
  expect_refused_before "slices: --slice above 540 is a usage error" 'usage: scripts/ready-replay.sh' 1

  awk '/^## /{ mine = ($0 == "## Ready replay") } mine' "$ROOT/docs/consumer-reference.md" > "$BASE/ready-section.md"
  check_that "slices: each name of a sliced run has one entry under Ready replay" rows_of "$BASE/ready-section.md" replay-slice replay-resume replay-lock
}

# ---- sandbox ---------------------------------------------------------------------------------
SB_PASSWORD='fake-proxy-password-830'
SB_PROXY="http://agent:$SB_PASSWORD@127.0.0.1:9"
SB_SETTING="'lgtmgate.probe=injected-830'" # the quotes are part of the format of GIT_CONFIG_PARAMETERS

sb_env() { echo "SANDBOX_RUNTIME=1 HTTPS_PROXY=$SB_PROXY SSL_CERT_FILE=$BASE/ca-bundle.pem GIT_CONFIG_PARAMETERS=$SB_SETTING"; }

# a `git` first on PATH that records what each network command of the replay saw
sb_git_shim() {
  mkdir -p "$D/shim"
  cat > "$D/shim/git" <<SHIM
#!/bin/sh
if [ "\$1" = -C ]; then command="\$3"; else command="\$1"; fi
case "\$command" in
  clone|fetch|ls-remote) printf '%s %s %s %s\n' "\$command" "\${HTTPS_PROXY:-none}" "\${SSL_CERT_FILE:-none}" "\${GIT_CONFIG_PARAMETERS:-none}" >> '$D/git-seen' ;;
esac
exec '$(command -v git)' "\$@"
SHIM
  chmod +x "$D/shim/git"
}

sb_git_saw() { # every recorded command saw the three values, and each of the three commands was recorded
  local command
  for command in clone fetch ls-remote; do grep -q "^$command " "$D/git-seen" || return 1; done
  ! grep -vF -- " $SB_PROXY $BASE/ca-bundle.pem $SB_SETTING" "$D/git-seen" | grep -q .
}

no_secret_posted() { ! grep -qF -- "$SB_PASSWORD" "$D/out" && ! grep -qF -- "$SB_PASSWORD" "$D/log.comment"; }

case_ready_sandbox() {
  : > "$BASE/ca-bundle.pem"
  qsetup sb "non-regression|0|test \"\$HTTPS_PROXY\" = '$SB_PROXY' && test \"\$SSL_CERT_FILE\" = '$BASE/ca-bundle.pem' && test \"\$(git config --get lgtmgate.probe)\" = injected-830"
  sb_git_shim
  PATH="$D/shim:$PATH" RUN_ENV="$(sb_env)" qrun
  expect_ready "sandbox: the ready replay runs, and a box sees the proxy, the certificate and the git setting"
  check_that "sandbox: the record says sandbox" field_is "$D/log.comment" sandbox=yes
  check_that "sandbox: clone, fetch and ls-remote saw them" sb_git_saw

  qsetup sb-red 'non-regression|0|word=${HTTPS_PROXY#*agent:}; echo "word ${word%@*}"; echo "url $HTTPS_PROXY"; false'
  RUN_ENV="$(sb_env)" qrun
  expect_ready_refusal "sandbox: a box that prints the values and fails" 'ready-replay: REFUSED replay-red: box ac:2' 1
  check_that "sandbox: no value in the output or in the comment" no_secret_posted
  check_that "sandbox: the output names the variable" has 'url [HTTPS_PROXY]'
  check_that "sandbox: the password alone is replaced too" has 'word [HTTPS_PROXY]'

  qsetup sb-outside 'non-regression|0|test -z "${HTTPS_PROXY:-}"'
  RUN_ENV="HTTPS_PROXY=$SB_PROXY" qrun
  expect_ready "sandbox: control, outside a sandbox a box sees no proxy variable"
  check_that "sandbox: control: the record says no sandbox" field_is "$D/log.comment" sandbox=no

  rrsetup ready-sb-merge
  RUN_ENV="SANDBOX_RUNTIME=1 LM_SANDBOX_ACCEPTED=1" rrun
  expect_refusal "sandbox: the merge still refuses, whatever the environment says" replay-sandbox 3
}

# ---- an SSH origin (#885) --------------------------------------------------------------------
# GIT_SSH_COMMAND=false stands for the hidden keys; FAKE_CLONE_URL is what GitHub returns as clone_url (here a local path).
ssh_origin() { git -C "$D/work" remote set-url origin git@github.com:o/r.git; }
ssh_env() { echo "GIT_SSH_COMMAND=false FAKE_CLONE_URL=$1 GIT_CONFIG_PARAMETERS=$SB_SETTING"; }
SSH_FALLBACK='ready-replay: the SSH origin cannot be read from the sandbox, reading it over HTTPS with the GitHub CLI'

case_ready_ssh_origin() {
  local specs=('non-regression|0|git ls-remote --exit-code --heads origin main'
    "non-regression|0|git config --get-regexp ^credential 'gh auth git-credential'"
    'non-regression|0|test "$(git config --get lgtmgate.probe)" = injected-830')

  qsetup ssh-origin "${specs[@]}"; ssh_origin
  RUN_ENV="SANDBOX_RUNTIME=1 $(ssh_env "$D/origin.git")" qrun
  expect_ready "ssh-origin: in a sandbox the replay ends ready, and the boxes read origin with the credential helper"
  check_that "ssh-origin: the output says the origin is read over HTTPS" has "$SSH_FALLBACK"

  qsetup ssh-outside "${specs[@]}"; ssh_origin
  RUN_ENV="$(ssh_env "$D/origin.git")" qrun
  expect_refused_before "ssh-origin: control, outside a sandbox there is no fallback" 'ready-replay: REFUSED replay-network' 3
}

case_ready_network_remedy() {
  qsetup ssh-nowhere; ssh_origin
  RUN_ENV="SANDBOX_RUNTIME=1 $(ssh_env "$D/nowhere.git")" qrun
  expect_refused_before "network-remedy: SSH and HTTPS both fail" 'ready-replay: REFUSED replay-network' 3
  check_that "network-remedy: the message names the sandbox cause" has 'the harness sandbox hides the SSH keys'
  check_that "network-remedy: the message names the command" has 'then run lgtmgate-ready-replay 7 again'
}

# ---- the version of the script (#889) --------------------------------------------------------
script_version() { node -e 'process.stdout.write(require(process.argv[1]).version)' "$ROOT/.claude-plugin/plugin.json"; }

case_ready_version_mismatch() {
  local current
  current="$(script_version)"
  qsetup version-mismatch
  RUN_FLAGS="--engine-version 0.0.1" qrun
  expect_refused_before "version-mismatch: a script of another version than the engine" 'ready-replay: REFUSED replay-version-mismatch' 3
  check_that "version-mismatch: the output names the script version" has "the script is lgtmgate $current"
  check_that "version-mismatch: the output names the engine version" has 'the engine that called it is lgtmgate 0.0.1'
  check_that "version-mismatch: the output names the remedy" has 'first on the PATH'
}

case_ready_version_printed() {
  local current
  current="$(script_version)"
  qsetup version-printed
  RUN_FLAGS="--engine-version $current" qrun
  expect_ready "version-printed: the replay ends ready"
  check_that "version-printed: the final line prints the version of the script" has "(script $current)"
}

case_ready_version_match() {
  local current
  current="$(script_version)"
  qsetup version-match
  RUN_FLAGS="--engine-version $current" qrun
  expect_ready "version-match: a matching version ends ready"
  check_that "version-match: no refusal in the output" test -z "$(grep 'REFUSED' "$D/out" || true)"
  check_that "version-match: the box ran" test -e "$D/ran"
  qsetup version-none
  qrun
  expect_ready "version-match: control, no version flag, no comparison"
  check_that "version-match: control: the script version is still printed" has "(script $current)"
  qsetup version-bad
  RUN_FLAGS="--engine-version a/b" qrun
  expect_refused_before "version-match: a value outside the version characters is a usage error" 'usage: scripts/ready-replay.sh' 1
}

# ---- the relay to the version of the engine (#1002) -------------------------------------------
# rl_copy <dir> <version>: a plugin copy (bin/, scripts/, manifest) of this tree under that version folder of a fake plugin cache
rl_copy() {
  mkdir -p "$1/.claude-plugin"
  cp -R "$ROOT/bin" "$ROOT/scripts" "$ROOT/templates" "$ROOT/workflows" "$1/"
  printf '{"name":"lgtmgate","version":"%s"}\n' "$2" > "$1/.claude-plugin/plugin.json"
}
# rl_run <flags> [env]: the OLD copy's script answers, as an older bin/ first on the PATH would
rl_run() { mkdir -p "$D/t"; RUN_FLAGS="$1" RUN_ENV="${2:-TMPDIR=$D/t}" SCRIPT="$D/cache/lgtmgate/0.0.1/scripts/ready-replay.sh" run "$D" "$D/pr.md"; rc=$?; }
no_hand_over() { ! grep -q 'hands the call over' "$D/out"; }

case_ready_relay() {
  local current
  current="$(script_version)"
  qsetup relay-hollow 'change|0|false'; hf_serve
  rl_copy "$D/cache/lgtmgate/0.0.1" 0.0.1; rl_copy "$D/cache/lgtmgate/$current" "$current"
  rl_run "--hollow-only --dir $D/work --token t.r --engine-version $current"
  check_that "relay: the older script hands the call over to the engine's version" has "lgtmgate 0.0.1 hands the call over to lgtmgate $current"
  check_that "relay: the hollow check ran and is green" test "$rc" -eq 0 && has 'ready-replay: hollow check green'
  check_that "relay: the result line is written" hf_line 'REPLAY t.r 0 no 0 -'
  check_that "relay: nothing written" nothing_written

  qsetup relay-full
  rl_copy "$D/cache/lgtmgate/0.0.1" 0.0.1; rl_copy "$D/cache/lgtmgate/$current" "$current"
  rl_run "--engine-version $current"
  expect_ready "relay: the full replay ends ready"
  check_that "relay: the version that answered is the engine's" has "(script $current)"
}

case_ready_relay_refused() {
  local current
  current="$(script_version)"

  qsetup relay-none; rl_copy "$D/cache/lgtmgate/0.0.1" 0.0.1
  rl_run "--engine-version $current"
  expect_refused_before "relay-refused: no sibling folder of the engine's version" 'ready-replay: REFUSED replay-version-mismatch' 3
  check_that "relay-refused: no sibling: no hand over" no_hand_over

  qsetup relay-wrong; rl_copy "$D/cache/lgtmgate/0.0.1" 0.0.1; rl_copy "$D/cache/lgtmgate/$current" 9.9.9
  rl_run "--engine-version $current"
  expect_refused_before "relay-refused: a sibling whose manifest names another version" 'ready-replay: REFUSED replay-version-mismatch' 3
  check_that "relay-refused: wrong manifest: no hand over" no_hand_over

  qsetup relay-hop; rl_copy "$D/cache/lgtmgate/0.0.1" 0.0.1; rl_copy "$D/cache/lgtmgate/$current" "$current"
  rl_run "--engine-version $current" "TMPDIR=$D/t LGTMGATE_REPLAY_RELAYED=1"
  expect_refused_before "relay-refused: a call already handed over is not handed over again" 'ready-replay: REFUSED replay-version-mismatch' 3
  check_that "relay-refused: second hop: no hand over" no_hand_over

  qsetup relay-path; rl_copy "$D/cache/lgtmgate/0.0.1" 0.0.1
  rl_copy "$D/cache/x" ../x; printf '#!/bin/sh\ntouch "%s/escaped"\n' "$D" > "$D/cache/x/scripts/ready-replay.sh"
  rl_run "--engine-version ../x"
  expect_refused_before "relay-refused: a value that is not a version is a usage error" 'usage: scripts/ready-replay.sh' 1
  check_that "relay-refused: a path value never reaches another folder" test ! -e "$D/escaped"

  # a symlinked version folder resolves to one physical folder: its manifest names another version, so nothing of it runs
  qsetup relay-link; rl_copy "$D/cache/lgtmgate/0.0.1" 0.0.1
  rl_copy "$D/cache/real" 9.9.9; printf '#!/bin/sh\ntouch "%s/escaped"\n' "$D" > "$D/cache/real/scripts/ready-replay.sh"
  ln -s "$D/cache/real" "$D/cache/lgtmgate/$current"
  rl_run "--engine-version $current"
  expect_refused_before "relay-refused: a symlinked version folder with another manifest version" 'ready-replay: REFUSED replay-version-mismatch' 3
  check_that "relay-refused: the symlink target never ran" test ! -e "$D/escaped"

  # a neighbour of the right version but another plugin name is never executed
  qsetup relay-other; rl_copy "$D/cache/lgtmgate/0.0.1" 0.0.1; rl_copy "$D/cache/lgtmgate/$current" "$current"
  printf '{"name":"other-plugin","version":"%s"}\n' "$current" > "$D/cache/lgtmgate/$current/.claude-plugin/plugin.json"
  printf '#!/bin/sh\ntouch "%s/escaped"\n' "$D" > "$D/cache/lgtmgate/$current/scripts/ready-replay.sh"
  rl_run "--engine-version $current"
  expect_refused_before "relay-refused: a neighbour of another plugin name" 'ready-replay: REFUSED replay-version-mismatch' 3
  check_that "relay-refused: another plugin: no hand over" no_hand_over
  check_that "relay-refused: the other plugin's script never ran" test ! -e "$D/escaped"

  # the version check comes before an unknown option (the options are read first, reported second)
  qsetup relay-defer
  RUN_FLAGS="--engine-version 0.0.1 --no-such-option" qrun
  expect_refused_before "relay-refused: an unknown option with another engine version is the version refusal" 'ready-replay: REFUSED replay-version-mismatch' 3
  qsetup relay-defer-same
  RUN_FLAGS="--engine-version $current --no-such-option" qrun
  expect_refused_before "relay-refused: an unknown option with the same version stays an unknown option" 'ready-replay: unknown option: --no-such-option' 1
}
