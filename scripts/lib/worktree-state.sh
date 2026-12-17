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
# A detached worktree runs `git fetch --prune origin` once per process (it writes remote-tracking refs only, also from the read-only inventory).

_WT_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=hooks/lib-worktree-root.sh
. "$_WT_LIB_DIR/../../hooks/lib-worktree-root.sh"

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
# freshness of the files around it (#633); a file that is empty, truncated, unreadable or without a status counts for nothing;
# no readable state file, or no issue number: any file under <worktree>/.pipeline touched within
# supervision.staleMinutes (default 30).
wt_inflight() {
  local sf st mins=30 cfg v hit found=0 d
  if [ -n "$3" ]; then
    for d in "$1" "$2"; do
      sf="$d/.pipeline/issue-$3.json"
      [ -f "$sf" ] || continue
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
    hit="$(find "$2/.pipeline" -type f -mmin "-$mins" 2>/dev/null | head -1)" || hit=""
    if [ -n "$hit" ]; then return 0; fi
  fi
  return 1
}

# wt_under_root <path> <root>: rc 0 when a strict ancestor of <path> is the same directory as <root> (device and inode, so
# a symlink alias or a case variant of the root on a case-insensitive filesystem matches; at any depth). <path> itself is not under it.
wt_under_root() {
  local d
  d="$(dirname "$1")"
  while :; do
    if [ "$d" -ef "$2" ]; then return 0; fi
    case "$d" in /|.) return 1 ;; esac
    d="$(dirname "$d")"
  done
}

# wt_regen_list <main>: the regenerated basenames, one per line. Key worktreeRegenerated (a JSON array) of
# <main>/.claude/pipeline.config.local.json then pipeline.config.json, the first file that has the key wins (an empty array = none);
# no jq or no readable key: Package.resolved and codebase-index.md.
wt_regen_list() {
  local f
  if command -v jq >/dev/null 2>&1; then
    for f in "$1/.claude/pipeline.config.local.json" "$1/.claude/pipeline.config.json"; do
      [ -f "$f" ] || continue
      jq -e 'has("worktreeRegenerated")' "$f" >/dev/null 2>&1 || continue
      jq -r '.worktreeRegenerated // empty | .[]?' "$f" 2>/dev/null
      return 0
    done
  fi
  printf 'Package.resolved\ncodebase-index.md\n'
}

# wt_classify <main> <worktree> <branch>: sets WT_ISSUE WT_PR WT_TREE WT_AHEAD WT_RUN WT_CLASS WT_WHY WT_REGEN
wt_classify() {
  local main="$1" wt="$2" branch="$3" base st lines list all line code p b head remote
  WT_ISSUE=""; WT_PR="-"; WT_TREE=clean; WT_AHEAD=0; WT_RUN=no; WT_CLASS=""; WT_WHY=""; WT_REGEN=""
  export WT_ISSUE WT_PR WT_TREE WT_AHEAD WT_RUN WT_CLASS WT_WHY WT_REGEN # the results, read by the sourcing script
  if [ -n "$branch" ]; then WT_ISSUE="$(wt_issue_of "$branch")"; fi
  lines="$(git -C "$wt" status --porcelain=v1 --untracked-files=normal 2>/dev/null)"
  if [ -n "$lines" ]; then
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
    if [ "$WT_TREE" != clean ]; then WT_WHY="uncommitted or untracked changes"; return 0; fi
    if [ -z "${_WT_FETCHED:-}" ]; then
      if git -C "$main" fetch --prune --quiet origin >/dev/null 2>&1; then _WT_FETCHED=1; else _WT_FETCHED=0; fi
      export _WT_FETCHED
    fi
    if [ "$_WT_FETCHED" != 1 ]; then WT_WHY="git fetch --prune failed, so the remote branches cannot be checked"; return 0; fi
    head="$(git -C "$wt" rev-parse HEAD 2>/dev/null)" || head=""
    remote=""
    if [ -n "$head" ]; then
      remote="$(git -C "$main" for-each-ref --contains "$head" --format='%(refname)' refs/remotes/ 2>/dev/null | grep -v '/HEAD$')" || remote=""
    fi
    if [ -n "$remote" ]; then WT_CLASS=detached-pushed; else WT_WHY="HEAD $(printf '%.7s' "$head") is in no remote branch (a commit of its own)"; fi
    return 0
  fi
  if wt_inflight "$main" "$wt" "$WT_ISSUE"; then WT_RUN=yes; fi
  base="$(wt_base_ref "$main")"
  WT_AHEAD="$(git -C "$main" rev-list --count "$base..$branch" 2>/dev/null)" || WT_AHEAD="?"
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
