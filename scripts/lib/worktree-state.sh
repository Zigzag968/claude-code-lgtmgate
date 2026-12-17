#!/usr/bin/env bash
# worktree-state.sh — sourced helper (never executed directly, never exits the caller). Bash 3.2 compatible.
#
# One classification of a pipeline worktree, shared by scripts/worktree-inventory.sh and scripts/cleanup-worktree.sh (#168).
# wt_classify sets WT_ISSUE WT_PR WT_TREE WT_AHEAD WT_RUN WT_CLASS WT_WHY WT_REGEN. First match wins:
#   detached (no branch, and dirty or HEAD in no remote branch) | in-flight | dirty | open-pr | unknown (PR lookup failed) -> never removed
#   merged | closed-unmerged | no-pr-empty (no PR, 0 commits ahead of base)            -> removable
#   detached-pushed (no branch, clean, HEAD contained in a remote-tracking branch)    -> removable (#973)
#   ahead (no PR, >= 1 commit ahead of base)                                          -> never removed
# TREE reads clean | dirty | regen. regen = every change is a tracked, modified file whose basename is in the regenerated list
# (key worktreeRegenerated, default Package.resolved and codebase-index.md); it counts as clean only for a MERGED PR (class merged,
# WT_REGEN holds the paths), otherwise the class is dirty. WT_WHY says why a detached worktree is kept.
# PR state: one REST call per worktree (no GraphQL). In flight: same convention as hooks/Stop-supervise-runs.sh.
# A detached worktree runs `git fetch --prune origin '+refs/heads/*:refs/remotes/origin/*'` once per process (explicit refspec, no tags: it writes
# remote-tracking refs only, whatever the configured refspec, also from the read-only inventory). It is kept at the slightest doubt: a git command in error, a run in flight, a git operation in progress
# (merge, cherry-pick, revert, bisect, rebase, sequencer), a commit of its HEAD reflog in no branch, tag or remote ref, a pushed branch
# that origin no longer has. The network calls (fetch, ls-remote) never prompt and are cut after a few seconds (the WorktreeRemove hook has 30 s).

_WT_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=hooks/lib-worktree-root.sh
. "$_WT_LIB_DIR/../../hooks/lib-worktree-root.sh"

_WT_FETCHED="" # never inherited: a stale value from the environment would skip the fetch
_WT_NET_SECS=10

_wt_phys() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s' "$1"; }

# wt_main_tree <path>: the main tree of the repository holding <path>
wt_main_tree() {
  git -C "$1" worktree list --porcelain 2>/dev/null | awk '/^worktree /&&!d{sub(/^worktree /,""); print; d=1}'
}

# wt_root <dir>: the physical worktree root resolved from <dir>'s repository (nothing when unresolvable)
wt_root() {
  local r
  r="$(cd "$1" 2>/dev/null && resolve_worktree_root)"
  [ -n "$r" ] || return 0
  _wt_phys "$r"
}

# wt_base_ref <main>: origin/<baseBranch> when that ref exists, else the local <baseBranch> (default main)
wt_base_ref() {
  local base=main v
  if [ -f "$1/.claude/pipeline.config.json" ] && command -v jq >/dev/null 2>&1; then
    v="$(jq -r '.baseBranch // empty' "$1/.claude/pipeline.config.json" 2>/dev/null)"
    if [ -n "$v" ]; then base="$v"; fi
  fi
  if git -C "$1" rev-parse --verify --quiet "refs/remotes/origin/$base" >/dev/null 2>&1; then
    printf 'origin/%s' "$base"
  else
    printf '%s' "$base"
  fi
}

# wt_pr_state <main> <branch>: NONE | OPEN | MERGED | CLOSED | UNKNOWN (REST, run from the main tree)
wt_pr_state() {
  local out
  out="$(cd "$1" && gh api "repos/{owner}/{repo}/pulls?state=all&head={owner}:$2&per_page=5" \
    --jq '(sort_by(.number)|last) as $p | if $p==null then "NONE" elif $p.merged_at!=null then "MERGED" elif $p.state=="open" then "OPEN" else "CLOSED" end' 2>/dev/null)" || out=""
  case "$out" in NONE|OPEN|MERGED|CLOSED) printf '%s' "$out" ;; *) printf 'UNKNOWN' ;; esac
}

# wt_issue_of <branch>: the trailing issue-<N> of a branch name (nothing otherwise)
wt_issue_of() {
  local n
  case "$1" in *issue-[0-9]*) ;; *) return 0 ;; esac
  n="${1##*issue-}"
  case "$n" in ''|*[!0-9]*) return 0 ;; esac
  printf '%s' "$n"
}

# wt_inflight <main> <worktree> <issue>: rc 0 when a run is in flight on that worktree.
# State file issue-<N>.json, read in <main>/.pipeline and in <worktree>/.pipeline: status in-progress|plan|dev|review = in flight
# (rc 0); at least one state file whose status could be read and none non-terminal = finished (rc 1) whatever its age or the
# freshness of the files around it (#633); a file that is empty, truncated or without a status counts for nothing, one that is there and cannot be read counts as a run in flight;
# no readable state file, or no issue number: any file under <worktree>/.pipeline touched within
# supervision.staleMinutes (default 30).
wt_inflight() {
  local sf st mins=30 cfg v hit found=0 d out
  if [ -n "$3" ]; then
    for d in "$1" "$2"; do
      sf="$d/.pipeline/issue-$3.json"
      [ -f "$sf" ] || continue
      [ -r "$sf" ] || return 0 # a state file that is there and cannot be read may be a run in flight: kept
      st="$(tr '\n' ' ' < "$sf" 2>/dev/null | grep -o '"status"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed -E 's/.*:[[:space:]]*"([^"]*)"/\1/')" || st=""
      case "$st" in in-progress|plan|dev|review) return 0 ;; esac
      [ -z "$st" ] || found=1
    done
    [ "$found" -eq 0 ] || return 1
  fi
  cfg="$1/.claude/pipeline.config.json"
  if [ -f "$cfg" ]; then
    v="$(grep -o '"staleMinutes"[[:space:]]*:[[:space:]]*[0-9]\+' "$cfg" 2>/dev/null | grep -o '[0-9]\+$' | head -1 || true)"
    if [ -n "${v:-}" ]; then mins="$v"; fi
  fi
  if [ -d "$2/.pipeline" ]; then
    # a find in error proves nothing about the files: it counts as a run in flight (kept), never as "no recent file"
    out="$(find "$2/.pipeline" -type f -mmin "-$mins" 2>/dev/null; echo "rc=$?")"
    case "${out##*rc=}" in 0) ;; *) return 0 ;; esac
    hit="${out%%$'\n'*}"
    case "$hit" in rc=*) hit="" ;; esac
    if [ -n "$hit" ]; then return 0; fi
  fi
  return 1
}

# wt_under_root <path> <root>: rc 0 when a strict ancestor of <path> is the same directory as <root> (device and inode, so
# a symlink alias or a case variant of the root on a case-insensitive filesystem matches; at any depth). <path> itself is not under it.
wt_under_root() {
  local d
  if [ "$2" -ef / ]; then return 1; fi # the filesystem root owns nothing (refused as before)
  d="$(dirname "$1")"
  while :; do
    if [ "$d" -ef "$2" ]; then return 0; fi
    case "$d" in /|.) return 1 ;; esac
    d="$(dirname "$d")"
  done
}

# _wt_bounded <seconds> <command> [args]: run the command with no prompt and no stdin, kill it after <seconds>; its stdout is kept
_wt_bounded() {
  local secs="$1" pid wd rc
  shift
  ( GIT_TERMINAL_PROMPT=0 exec "$@" ) </dev/null 2>/dev/null &
  pid=$!
  ( sleep "$secs"; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &
  wd=$!
  wait "$pid" 2>/dev/null; rc=$?
  kill "$wd" 2>/dev/null
  { wait "$wd"; } 2>/dev/null
  return "$rc"
}

# wt_run_state <worktree>: rc 0 and WT_WHY set when a state file <worktree>/.pipeline/issue-*.json holds a non-terminal status
wt_run_state() {
  local f st
  for f in "$1"/.pipeline/issue-*.json; do
    [ -f "$f" ] || continue
    if [ ! -r "$f" ]; then WT_WHY="a pipeline run may be in flight (${f##*/} cannot be read)"; return 0; fi
    st="$(tr '\n' ' ' < "$f" 2>/dev/null | grep -o '"status"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed -E 's/.*:[[:space:]]*"([^"]*)"/\1/')" || st=""
    case "$st" in in-progress|plan|dev|review) WT_WHY="a pipeline run is in flight (${f##*/}: status $st)"; return 0 ;; esac
  done
  return 1
}

# wt_git_op <worktree>: rc 0 and WT_WHY set when a git operation is in progress in that worktree (its own git dir)
wt_git_op() {
  local gd n
  gd="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" || { WT_WHY="the git directory cannot be read"; return 0; }
  for n in MERGE_HEAD MERGE_AUTOSTASH CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG sequencer rebase-merge rebase-apply; do
    if [ -e "$gd/$n" ]; then WT_WHY="a git operation is in progress ($n)"; return 0; fi
  done
  return 1
}

# wt_reflog_ok <worktree> [<branch>]: rc 0 when every commit of the worktree's HEAD reflog is in a branch, a tag or a remote ref (a commit seen only
# there is lost with the directory); rc 1 with WT_WHY otherwise. With a <branch>, the commits that ALSO appear in the reflog of that branch
# (an amend, a reset) were deliberately replaced on it and are ignored; a commit made while detached is not in that reflog and still refuses;
# an unreadable or absent branch reflog changes nothing (refuse); an error while filtering refuses (only grep's exit 1 means none left). Limit written: an absent reflog (core.logAllRefUpdates=false) proves nothing.
wt_reflog_ok() {
  local shas sha out reflog bshas rc gd lf
  # git log -g answers rc 0 and nothing when logs/HEAD cannot be opened: look at the file first (a present file that cannot be read is a failed read)
  gd="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" || { WT_WHY="the HEAD reflog cannot be read"; return 1; }
  lf="$gd/logs/HEAD"
  # a logs directory that is there and cannot be read or crossed hides logs/HEAD itself (the -e test below would be false)
  if [ -e "$gd/logs" ] && { [ ! -d "$gd/logs" ] || [ ! -r "$gd/logs" ] || [ ! -x "$gd/logs" ]; }; then WT_WHY="the HEAD reflog cannot be read"; return 1; fi
  if [ -e "$lf" ] && { [ ! -f "$lf" ] || [ ! -r "$lf" ]; }; then WT_WHY="the HEAD reflog cannot be read"; return 1; fi
  shas="$(git -C "$1" log -g --format=%H HEAD 2>/dev/null)" || { WT_WHY="the HEAD reflog cannot be read"; return 1; }
  # a present, non-empty reflog file that yields no commit (corrupt lines) is a failed read, never "nothing to lose"
  if [ -z "$shas" ] && [ -s "$lf" ]; then WT_WHY="the HEAD reflog cannot be read (no entry could be taken from it)"; return 1; fi
  if [ -n "${2:-}" ] && [ -n "$shas" ]; then
    if bshas="$(git -C "$1" log -g --format=%H "refs/heads/$2" 2>/dev/null)" && [ -n "$bshas" ]; then
      shas="$(printf '%s\n' "$shas" | grep -vxF -f <(printf '%s\n' "$bshas") 2>/dev/null)"; rc=$?
      # grep: 0 = commits left, 1 = none left (all replaced on the branch), anything else = the filter failed (never "none left")
      case "$rc" in
        0) ;;
        1) shas="" ;;
        *) WT_WHY="the HEAD reflog cannot be filtered against the reflog of branch $2"; return 1 ;;
      esac
    fi
  fi
  if [ -n "$shas" ]; then
    reflog=()
    while IFS= read -r sha; do reflog+=("$sha"); done <<EOF_WT_REFLOG
$shas
EOF_WT_REFLOG
    out="$(git -C "$1" rev-list -n 1 "${reflog[@]}" --not --branches --tags --remotes 2>/dev/null)" || { WT_WHY="the HEAD reflog cannot be checked"; return 1; }
    if [ -n "$out" ]; then WT_WHY="commit $(printf '%.7s' "$out") of the HEAD reflog is in no branch, tag or remote ref"; return 1; fi
  fi
  return 0
}

# wt_pushed <main> <worktree> <head>: rc 0 when <head> is in a branch that origin still has (after the fetch), rc 1 with WT_WHY otherwise.
# The branch is read in refs/remotes/origin/ only, confirmed by ls-remote, and every commit of the worktree's HEAD reflog must be in a
# branch, a tag or a remote ref (a commit seen only there is lost with the directory).
wt_pushed() {
  local main="$1" wt="$2" head="$3" cands ref name out sha found=0
  cands="$(git -C "$main" for-each-ref --contains "$head" --format='%(refname)' refs/remotes/origin/ 2>/dev/null)" || cands=""
  while IFS= read -r ref; do
    case "$ref" in ''|*/HEAD) continue ;; esac
    name="${ref#refs/remotes/origin/}"
    out="$(_wt_bounded "$_WT_NET_SECS" git -C "$main" ls-remote --heads origin "refs/heads/$name")" || continue
    sha="${out%%[[:space:]]*}"
    [ -n "$sha" ] || continue
    if git -C "$main" merge-base --is-ancestor "$head" "$sha" 2>/dev/null; then found=1; break; fi
  done <<EOF_WT_CANDS
$cands
EOF_WT_CANDS
  if [ "$found" -eq 0 ]; then WT_WHY="HEAD $(printf '%.7s' "$head") is in no remote branch (a commit of its own, or a branch origin no longer has)"; return 1; fi
  wt_reflog_ok "$wt" || return 1
  return 0
}

# wt_regen_list <main>: the regenerated basenames, one per line. Key worktreeRegenerated (a JSON array of strings) of
# <main>/.claude/pipeline.config.local.json then pipeline.config.json, the first file that holds a valid array wins (an empty array = none);
# an unreadable or unparsable file (or no jq with the key set): nothing is restored; a value that is not an array of strings: next file, then
# Package.resolved and codebase-index.md.
wt_regen_list() {
  local f out
  if command -v jq >/dev/null 2>&1; then
    for f in "$1/.claude/pipeline.config.local.json" "$1/.claude/pipeline.config.json"; do
      [ -e "$f" ] || continue
      [ -f "$f" ] && [ -r "$f" ] || return 0 # an unreadable config restores nothing
      out="$(jq -r 'if ((.worktreeRegenerated | type) == "array") and (.worktreeRegenerated | all(type == "string")) then "OK", .worktreeRegenerated[] else empty end' "$f" 2>/dev/null)" || return 0 # unparsable: nothing
      case "$out" in OK|OK$'\n'*) printf '%s\n' "$out" | sed 1d; return 0 ;; esac
    done
  else
    for f in "$1/.claude/pipeline.config.local.json" "$1/.claude/pipeline.config.json"; do
      if [ -e "$f" ] && { [ ! -r "$f" ] || grep -q -F '"worktreeRegenerated"' "$f"; }; then return 0; fi # key set but unreadable without jq: nothing
    done
  fi
  printf 'Package.resolved\ncodebase-index.md\n'
}

# wt_classify <main> <worktree> <branch>: sets WT_ISSUE WT_PR WT_TREE WT_AHEAD WT_RUN WT_CLASS WT_WHY WT_REGEN WT_HEAD
wt_classify() {
  local main="$1" wt="$2" branch="$3" base st lines list all line code p b rc n
  WT_ISSUE=""; WT_PR="-"; WT_TREE=clean; WT_AHEAD=0; WT_RUN=no; WT_CLASS=""; WT_WHY=""; WT_REGEN=""
  WT_HEAD="$(git -C "$wt" rev-parse HEAD 2>/dev/null)" || WT_HEAD=""
  export WT_ISSUE WT_PR WT_TREE WT_AHEAD WT_RUN WT_CLASS WT_WHY WT_REGEN WT_HEAD # the results, read by the sourcing script
  if [ -n "$branch" ]; then WT_ISSUE="$(wt_issue_of "$branch")"; fi
  # -z: paths are read as written (a space in a name); a git status in error is a dirty tree, never a clean one
  lines="$(git -C "$wt" status --porcelain=v1 -z --untracked-files=normal 2>/dev/null | tr '\0' '\n'; printf 'rc=%s' "${PIPESTATUS[0]}")"
  rc="${lines##*rc=}"; lines="${lines%rc=*}"; lines="${lines%$'\n'}"
  if [ "$rc" != 0 ]; then
    WT_TREE=dirty; WT_WHY="git status failed, so the tree cannot be checked"
  elif [ -n "$lines" ]; then
    WT_TREE=dirty
    list="$(wt_regen_list "$main")"; all=1; p=""
    while IFS= read -r line; do
      code="${line%"${line#??}"}"
      case "$code" in " M"|"M "|"MM") ;; *) all=0; break ;; esac
      b="${line#???}"; b="${b##*/}"
      if ! printf '%s\n' "$list" | grep -qxF -- "$b"; then all=0; break; fi
      p="$p${line#???}"$'\n'
    done <<EOF_WT_LINES
$lines
EOF_WT_LINES
    if [ "$all" -eq 1 ]; then WT_TREE=regen; WT_REGEN="${p%$'\n'}"; fi
  fi
  if [ -z "$branch" ]; then
    WT_AHEAD="-"; WT_CLASS=detached
    if [ "$WT_TREE" != clean ]; then [ -n "$WT_WHY" ] || WT_WHY="uncommitted or untracked changes"; return 0; fi
    if [ -z "$WT_HEAD" ]; then WT_WHY="HEAD cannot be read"; return 0; fi
    n="$(wt_issue_of "$(basename "$wt")")"
    # the engine writes the run state in the MAIN checkout: the number comes from the folder name; with none, any run in flight there keeps it
    if wt_run_state "$wt" || { [ -z "$n" ] && wt_run_state "$main"; } || wt_inflight "$main" "$wt" "$n"; then
      WT_RUN=yes; [ -n "$WT_WHY" ] || WT_WHY="a pipeline run is in flight (a file of .pipeline was touched lately)"; return 0
    fi
    if wt_git_op "$wt"; then return 0; fi
    if [ -z "$_WT_FETCHED" ]; then
      if _wt_bounded "$_WT_NET_SECS" git -C "$main" -c fetch.pruneTags=false -c remote.origin.pruneTags=false fetch --prune --quiet --no-tags --refmap= origin '+refs/heads/*:refs/remotes/origin/*' >/dev/null; then _WT_FETCHED=1; else _WT_FETCHED=0; fi
    fi
    if [ "$_WT_FETCHED" != 1 ]; then WT_WHY="git fetch --prune failed, so the remote branches cannot be checked"; return 0; fi
    if wt_pushed "$main" "$wt" "$WT_HEAD"; then WT_CLASS=detached-pushed; WT_WHY=""; fi
    return 0
  fi
  if wt_inflight "$main" "$wt" "$WT_ISSUE"; then WT_RUN=yes; fi
  base="$(wt_base_ref "$main")"
  WT_AHEAD="$(git -C "$main" rev-list --count "$base..refs/heads/$branch" 2>/dev/null)" || WT_AHEAD="?"
  case "$WT_AHEAD" in ''|*[!0-9]*) WT_AHEAD="?" ;; esac
  st="$(wt_pr_state "$main" "$branch")"
  case "$st" in
    NONE) WT_PR=none ;; OPEN) WT_PR=open ;; MERGED) WT_PR=merged ;; CLOSED) WT_PR=closed ;; *) WT_PR=unknown ;;
  esac
  if [ "$WT_RUN" = yes ]; then WT_CLASS=in-flight
  elif [ "$WT_TREE" = dirty ]; then WT_CLASS=dirty
  elif [ "$WT_TREE" = regen ] && [ "$st" != MERGED ]; then WT_CLASS=dirty
  else
    case "$st" in
      OPEN) WT_CLASS=open-pr ;;
      MERGED) WT_CLASS=merged ;;
      CLOSED) WT_CLASS=closed-unmerged ;;
      NONE) if [ "$WT_AHEAD" = 0 ]; then WT_CLASS=no-pr-empty; else WT_CLASS=ahead; fi ;;
      *) WT_CLASS=unknown ;;
    esac
  fi
  case "$WT_CLASS" in
    merged|closed-unmerged|no-pr-empty)
      # every removable class: a git operation in progress or a commit only in the reflog loses work with the directory
      if wt_git_op "$wt" || ! wt_reflog_ok "$wt" "$branch"; then WT_CLASS=dirty; WT_TREE=dirty; WT_REGEN=""; fi ;;
  esac
  return 0
}

# wt_each <dir>: one "path<TAB>branch" line per linked, non-main worktree of <dir>'s repository that sits under the worktree root
wt_each() {
  local root p b pp
  root="$(wt_root "$1")"
  [ -n "$root" ] || return 0
  git -C "$1" worktree list --porcelain 2>/dev/null | awk -v RS= -F'\n' '
    { p=""; b=""
      for (i = 1; i <= NF; i++) { if ($i ~ /^worktree /) p = substr($i, 10); else if ($i ~ /^branch /) b = substr($i, 19) }
      n++; if (n > 1) printf "%s\t%s\n", p, b }' | while IFS="$(printf '\t')" read -r p b; do
    [ -d "$p" ] || continue
    pp="$(_wt_phys "$p")"
    if wt_under_root "$pp" "$root"; then printf '%s\t%s\n' "$pp" "$b"; fi
  done
}
