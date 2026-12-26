#!/usr/bin/env bash
# The ready replay (#822): scripts/ready-replay.sh <pr> [-R owner/repo] [--slice <seconds>] [--dir <checkout> [--token <t>]] [--record-only]
#     [--after-no-change] [--hollow-only] [--engine-version <v>]
# --engine-version (#889, #964: the Lead's retyped command and the rerun hints carry it too): the plugin version of the engine that calls;a script of another version refuses (exit 3) before any read
# or write, and the final line prints the version of the script that ran. A script of another version first hands the call over (#1002, rr_relay,
# before the options are read) to the sibling version folder of the engine in the same plugin cache, one hop, exact manifest match; with none it refuses.
# An option this script does not know is reported after that version check, so an older script answers with the refusal, not with `unknown option`.
# bin/lgtmgate-ready-replay is the bare command the workflow runs it by (#823).
# Replays the frozen list of a linked pull request before it is ready for review. Run from a checkout of the repository; that checkout
# is not written, nothing is pushed or merged. Inside a harness sandbox it stays in it and redacts the injected values from its output
# (#830). docs/proof-replay.md, Ready replay.
#   1. read the pull request (open), its head, base and body.
#   2. clone the local repository into a temporary folder, point its origin at the real URL, check out the PR head.
#   3. pre-checks, writing nothing: review freshness, verdict and frozen list, link, open boxes, declared exceptions, R2 waivers,
#      replay settings and body boxes, the base merged into the head, the fixture box.
#      A valid green replay record on this base, list, keys and tree stands for the run (#831): no box runs, no comment is
#      posted, and step 7 goes on from the ticks. With --record-only and no such record, nothing is written and the exit is 1.
#   4. untick the command boxes.
#   5. run every command box on the merged commit (the audit of the merged tree first), then the old version.
#   6. red: print every refusal, post one red record, or `proof-wrong` when the records say a box is a wrong proof (#824:
#      outside a sandbox only; --after-no-change states that a fix round changed nothing since the last replay). A refused fixture
#      box is a red too.
#   7. green: the head must not have moved; post the record, tick, set the commit status `lgtmgate/proof-replay`, and, unless a human
#      gate was open at step 3, take the pull request out of draft.
# With --slice (1 to 540, #830) no step of step 5 runs past that many seconds after the start: exit 4, the same call again goes on.
# With --dir (#823) the run works from that checkout; with --token it also leaves one line for the workflow in
# <dir>/.pipeline/ready-replay-<pr>: REPLAY <token> <exit> <yes|no: sandbox> <steps done> <refusal names, comma separated, or ->,
# plus, after a red record, <box codes> (`id:expected:first:final:old` per red box, comma separated).
# When a human gate is open at the start, neither the verdict nor the gates are checked and the pull request stays in draft.
# With --hollow-only (#1001, run by the workflow after Dev and before the first review) only the hollow check runs: each `change` box on the old
# version (the base overlaid with the test paths), nothing on the final tree. No LGTM, review freshness, exception or fixture is needed; nothing
# is posted, ticked, set as a commit status or undrafted, and the slice folder is its own. Inside a sandbox a `change` box that expects a
# non-zero code or holds a `!` is not run and is listed as not judged (exit 0, in the result line): a sandbox denial can turn it into a false
# "already passes". Exit 1 names `replay-hollow` and the boxes; exit 3 and 4 as below.
# Exit codes: 0 green; 1 refusal (a proof or a pre-check); 3 the environment or a failed write; 4 the slice ended, run again.
set -euo pipefail
# #931: isolate every python3 call (here and in the sourced libs) from a json.py in the current directory; -I ignores PYTHON* env and cwd.
python3() { command python3 -I "$@"; }

RR_STARTED="$(date +%s)" # the deadline of a slice counts the pre-checks too
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# #1002: an older bin/ first on the PATH answers a call of a newer engine. Before any option is read, hand the call over to the sibling
# version folder of the engine (<plugin cache>/<version>/), when its manifest names exactly that version. One hop; no match: the normal flow refuses.
rr_relay() {
  local value="" previous="" arg own_name="" own_version="" target target_name="" target_version="" version_re='^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.]+)?$'
  local read_manifest='const m = require(process.argv[1]); process.stdout.write(String(m.name || "") + "\n" + String(m.version || "") + "\n")'
  [ -z "${LGTMGATE_REPLAY_RELAYED:-}" ] || return 0
  for arg in "$@"; do
    [ "$previous" != --engine-version ] || value="$arg"
    previous="$arg"
  done
  [[ $value =~ $version_re ]] || return 0
  { read -r own_name && read -r own_version; } < <(node -e "$read_manifest" "$SCRIPT_DIR/../.claude-plugin/plugin.json" 2>/dev/null) || true
  [ "$own_version" != "$value" ] || return 0
  # one physical target: the existence of the script, the manifest and the exec all use this one path (a symlinked folder cannot split them)
  target="$(cd -P "$SCRIPT_DIR/../../$value" 2>/dev/null && pwd -P)" || return 0
  [ -f "$target/scripts/ready-replay.sh" ] || return 0
  { read -r target_name && read -r target_version; } < <(node -e "$read_manifest" "$target/.claude-plugin/plugin.json" 2>/dev/null) || true
  [ -n "$own_name" ] && [ "$target_name" = "$own_name" ] || return 0 # never another plugin
  [ "$target_version" = "$value" ] || return 0
  echo "ready-replay: lgtmgate ${own_version:-unknown} hands the call over to lgtmgate $value" >&2
  LGTMGATE_REPLAY_RELAYED=1 exec bash "$target/scripts/ready-replay.sh" "$@"
}
rr_relay "$@"

# shellcheck source=lib/acceptance-check.sh
. "$SCRIPT_DIR/lib/acceptance-check.sh"
# shellcheck source=lib/review-check.sh
. "$SCRIPT_DIR/lib/review-check.sh"
# shellcheck source=lib/merge-gates.sh
. "$SCRIPT_DIR/lib/merge-gates.sh"
# shellcheck source=lib/list-gates.sh
. "$SCRIPT_DIR/lib/list-gates.sh"
# shellcheck source=lib/proof-replay.sh
. "$SCRIPT_DIR/lib/proof-replay.sh"
# shellcheck source=lib/shared-gates.sh
. "$SCRIPT_DIR/lib/shared-gates.sh"

export LM_SANDBOX_ACCEPTED=1 # after the sources, which empty it: this script runs inside a sandbox too, the merge does not (#830)

# read by the sourced libraries
export MANIFEST=".claude-plugin/plugin.json"
export WORKFLOW="workflows/deliver-pipeline.js"
export LM_PREFIX="ready-replay"
export LM_RERUN="lgtmgate-ready-replay" # the command a consumer repository can run: it holds no scripts/ready-replay.sh
export LM_NO_POST=1 # no comment before the run: a refused pre-check writes nothing
export LM_REPLAY_SHA LM_RECORD_TREE
body="" # set by acceptance_read_pr_body

die() { echo "ready-replay: $*" >&2; exit 1; }
env_die() { echo "ready-replay: $*" >&2; exit 3; }

# git exports GIT_DIR and its family to hooks and aliases: inherited, they would point every git call below at that repository.
rr_git_environment() {
  local names name
  names="$(node -e 'const clean = require(process.argv[1]).cleanGitEnvironment(); for (const name of Object.keys(process.env)) if (!(name in clean)) console.log(name)' "$SCRIPT_DIR/lib/git-env.cjs")" \
    || env_die "the git variables of the environment cannot be read"
  for name in $names; do
    # inside a sandbox the injected git settings (proxy, credential helper) must stay (#830)
    [ "$name" = GIT_CONFIG_PARAMETERS ] && [ -n "${SANDBOX_RUNTIME:-}" ] && continue
    unset "$name"
  done
}
rr_git_environment

lm_tmp=""
rr_clean() {
  [ -n "$lm_tmp" ] || return 0
  cd / && rm -rf "$lm_tmp"
}

# The result line of a --token run (#823), written by rename, so an existing link is replaced and never written through.
rr_result() { # <exit code>
  local code="$1" sandbox=no steps names boxes line
  [ -n "$LM_REPLAY_NAMES" ] || return 0
  # an exit 0 that never reached the end of rr_green is not green: bash 3.2 can hand 0 to a trap after an error
  [ "$code" -ne 0 ] || grep -q '^green=' "$LM_REPLAY_NAMES" || code=3
  [ -z "${SANDBOX_RUNTIME:-}" ] || sandbox=yes
  steps="$(sed -n 's/^steps=//p' "$LM_REPLAY_NAMES" | tail -n 1)"
  names="$(grep -v '=' "$LM_REPLAY_NAMES" | paste -sd, -)"
  boxes="$(sed -n 's/^boxes=//p' "$LM_REPLAY_NAMES" | tail -n 1)"
  mkdir -p "$RR_DIR/.pipeline" && line="$(mktemp "$RR_DIR/.pipeline/ready-replay-new.XXXXXX")" \
    && printf 'REPLAY %s %s %s %s %s%s\n' "$RR_TOKEN" "$code" "$sandbox" "${steps:-0}" "${names:--}" "${boxes:+ $boxes}" > "$line" \
    && node -e 'require("fs").renameSync(process.argv[1], process.argv[2])' "$line" "$RR_DIR/.pipeline/ready-replay-$PR" \
    || echo "ready-replay: the result line cannot be written in $RR_DIR/.pipeline" >&2
  rm -f "$LM_REPLAY_NAMES"
}
rr_exit() {
  local code=$?
  set +e
  rr_clean
  rr_result "$code"
}
trap rr_exit EXIT

RR_USAGE="usage: scripts/ready-replay.sh <pr-number> [-R owner/repo] [--slice <seconds, 1 to 540>] [--dir <checkout> [--token <t>]] [--record-only] [--after-no-change] [--hollow-only] [--engine-version <version>]"
rr_slice() { # <seconds>
  case "$1" in ''|*[!0-9]*|????*) die "$RR_USAGE" ;; esac
  RR_SLICE=$((10#$1))
  [ "$RR_SLICE" -ge 1 ] && [ "$RR_SLICE" -le 540 ] || die "$RR_USAGE"
}

rr_arguments() {
  RR_BAD=""
  PR=""; REPO=""; RR_SLICE=""; RR_WORK=""; RR_DIR=""; RR_TOKEN=""; RR_RECORD_ONLY=""; RR_AFTER_NO_CHANGE=no; RR_ENGINE_VERSION=""; RR_HOLLOW_ONLY=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -R|--repo) [ $# -ge 2 ] || die "$1 needs a value"; REPO="$2"; shift 2 ;;
      --slice) [ $# -ge 2 ] || die "$1 needs a value"; rr_slice "$2"; shift 2 ;;
      --dir) [ $# -ge 2 ] || die "$1 needs a value"; RR_DIR="$2"; shift 2 ;;
      --token) [ $# -ge 2 ] || die "$1 needs a value"; case "$2" in ''|*[!A-Za-z0-9.:-]*) die "$RR_USAGE" ;; esac; RR_TOKEN="$2"; shift 2 ;;
      --engine-version) [ $# -ge 2 ] || die "$1 needs a value"; case "$2" in ''|*[!A-Za-z0-9.+-]*) die "$RR_USAGE" ;; esac; RR_ENGINE_VERSION="$2"; shift 2 ;;
      --record-only) RR_RECORD_ONLY=1; shift ;;
      --after-no-change) RR_AFTER_NO_CHANGE=yes; shift ;;
      --hollow-only) RR_HOLLOW_ONLY=1; shift ;;
      -*) [ -n "$RR_BAD" ] || RR_BAD="unknown option: $1"; shift ;; # reported after the version check (#1002)
      *) if [ -n "$PR" ]; then [ -n "$RR_BAD" ] || RR_BAD="unexpected argument: $1"; else PR="$1"; fi; shift ;;
    esac
  done
  case "$PR" in ''|*[!0-9]*) die "$RR_USAGE" ;; esac
  [ -z "$RR_TOKEN" ] || [ -n "$RR_DIR" ] || die "$RR_USAGE"
  [ -z "$RR_HOLLOW_ONLY" ] || [ -z "$RR_RECORD_ONLY" ] || die "$RR_USAGE"
  # #964: the rerun hints carry the guard, so a Lead who retypes them keeps it (the value holds only [A-Za-z0-9.+-])
  [ -z "$RR_ENGINE_VERSION" ] || LM_RERUN="lgtmgate-ready-replay --engine-version $RR_ENGINE_VERSION"
}

# --dir first, then the state file of a --token run, outside lm_tmp: the trap reads it after the clone is gone.
rr_session() {
  [ -n "$RR_DIR" ] || return 0
  cd "$RR_DIR" || env_die "cannot enter $RR_DIR"
  RR_DIR="$(pwd)"
  [ -n "$RR_TOKEN" ] || return 0
  LM_REPLAY_NAMES="$(mktemp "${TMPDIR:-/tmp}/ready-replay-state.XXXXXX")" || env_die "no temporary file"
}

# The plugin version of this script's own root (#889): `unknown` when the manifest cannot be read.
rr_script_version() {
  RR_SCRIPT_VERSION="$(node -e 'process.stdout.write(String(require(process.argv[1]).version || ""))' "$SCRIPT_DIR/../.claude-plugin/plugin.json" 2>/dev/null || true)"
  [ -n "$RR_SCRIPT_VERSION" ] || RR_SCRIPT_VERSION=unknown
}

# First step of the run: an older bin/ earlier on the PATH runs an older script than the engine that asked (#889).
rr_check_version() {
  rr_script_version
  [ -n "$RR_ENGINE_VERSION" ] || return 0
  [ "$RR_ENGINE_VERSION" = "$RR_SCRIPT_VERSION" ] && return 0
  lm_replay_refuse replay-version-mismatch "the script is lgtmgate $RR_SCRIPT_VERSION but the engine that called it is lgtmgate $RR_ENGINE_VERSION (an older bin/ comes first on the PATH)" 3
}

# Repo resolution, as the merge script: -R flag, else .claude/pipeline.config.json "repo", else gh repo view.
rr_repository() {
  if [ -z "$REPO" ] && [ -f .claude/pipeline.config.json ]; then
    REPO="$(python3 -c "import json; print(json.load(open('.claude/pipeline.config.json')).get('repo',''))" 2>/dev/null || true)"
  fi
  if [ -z "$REPO" ]; then
    REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)" || env_die "cannot resolve the repo (pass -R owner/repo)"
  fi
  [ -n "$REPO" ] || env_die "cannot resolve the repo (pass -R owner/repo)"
}

rr_field() { # <jq path of the pull request>
  gh api "repos/$REPO/pulls/$PR" --jq "$1" || env_die "cannot read $1 of PR #$PR"
}

rr_read_pull_request() {
  local state
  state="$(rr_field .state)"
  [ "$state" = open ] || lm_replay_refuse ready-closed "pull request #$PR is $state" 1
  pr_head="$(rr_field .head.sha)"
  head_branch="$(rr_field .head.ref)"
  LM_BASE="$(rr_field .base.ref)"
  LM_DEFAULT="$(gh api "repos/$REPO" --jq .default_branch)" || LM_DEFAULT=""
  [ -n "$pr_head" ] && [ -n "$head_branch" ] && [ -n "$LM_BASE" ] && [ -n "$LM_DEFAULT" ] || env_die "PR #$PR cannot be read (head, base or default branch empty)"
  acceptance_read_pr_body "$PR" "$REPO" || env_die "cannot read PR #$PR body (or it holds a NUL byte)"
}

rr_fetch() { # <clone>
  git -C "$1" fetch --quiet origin "+refs/heads/$LM_BASE:refs/remotes/origin/$LM_BASE" "+refs/heads/$LM_DEFAULT:refs/remotes/origin/$LM_DEFAULT" \
    "+refs/heads/$head_branch:refs/remotes/origin/$head_branch"
}

# A sandbox hides the SSH keys (#885): an SSH origin is then read over HTTPS with the GitHub CLI. The settings travel in
# GIT_CONFIG_PARAMETERS, so every later git read of origin has them too: the clones of the replay and the box commands.
rr_over_https() { # <origin url>
  local https host
  [ -n "${SANDBOX_RUNTIME:-}" ] || return 1
  case "$1" in
    ssh://*) ;;
    /*|*://*) return 1 ;;
    *) case "${1%%/*}" in *:*) ;; *) return 1 ;; esac ;;
  esac
  https="$(gh api "repos/$REPO" --jq .clone_url)" || return 1
  [ -n "$https" ] || return 1
  host="${https%/*/*}"
  export GIT_CONFIG_PARAMETERS="${GIT_CONFIG_PARAMETERS:+$GIT_CONFIG_PARAMETERS }'url.$https.insteadOf=$1' 'credential.$host.helper=' 'credential.$host.helper=!gh auth git-credential'"
  echo "ready-replay: the SSH origin cannot be read from the sandbox, reading it over HTTPS with the GitHub CLI"
}

# A clone of the local repository, detached on the PR head, so the user's checkout is never written.
rr_clone() {
  local url clone
  LM_PII_DIR="$(git rev-parse --show-toplevel)" || env_die "run from a checkout of the repository"
  url="$(git remote get-url origin)" || env_die "the origin URL cannot be read"
  case "$url" in
    /*|*://*) ;;
    *) case "${url%%/*}" in *:*) ;; *) url="$LM_PII_DIR/$url" ;; esac ;; # `host:path` stays; a relative path is made absolute
  esac
  lm_tmp="$(mktemp -d "${TMPDIR:-/tmp}/ready-replay.XXXXXX")" || env_die "no temporary folder"
  clone="$lm_tmp/clone"
  git clone --quiet --no-checkout "$LM_PII_DIR" "$clone" || lm_replay_refuse replay-clone "the local repository cannot be cloned" 3
  git -C "$clone" remote set-url origin "$url"
  git -C "$clone" config user.name ready-replay
  git -C "$clone" config user.email ready-replay@localhost
  git -C "$clone" config commit.gpgsign false
  rr_fetch "$clone" || { rr_over_https "$url" && rr_fetch "$clone"; } || lm_replay_refuse replay-network "origin cannot be fetched" 3
  git -C "$clone" checkout --quiet --detach "$pr_head" || lm_replay_refuse replay-clone "the PR head $pr_head cannot be checked out" 3
  cd "$clone"
}

# the ids of the unticked human gates of the body, comma separated, in LM_GATES_OPEN
rr_open_gates() {
  local block ids rc=0
  block="$(printf '%s\n' "$body" | acceptance_extract_block)" || block=""
  ids="$(printf '%s\n' "$block" | node "$SCRIPT_DIR/lib/list-check.cjs" gates)" || rc=$?
  [ "$rc" -le 1 ] || env_die "the human gates of PR #$PR cannot be read"
  LM_GATES_OPEN="$(printf '%s' "$ids" | tr '\n' ',')"
}

rr_review_and_list() {
  local rc=0
  printf '%s\n' "$body" | acceptance_check_body 2> "$lm_tmp/acceptance.err" || rc=$?
  [ "$rc" -le 1 ] || { cat "$lm_tmp/acceptance.err" >&2; die "PR #$PR acceptance gate failed (rc=$rc); nothing written"; }
  gh api "repos/$REPO/issues/$PR/comments" --paginate > "$lm_tmp/comments.json" || env_die "cannot read the comments of PR #$PR"
  lm_gate_review_fresh "$pr_head"
  lm_gate_list "$lm_tmp" "$body" ${LM_GATES_OPEN:+gates-open}
  [ -n "$LM_ISSUE" ] || lm_replay_refuse ready-unlinked "pull request #$PR is not linked to an issue, so no frozen list can be replayed" 1
  if [ "$rc" -ne 0 ] && ! lm_open_boxes_replayable "$body"; then
    cat "$lm_tmp/acceptance.err" >&2
    die "PR #$PR acceptance gate failed (an open box without id); nothing written"
  fi
}

rr_prechecks() {
  rr_open_gates
  rr_review_and_list
  lm_gate_declared_exceptions "$body" "$pr_head"
  lm_gate_r2_waivers "$body" "$pr_head" "$lm_tmp"
  lm_replay_preflight
}

# A resumed slice keeps the base it started with, as an unsliced run does, even when the base moved between two calls (#830).
rr_pin_base() {
  local pinned
  pinned="$(node "$SCRIPT_DIR/lib/proof-replay.cjs" pinned "$RR_WORK" "$pr_head")" || env_die "cannot read the slice folder $RR_WORK"
  [ -n "$pinned" ] && git merge-base --is-ancestor "$pinned" "origin/$LM_BASE" 2>/dev/null || return 0
  LM_BASE_SHA="$pinned"
  git update-ref "refs/remotes/origin/$LM_BASE" "$pinned" || env_die "cannot set origin/$LM_BASE to $pinned"
}

# The base merged into the head (LM_BASE_SHA, merged_sha), the tree a record names, the fixture box.
rr_merge_and_fixture() {
  LM_BASE_SHA="$(git rev-parse "origin/$LM_BASE")" || env_die "cannot resolve origin/$LM_BASE"
  RR_BASE_TIP="$LM_BASE_SHA"
  [ -z "$RR_SLICE" ] || rr_pin_base
  lm_replay_base_keys # #1022, on the base the replay keeps
  lm_merge_base_in "$LM_BASE" >/dev/null \
    || lm_replay_refuse mergeable-conflicting "merging $LM_BASE at $LM_BASE_SHA into the head conflicts ($(printf '%s' "${LM_CONFLICTS:-unknown}" | tr '\n' ' '))" 1
  if lm_recount_applies; then lm_recount_readme >/dev/null || env_die "the README test recount failed on the merged head"; fi
  merged_sha="$(git rev-parse HEAD)"
  LM_RECORD_TREE="$(review_prebump_tree)" || env_die "cannot read the tree of the merged head"
  LM_REPLAY_SHA="$merged_sha"
  [ -n "$RR_HOLLOW_ONLY" ] || lm_replay_fixture # --hollow-only has no verdict on the fixture box
  LM_REPLAY_SHA=""
}

# A record is reused only on the base tip of now: a resumed slice that pinned an older base replays (#824).
rr_recorded() {
  local pinned="$LM_BASE_SHA" rc=0
  LM_BASE_SHA="$RR_BASE_TIP"
  lm_replay_record "$LM_RECORD_TREE" || rc=$?
  LM_BASE_SHA="$pinned"
  return "$rc"
}

# What the records of the pull request say about this red (#824): sets RR_WRONG (the refusal name of a wrong proof, else empty) and
# RR_CAUSE, and keeps the box codes for the result line.
rr_judge() { # <hollow yes|no>
  local login out sandbox=no key value twice=no wrong=no codes=""
  RR_WRONG=""; RR_CAUSE=""
  [ -z "${SANDBOX_RUNTIME:-}" ] || sandbox=yes
  gh api "repos/$REPO/issues/$PR/comments" --paginate > "$lm_tmp/judge-comments.json" \
    || lm_replay_refuse replay-write "the comments of PR #$PR cannot be read" 3
  login="$(gh api user --jq .login)" || login=""
  [ -n "$login" ] || lm_replay_refuse replay-write "the login of the gh account cannot be read" 3
  out="$(node "$SCRIPT_DIR/lib/replay-history.cjs" judge "$PR" "$lm_tmp/judge-comments.json" "$login" "$lm_tmp/list.json" "$lm_tmp/results.json" \
    "$pr_head" "$1" "$RR_AFTER_NO_CHANGE" "$sandbox")" || env_die "the replay records of PR #$PR cannot be judged"
  while IFS=$'\t' read -r key value; do
    case "$key" in
      wrong) wrong="$value" ;;
      twice) twice="$value" ;;
      codes) codes="$value" ;;
      cause) RR_CAUSE="$value" ;;
    esac
  done <<EOF
$out
EOF
  [ -z "$LM_REPLAY_NAMES" ] || echo "boxes=$codes" >> "$LM_REPLAY_NAMES"
  [ "$wrong" = yes ] || return 0
  RR_WRONG=replay-proof-wrong
  [ "$twice" != yes ] || RR_WRONG=replay-proof-wrong-twice
}

# red: every refused box printed, one record posted. `ready-audit` is not a proof outcome: nothing is posted.
rr_red() { # <lines `name<TAB>cause`>
  local name cause verdict="" hollow=no
  while IFS=$'\t' read -r name cause; do
    [ -n "$name" ] || continue
    lm_replay_say "$name" "$cause"
    case "$name" in
      replay-red|replay-timeout) case "$verdict" in ''|replay-hollow) verdict="$name" ;; esac ;;
      replay-hollow) hollow=yes; [ -n "$verdict" ] || verdict="$name" ;;
      replay-fixture) verdict="$name" ;;
    esac
  done <<EOF
$1
EOF
  if [ -n "$verdict" ]; then
    rr_judge "$hollow"
    if [ -n "$RR_WRONG" ]; then
      lm_replay_say "$RR_WRONG" "$RR_CAUSE"
      verdict=replay-proof-wrong
    fi
    LM_NO_POST=""; LM_REPLAY_SHA="$pr_head"
    lm_replay_post "REFUSED $verdict"
  fi
  exit 1
}

# A refused fixture box is a red of this replay (a record is posted), except in --record-only, which writes nothing.
lm_fixture_refuse() { # <cause>
  [ -z "$RR_RECORD_ONLY" ] || lm_replay_refuse replay-fixture "$1" 1
  rr_red "replay-fixture"$'\t'"$1"
}

rr_run() {
  local out rc=0 steps
  set -- run "$lm_tmp/list.json" "$lm_tmp/settings.json" "$LM_BASE" "$LM_BASE_SHA" "$merged_sha" "$lm_tmp/results.json" --source "$PWD" --all-reds
  if lm_audit_applies; then set -- "$@" --before "$LM_AUDIT_COMMAND"; fi
  if [ -n "$RR_SLICE" ]; then set -- "$@" --resume "$RR_WORK" --deadline "$((RR_STARTED + RR_SLICE))"; fi
  out="$(node "$SCRIPT_DIR/lib/proof-replay.cjs" "$@")" || rc=$?
  case "$rc" in
    0) ;;
    1) rr_red "$out" ;;
    3) lm_replay_say "${out%%	*}" "${out#*	}"; exit 3 ;;
    4) steps="${out#*	}"
       [ -z "$LM_REPLAY_NAMES" ] || echo "steps=${steps%% *}" >> "$LM_REPLAY_NAMES"
       echo "ready-replay: PAUSED replay-resume: ${out#*	}; run $LM_RERUN $PR --slice $RR_SLICE again; see docs/consumer-reference.md (replay-resume)" >&2; exit 4 ;;
    *) env_die "the proof replay did not finish (exit $rc); nothing ticked" ;;
  esac
}

# --hollow-only (#1001): the frozen list of the linked issue, with no LGTM, no review freshness and no tick check.
rr_hollow_list() {
  gh api "repos/$REPO/issues/$PR/comments" --paginate > "$lm_tmp/comments.json" || env_die "cannot read the comments of PR #$PR"
  lm_gate_list "$lm_tmp" "$body" hollow-only
  [ -n "$LM_ISSUE" ] || lm_replay_refuse ready-unlinked "pull request #$PR is not linked to an issue, so no frozen list can be replayed" 1
}

# --hollow-only: the hollow check of the change boxes on the old version, and nothing else. Writes no comment, tick, status or undraft.
rr_run_hollow() {
  local out rc=0 steps boxes name cause
  set -- run "$lm_tmp/list.json" "$lm_tmp/settings.json" "$LM_BASE" "$LM_BASE_SHA" "$merged_sha" "$lm_tmp/results.json" --source "$PWD" --all-reds --hollow-only
  if [ -n "$RR_SLICE" ]; then set -- "$@" --resume "$RR_WORK" --deadline "$((RR_STARTED + RR_SLICE))"; fi
  out="$(node "$SCRIPT_DIR/lib/proof-replay.cjs" "$@")" || rc=$?
  case "$rc" in
    0) boxes="$(node "$SCRIPT_DIR/lib/proof-replay.cjs" ids "$lm_tmp/list.json" unjudged "$lm_tmp/results.json")" || env_die "cannot read the hollow check results"
       [ -z "$LM_REPLAY_NAMES" ] || [ -z "$boxes" ] || echo "boxes=$boxes" >> "$LM_REPLAY_NAMES"
       echo "ready-replay: hollow check green on $pr_head (list of issue #$LM_ISSUE): no change box passes on the old version${boxes:+; not judged in a sandbox: $boxes}; nothing written"
       [ -z "$LM_REPLAY_NAMES" ] || echo "green=" >> "$LM_REPLAY_NAMES" ;;
    1) boxes="$(node "$SCRIPT_DIR/lib/proof-replay.cjs" ids "$lm_tmp/list.json" hollow-codes "$lm_tmp/results.json")" || env_die "cannot read the hollow check results"
       [ -z "$LM_REPLAY_NAMES" ] || [ -z "$boxes" ] || echo "boxes=$boxes" >> "$LM_REPLAY_NAMES"
       while IFS=$'\t' read -r name cause; do
         [ -z "$name" ] || lm_replay_say "$name" "$cause"
       done <<HOLLOW_OUT
$out
HOLLOW_OUT
       exit 1 ;;
    3) lm_replay_say "${out%%	*}" "${out#*	}"; exit 3 ;;
    4) steps="${out#*	}"
       [ -z "$LM_REPLAY_NAMES" ] || echo "steps=${steps%% *}" >> "$LM_REPLAY_NAMES"
       echo "ready-replay: PAUSED replay-resume: ${out#*	}; run $LM_RERUN $PR --hollow-only --slice $RR_SLICE again; see docs/consumer-reference.md (replay-resume)" >&2; exit 4 ;;
    *) env_die "the hollow check did not finish (exit $rc); nothing written" ;;
  esac
}

rr_hollow_main() {
  rr_check_version
  [ -z "$RR_BAD" ] || die "$RR_BAD"
  rr_repository
  [ -z "$RR_SLICE" ] || RR_WORK="${TMPDIR:-/tmp}/ready-replay-slice.$(printf '%s' "$REPO" | tr '/' '.').$PR.hollow"
  rr_read_pull_request
  rr_clone
  rr_hollow_list
  lm_replay_preflight
  rr_merge_and_fixture
  rr_run_hollow
}

rr_undraft() {
  local out draft
  out="$(gh pr ready "$PR" -R "$REPO" 2>&1)" || { printf '%s\n' "$out" >&2; lm_replay_refuse replay-write "pull request #$PR cannot be taken out of draft" 3; }
  draft="$(gh api "repos/$REPO/pulls/$PR" --jq .draft)" || draft=""
  [ "$draft" = false ] || lm_replay_refuse replay-write "pull request #$PR does not read as ready for review" 3
}

rr_head_unmoved() {
  local now
  now="$(rr_field .head.sha)"
  [ "$now" = "$pr_head" ] || lm_replay_refuse ready-head-moved "the PR head moved from $pr_head to $now during the replay" 1
}

# The end of a green run, replayed or recorded: the ticks, the commit status and, with no open human gate, the undraft.
rr_finish() { # <csv of ids to tick> <what stands for the proofs>
  local ids="$1" count final="final" outcome
  [ -z "$LM_GATES_OPEN" ] || final=""
  lm_replay_body "$ids" "$final"
  count="$(printf '%s' "$ids" | tr ',' '\n' | grep -c . || true)"
  lm_set_proof_status "$pr_head" || lm_replay_refuse replay-write "the commit status lgtmgate/proof-replay cannot be set on $pr_head" 3
  if [ -z "$LM_GATES_OPEN" ]; then
    rr_undraft
    outcome="pull request #$PR is ready for review"
  else
    outcome="pull request #$PR stays in draft: human gates ac:$(printf '%s' "$LM_GATES_OPEN" | sed 's/,/ ac:/g') not ticked"
  fi
  echo "ready-replay: $2, $count boxes ticked, status lgtmgate/proof-replay set, $outcome (script $RR_SCRIPT_VERSION)"
  [ -z "$LM_REPLAY_NAMES" ] || echo "green=" >> "$LM_REPLAY_NAMES"
}

rr_green() {
  local proven
  rr_head_unmoved
  echo "ready-replay: proof replay green on $pr_head (list of issue #$LM_ISSUE), head merged with $LM_BASE at $LM_BASE_SHA"
  LM_NO_POST=""; LM_REPLAY_SHA="$pr_head"
  lm_replay_post GREEN
  proven="$(node "$SCRIPT_DIR/lib/proof-replay.cjs" ids "$lm_tmp/list.json" proven "$lm_tmp/results.json")" || env_die "cannot read the replay results"
  rr_finish "$proven${LM_FIXTURE_ID:+,$LM_FIXTURE_ID}" "record posted"
}

rr_main() {
  [ -z "$RR_HOLLOW_ONLY" ] || { rr_hollow_main; return 0; }
  rr_check_version
  [ -z "$RR_BAD" ] || die "$RR_BAD"
  rr_repository
  [ -z "$RR_SLICE" ] || RR_WORK="${TMPDIR:-/tmp}/ready-replay-slice.$(printf '%s' "$REPO" | tr '/' '.').$PR"
  rr_read_pull_request
  rr_clone
  rr_prechecks
  rr_merge_and_fixture
  if rr_recorded; then
    rr_head_unmoved
    rr_finish "$LM_TICK_IDS" "record reused"
    return 0
  fi
  if [ -n "$RR_RECORD_ONLY" ]; then
    echo "ready-replay: no replay record stands for $pr_head; nothing written (--record-only)" >&2
    exit 1
  fi
  lm_replay_body ""
  rr_run
  rr_green
}

rr_arguments "$@"
rr_session
if [ -z "${SANDBOX_RUNTIME:-}" ]; then
  rr_main
else
  # inside a sandbox every line of the output is redacted; a subshell does not inherit the EXIT trap
  set +e
  ( set -e; trap rr_clean EXIT; rr_main ) 2>&1 | node "$SCRIPT_DIR/lib/sandbox-env.cjs" redact
  exit "${PIPESTATUS[0]}"
fi
