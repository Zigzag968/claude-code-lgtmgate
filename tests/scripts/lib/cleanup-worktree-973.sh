#!/usr/bin/env bash
# Cases of #973 for tests/scripts/test-cleanup-worktree.sh (sourced, never executed): it shares that script's helpers and variables.
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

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
mkwt6() { git -C "$MAIN6" worktree add -q -b "feat/$1" "$ROOT6/$1" main; setpr "$1" "${2:-merged}"; } # mkwt6 <name> [kind]: the age only keeps a worktree with no pull request (kind none)
age_old() { touch -t 202001010000 "$(git -C "$ROOT6/$1" rev-parse --absolute-git-dir)/gitdir"; }
rm -f "$PULLS_DIR"/*

mkwt6 yy
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class merged 2>&1)"; RC=$?
check "min age: a young worktree whose pull request is merged is REMOVED by the sweep" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT6/yy" ] && printf '%s' "$OUT" | grep -q '^REMOVED 1, REFUSED 0$' && echo 1 || echo 0)"
mkwt6 y1 none
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class no-pr-empty 2>&1)"; RC=$?
check "min age: a young worktree with no pull request and no commit is KEPT and the refusal names the age" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT6/y1" ] && printf '%s' "$OUT" | grep -q 'is younger than the minimal age of 24 h' && echo 1 || echo 0)"
check "min age: a sweep keeps a worktree younger than the minimal age and the refusal names it" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT6/y1" ] && printf '%s' "$OUT" | grep -q "$ROOT6/y1 is younger than the minimal age of 24 h" && echo 1 || echo 0)"
age_old y1
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class no-pr-empty 2>&1)"; RC=$?
check "min age: an old enough worktree is removed by the sweep" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT6/y1" ] && printf '%s' "$OUT" | grep -q '^REMOVED 1, REFUSED 0$' && echo 1 || echo 0)"
mkwt6 y1b none
printf '{"worktreeMinAgeHours":"soon"}\n' >"$MAIN6/.claude/pipeline.config.json"
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class no-pr-empty 2>&1)"; RC=$?
check "min age: an invalid worktreeMinAgeHours warns and keeps 24 h, never 0" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT6/y1b" ] && printf '%s' "$OUT" | grep -q 'using 24' && echo 1 || echo 0)"
rm -f "$MAIN6/.claude/pipeline.config.json"
age_old y1b
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class no-pr-empty 2>&1)"

mkwt6 y2 none
mkwt6 fl; age_old fl
printf -- '- [ ] still to treat\n' >"$ROOT6/fl/FRICTION.md"
printf '{"frictionLog":"FRICTION.md"}\n' >"$MAIN6/.claude/pipeline.config.local.json"
mkwt6 ok1; age_old ok1
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class all --dry-run 2>&1)"; RC=$?
check "dry-run: each refusal is named with a reason code" \
  "$([ "$RC" -eq 1 ] && printf '%s' "$OUT" | grep -q "^WOULD-REFUSE $ROOT6/y2 reason=min-age: " && printf '%s' "$OUT" | grep -q "^WOULD-REFUSE $ROOT6/fl reason=friction-log: " && printf '%s' "$OUT" | grep -q "^WOULD-REMOVE $ROOT6/ok1\$" && [ -d "$ROOT6/y2" ] && [ -d "$ROOT6/fl" ] && [ -d "$ROOT6/ok1" ] && echo 1 || echo 0)"
rm -f "$MAIN6/.claude/pipeline.config.local.json" "$ROOT6/fl/FRICTION.md"
age_old y2; age_old fl
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class all 2>&1)"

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

# --- #973 review round: a detached worktree is removable only if nothing is lost; any doubt keeps it --------------------------
export LGTMGATE_WORKTREE_ROOT="$ROOT5"
mkdet() { git -C "$MAIN5" worktree add -q --detach "$ROOT5/$1" main; }
run_in() { OUT="$(cd "$1" && shift && "$@" 2>&1)"; RC=$?; } # run_in <cwd> <command...>

mkdet b1; mkdir -p "$ROOT5/b1/.pipeline"
printf '{"status":"dev"}\n' >"$ROOT5/b1/.pipeline/issue-9.json"; touch -t 202001010000 "$ROOT5/b1/.pipeline/issue-9.json" "$ROOT5/b1/.pipeline"
run_script "$MAIN5" "$ROOT5/b1"
check "detached: a run in flight in a detached worktree (state file status dev) keeps it" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT5/b1" ] && printf '%s' "$OUT" | grep -q 'in flight' && echo 1 || echo 0)"

mkdet b2; git -C "$ROOT5/b2" bisect start >/dev/null 2>&1
run_script "$MAIN5" "$ROOT5/b2"
check "detached: a git operation in progress (bisect) on a clean tree keeps it" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT5/b2" ] && printf '%s' "$OUT" | grep -q 'git operation is in progress' && echo 1 || echo 0)"

mkdet b3; commit_in "$ROOT5/b3"; git -C "$ROOT5/b3" checkout -q --detach main
run_script "$MAIN5" "$ROOT5/b3"
check "detached: a commit seen only in the HEAD reflog keeps it" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT5/b3" ] && printf '%s' "$OUT" | grep -q 'reflog' && echo 1 || echo 0)"

mkdet b4
LSOF_COMMIT_DIR="$ROOT5/b4" run_script "$MAIN5" "$ROOT5/b4"
check "race: a commit made between the check and the removal keeps the worktree" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT5/b4" ] && printf '%s' "$OUT" | grep -q 'changed since it was checked' && echo 1 || echo 0)"

git -C "$MAIN5" config remote.origin.fetch '+refs/heads/main:refs/remotes/origin/main'
mkdet i1; commit_in "$ROOT5/i1"
git -C "$MAIN5" update-ref refs/remotes/origin/ghost "$(git -C "$ROOT5/i1" rev-parse HEAD)"
run_script "$MAIN5" "$ROOT5/i1"
check "detached: a stale remote-tracking ref whose branch origin no longer has is not pushed" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT5/i1" ] && printf '%s' "$OUT" | grep -q 'no remote branch' && echo 1 || echo 0)"
git -C "$MAIN5" update-ref -d refs/remotes/origin/ghost
git -C "$MAIN5" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'

mkdet i2; commit_in "$ROOT5/i2"
git -C "$MAIN5" update-ref refs/remotes/origin/ghost2 "$(git -C "$ROOT5/i2" rev-parse HEAD)"
_WT_FETCHED=1 run_script "$MAIN5" "$ROOT5/i2"
check "detached: an inherited _WT_FETCHED=1 does not skip the fetch (the stale ref is pruned, the worktree stays)" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT5/i2" ] && ! git -C "$MAIN5" show-ref --verify --quiet refs/remotes/origin/ghost2 && echo 1 || echo 0)"

git -C "$MAIN5" config fetch.pruneTags true
git -C "$MAIN5" tag localonly main
mkdet i5
run_in "$MAIN5" bash "$INV" -C "$MAIN5"
check "fetch: a plain inventory deletes no local tag even with fetch.pruneTags=true" \
  "$(git -C "$MAIN5" show-ref --verify --quiet refs/tags/localonly && echo 1 || echo 0)"
git -C "$MAIN5" config --unset fetch.pruneTags
git -C "$MAIN5" tag -d localonly >/dev/null

mkwt5 lk; printf 'regenerated\n' >>"$ROOT5/lk/Package.resolved"
git -C "$MAIN5" worktree lock "$ROOT5/lk"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/lk"
lk_rc="$RC"; lk_out="$OUT"
printf '{"worktreeMinAgeHours":0}\n' >"$MAIN5/.claude/pipeline.config.json"
DRY_OUT="$(cd "$MAIN5" && FAKE_PULLS="$(pulls_json merged)" bash "$SCRIPT" --class merged --dry-run 2>&1)"
rm -f "$MAIN5/.claude/pipeline.config.json"
check "locked: a locked worktree is refused before the file is restored, the dry-run names reason=locked" \
  "$([ "$lk_rc" -eq 1 ] && [ -d "$ROOT5/lk" ] && printf '%s' "$lk_out" | grep -q 'locked' && grep -q regenerated "$ROOT5/lk/Package.resolved" && printf '%s' "$DRY_OUT" | grep -q "^WOULD-REFUSE $ROOT5/lk reason=locked: " && echo 1 || echo 0)"
git -C "$MAIN5" worktree unlock "$ROOT5/lk"

mkwt5 rg5; printf 'regenerated\n' >>"$ROOT5/rg5/Package.resolved"
printf '{"worktreeRegenerated":"Other.lock"}\n' >"$MAIN5/.claude/pipeline.config.json"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/rg5"
rg5_rc="$RC"; rg5_dir=0; [ -d "$ROOT5/rg5" ] && rg5_dir=1
mkwt5 rg6; printf 'regenerated\n' >>"$ROOT5/rg6/Package.resolved"
printf '{ not json\n' >"$MAIN5/.claude/pipeline.config.json"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/rg6"
rm -f "$MAIN5/.claude/pipeline.config.json"
check "regenerated: a worktreeRegenerated that is not an array falls back to the default list, an unparsable config restores nothing" \
  "$([ "$rg5_rc" -eq 0 ] && [ "$rg5_dir" -eq 0 ] && [ "$RC" -eq 1 ] && [ -d "$ROOT5/rg6" ] && grep -q regenerated "$ROOT5/rg6/Package.resolved" && echo 1 || echo 0)"

mkwt5 sp
mkdir "$ROOT5/sp/sub dir"; printf 'v1\n' >"$ROOT5/sp/sub dir/my lock.resolved"
git -C "$ROOT5/sp" add . ; git -C "$ROOT5/sp" commit -q -m "add"
printf 'regenerated\n' >>"$ROOT5/sp/sub dir/my lock.resolved"
printf '{"worktreeRegenerated":["my lock.resolved"]}\n' >"$MAIN5/.claude/pipeline.config.json"
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/sp"
rm -f "$MAIN5/.claude/pipeline.config.json"
check "regenerated: a regenerated file whose path holds a space is restored and the worktree REMOVED" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT5/sp" ] && echo 1 || echo 0)"

mkwt5 rt
LGTMGATE_WORKTREE_ROOT=/ FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/rt"
check "ownership: a worktree root of / owns nothing, the removal is refused" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT5/rt" ] && printf '%s' "$OUT" | grep -q 'not under the worktree root' && echo 1 || echo 0)"

# minimal age and environment, own repo MAIN6
export LGTMGATE_WORKTREE_ROOT="$ROOT6"
mkwt6 i3 none
printf '{"worktreeMinAgeHours":"99999999999999999999"}\n' >"$MAIN6/.claude/pipeline.config.json"
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class no-pr-empty 2>&1)"; RC=$?
check "min age: a value of more than 6 digits warns and keeps 24 h, the young worktree stays" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT6/i3" ] && printf '%s' "$OUT" | grep -q 'using 24' && echo 1 || echo 0)"
nw_ok=1
for v in null false '""'; do
  printf '{"worktreeMinAgeHours":%s}\n' "$v" >"$MAIN6/.claude/pipeline.config.json"
  OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class no-pr-empty 2>&1)"; RC=$?
  if [ "$RC" -ne 1 ] || [ ! -d "$ROOT6/i3" ] || ! printf '%s' "$OUT" | grep -q 'using 24'; then nw_ok=0; fi
done
check "min age: null, false and an empty string warn and keep 24 h" "$nw_ok"
age_old i3
printf '{"worktreeMinAgeHours":"08"}\n' >"$MAIN6/.claude/pipeline.config.json"
OUT="$(cd "$MAIN6" && bash "$SCRIPT" --class no-pr-empty 2>&1)"; RC=$?
check "min age: 08 is eight hours (not an octal error) and does not stop the sweep" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT6/i3" ] && printf '%s' "$OUT" | grep -q '^REMOVED 1, REFUSED 0$' && echo 1 || echo 0)"
rm -f "$MAIN6/.claude/pipeline.config.json"

mkwt6 i6; age_old i6
OUT="$(cd "$MAIN6" && CLEANUP_CHECK=1 bash "$SCRIPT" --class merged 2>&1)"; RC=$?
check "environment: an inherited CLEANUP_CHECK=1 does not turn a real sweep into a check" \
  "$([ "$RC" -eq 0 ] && [ ! -d "$ROOT6/i6" ] && printf '%s' "$OUT" | grep -q '^REMOVED ' && echo 1 || echo 0)"

mkwt6 se
printf 'garbage' >"$(git -C "$ROOT6/se" rev-parse --absolute-git-dir)/index"
run_script "$MAIN6" "$ROOT6/se"
check "status: a git status in error keeps the worktree (class dirty), it is never read as clean" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT6/se" ] && printf '%s' "$OUT" | grep -q 'class dirty' && echo 1 || echo 0)"
export LGTMGATE_WORKTREE_ROOT="$ROOT"

# --- #973 review round 2: N1 run state of the main checkout, N2 fetch refspec, N3 every class, N4 nested worktree ---------------
export LGTMGATE_WORKTREE_ROOT="$ROOT5"
PRW="$SCRIPT_DIR/runtime/pr-write.sh"

# N1: the engine writes the run state in the MAIN checkout (pr-write.sh run-state); a detached worktree named issue-7 is that run's
(cd "$MAIN5" && bash "$PRW" run-state --issue 7 --status dev >/dev/null 2>&1)
git -C "$MAIN5" worktree add -q --detach "$ROOT5/issue-7" main
run_script "$MAIN5" "$ROOT5/issue-7"
n1_rc="$RC"; n1_out="$OUT"
git -C "$MAIN5" worktree add -q --detach "$ROOT5/scratchx" main
run_script "$MAIN5" "$ROOT5/scratchx"
n1b_rc="$RC"; n1b_dir=0; [ -d "$ROOT5/scratchx" ] && n1b_dir=1
(cd "$MAIN5" && bash "$PRW" run-state --issue 7 --status 'done' >/dev/null 2>&1)
run_script "$MAIN5" "$ROOT5/issue-7"
check "run state: a run state written in the main checkout keeps a detached worktree named issue-N, and one with no number while a run is in flight"   "$([ -f "$MAIN5/.pipeline/issue-7.json" ] && [ "$n1_rc" -eq 1 ] && printf '%s' "$n1_out" | grep -q 'in flight' && [ "$n1b_rc" -eq 1 ] && [ "$n1b_dir" -eq 1 ] && [ "$RC" -eq 0 ] && [ ! -d "$ROOT5/issue-7" ] && echo 1 || echo 0)"
run_script "$MAIN5" "$ROOT5/scratchx"
rm -f "$MAIN5/.pipeline/issue-7.json"

# N2: the fetch never follows a configured refspec that maps tags or local branches
git -C "$MAIN5" tag localonly2 main
git -C "$MAIN5" branch unpushed2 main
git -C "$MAIN5" config remote.origin.fetch '+refs/tags/*:refs/tags/*'
mkdet n2
run_in "$MAIN5" bash "$INV" -C "$MAIN5"
n2_tag=0; git -C "$MAIN5" show-ref --verify --quiet refs/tags/localonly2 && n2_tag=1
git -C "$MAIN5" config remote.origin.fetch '+refs/heads/*:refs/heads/*'
run_in "$MAIN5" bash "$INV" -C "$MAIN5"
n2_br=0; git -C "$MAIN5" show-ref --verify --quiet refs/heads/unpushed2 && n2_br=1
git -C "$MAIN5" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
check "fetch: a configured refspec on tags or local branches deletes neither a local tag nor an unpushed local branch" \
  "$([ "$n2_tag" -eq 1 ] && [ "$n2_br" -eq 1 ] && echo 1 || echo 0)"
git -C "$MAIN5" tag -d localonly2 >/dev/null; git -C "$MAIN5" branch -D unpushed2 >/dev/null 2>&1

# N3: a git operation in progress and a commit seen only in the reflog keep a worktree of EVERY class, a merge commit does not
mkwt5 mgsrc; commit_in "$ROOT5/mgsrc"
mkwt5 n3a
printf 'stashed\n' >>"$ROOT5/n3a/Other.lock"
git -C "$ROOT5/n3a" merge -q --autostash --no-commit --no-ff feat/mgsrc >/dev/null 2>&1
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/n3a"
n3a_rc="$RC"; n3a_dir=0; [ -d "$ROOT5/n3a" ] && n3a_dir=1
n3a_kept=0; grep -q stashed "$ROOT5/n3a/Other.lock" 2>/dev/null || [ -e "$(git -C "$ROOT5/n3a" rev-parse --absolute-git-dir)/MERGE_AUTOSTASH" ] && n3a_kept=1
mkwt5 n3b
git -C "$ROOT5/n3b" checkout -q --detach; git -C "$ROOT5/n3b" commit -q --allow-empty -m "n3b only"; git -C "$ROOT5/n3b" checkout -q feat/n3b
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/n3b"
n3b_rc="$RC"; n3b_dir=0; [ -d "$ROOT5/n3b" ] && n3b_dir=1
mkwt5 n3c
git -C "$ROOT5/n3c" merge -q --no-ff -m "merge" feat/mgsrc >/dev/null 2>&1
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/n3c"
check "every class: a merged branch with a merge in progress (autostash) or a commit only in the reflog is kept, a merge commit is removed" \
  "$([ "$n3a_rc" -eq 1 ] && [ "$n3a_dir" -eq 1 ] && [ "$n3a_kept" -eq 1 ] && [ "$n3b_rc" -eq 1 ] && [ "$n3b_dir" -eq 1 ] && [ "$RC" -eq 0 ] && [ ! -d "$ROOT5/n3c" ] && echo 1 || echo 0)"

# N4: a worktree with another registered worktree under it is refused
printf 'inner\n' >>"$MAIN5/.git/info/exclude"
mkwt5 n4
git -C "$MAIN5" worktree add -q -b feat/n4-inner "$ROOT5/n4/inner" main
FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN5" "$ROOT5/n4"
check "nested: a worktree with another registered worktree under it is REFUSED and both stay" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT5/n4" ] && [ -d "$ROOT5/n4/inner" ] && printf '%s' "$OUT" | grep -q 'another worktree' && echo 1 || echo 0)"
export LGTMGATE_WORKTREE_ROOT="$ROOT"

# --- a failed read is never "nothing to lose" (#994) ----------------------------------------------
SHIM="$WORK/shim"; mkdir -p "$SHIM"
REAL_GREP="$(command -v grep)"
printf '#!/usr/bin/env bash\ncase " $* " in *" -vxF "*) exit 2 ;; esac\nexec %s "$@"\n' "$REAL_GREP" >"$SHIM/grep"
chmod +x "$SHIM/grep"

mkwt rl-fail; commit_in "$ROOT/rl-fail"; git -C "$ROOT/rl-fail" commit -q --amend --allow-empty -m "work amended"
OUT="$(cd "$MAIN" && PATH="$SHIM:$PATH" FAKE_PULLS="$(pulls_json merged)" bash "$SCRIPT" "$ROOT/rl-fail" 2>&1)"; RC=$?
check "reflog: a failing filter keeps the worktree and names the failed read" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/rl-fail" ] && printf '%s' "$OUT" | grep -q 'cannot be filtered' && echo 1 || echo 0)"

rm -f "$SHIM/grep"
printf '#!/usr/bin/env bash\nexit 2\n' >"$SHIM/find"; chmod +x "$SHIM/find"
mkwt if-find; mkdir -p "$ROOT/if-find/.pipeline"
printf '.pipeline/\n' >>"$(git -C "$ROOT/if-find" rev-parse --git-common-dir)/info/exclude"
OUT="$(cd "$MAIN" && PATH="$SHIM:$PATH" FAKE_PULLS="$(pulls_json merged)" bash "$SCRIPT" "$ROOT/if-find" 2>&1)"; RC=$?
check "in-flight: a find in error keeps the worktree, it is never read as no run" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/if-find" ] && printf '%s' "$OUT" | grep -q 'class in-flight' && echo 1 || echo 0)"
rm -f "$SHIM/find"

mkwt hd-gone
OUT="$(cd "$MAIN" && LSOF_REMOVE_DIR="$ROOT/hd-gone" FAKE_PULLS="$(pulls_json merged)" bash "$SCRIPT" "$ROOT/hd-gone" 2>&1)"; RC=$?
check "head: a worktree removed meanwhile is refused as unreadable, not as changed" \
  "$([ "$RC" -eq 1 ] && printf '%s' "$OUT" | grep -q 'cannot be read now' && ! printf '%s' "$OUT" | grep -q 'changed since it was checked' && echo 1 || echo 0)"

# a reflog file that is there and cannot be read is a failed read, never "nothing to lose"; a state file the same (#994)
if [ "$(id -u)" -eq 0 ]; then
  echo "SKIP - chmod 000 cases (running as root)"
else
  mkwt rl-unread
  git -C "$ROOT/rl-unread" checkout -q --detach
  commit_in "$ROOT/rl-unread"
  git -C "$ROOT/rl-unread" checkout -q feat/rl-unread
  RL_GD="$(git -C "$ROOT/rl-unread" rev-parse --absolute-git-dir)"
  chmod 000 "$RL_GD/logs/HEAD"
  FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN" "$ROOT/rl-unread"
  chmod 644 "$RL_GD/logs/HEAD"
  check "reflog: a HEAD reflog file that cannot be read keeps the worktree and names the failed read" \
    "$([ "$RC" -eq 1 ] && [ -d "$ROOT/rl-unread" ] && printf '%s' "$OUT" | grep -q 'HEAD reflog cannot be read' && echo 1 || echo 0)"

  mkwt rl-nodir
  git -C "$ROOT/rl-nodir" checkout -q --detach
  commit_in "$ROOT/rl-nodir"
  git -C "$ROOT/rl-nodir" checkout -q feat/rl-nodir
  RL_GD="$(git -C "$ROOT/rl-nodir" rev-parse --absolute-git-dir)"
  chmod 000 "$RL_GD/logs"
  FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN" "$ROOT/rl-nodir"
  chmod 755 "$RL_GD/logs"
  check "reflog: a logs directory that cannot be read keeps the worktree and names the failed read" \
    "$([ "$RC" -eq 1 ] && [ -d "$ROOT/rl-nodir" ] && printf '%s' "$OUT" | grep -q 'HEAD reflog cannot be read' && echo 1 || echo 0)"

  git -C "$MAIN" worktree add -q -b "feat/issue-971" "$ROOT/sf-unread" main
  mkdir -p "$ROOT/sf-unread/.pipeline"
  printf '{"status":"merged"}\n' >"$ROOT/sf-unread/.pipeline/issue-971.json"; chmod 000 "$ROOT/sf-unread/.pipeline/issue-971.json"; touch -t 202001010000 "$ROOT/sf-unread/.pipeline/issue-971.json" # old, so no fresh file proves a run
  FAKE_PULLS="$(pulls_json merged)" run_script "$MAIN" "$ROOT/sf-unread"
  chmod 644 "$ROOT/sf-unread/.pipeline/issue-971.json"
  check "in-flight: a state file that is there and cannot be read, with no other file, keeps the worktree" \
    "$([ "$RC" -eq 1 ] && [ -d "$ROOT/sf-unread" ] && printf '%s' "$OUT" | grep -q 'class in-flight' && echo 1 || echo 0)"
fi

# a tag named like the branch does not skew the count of commits ahead (#994)
mkwt tg-ahead; commit_in "$ROOT/tg-ahead"
git -C "$MAIN" tag feat/tg-ahead main
FAKE_PULLS="$(pulls_json none)" run_script "$MAIN" "$ROOT/tg-ahead"
check "ahead: a tag with the branch name does not hide the commit of its own" \
  "$([ "$RC" -eq 1 ] && [ -d "$ROOT/tg-ahead" ] && printf '%s' "$OUT" | grep -q 'class ahead' && echo 1 || echo 0)"
git -C "$MAIN" tag -d feat/tg-ahead >/dev/null
