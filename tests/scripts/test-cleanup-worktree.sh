#!/usr/bin/env bash
# Regression test for scripts/cleanup-worktree.sh (and the classification of scripts/lib/worktree-state.sh, #168) — bash + git + jq.
# Builds a temp repo and linked worktrees under $TMPDIR, exports LGTMGATE_WORKTREE_ROOT, and puts a stub `gh` first on PATH:
# `gh api ... --jq EXPR` pipes a canned pulls JSON ($FAKE_PULLS, or the file $PULLS_DIR/<branch with / as _>) through the real
# `jq -r EXPR`; FAKE_GH_FAIL=1 makes it fail. No network, no real gh.
# Also covers the consumer layout: the script run from a plugin folder on a repo without scripts/.
set -uo pipefail
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../scripts" && pwd)"
SCRIPT="$SCRIPT_DIR/cleanup-worktree.sh"
# shellcheck source=lib/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh" # case_verdict: with case names as arguments the run is judged on those cases only (#633)

TMP_BASE="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$(mktemp -d "$TMP_BASE/cleanup-wt-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

MAIN="$WORK/main"
ROOT="$WORK/root"
BIN="$WORK/bin"
PULLS_DIR="$WORK/pulls"
mkdir -p "$MAIN" "$ROOT" "$BIN" "$PULLS_DIR"
export PULLS_DIR

# Stub gh: `gh api <endpoint> --jq <expr>` -> canned pulls JSON through the real jq.
cat >"$BIN/gh" <<'STUB'
#!/usr/bin/env bash
[ "${FAKE_GH_FAIL:-0}" -eq 0 ] || { echo "gh: HTTP 502" >&2; exit 1; }
[ "$1" = "api" ] || { echo "stub gh: unexpected: $*" >&2; exit 99; }
b="${2#*head=}"; b="${b#*:}"; b="${b%%&*}"
f="$PULLS_DIR/$(printf '%s' "$b" | tr '/' '_')"
if [ -f "$f" ]; then json="$(cat "$f")"; else json="${FAKE_PULLS:-[]}"; fi
expr=""
while [ $# -gt 0 ]; do if [ "$1" = "--jq" ]; then expr="$2"; fi; shift; done
printf '%s' "$json" | jq -r "$expr"
STUB
chmod +x "$BIN/gh"
# Stub lsof (#633): prints $LSOF_OUT (empty by default = no process seen)
cat >"$BIN/lsof" <<'STUB'
#!/usr/bin/env bash
printf '%s' "${LSOF_OUT:-}"
[ -z "${LSOF_SELF_DIR:-}" ] || printf 'p%s\nclsof\nn%s\n' "$$" "$LSOF_SELF_DIR"
[ -z "${LSOF_ANC_DIR:-}" ] || printf 'p%s\nczsh\nn%s\n' "$LSOF_ANC_PID" "$LSOF_ANC_DIR" # an ancestor of the script with its cwd inside
STUB
chmod +x "$BIN/lsof"

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export LGTMGATE_WORKTREE_ROOT="$ROOT"
export PATH="$BIN:$PATH"

pulls_json() { # merged | closed | open | none
  case "$1" in
    merged) echo '[{"number":3,"state":"closed","merged_at":"2026-01-01T00:00:00Z"}]' ;;
    closed) echo '[{"number":3,"state":"closed","merged_at":null}]' ;;
    open) echo '[{"number":3,"state":"open","merged_at":null}]' ;;
    *) echo '[]' ;;
  esac
}

git -C "$MAIN" init -q -b main
git -C "$MAIN" commit -q --allow-empty -m init

mkwt() { git -C "$MAIN" worktree add -q -b "feat/$1" "$ROOT/$1" main; }
commit_in() { git -C "$1" commit -q --allow-empty -m "work"; } # a commit of its own on the worktree's branch
branch_exists() { git -C "$MAIN" show-ref --verify --quiet "refs/heads/$1"; }

pass_count=0
fail_count=0
total=0

check() {
  local name="$1" ok="$2"
  total=$((total + 1))
  if [ "$ok" -eq 1 ]; then echo "PASS - $name"; pass_count=$((pass_count + 1)); OK_LIST="$OK_LIST$name"$'\n'
  else echo "FAIL - $name"; fail_count=$((fail_count + 1)); fi
}

# run_script <cwd> <path> -> sets RC and OUT
run_script() {
  OUT="$(cd "$1" && bash "$SCRIPT" "$2" 2>&1)"; RC=$?
}

# --- refusal cases (each leaves the target in place) ------------------------------

mkwt wt-open
FAKE_PULLS="$(pulls_json merged)"
export FAKE_PULLS

# outside root
OUTSIDE="$WORK/outside"
git -C "$MAIN" worktree add -q -b feat/outside "$OUTSIDE" main
run_script "$MAIN" "$OUTSIDE"
check "refusal outside-root: a worktree outside the root is refused and stays" \
  "$([ "$RC" -eq 1 ] && [ -d "$OUTSIDE" ] && printf '%s' "$OUT" | grep -q 'not under the worktree root' && echo 1 || echo 0)"

# main tree
# (root widened to $WORK so the main tree passes the root guard and hits the main-tree guard)
LGTMGATE_WORKTREE_ROOT="$WORK" run_script "$WORK" "$MAIN"
check "refuses the main tree" "$([ "$RC" -eq 1 ] && [ -d "$MAIN/.git" ] && printf '%s' "$OUT" | grep -q 'main tree' && echo 1 || echo 0)"

# unregistered directory under the root
mkdir -p "$ROOT/not-a-worktree"
run_script "$MAIN" "$ROOT/not-a-worktree"
check "refuses an unregistered directory" "$([ "$RC" -eq 1 ] && [ -d "$ROOT/not-a-worktree" ] && echo 1 || echo 0)"

# missing path
run_script "$MAIN" "$ROOT/does-not-exist"
check "refuses a missing path" "$([ "$RC" -eq 1 ] && echo 1 || echo 0)"

# cwd inside the path
run_script "$ROOT/wt-open" "$ROOT/wt-open"
check "refuses when cwd is inside the worktree" "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-open" ] && echo 1 || echo 0)"

# usage errors
OUT="$(cd "$MAIN" && bash "$SCRIPT" 2>&1)"; RC=$?
check "no argument is a usage error (exit 2)" "$([ "$RC" -eq 2 ] && echo 1 || echo 0)"
OUT="$(cd "$MAIN" && bash "$SCRIPT" --class bogus 2>&1)"; RC=$?
check "--class with an unknown class is a usage error (exit 2)" "$([ "$RC" -eq 2 ] && echo 1 || echo 0)"
OUT="$(cd "$MAIN" && bash "$SCRIPT" --dry-run "$ROOT/wt-open" 2>&1)"; RC=$?
check "--dry-run without --class is a usage error (exit 2)" "$([ "$RC" -eq 2 ] && [ -d "$ROOT/wt-open" ] && echo 1 || echo 0)"

# dirty tree
mkwt wt-dirty
: >"$ROOT/wt-dirty/untracked.txt"
run_script "$MAIN" "$ROOT/wt-dirty"
check "refusal dirty: uncommitted or untracked changes keep the worktree (class named)" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-dirty" ] && printf '%s' "$OUT" | grep -q 'class dirty' && echo 1 || echo 0)"

# PR still open
FAKE_PULLS="$(pulls_json open)" run_script "$MAIN" "$ROOT/wt-open"
check "refusal open-pr: an open PR keeps the worktree (class named)" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-open" ] && printf '%s' "$OUT" | grep -q 'class open-pr' && echo 1 || echo 0)"

# PR state unreadable
FAKE_GH_FAIL=1 run_script "$MAIN" "$ROOT/wt-open"
check "refusal unknown: a failed PR lookup keeps the worktree (class named)" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-open" ] && printf '%s' "$OUT" | grep -q 'class unknown' && echo 1 || echo 0)"

# no PR, commits ahead of the base
mkwt wt-ahead
commit_in "$ROOT/wt-ahead"
FAKE_PULLS="$(pulls_json none)" run_script "$MAIN" "$ROOT/wt-ahead"
check "refusal ahead: no PR and a commit ahead of the base keeps the worktree and the branch" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-ahead" ] && branch_exists feat/wt-ahead && printf '%s' "$OUT" | grep -q 'class ahead' && echo 1 || echo 0)"

# run in flight: state file in the main tree
git -C "$MAIN" worktree add -q -b feat/issue-77 "$ROOT/wt-flight" main
mkdir -p "$MAIN/.pipeline"
printf '{"status":"dev"}\n' >"$MAIN/.pipeline/issue-77.json"
run_script "$MAIN" "$ROOT/wt-flight"
check "refusal in-flight: a run in flight (state file status dev) keeps the worktree, even merged" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-flight" ] && printf '%s' "$OUT" | grep -q 'class in-flight' && echo 1 || echo 0)"

# run in flight: no state file, a fresh file under <worktree>/.pipeline
mkwt wt-flight2
mkdir -p "$ROOT/wt-flight2/.pipeline"
: >"$ROOT/wt-flight2/.pipeline/activity.json"
run_script "$MAIN" "$ROOT/wt-flight2"
check "refusal in-flight: no state file but a fresh file under the worktree .pipeline keeps it" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-flight2" ] && printf '%s' "$OUT" | grep -q 'class in-flight' && echo 1 || echo 0)"

# --- removable classes -------------------------------------------------------------

# merged: the branch is merged into main, so branch -d deletes it
mkwt wt-done
commit_in "$ROOT/wt-done"
git -C "$MAIN" merge -q --no-ff -m "merge wt-done" feat/wt-done
run_script "$MAIN" "$ROOT/wt-done"
check "class merged: a merged clean worktree is removed, REMOVED printed, the merged branch deleted" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT/wt-done" ] && printf '%s' "$OUT" | grep -q '^REMOVED ' && printf '%s' "$OUT" | grep -q '^BRANCH-DELETED feat/wt-done' && ! branch_exists feat/wt-done && echo 1 || echo 0)"
check "removed worktree is no longer registered" \
  "$(git -C "$MAIN" worktree list --porcelain | grep -q 'wt-done' && echo 0 || echo 1)"

# merged, with a finished run state file: not in flight
git -C "$MAIN" worktree add -q -b feat/issue-78 "$ROOT/wt-finished" main
printf '{"status":"merged"}\n' >"$MAIN/.pipeline/issue-78.json"
run_script "$MAIN" "$ROOT/wt-finished"
check "class merged: a terminal run state file does not block the removal" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT/wt-finished" ] && echo 1 || echo 0)"

# merged but git branch -d refuses (the branch carries a commit main does not have): the worktree goes, the branch stays
mkwt wt-unsynced
commit_in "$ROOT/wt-unsynced"
run_script "$MAIN" "$ROOT/wt-unsynced"
check "class merged: a branch -d refusal prints BRANCH-KEPT and is not an error" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT/wt-unsynced" ] && printf '%s' "$OUT" | grep -q '^BRANCH-KEPT feat/wt-unsynced' && branch_exists feat/wt-unsynced && echo 1 || echo 0)"

# closed unmerged, with a commit of its own: removed, the branch is never touched
mkwt wt-closed
commit_in "$ROOT/wt-closed"
FAKE_PULLS="$(pulls_json closed)" run_script "$MAIN" "$ROOT/wt-closed"
check "class closed-unmerged: the worktree is removed and the branch with its commit is kept" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT/wt-closed" ] && printf '%s' "$OUT" | grep -q '^BRANCH-KEPT feat/wt-closed' && branch_exists feat/wt-closed && echo 1 || echo 0)"

# no PR and nothing ahead: removed, the empty branch deleted
mkwt wt-empty
FAKE_PULLS="$(pulls_json none)" run_script "$MAIN" "$ROOT/wt-empty"
check "class no-pr-empty: no PR and no commit ahead is removed, the empty branch deleted" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT/wt-empty" ] && printf '%s' "$OUT" | grep -q '^BRANCH-DELETED feat/wt-empty' && ! branch_exists feat/wt-empty && echo 1 || echo 0)"

# sub-agent worktree under <main>/.claude/worktrees (outside the root): exactly agent-<alnum> is accepted
AGENT_DIR="$MAIN/.claude/worktrees"
mkdir -p "$AGENT_DIR"
git -C "$MAIN" worktree add -q -b feat/agent-xyz "$AGENT_DIR/agent-xyz" main
FAKE_PULLS="$(pulls_json none)" run_script "$MAIN" "$AGENT_DIR/agent-xyz"
check "agent exemption: agent-<id> under <main>/.claude/worktrees is removed and its empty branch deleted" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$AGENT_DIR/agent-xyz" ] && printf '%s' "$OUT" | grep -q '^BRANCH-DELETED feat/agent-xyz' && ! branch_exists feat/agent-xyz && echo 1 || echo 0)"

git -C "$MAIN" worktree add -q -b feat/agent-ahead "$AGENT_DIR/agent-ahead" main
commit_in "$AGENT_DIR/agent-ahead"
FAKE_PULLS="$(pulls_json none)" run_script "$MAIN" "$AGENT_DIR/agent-ahead"
check "agent exemption keeps the class guard: an agent worktree with a commit ahead and no PR stays" \
  "$([ "$RC" -eq 1 ] && [ -d "$AGENT_DIR/agent-ahead" ] && branch_exists feat/agent-ahead && printf '%s' "$OUT" | grep -q 'class ahead' && echo 1 || echo 0)"

git -C "$MAIN" worktree add -q -b feat/other "$AGENT_DIR/other" main
FAKE_PULLS="$(pulls_json none)" run_script "$MAIN" "$AGENT_DIR/other"
check "agent exemption is narrow: a non-agent name under .claude/worktrees is refused and stays" \
  "$([ "$RC" -eq 1 ] && [ -d "$AGENT_DIR/other" ] && printf '%s' "$OUT" | grep -q 'not under the worktree root' && echo 1 || echo 0)"

mkdir -p "$AGENT_DIR/agent-x"
git -C "$MAIN" worktree add -q -b feat/agent-nested "$AGENT_DIR/agent-x/y" main
FAKE_PULLS="$(pulls_json none)" run_script "$MAIN" "$AGENT_DIR/agent-x/y"
check "agent exemption is narrow: a nested agent-x/y path is refused and stays" \
  "$([ "$RC" -eq 1 ] && [ -d "$AGENT_DIR/agent-x/y" ] && printf '%s' "$OUT" | grep -q 'not under the worktree root' && echo 1 || echo 0)"

git -C "$MAIN" worktree add -q -b feat/agent-a-b "$AGENT_DIR/agent-a-b" main
FAKE_PULLS="$(pulls_json none)" run_script "$MAIN" "$AGENT_DIR/agent-a-b"
check "agent exemption is narrow: agent-a-b (non-alphanumeric id) is refused and stays" \
  "$([ "$RC" -eq 1 ] && [ -d "$AGENT_DIR/agent-a-b" ] && printf '%s' "$OUT" | grep -q 'not under the worktree root' && echo 1 || echo 0)"

# --- #633: open PR with local work, terminal state files, friction log, live process ------------------

mkwt wt-op-tracked
echo a >"$ROOT/wt-op-tracked/tracked.txt"; git -C "$ROOT/wt-op-tracked" add tracked.txt; git -C "$ROOT/wt-op-tracked" commit -q -m "tracked"
echo b >>"$ROOT/wt-op-tracked/tracked.txt"
FAKE_PULLS="$(pulls_json open)" run_script "$MAIN" "$ROOT/wt-op-tracked"
check "open-pr: tracked change REFUSED class dirty" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-op-tracked" ] && printf '%s' "$OUT" | grep -q 'class dirty' && echo 1 || echo 0)"

mkwt wt-op-untracked
: >"$ROOT/wt-op-untracked/new.txt"
FAKE_PULLS="$(pulls_json open)" run_script "$MAIN" "$ROOT/wt-op-untracked"
check "open-pr: untracked file REFUSED class dirty" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-op-untracked" ] && printf '%s' "$OUT" | grep -q 'class dirty' && echo 1 || echo 0)"

mkwt wt-op-ahead
commit_in "$ROOT/wt-op-ahead"
FAKE_PULLS="$(pulls_json open)" run_script "$MAIN" "$ROOT/wt-op-ahead"
check "open-pr: unpushed commits REFUSED class open-pr" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-op-ahead" ] && printf '%s' "$OUT" | grep -q 'class open-pr' && echo 1 || echo 0)"

# the .pipeline folder and the friction log of a worktree are git-ignored in real runs; mirror that so they do not make it dirty
printf '.pipeline/\nFRICTION.md\n' >>"$MAIN/.git/info/exclude"

git -C "$MAIN" worktree add -q -b feat/issue-91 "$ROOT/wt-s91" main
mkdir -p "$ROOT/wt-s91/.pipeline"
printf '{"status":"merged"}\n' >"$ROOT/wt-s91/.pipeline/issue-91.json"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN" "$ROOT/wt-s91"
check "state: terminal in the worktree is finished though fresh" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT/wt-s91" ] && printf '%s' "$OUT" | grep -q '^REMOVED ' && echo 1 || echo 0)"

git -C "$MAIN" worktree add -q -b feat/issue-92 "$ROOT/wt-s92" main
mkdir -p "$ROOT/wt-s92/.pipeline"
printf '{"status":"dev"}\n' >"$ROOT/wt-s92/.pipeline/issue-92.json"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN" "$ROOT/wt-s92"
check "state: non-terminal in the worktree refuses" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-s92" ] && printf '%s' "$OUT" | grep -q 'class in-flight' && echo 1 || echo 0)"

mkwt wt-fl
printf -- '- [x] done\n- [ ] still to treat\n' >"$ROOT/wt-fl/FRICTION.md"
mkdir -p "$MAIN/.claude"
printf '{"frictionLog":"FRICTION.md"}\n' >"$MAIN/.claude/pipeline.config.local.json"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN" "$ROOT/wt-fl"
check "friction log: untreated entry REFUSED naming the file" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-fl" ] && printf '%s' "$OUT" | grep -q 'FRICTION.md' && printf '%s' "$OUT" | grep -q 'untreated entry' && echo 1 || echo 0)"
rm -f "$MAIN/.claude/pipeline.config.local.json"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN" "$ROOT/wt-fl"
check "friction log: no key, no check" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT/wt-fl" ] && echo 1 || echo 0)"

mkwt wt-lsof
FAKE_PULLS="$(pulls_json merged)" LSOF_OUT="$(printf 'p1\nn%s/sub' "$ROOT/wt-lsof")" run_script "$MAIN" "$ROOT/wt-lsof"
lsof_pos_rc="$RC"; lsof_pos_out="$OUT"; lsof_pos_dir=0; [ -d "$ROOT/wt-lsof" ] && lsof_pos_dir=1
FAKE_PULLS="$(pulls_json merged)" LSOF_OUT="" run_script "$MAIN" "$ROOT/wt-lsof"
check "lsof: positive hit REFUSED" \
  "$([ "$lsof_pos_rc" -eq 1 ] && [ "$lsof_pos_dir" -eq 1 ] && printf '%s' "$lsof_pos_out" | grep -q 'live process' && [ "$RC" -eq 0 ] && [ ! -d "$ROOT/wt-lsof" ] && echo 1 || echo 0)"

mkwt wt-lsof-self
FAKE_PULLS="$(pulls_json merged)" LSOF_SELF_DIR="$ROOT/wt-lsof-self" run_script "$MAIN" "$ROOT/wt-lsof-self"
check "lsof: the caller's own process chain is no live process" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT/wt-lsof-self" ] && echo 1 || echo 0)"

# D1: the post-merge call counts an ancestor with its cwd inside as live; the hook and a manual call skip their own chain
mkwt wt-anc-merge
FAKE_PULLS="$(pulls_json merged)" LSOF_ANC_PID=$$ LSOF_ANC_DIR="$ROOT/wt-anc-merge" LM_POST_MERGE_CALL=1 run_script "$MAIN" "$ROOT/wt-anc-merge"
check "lsof: post-merge call, an ancestor with its cwd inside is a live process, REFUSED" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-anc-merge" ] && printf '%s' "$OUT" | grep -q 'live process' && echo 1 || echo 0)"
mkwt wt-anc-hook
OUT="$(cd "$ROOT/wt-anc-hook" && printf '{"worktree_path":"%s"}' "$ROOT/wt-anc-hook" | FAKE_PULLS="$(pulls_json merged)" LSOF_ANC_PID=$$ LSOF_ANC_DIR="$ROOT/wt-anc-hook" bash "$SCRIPT_DIR/../hooks/worktree-remove.sh" 2>&1)"; RC=$?
# a sandbox that denies ps leaves the ancestor chain unknown (nothing skipped, so the hook is refused): the case then proves nothing
_ps_ok=0; ps -o ppid= -p $$ >/dev/null 2>&1 && _ps_ok=1
check "lsof: WorktreeRemove hook call keeps skipping its own ancestors, REMOVED" \
  "$([ "$_ps_ok" -eq 0 ] || { [ "$RC" -eq 0 ] && [ ! -d "$ROOT/wt-anc-hook" ]; } && echo 1 || echo 0)"

# D1: a repository with many worktrees (porcelain list over the 64 KB pipe buffer) is read whole: no SIGPIPE on an early awk exit
MAINX="$WORK/mainx"
git -C "$MAINX" init -q -b main 2>/dev/null || { mkdir -p "$MAINX"; git -C "$MAINX" init -q -b main; }
git -C "$MAINX" commit -q --allow-empty -m init
_long="$(printf 'x%.0s' $(seq 1 90))"
for _i in $(seq 1 700); do
  _d="$MAINX/.git/worktrees/ghost-$_i"; mkdir -p "$_d"
  printf '%s/gone/%s-%s/.git\n' "$WORK" "$_long" "$_i" >"$_d/gitdir"
  printf 'ref: refs/heads/main\n' >"$_d/HEAD"; printf '../..\n' >"$_d/commondir"
done
git -C "$MAINX" worktree add -q -b feat/many "$ROOT/wt-many" main
_plen="$(git -C "$MAINX" worktree list --porcelain | wc -c)"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAINX" "$ROOT/wt-many"
check "many worktrees: the porcelain list over 64 KB is read whole, merged worktree REMOVED" \
  "$([ "$_plen" -gt 70000 ] && [ "$RC" -eq 0 ] && [ ! -d "$ROOT/wt-many" ] && printf '%s' "$OUT" | grep -q '^REMOVED ' && echo 1 || echo 0)"

# the reads of the worktree list keep a zero status under pipefail on a list over the pipe buffer: no awk that exits early
_rd_rc="$(set -o pipefail; . "$SCRIPT_DIR/lib/worktree-state.sh"; wt_main_tree "$MAINX" >/dev/null; echo $?)"
_early_exit="$(grep -hvE '^[[:space:]]*#' "$SCRIPT" "$SCRIPT_DIR/lib/worktree-state.sh" "$SCRIPT_DIR/lib/post-merge-cleanup.sh" "$SCRIPT_DIR/lib/post-merge-install.sh" | grep -cE "awk .*[;{ ]exit[ }']")"
check "many worktrees: wt_main_tree exits 0 under pipefail and no read of the list uses an awk that exits early" \
  "$([ "$_plen" -gt 70000 ] && [ "$_rd_rc" = 0 ] && [ "$_early_exit" = 0 ] && echo 1 || echo 0)"

# --- #633 review round 2: untracked files hidden by config, unreadable state files, friction log checks that cannot run ------

git -C "$MAIN" config status.showUntrackedFiles no
mkwt wt-hidden
: >"$ROOT/wt-hidden/new-untracked.txt"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN" "$ROOT/wt-hidden"
check "status.showUntrackedFiles=no does not hide an untracked file: REFUSED class dirty" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-hidden" ] && printf '%s' "$OUT" | grep -q 'class dirty' && echo 1 || echo 0)"
git -C "$MAIN" config --unset status.showUntrackedFiles

# a state file that is empty, truncated, unreadable or without a status is no proof of a finished run
n=93
for form in empty truncated unreadable nostatus; do
  git -C "$MAIN" worktree add -q -b "feat/issue-$n" "$ROOT/wt-form-$form" main
  mkdir -p "$ROOT/wt-form-$form/.pipeline"
  : >"$ROOT/wt-form-$form/.pipeline/activity.json"
  case "$form" in
    empty) : >"$ROOT/wt-form-$form/.pipeline/issue-$n.json" ;;
    truncated) printf '{"status":"merg' >"$ROOT/wt-form-$form/.pipeline/issue-$n.json" ;;
    unreadable) printf '{"status":"merged"}\n' >"$ROOT/wt-form-$form/.pipeline/issue-$n.json"; chmod 000 "$ROOT/wt-form-$form/.pipeline/issue-$n.json" ;;
    nostatus) printf '{"issue":%s}\n' "$n" >"$ROOT/wt-form-$form/.pipeline/issue-$n.json" ;;
  esac
  FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN" "$ROOT/wt-form-$form"
  check "state: $form state file with a fresh activity file is not finished, REFUSED in-flight" \
    "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-form-$form" ] && printf '%s' "$OUT" | grep -q 'class in-flight' && echo 1 || echo 0)"
  n=$((n + 1))
done

# friction log: a configured key whose check cannot run keeps the worktree with a stated reason
mkwt wt-flx
printf -- '- [ ] still to treat\n' >"$ROOT/wt-flx/FRICTION.md"
mkdir -p "$MAIN/.claude"
printf '{"frictionLog":' >"$MAIN/.claude/pipeline.config.local.json"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN" "$ROOT/wt-flx"
check "friction log: unparsable config REFUSED, the reason says so" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-flx" ] && printf '%s' "$OUT" | grep -q 'cannot be parsed' && echo 1 || echo 0)"
rm -f "$MAIN/.claude/pipeline.config.local.json"

printf '{"frictionLog":"FRICTION.md"}\n' >"$MAIN/.claude/pipeline.config.local.json"
rm -f "$ROOT/wt-flx/FRICTION.md"; : >"$ROOT/wt-flx/FRICTION.md"; chmod 000 "$ROOT/wt-flx/FRICTION.md"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN" "$ROOT/wt-flx"
check "friction log: unreadable log REFUSED, the reason says so" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-flx" ] && printf '%s' "$OUT" | grep -q 'FRICTION.md cannot be read' && echo 1 || echo 0)"
chmod 600 "$ROOT/wt-flx/FRICTION.md"

printf -- '- [ ] still to treat\n' >"$ROOT/wt-flx/my  log.md"
printf '.pipeline/\nFRICTION.md\nmy  log.md\n' >"$MAIN/.git/info/exclude"
printf '{"frictionLog":"my  log.md"}\n' >"$MAIN/.claude/pipeline.config.local.json"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN" "$ROOT/wt-flx"
check "friction log: a path with two spaces is read as written, untreated entry REFUSED" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-flx" ] && printf '%s' "$OUT" | grep -q 'untreated entry' && echo 1 || echo 0)"

# jq absent: a PATH with the needed tools but no jq (the gh stub answers MERGED without jq)
NOJQ="$WORK/nojq"; mkdir -p "$NOJQ"
for t in git awk sed tr grep find head cat ps dirname basename bash sh env rm mkdir sort lsof cut wc date; do
  [ "$t" = lsof ] && { ln -sf "$BIN/lsof" "$NOJQ/lsof"; continue; }
  tp="$(command -v "$t" 2>/dev/null || true)"; [ -z "$tp" ] || ln -sf "$tp" "$NOJQ/$t"
done
printf '#!/usr/bin/env bash\necho MERGED\n' >"$NOJQ/gh"; chmod +x "$NOJQ/gh"
printf '{"frictionLog":"FRICTION.md"}\n' >"$MAIN/.claude/pipeline.config.local.json"
OUT="$(cd "$MAIN" && PATH="$NOJQ" bash "$SCRIPT" "$ROOT/wt-flx" 2>&1)"; RC=$?
check "friction log: jq absent REFUSED, the reason says so" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/wt-flx" ] && printf '%s' "$OUT" | grep -q 'jq is not installed' && echo 1 || echo 0)"
rm -f "$MAIN/.claude/pipeline.config.local.json"
printf '.pipeline/\nFRICTION.md\n' >"$MAIN/.git/info/exclude"

# --- --class mode (own repo and root: only the worktrees built here) ------------------

MAIN2="$WORK/main2"
ROOT2="$WORK/root2"
mkdir -p "$MAIN2" "$ROOT2"
git -C "$MAIN2" init -q -b main
git -C "$MAIN2" commit -q --allow-empty -m init
export LGTMGATE_WORKTREE_ROOT="$ROOT2"
mkwt2() { git -C "$MAIN2" worktree add -q -b "feat/$1" "$ROOT2/$1" main; }
setpr() { pulls_json "$2" >"$PULLS_DIR/feat_$1"; } # setpr <name> <kind>
unset FAKE_PULLS
rm -f "$PULLS_DIR"/*
mkdir -p "$MAIN2/.claude"; printf '{"worktreeMinAgeHours": 0}\n' >"$MAIN2/.claude/pipeline.config.json" # the sweep keeps young worktrees by default (#973)

mkwt2 k-merged; setpr k-merged merged
mkwt2 k-closed; setpr k-closed closed; commit_in "$ROOT2/k-closed"
mkwt2 k-empty; setpr k-empty none
mkwt2 k-dirty; setpr k-dirty merged; : >"$ROOT2/k-dirty/x.txt"
mkwt2 k-open; setpr k-open open

OUT="$(cd "$MAIN2" && bash "$SCRIPT" --class closed-unmerged --dry-run 2>&1)"; RC=$?
check "class closed-unmerged: --dry-run lists the closed worktree and removes nothing" \
  "$([ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q "^WOULD-REMOVE $ROOT2/k-closed\$" && [ "$(printf '%s\n' "$OUT" | grep -c '^WOULD-REMOVE')" -eq 1 ] && [ -d "$ROOT2/k-closed" ] && [ -d "$ROOT2/k-merged" ] && echo 1 || echo 0)"

OUT="$(cd "$MAIN2" && bash "$SCRIPT" --class all 2>&1)"; RC=$?
check "class all: --class all removes merged, closed-unmerged and no-pr-empty and leaves dirty and open-pr" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT2/k-merged" ] && [ ! -d "$ROOT2/k-closed" ] && [ ! -d "$ROOT2/k-empty" ] && [ -d "$ROOT2/k-dirty" ] && [ -d "$ROOT2/k-open" ] && printf '%s' "$OUT" | grep -q '^REMOVED 3, REFUSED 0$' && echo 1 || echo 0)"

# a candidate whose guard refuses (cwd inside it) is counted and sets exit 1; the others still go
mkwt2 k-cwd; setpr k-cwd merged
mkwt2 k-other; setpr k-other merged
OUT="$(cd "$ROOT2/k-cwd" && bash "$SCRIPT" --class merged 2>&1)"; RC=$?
check "class merged: --class counts a refused candidate (exit 1) and still removes the others" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT2/k-cwd" ] && [ ! -d "$ROOT2/k-other" ] && printf '%s' "$OUT" | grep -q '^REMOVED 1, REFUSED 1$' && echo 1 || echo 0)"
export LGTMGATE_WORKTREE_ROOT="$ROOT"

# --- #973: detached-pushed, regenerated files, nested and differently spelled roots, minimal age, dry-run reasons ------------

MAIN5="$WORK/main5"; ROOT5="$WORK/root5"; ORIGIN5="$WORK/origin.git"
mkdir -p "$MAIN5" "$ROOT5"
git init -q --bare -b main "$ORIGIN5"
git -C "$MAIN5" init -q -b main
printf 'v1\n' >"$MAIN5/Package.resolved"; printf 'v1\n' >"$MAIN5/Other.lock"
git -C "$MAIN5" add Package.resolved Other.lock
git -C "$MAIN5" commit -q -m init
git -C "$MAIN5" remote add origin "$ORIGIN5"
git -C "$MAIN5" push -q origin main
printf '.pipeline/\n' >>"$MAIN5/.git/info/exclude"
export LGTMGATE_WORKTREE_ROOT="$ROOT5"
mkwt5() { git -C "$MAIN5" worktree add -q -b "feat/$1" "$ROOT5/$1" main; }

git -C "$MAIN5" worktree add -q --detach "$ROOT5/dp" main
run_script "$MAIN5" "$ROOT5/dp"
check "detached-pushed: a clean detached worktree contained in a remote branch is REMOVED" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT5/dp" ] && printf '%s' "$OUT" | grep -q '^REMOVED ' && ! printf '%s' "$OUT" | grep -q 'BRANCH' && ! git -C "$MAIN5" worktree list --porcelain | grep -q '/dp$' && echo 1 || echo 0)"

git -C "$MAIN5" worktree add -q --detach "$ROOT5/dq" main
commit_in "$ROOT5/dq"
run_script "$MAIN5" "$ROOT5/dq"
check "detached: a detached worktree with a commit of its own is REFUSED" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT5/dq" ] && printf '%s' "$OUT" | grep -q 'class detached' && printf '%s' "$OUT" | grep -q 'no remote branch' && echo 1 || echo 0)"

mkwt5 rg1
printf 'regenerated\n' >>"$ROOT5/rg1/Package.resolved"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/rg1"
check "regenerated: a merged worktree whose only change is Package.resolved is restored and REMOVED" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT5/rg1" ] && printf '%s' "$OUT" | grep -q '^REMOVED ' && echo 1 || echo 0)"

mkwt5 rg2
printf 'regenerated\n' >>"$ROOT5/rg2/Package.resolved"
FAKE_PULLS="$(pulls_json open)" run_script "$MAIN5" "$ROOT5/rg2"
check "regenerated: an unmerged branch with the same change is REFUSED and the file keeps its change" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT5/rg2" ] && printf '%s' "$OUT" | grep -q 'class dirty' && grep -q regenerated "$ROOT5/rg2/Package.resolved" && echo 1 || echo 0)"

# a merged worktree with another change next to the regenerated one is kept whole
printf 'other\n' >"$ROOT5/rg2/notes.txt"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/rg2"
rg_mixed_rc="$RC"; rg_mixed_keep=0
if grep -q regenerated "$ROOT5/rg2/Package.resolved" && [ -f "$ROOT5/rg2/notes.txt" ]; then rg_mixed_keep=1; fi

mkwt5 rg3; printf 'regenerated\n' >>"$ROOT5/rg3/Package.resolved"
mkwt5 rg4; printf 'regenerated\n' >>"$ROOT5/rg4/Other.lock"
mkdir -p "$MAIN5/.claude"
printf '{"worktreeRegenerated":["Other.lock"]}\n' >"$MAIN5/.claude/pipeline.config.json"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/rg3"
rg3_rc="$RC"; rg3_out="$OUT"; rg3_dir=0; [ -d "$ROOT5/rg3" ] && rg3_dir=1
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/rg4"
check "regenerated: the list is configurable through worktreeRegenerated" \
  "$([ "$rg3_rc" -eq 1 ] && [ "$rg3_dir" -eq 1 ] && printf '%s' "$rg3_out" | grep -q 'class dirty' && [ "$RC" -eq 0 ] && [ ! -d "$ROOT5/rg4" ] && [ "$rg_mixed_rc" -eq 1 ] && [ "$rg_mixed_keep" -eq 1 ] && echo 1 || echo 0)"
rm -f "$MAIN5/.claude/pipeline.config.json"

git -C "$MAIN5" worktree add -q --detach "$ROOT5/a/b/c" main
INV="$SCRIPT_DIR/worktree-inventory.sh"
INV_OUT="$(cd "$MAIN5" && FAKE_PULLS="$(pulls_json none)" bash "$INV" -C "$MAIN5" 2>&1)"
check "inventory: a detached-pushed worktree three levels under the root is listed as removable" \
  "$(printf '%s\n' "$INV_OUT" | awk -F'\t' -v p="$ROOT5/a/b/c" '$1=="detached-pushed" && $8==p {ok=1} END{exit ok?0:1}' && echo 1 || echo 0)"

ALIAS5="$WORK/alias5"; ln -s "$ROOT5" "$ALIAS5"
own_ok="$( . "$SCRIPT_DIR/lib/worktree-state.sh"
  wt_under_root "$ROOT5/a/b/c" "$ALIAS5" && wt_under_root "$ALIAS5/a/b/c" "$ROOT5" && wt_under_root "$ROOT5/a/b/c" "$ROOT5" \
    && ! wt_under_root "$ROOT5" "$ROOT5" && ! wt_under_root "$ROOT5/a/b/c" "$ROOT5/a/b/c" && ! wt_under_root "$MAIN5" "$ROOT5" && echo 1 || echo 0)"
own_case=1
if [ -d "$WORK/ROOT5" ]; then # a case-insensitive filesystem: the case variant is the same directory
  own_case="$( . "$SCRIPT_DIR/lib/worktree-state.sh"; wt_under_root "$ROOT5/a/b/c" "$WORK/ROOT5" && echo 1 || echo 0)"
fi
ALIAS_OUT="$(cd "$MAIN5" && LGTMGATE_WORKTREE_ROOT="$ALIAS5" FAKE_PULLS="$(pulls_json none)" bash "$INV" -C "$MAIN5" 2>&1)"
check "ownership: a root spelled differently from the registered path still owns the worktree" \
  "$([ "$own_ok" = 1 ] && [ "$own_case" = 1 ] && printf '%s\n' "$ALIAS_OUT" | awk -F'\t' -v p="$ROOT5/a/b/c" '$1=="detached-pushed" && $8==p {ok=1} END{exit ok?0:1}' && echo 1 || echo 0)"
LGTMGATE_WORKTREE_ROOT="$ALIAS5" run_script "$MAIN5" "$ROOT5/a/b/c"
check "ownership: the single-path removal accepts the nested worktree through an alias of the root" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT5/a/b/c" ] && echo 1 || echo 0)"

# minimal age, dry-run reasons, live process, scratch files: own repo and root, no config = 24 h
MAIN6="$WORK/main6"; ROOT6="$WORK/root6"
mkdir -p "$MAIN6/.claude" "$ROOT6"
git -C "$MAIN6" init -q -b main
git -C "$MAIN6" commit -q --allow-empty -m init
printf '.pipeline/\nFRICTION.md\n' >>"$MAIN6/.git/info/exclude"
export LGTMGATE_WORKTREE_ROOT="$ROOT6"
mkwt6() { git -C "$MAIN6" worktree add -q -b "feat/$1" "$ROOT6/$1" main; setpr "$1" merged; }
age_old() { touch -t 202001010000 "$(git -C "$ROOT6/$1" rev-parse --absolute-git-dir)/gitdir"; }
rm -f "$PULLS_DIR"/*

mkwt6 y1
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class merged 2>&1)"; RC=$?
check "min age: a sweep keeps a worktree younger than the minimal age and the refusal names it" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT6/y1" ] && printf '%s' "$OUT" | grep -q "$ROOT6/y1 is younger than the minimal age of 24 h" && echo 1 || echo 0)"
age_old y1
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class merged 2>&1)"; RC=$?
check "min age: an old enough worktree is removed by the sweep" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT6/y1" ] && printf '%s' "$OUT" | grep -q '^REMOVED 1, REFUSED 0$' && echo 1 || echo 0)"
mkwt6 y1b
printf '{"worktreeMinAgeHours":"soon"}\n' >"$MAIN6/.claude/pipeline.config.json"
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class merged 2>&1)"; RC=$?
check "min age: an invalid worktreeMinAgeHours warns and keeps 24 h, never 0" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT6/y1b" ] && printf '%s' "$OUT" | grep -q 'using 24' && echo 1 || echo 0)"
rm -f "$MAIN6/.claude/pipeline.config.json"
age_old y1b
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class merged 2>&1)"

mkwt6 y2
mkwt6 fl; age_old fl
printf -- '- [ ] still to treat\n' >"$ROOT6/fl/FRICTION.md"
printf '{"frictionLog":"FRICTION.md"}\n' >"$MAIN6/.claude/pipeline.config.local.json"
mkwt6 ok1; age_old ok1
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class merged --dry-run 2>&1)"; RC=$?
check "dry-run: each refusal is named with a reason code" \
  "$([ "$RC" -eq 1 ] && printf '%s' "$OUT" | grep -q "^WOULD-REFUSE $ROOT6/y2 reason=min-age: " && printf '%s' "$OUT" | grep -q "^WOULD-REFUSE $ROOT6/fl reason=friction-log: " && printf '%s' "$OUT" | grep -q "^WOULD-REMOVE $ROOT6/ok1\$" && [ -d "$ROOT6/y2" ] && [ -d "$ROOT6/fl" ] && [ -d "$ROOT6/ok1" ] && echo 1 || echo 0)"
rm -f "$MAIN6/.claude/pipeline.config.local.json" "$ROOT6/fl/FRICTION.md"
age_old y2; age_old fl
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class merged 2>&1)"

mkwt6 lp; age_old lp
mkwt6 lq; age_old lq
LSOF_OUT="$(printf 'p1\nn%s/sub\n' "$ROOT6/lp")"; export LSOF_OUT
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class merged --dry-run 2>&1)"; RC=$?
lp_dry_rc="$RC"; lp_dry_out="$OUT"
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class merged 2>&1)"; RC=$?
unset LSOF_OUT
check "dry-run: a live process is named reason=live-process while the real removal still refuses" \
  "$([ "$lp_dry_rc" -eq 1 ] && printf '%s' "$lp_dry_out" | grep -q "^WOULD-REFUSE $ROOT6/lp reason=live-process: " && printf '%s' "$lp_dry_out" | grep -q "^WOULD-REMOVE $ROOT6/lq\$" && [ "$RC" -eq 1 ] && [ -d "$ROOT6/lp" ] && [ ! -d "$ROOT6/lq" ] && printf '%s' "$OUT" | grep -q 'live process' && echo 1 || echo 0)"

git -C "$MAIN6" worktree add -q -b feat/issue-5 "$ROOT6/scratch" main
mkdir -p "$ROOT6/scratch/.pipeline"
printf '{"status":"merged"}\n' >"$ROOT6/scratch/.pipeline/issue-5.json"
printf 'body\n' >"$ROOT6/scratch/.pipeline/nick-pr-body-issue-5.md"; printf 'body\n' >"$ROOT6/scratch/.pipeline/pr-body-5.md"
setpr issue-5 merged
run_script "$MAIN6" "$ROOT6/scratch"
check "scratch: files under .pipeline/ leave a merged worktree removable" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT6/scratch" ] && printf '%s' "$OUT" | grep -q '^REMOVED ' && echo 1 || echo 0)"
export LGTMGATE_WORKTREE_ROOT="$ROOT"

# --- consumer layout: script called from a plugin folder, repo has no scripts/ ------

PLUGIN="$WORK/plugin"
mkdir -p "$PLUGIN/scripts/lib" "$PLUGIN/hooks"
cp "$SCRIPT" "$PLUGIN/scripts/cleanup-worktree.sh"
cp "$SCRIPT_DIR/lib/worktree-state.sh" "$PLUGIN/scripts/lib/worktree-state.sh"
cp "$SCRIPT_DIR/../hooks/lib-worktree-root.sh" "$PLUGIN/hooks/lib-worktree-root.sh"
CONSUMER="$WORK/consumer"
mkdir -p "$CONSUMER"
git -C "$CONSUMER" init -q -b main
git -C "$CONSUMER" commit -q --allow-empty -m init
git -C "$CONSUMER" worktree add -q -b feat/wt-consumer "$ROOT/wt-consumer" main
export CLAUDE_PLUGIN_ROOT="$PLUGIN"
FAKE_PULLS="$(pulls_json merged)"
export FAKE_PULLS
OUT="$(cd "$CONSUMER" && bash "$CLAUDE_PLUGIN_ROOT/scripts/cleanup-worktree.sh" "$ROOT/wt-consumer" 2>&1)"; RC=$?
printf '%s\n' "$OUT"
check "consumer layout: script called from the plugin folder removes a merged clean worktree" \
  "$([ "$RC" -eq 0 ] && [ ! -e "$CONSUMER/scripts/cleanup-worktree.sh" ] && [ ! -d "$ROOT/wt-consumer" ] && printf '%s' "$OUT" | grep -q '^REMOVED ' && echo 1 || echo 0)"

# --- #734: no lgtmgate configuration, the default layout <main>/.claude/worktrees/<name> only ----------

MAIN3="$WORK/main3"
mkdir -p "$MAIN3/.claude/worktrees"
git -C "$MAIN3" init -q -b main
git -C "$MAIN3" commit -q --allow-empty -m init
saved_root="$LGTMGATE_WORKTREE_ROOT"
unset LGTMGATE_WORKTREE_ROOT
dwt() { git -C "$MAIN3" worktree add -q -b "worktree-$1" "$MAIN3/.claude/worktrees/$1" main; }
DW="$MAIN3/.claude/worktrees"

dwt foo
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN3" "$DW/foo"
check "default layout: merged clean non-agent REMOVED, branch -d" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$DW/foo" ] && printf '%s' "$OUT" | grep -q '^BRANCH-DELETED worktree-foo' && ! git -C "$MAIN3" show-ref --verify --quiet refs/heads/worktree-foo && echo 1 || echo 0)"

dwt dirty
: >"$DW/dirty/x.txt"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN3" "$DW/dirty"
check "default layout: dirty REFUSED" \
  "$([ "$RC" -eq 1 ] && [ -d "$DW/dirty" ] && printf '%s' "$OUT" | grep -q 'class dirty' && echo 1 || echo 0)"

dwt ahead
commit_in "$DW/ahead"
FAKE_PULLS="$(pulls_json none)" run_script "$MAIN3" "$DW/ahead"
check "default layout: unpushed commits REFUSED" \
  "$([ "$RC" -eq 1 ] && [ -d "$DW/ahead" ] && printf '%s' "$OUT" | grep -q 'class ahead' && echo 1 || echo 0)"

dwt flight
mkdir -p "$DW/flight/.pipeline"
: >"$DW/flight/.pipeline/activity.json"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN3" "$DW/flight"
check "default layout: run in flight REFUSED" \
  "$([ "$RC" -eq 1 ] && [ -d "$DW/flight" ] && printf '%s' "$OUT" | grep -q 'class in-flight' && echo 1 || echo 0)"

git -C "$MAIN3" worktree add -q -b elsewhere "$WORK/elsewhere" main
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN3" "$WORK/elsewhere"
check "default layout: path outside .claude/worktrees REFUSED" \
  "$([ "$RC" -eq 1 ] && [ -d "$WORK/elsewhere" ] && printf '%s' "$OUT" | grep -q 'not under the default layout' && echo 1 || echo 0)"

HOOK="$SCRIPT_DIR/../hooks/worktree-remove.sh"
check "default layout: WorktreeRemove hook only calls the script" \
  "$(grep -q 'exec bash' "$HOOK" && grep -q 'cleanup-worktree.sh' "$HOOK" && ! grep -vE '^[[:space:]]*#' "$HOOK" | grep -qE 'git worktree remove|rm -r' && echo 1 || echo 0)"
# a RELATIVE worktreeRoot (the init default) is resolved from the main checkout; #734 default layout applies only with no root
MAIN4="$WORK/main4"
mkdir -p "$MAIN4/.claude"
git -C "$MAIN4" init -q -b main
git -C "$MAIN4" commit -q --allow-empty -m init
printf '{"worktreeRoot":"wts"}\n' >"$MAIN4/.claude/pipeline.config.json"
git -C "$MAIN4" worktree add -q -b feat/rel "$MAIN4/wts/rel" main
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN4" "$MAIN4/wts/rel"
check "relative worktreeRoot: a worktree under it is accepted and REMOVED" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$MAIN4/wts/rel" ] && ! printf '%s' "$OUT" | grep -q 'no worktreeRoot configured' && echo 1 || echo 0)"
git -C "$MAIN4" worktree add -q -b feat/rel-out "$WORK/elsewhere4" main
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN4" "$WORK/elsewhere4"
check "relative worktreeRoot: a worktree outside it is REFUSED naming the root, not the default layout" \
  "$([ "$RC" -eq 1 ] && [ -d "$WORK/elsewhere4" ] && printf '%s' "$OUT" | grep -q 'not under the worktree root' && ! printf '%s' "$OUT" | grep -q 'no worktreeRoot configured' && echo 1 || echo 0)"
export LGTMGATE_WORKTREE_ROOT="$saved_root"

# --- static guards: never --force, never branch -D, no GraphQL ------------------------

check "script never passes --force to worktree remove" \
  "$(grep -E 'worktree remove' "$SCRIPT" | grep -vE '^[[:space:]]*#' | grep -q -- '--force' && echo 0 || echo 1)"
for f in cleanup-worktree.sh worktree-inventory.sh lib/worktree-state.sh lib/post-merge-cleanup.sh; do
  check "static guard: $f has no --force, no branch -D, no GraphQL call" \
    "$(grep -vE '^[[:space:]]*#' "$SCRIPT_DIR/$f" | grep -qE -- '--force|branch -D|gh (pr|issue|project) ' && echo 0 || echo 1)"
done

echo "${pass_count}/${total} PASS"
if [ $# -gt 0 ]; then case_verdict "$@"; exit $?; fi # named cases: judged on those cases only (#633)
[ "$fail_count" -eq 0 ] || exit 1
exit 0
