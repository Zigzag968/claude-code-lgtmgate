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
