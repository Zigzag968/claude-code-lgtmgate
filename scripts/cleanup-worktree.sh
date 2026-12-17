#!/usr/bin/env bash
# cleanup-worktree.sh — sanctioned removal of the pipeline worktrees that are done (merged, closed unmerged, empty, or detached and pushed).
#
# Usage: cleanup-worktree.sh <worktree-path>
#        cleanup-worktree.sh --class <merged|closed-unmerged|no-pr-empty|detached-pushed|all> [-C <dir>] [--dry-run]
#
# This is the only sanctioned way to remove a worktree: hooks/deny-destructive-git.sh denies the raw
# `git worktree remove|prune` and a bare recursive rm of a worktree (issue #129 — a concurrent run can be using it).
# For one path the script refuses (exit 1, named reason on stderr) unless ALL of these hold, checked cheapest first:
#   1. the path argument is present and is an existing directory
#   2. the path is a registered worktree and is not the main tree
#   3. the path is under the worktree root (hooks/lib-worktree-root.sh), or is exactly a sub-agent worktree
#      <main tree>/.claude/worktrees/agent-<alnum> (the shape hooks/worktree-create.sh makes; no other name)
#   4. the caller's cwd is neither the path nor inside it
#      A relative worktreeRoot is resolved from the main tree. With no worktree root configured (env or config) only the default layout <main tree>/.claude/worktrees/<name> is accepted,
#      on its branch worktree-<name> (#734)
#      Another registered worktree under the path keeps it (reason nested-worktree).
#   5. its class (scripts/lib/worktree-state.sh, #168) is merged, closed-unmerged, no-pr-empty or detached-pushed. Never removed:
#      detached (no branch, and dirty or HEAD in no remote branch), in-flight (a run in flight), dirty (uncommitted or untracked
#      files), open-pr, unknown (PR lookup failed), ahead (commits ahead of the base and no PR).
#      detached-pushed (#973): no branch, a clean tree, and HEAD contained in a remote-tracking branch after `git fetch --prune origin`
#      (the fetch writes remote-tracking refs only; a failed fetch or no origin keeps the worktree). A merged worktree whose only
#      change is a tracked, modified file of the regenerated list (key worktreeRegenerated) is restored (git checkout HEAD -- <file>)
#      just before the removal, after every guard; the same change on an unmerged branch stays dirty.
#      A locked worktree is refused (reason locked) before any file is restored. Just before the removal HEAD and the status are read again:
#      a commit or a change made since the class was read keeps the worktree (reason changed); a commit made after that read is a written limit.
#   6. the optional frictionLog file (config key, path relative to the worktree) has no untreated entry (a `- [ ]` line);
#      a configured key whose check cannot run (jq absent, config or log unreadable or unparsable) refuses too
#   7. no live process has its working directory inside (lsof; an empty answer proves nothing under a sandbox, so it is no refusal)
# Then: git worktree remove <path> (never --force) + git worktree prune; prints REMOVED <path>. The branch is then deleted
# with git branch -d (never -D) in the main tree when the class is merged or the branch has no commit ahead of the base;
# a refusal prints BRANCH-KEPT <branch> (<reason>), it is not an error. A closed-unmerged branch with commits is never touched.
#
# --class: every worktree of that class under the root of <dir>'s repository (default: the current directory) goes through
# the single-path run above, so every guard re-runs per path; `all` = the four removable classes. Only the sweep keeps a worktree
# younger than the minimal age, except one whose pull request is merged or closed (class merged, closed-unmerged) (key worktreeMinAgeHours, whole hours of at most 6 digits, 24 by default; an invalid value, null, false or "" warns and uses 24; age = mtime of
# <git dir>/gitdir); the single-path call (lead-merge, the hook) has no age. --dry-run removes nothing: each candidate runs the
# guards with CLEANUP_CHECK=1 and prints `WOULD-REMOVE <path>` or `WOULD-REFUSE <path> reason=<code>: <text>` (code: class-<name>,
# locked, nested-worktree, friction-log, live-process, min-age, changed, refused); exit 1 when one is refused. The live-process reason is a snapshot of the process list
# at that moment, the real removal reads it again. The last line of a real run is `REMOVED n, REFUSED m`.
# Limits: an absent reflog (core.logAllRefUpdates=false) proves nothing and is no refusal; a change hidden by skip-worktree or assume-unchanged is not seen by git status and goes with the directory.
#
# Exit codes: 0 removed (--class: no candidate refused), 1 refused, 2 usage error.
set -uo pipefail
# repo-bound GIT_* variables leak in from a hook; they must not point git at another repository (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/worktree-state.sh
. "$SCRIPT_DIR/lib/worktree-state.sh"

# refuse <text> [<reason code>]: CLEANUP_CHECK=1 (the dry-run of the sweep) adds a script-readable REASON line
refuse() {
  printf 'cleanup-worktree: REFUSED - %s\n' "$1" >&2
  if [ "${CLEANUP_CHECK:-}" = 1 ]; then printf 'cleanup-worktree: REASON %s\n' "${2:-refused}" >&2; fi
  exit 1
}
usage() {
  echo "usage: cleanup-worktree.sh <worktree-path> | --class <merged|closed-unmerged|no-pr-empty|detached-pushed|all> [-C <dir>] [--dry-run]" >&2
  exit 2
}

CLASS=""; DIR=""; DRY=0; have_target=0; target_arg=""
while [ $# -gt 0 ]; do
  case "$1" in
    --class) [ $# -ge 2 ] || usage; CLASS="$2"; shift 2 ;;
    -C) [ $# -ge 2 ] || usage; DIR="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -?*) usage ;;
    *) [ "$have_target" -eq 0 ] || usage; have_target=1; target_arg="$1"; shift ;;
  esac
done

if [ -n "$CLASS" ]; then
  case "$CLASS" in merged|closed-unmerged|no-pr-empty|detached-pushed|all) ;; *) usage ;; esac
  [ "$have_target" -eq 0 ] || usage
  dir="${DIR:-$PWD}"
  [ -d "$dir" ] || { echo "cleanup-worktree: not a directory: $dir" >&2; exit 2; }
  main="$(wt_main_tree "$dir")"
  [ -n "$main" ] || { echo "cleanup-worktree: not inside a git repository: $dir" >&2; exit 2; }
  # minimal age in hours (sweep only): worktreeMinAgeHours of the local then the shared config, 24 when absent, never 0 on a bad value
  min_age=24
  for f in "$main/.claude/pipeline.config.local.json" "$main/.claude/pipeline.config.json"; do
    [ -f "$f" ] || continue
    grep -q -F '"worktreeMinAgeHours"' "$f" || continue
    if v="$(jq -r 'if has("worktreeMinAgeHours") then "V:" + (.worktreeMinAgeHours | if type == "number" or type == "string" then tostring else "invalid" end) else "ABSENT" end' "$f" 2>/dev/null)"; then
      [ "$v" != ABSENT ] || continue
      v="${v#V:}"
      case "$v" in
        ''|*[!0-9]*) echo "cleanup-worktree: worktreeMinAgeHours in $f is not a whole number of hours, using 24" >&2 ;;
        *) if [ "${#v}" -gt 6 ]; then echo "cleanup-worktree: worktreeMinAgeHours in $f has more than 6 digits, using 24" >&2; else min_age=$((10#$v)); fi ;;
      esac
    else
      echo "cleanup-worktree: worktreeMinAgeHours in $f cannot be read (jq absent or config unparsable), using 24" >&2
    fi
    break
  done
  now="$(date +%s)"
  removed=0; refused=0
  while IFS="$(printf '\t')" read -r path branch; do
    [ -n "$path" ] || continue
    wt_classify "$main" "$path" "$branch"
    match=0
    case "$CLASS:$WT_CLASS" in
      all:merged|all:closed-unmerged|all:no-pr-empty|all:detached-pushed) match=1 ;;
      "$CLASS:$CLASS") match=1 ;;
    esac
    [ "$match" -eq 1 ] || continue
    # age: mtime of the file git itself ages a worktree by (<absolute git dir>/gitdir); unreadable = refused
    # a worktree whose pull request is merged or closed is judged by the other guards whatever its age; the age keeps only the classes
    # where nothing says "done" (no pull request and no commit, detached and pushed)
    young=""
    case "$WT_CLASS" in
      merged|closed-unmerged) ;;
      *)
        gd="$(git -C "$path" rev-parse --absolute-git-dir 2>/dev/null)" || gd=""
        mt="$(stat -c %Y "$gd/gitdir" 2>/dev/null || stat -f %m "$gd/gitdir" 2>/dev/null)" || mt=""
        case "$mt" in
          ''|*[!0-9]*) young="the age of $path cannot be read, so the minimal age cannot be checked" ;;
          *) if [ $((now - mt)) -lt $((min_age * 3600)) ]; then young="$path is younger than the minimal age of $min_age h (age $(((now - mt) / 3600)) h)"; fi ;;
        esac ;;
    esac
    if [ -n "$young" ]; then
      refused=$((refused + 1))
      if [ "$DRY" -eq 1 ]; then printf 'WOULD-REFUSE %s reason=min-age: %s\n' "$path" "$young"
      else printf 'cleanup-worktree: REFUSED - %s\n' "$young" >&2; fi
      continue
    fi
    if [ "$DRY" -eq 1 ]; then
      if out="$(CLEANUP_CHECK=1 bash "$0" "$path" 2>&1)"; then
        printf 'WOULD-REMOVE %s\n' "$path"
      else
        refused=$((refused + 1))
        code="$(printf '%s\n' "$out" | sed -n 's/^cleanup-worktree: REASON //p' | head -n 1)"
        txt="$(printf '%s\n' "$out" | sed -n 's/^cleanup-worktree: REFUSED - //p' | head -n 1)"
        printf 'WOULD-REFUSE %s reason=%s: %s\n' "$path" "${code:-refused}" "$txt"
      fi
      continue
    fi
    if out="$(env -u CLEANUP_CHECK bash "$0" "$path" 2>&1)"; then # a CLEANUP_CHECK of the caller's environment must never turn a real removal into a check
      removed=$((removed + 1)); printf '%s\n' "$out"
    else
      refused=$((refused + 1)); printf '%s\n' "$out" >&2
    fi
  done < <(wt_each "$dir")
  if [ "$DRY" -eq 0 ]; then printf 'REMOVED %s, REFUSED %s\n' "$removed" "$refused"; fi
  [ "$refused" -eq 0 ] || exit 1
  exit 0
fi

[ "$have_target" -eq 1 ] && [ -z "$DIR" ] && [ "$DRY" -eq 0 ] || usage
[ -n "$target_arg" ] || refuse "empty path argument"
[ -d "$target_arg" ] || refuse "not an existing directory: $target_arg"
target="$(cd "$target_arg" && pwd -P)" || refuse "cannot resolve path: $target_arg"

# Registered + not main. Always query from the target itself (any tree of the repo works).
porcelain="$(git -C "$target" worktree list --porcelain 2>/dev/null)" || refuse "not inside a git repository: $target"
main_tree="$(printf '%s\n' "$porcelain" | awk '/^worktree /&&!d{sub(/^worktree /,""); print; d=1}')"
[ -n "$main_tree" ] || refuse "cannot determine the main tree"
main_phys="$(cd "$main_tree" 2>/dev/null && pwd -P || printf '%s' "$main_tree")"
{ [ "$target" != "$main_phys" ] && ! [ "$target" -ef "$main_phys" ]; } || refuse "$target is the main tree"

# Ownership: under the worktree root (resolved from the target's own repo context: its config, or the parent
# fallback), OR exactly the sub-agent shape hooks/worktree-create.sh makes: <main tree>/.claude/worktrees/agent-<id>.
# Nothing else under .claude/worktrees is accepted.
agent_shape=0
if [ "$(dirname "$target")" = "$main_phys/.claude/worktrees" ]; then
  case "$(basename "$target")" in
    agent-|agent-*[!A-Za-z0-9]*) ;;
    agent-*) agent_shape=1 ;;
  esac
fi
default_layout=0
if [ "$agent_shape" -eq 0 ]; then
  # #734: with no worktree root configured (env or config, absolute) the only accepted place is the default layout
  # <main>/.claude/worktrees/<name>; the parent-directory fallback of resolve_worktree_root would accept any linked worktree.
  configured=0
  case "${LGTMGATE_WORKTREE_ROOT:-}" in /*) configured=1 ;; esac
  rel=""
  if [ "$configured" -eq 0 ]; then
    rel="$(cd "$target" && resolve_config_value worktreeRoot)"
    case "$rel" in '') ;; /*) rel=""; configured=1 ;; *) configured=1 ;; esac
  fi
  if [ "$configured" -eq 0 ]; then
    tbase="$(basename "$target")"
    [ "$(dirname "$target")" = "$main_phys/.claude/worktrees" ] && case "$tbase" in -*|.*|*[!A-Za-z0-9._-]*) false ;; *) true ;; esac \
      || refuse "$target is not under the default layout $main_phys/.claude/worktrees (no worktreeRoot configured)"
    default_layout=1
  else
    # a relative worktreeRoot (the init default) is resolved from the main checkout
    if [ -n "$rel" ]; then root="$main_phys/${rel%/}"; else root="$(cd "$target" && resolve_worktree_root)"; fi
    [ -n "$root" ] || refuse "worktree root cannot be resolved (set LGTMGATE_WORKTREE_ROOT or worktreeRoot in pipeline.config.json)"
    root_phys="$(cd "$root" 2>/dev/null && pwd -P || printf '%s' "$root")"
    wt_under_root "$target" "$root_phys" || refuse "$target is not under the worktree root $root_phys"
  fi
fi

branch=""
found=0
cur_match=0
locked=0
nested=""
while IFS= read -r line; do
  case "$line" in
    "worktree "*)
      cur="${line#worktree }"
      cur_phys="$(cd "$cur" 2>/dev/null && pwd -P || printf '%s' "$cur")"
      if [ "$cur_phys" != "$target" ] && ! [ "$cur_phys" -ef "$target" ] && wt_under_root "$cur_phys" "$target"; then nested="$cur"; fi
      if [ "$cur_phys" = "$target" ] || [ "$cur_phys" -ef "$target" ]; then cur_match=1; found=1; else cur_match=0; fi
      ;;
    "branch "*)
      [ "$cur_match" -eq 1 ] && branch="${line#branch refs/heads/}"
      ;;
    locked|"locked "*)
      [ "$cur_match" -eq 1 ] && locked=1
      ;;
  esac
done <<EOF_PORCELAIN
$porcelain
EOF_PORCELAIN
[ "$found" -eq 1 ] || refuse "$target is not a registered worktree"
[ -z "$nested" ] || refuse "another worktree is registered inside $target ($nested), so it is kept" "nested-worktree"
[ "$default_layout" -eq 0 ] || [ "$branch" = "worktree-$(basename "$target")" ] \
  || refuse "$target is in the default layout but its branch is not worktree-$(basename "$target")"

# Caller cwd must not be the target or inside it.
here="$(pwd -P)"
case "$here" in
  "$target"|"$target"/*) refuse "current directory is inside the worktree to remove ($here)" ;;
esac

# Class (local checks first, then one REST call for the PR state).
wt_classify "$main_phys" "$target" "$branch"
case "$WT_CLASS" in
  merged|closed-unmerged|no-pr-empty|detached-pushed) ;;
  detached) refuse "class detached: $WT_WHY" "class-detached" ;;
  in-flight) refuse "class in-flight: a pipeline run is in flight on branch $branch" "class-in-flight" ;;
  dirty) refuse "class dirty: ${WT_WHY:-worktree has uncommitted or untracked changes}" "class-dirty" ;;
  open-pr) refuse "class open-pr: the PR of branch $branch is still open" "class-open-pr" ;;
  ahead) refuse "class ahead: branch $branch has $WT_AHEAD commit(s) ahead of the base and no PR" "class-ahead" ;;
  *) refuse "class $WT_CLASS: the PR state of branch $branch could not be read" "class-$WT_CLASS" ;;
esac

# A locked worktree is never removed: refused here, before the dry-run point and before any file is restored
[ "$locked" -eq 0 ] || refuse "$target is locked (git worktree unlock it first), so it cannot be removed" "locked"

# Friction log (#633): the optional frictionLog key (a path relative to the worktree); an unchecked box line is an untreated entry.
# A configured key whose check is impossible (jq absent, a config or the log unreadable) keeps the worktree with that reason.
fl=""
for name in pipeline.config.local.json pipeline.config.json; do
  for d in "$target" "$main_phys"; do
    f="$d/.claude/$name"
    [ -e "$f" ] || continue
    [ -f "$f" ] && [ -r "$f" ] || refuse "pipeline config $f cannot be read, so the friction log cannot be checked" "friction-log"
    grep -q -F '"frictionLog"' "$f" || continue
    command -v jq >/dev/null 2>&1 || refuse "frictionLog is set in $f but jq is not installed, so the friction log cannot be checked" "friction-log"
    v="$(jq -r '.frictionLog // empty' "$f" 2>/dev/null)" || refuse "pipeline config $f cannot be parsed, so the friction log cannot be checked" "friction-log"
    if [ -n "$v" ]; then fl="$v"; break 2; fi
  done
done
if [ -n "$fl" ]; then
  case "$fl" in /*|*..*) refuse "frictionLog $fl must be a path relative to the worktree, without .." "friction-log" ;; esac
  if [ -e "$target/$fl" ]; then
    [ -f "$target/$fl" ] && [ -r "$target/$fl" ] || refuse "friction log $fl cannot be read, so it cannot be checked" "friction-log"
    entry="$(grep -m1 -E '^[[:space:]]*[-*][[:space:]]+\[ \]' "$target/$fl" 2>/dev/null)"; rc=$?
    [ "$rc" -le 1 ] || refuse "friction log $fl cannot be read, so it cannot be checked" "friction-log"
    [ -z "$entry" ] || refuse "friction log $fl has an untreated entry: $entry" "friction-log"
  fi
fi

# Live process (#633): a positive lsof answer refuses. An empty answer, an error or no lsof is no refusal: under a sandbox
# lsof cannot see the processes of others, so an empty answer proves nothing. The caller's own chain is no live process:
# this script, its descendants (lsof itself) and its ancestors (the hook, the shell that launched it) are skipped, since
# the WorktreeRemove hook and a manual call from inside the worktree run with cwd = the worktree. The exception does not
# hold for the call of scripts/lib/post-merge-cleanup.sh (LM_POST_MERGE_CALL=1): there an ancestor with its working directory
# inside is a live process (the Lead's session), and the removal is refused with the command to run again (D1).
_own_chain=" $$ "
_p=$$
while [ "${LM_POST_MERGE_CALL:-}" != 1 ] && [ -n "$_p" ] && [ "$_p" -gt 1 ] 2>/dev/null; do
  _p="$(ps -o ppid= -p "$_p" 2>/dev/null | tr -d ' ')"
  [ -n "$_p" ] && [ "$_p" -gt 1 ] 2>/dev/null && _own_chain="$_own_chain$_p "
done
_is_own() { # <pid>: in the ancestor chain, or a descendant of this script
  local q="$1" n=0
  case "$_own_chain" in *" $q "*) return 0 ;; esac
  while [ -n "$q" ] && [ "$q" -gt 1 ] 2>/dev/null && [ "$n" -lt 64 ]; do
    [ "$q" = "$$" ] && return 0
    q="$(ps -o ppid= -p "$q" 2>/dev/null | tr -d ' ')"; n=$((n + 1))
  done
  return 1
}
lsof_bin="$(command -v lsof 2>/dev/null || true)"
[ -n "$lsof_bin" ] || [ ! -x /usr/sbin/lsof ] || lsof_bin=/usr/sbin/lsof
if [ -n "$lsof_bin" ]; then
  hit=""; lpid=""; lcmd=""
  while IFS= read -r l || [ -n "$l" ]; do
    case "$l" in
      p*) lpid="${l#p}"; lcmd="" ;;
      c*) lcmd="${l#c}" ;;
      n*) p="${l#n}"
          if [ "$p" = "$target" ] || [ "${p#"$target"/}" != "$p" ]; then
            # lsof lists itself (gone by now, so its parent chain cannot be read): skipped by command name
            [ "$lcmd" = lsof ] || _is_own "$lpid" || { hit="$p"; break; }
          fi ;;
    esac
  done < <(LC_ALL=en_US.UTF-8 "$lsof_bin" -b -w -a -d cwd -Fpcn 2>/dev/null || true) # UTF-8: lsof escapes non-ASCII paths in the C locale
  [ -z "$hit" ] || refuse "a live process (pid $lpid, $lcmd) has its working directory inside the worktree (an empty lsof answer proves nothing under a sandbox)" "live-process"
fi

# dry-run of the sweep: every guard passed, nothing is changed
if [ "${CLEANUP_CHECK:-}" = 1 ]; then printf 'WOULD-REMOVE %s\n' "$target"; exit 0; fi

# regenerated files (#973): a merged worktree whose only change is a listed tracked file is restored just before the removal
if [ -n "$WT_REGEN" ]; then
  regen_paths=()
  while IFS= read -r rp; do [ -z "$rp" ] || regen_paths+=("$rp"); done <<EOF_REGEN
$WT_REGEN
EOF_REGEN
  git -C "$target" checkout -q HEAD -- "${regen_paths[@]}" || refuse "cannot restore the regenerated files of $target"
  [ -z "$(git -C "$target" status --porcelain --untracked-files=normal 2>/dev/null)" ] \
    || refuse "cannot restore the regenerated files of $target (the tree is still not clean)"
fi

# the check is not the removal: a commit or a change made since the class was read (the window of the guards above) keeps the worktree.
# Limit written: a commit made between this read and the removal itself is not seen.
head_now="$(git -C "$target" rev-parse HEAD 2>/dev/null)" || head_now=""
[ -n "$head_now" ] || refuse "HEAD of $target cannot be read now (the directory is gone or git failed), so it is kept"
[ "$head_now" = "$WT_HEAD" ] || refuse "HEAD of $target changed since it was checked, so it is kept" "changed"
st_now="$(git -C "$target" status --porcelain --untracked-files=normal 2>/dev/null; echo "rc=$?")"
[ "$st_now" = "rc=0" ] || refuse "the tree of $target changed since it was checked (or cannot be read), so it is kept" "changed"

git -C "$main_phys" worktree remove "$target" || refuse "git worktree remove failed for $target"
git -C "$main_phys" worktree prune
printf 'REMOVED %s\n' "$target"

# Branch rule: git branch -d only (never -D), only for a merged branch or one with no commit of its own; a detached worktree has no branch.
[ -n "$branch" ] || exit 0
if [ "$WT_CLASS" = merged ] || [ "$WT_AHEAD" = 0 ]; then
  if err="$(git -C "$main_phys" branch -d "$branch" 2>&1)"; then
    printf 'BRANCH-DELETED %s\n' "$branch"
  else
    printf 'BRANCH-KEPT %s (%s)\n' "$branch" "$(printf '%s' "$err" | head -n 1)"
  fi
else
  printf 'BRANCH-KEPT %s (commits ahead of the base, PR closed unmerged)\n' "$branch"
fi
exit 0
