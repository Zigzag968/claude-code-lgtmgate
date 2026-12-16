#!/usr/bin/env bash
# PreToolUse(Bash) — the merge gate of a session with the plugin loaded (#74, #157, #755). Enforces .claude/rules/pr-acceptance.md.
# Known limits (written in the rule, section Merge preconditions): a repository without the plugin, a merge from the web and a command
# typed by a person keep working; the hook only sees a session that has the plugin loaded.
#
# When node is there, the command is read as shell words by scripts/lib/merge-command.cjs, the only reader (no regex or prefilter over
# the raw text): every merge it holds is judged (chained, in a subshell or a substitution, `-R` anywhere, the number after a flag). A
# pull request number, repository or method that is not a literal word (quoted, `$var`, glob) and a GraphQL merge are refused
# (`BLOCKED by merge-read gate`); a hook input that is not JSON or a command that cannot be lexed refuses too. Wrappers are not parsed
# (`bash -c`, `eval`, `env`, `xargs`, a script that calls `gh`): a merge hidden in one is outside the guarantee. A direct merge after
# `cd`, `pushd` or `git -C` with no `-R` is refused (the hook's own repository is not the merge's). The script path after a `cd` is
# judged in the directory it moved to (a leading `cd <literal absolute path> &&`, the Lead's gesture); a directory that cannot be
# determined refuses unless the call names `-R`.
# More than 8 candidate issues in the header refuse (the candidate reads are bounded, so they cannot outrun the hook timeout).
# Limit written, without node: `gh api graphql` with `enablePullRequestAutoMerge` passes (the case patterns below do not match it),
# `GH pr merge` is not detected on a case-insensitive file system, and `*/merge*` refuses a harmless `git merge feature/merge-fix`.
# Without node (or merge-command.cjs) nothing can be parsed: the command string is cut out of the input and only a command matching
# `*lead-merge*`, `*gh*merge*` or `*/merge*` refuses; anything else, and an input in which no command is found, passes. A missing jq
# refuses a merge only.
#
# Acts on three commands: `gh pr merge [N]`, `gh api ... repos/<o>/<r>/pulls/<N>/merge` with the PUT method (a GET on that path is a read
# and passes), and an executed `scripts/lead-merge.sh <N>`. Everything is read over REST (`gh api`), never `gh pr view` and never
# GraphQL, and every read that decides is fail-closed: a body, a comments list, a pull request or a link that cannot be read refuses
# (`BLOCKED by merge-read gate`), never waves the merge through. The `--tick-from-review` / `--tick-ids` flags of lead-merge.sh get no
# exemption any more: a pull request goes through the same checks whatever flags its merge carries.
#
# A pull request LINKED to an issue (head branch `<branchPrefix>issue-<N>`, or recorded as `expectedBranchName` in the issue's frozen
# list; scripts/lib/list-check.cjs link) merges only through scripts/lead-merge.sh, which checks the verdict and the frozen list: a
# direct `gh pr merge` or `gh api` PUT is refused (`BLOCKED by merge-path gate`). On the script path the hook only refuses an acceptance
# block that is absent or ambiguous, or a human-gate box that is not ticked; open command boxes pass (the script's own checks and the
# pipeline decide them). An unlinked pull request keeps the checks of before: no open box in the acceptance block, and for a direct merge
# the latest sha-bearing review marker must name the head (#157, scripts/lib/review-check.sh).
#
# The acceptance and review-freshness refusals of an unlinked pull request apply only to a repository with a pipeline configuration (a
# .claude/pipeline.config.json on the base or default branch of the pull request; HTTP 404 on both = not adopted = no gate; any other read
# failure refuses, #768).
#
# `<branchPrefix>` is any of the prefixes of the repository the merge targets (#861, #862), read over REST from its
# .claude/pipeline.config.json, never from the working directory: the one of the base branch of the pull request when the file is there, and
# the one of the default branch (`features/` when the file is absent); the same prefixes as lm_prefixes in scripts/lib/list-gates.sh.
# One deliberate difference: with no configuration on either branch the hook links no branch by name and refuses nothing on the merge path
# (the repository does not use the pipeline), whereas scripts/lead-merge.sh keeps its `features/` default.
#
# Reads, per merge found: the pull request (body, head branch, head sha) and, for an unlinked direct merge, the PR comments; a forced head
# branch with a `Closes #M` candidate adds one read of the comments of M; a head holding `issue-<digit>` adds one read of the target config
# (always two: the base branch, then the default branch); an unlinked merge that would be refused adds the same two config reads unless
# its head already made them; a bare `gh pr merge` first resolves its number with one read.
#
# Adapted for this repo: only the block delimited by <!-- acceptance:start --> ... <!-- acceptance:end --> is inspected. The PR template
# carries other `- [ ]` boxes (remoteconfig section) that must NOT block merge. A body with no acceptance section is not gated (PRs
# without an acceptance checklist), as before.
set -uo pipefail

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

unreadable() { # <what>
  echo "BLOCKED by merge-read gate: $1 could not be read — fail-closed (a merge that could not be checked is never allowed); see docs/consumer-reference.md (hook messages)." >&2
  exit 2
}
refused_word() { # <reason from the parser>
  echo "BLOCKED by merge-read gate: $1 — fail-closed (a merge that could not be judged is never allowed); see docs/consumer-reference.md (hook messages)." >&2
  exit 2
}

input="$(cat)"
MC="$HOOK_DIR/../scripts/lib/merge-command.cjs"
[ -f "$MC" ] || MC="${CLAUDE_PLUGIN_ROOT:-}/scripts/lib/merge-command.cjs"

# The merge commands of the input, read as shell words by scripts/lib/merge-command.cjs (the only reader when node is there: no regex over
# the raw text, no prefilter). One line per merge: `merge <gh|api|script> <N|-> <repo|-> <selector|-> [<directory>]`, or `refuse <reason>`.
if command -v node >/dev/null 2>&1 && [ -f "$MC" ]; then
  found="$(printf '%s' "$input" | node "$MC" 2>/dev/null)" || unreadable "the merge command"
  [ -n "$found" ] || exit 0
else
  # Nothing can parse: cut the command string out of the input and refuse only what may be a merge (never match the raw input: its other
  # fields may hold these words).
  re='"command"[[:space:]]*:[[:space:]]*"(([^"\]|\\.)*)"'
  [[ $input =~ $re ]] || exit 0
  case "${BASH_REMATCH[1]}" in
    *lead-merge*|*gh*merge*|*/merge*)
      command -v node >/dev/null 2>&1 || unreadable "the merge command (node is missing)"
      unreadable "the merge command (scripts/lib/merge-command.cjs is missing)" ;;
  esac
  exit 0
fi

command -v jq >/dev/null 2>&1 || { echo "BLOCKED: jq is required to inspect the PR body but is not on PATH, so this merge could not be judged — fail-closed (a merge that could not be checked is never silently allowed). Install jq: https://jqlang.github.io/jq/." >&2; exit 2; }
LIB="$HOOK_DIR/../scripts/lib/acceptance-check.sh"
[ -f "$LIB" ] || LIB="${CLAUDE_PLUGIN_ROOT:-}/scripts/lib/acceptance-check.sh"
# shellcheck source=../scripts/lib/acceptance-check.sh
. "$LIB" 2>/dev/null || { echo "BLOCKED: cannot source scripts/lib/acceptance-check.sh — fail-closed." >&2; exit 2; }
REVLIB="$HOOK_DIR/../scripts/lib/review-check.sh"
[ -f "$REVLIB" ] || REVLIB="${CLAUDE_PLUGIN_ROOT:-}/scripts/lib/review-check.sh"
# shellcheck source=../scripts/lib/review-check.sh
. "$REVLIB" 2>/dev/null || { echo "BLOCKED: cannot source scripts/lib/review-check.sh — fail-closed." >&2; exit 2; }
LISTLIB="$HOOK_DIR/../scripts/lib/list-gates.sh"
[ -f "$LISTLIB" ] || LISTLIB="${CLAUDE_PLUGIN_ROOT:-}/scripts/lib/list-gates.sh"
# shellcheck source=../scripts/lib/list-gates.sh
. "$LISTLIB" 2>/dev/null || { echo "BLOCKED: cannot source scripts/lib/list-gates.sh — fail-closed." >&2; exit 2; }
LC="$HOOK_DIR/../scripts/lib/list-check.cjs"
[ -f "$LC" ] || LC="${CLAUDE_PLUGIN_ROOT:-}/scripts/lib/list-check.cjs"
[ -f "$LC" ] || unreadable "the link of the pull request to its issue (scripts/lib/list-check.cjs is missing)"

SESSION_DIRECTORY="$PWD"
LT_ROOT=""
# The branch prefixes of the repository the merge targets (#861, #862), never of the working directory: its .claude/pipeline.config.json
# over REST. One prefix per line, the same prefixes as lm_prefixes in scripts/lib/list-gates.sh: the one of the base branch of the pull
# request when the file is there (a 404 skips it), then the one of the default branch (`features/` when the file is absent). A file that sets
# no branchPrefix gives `features/`. 1 when a read fails or a config is not one JSON object (the script reads such a config as `{}`: the
# hook stays stricter, fail-closed). With no configuration on either branch (both reads 404) it prints nothing and returns 0: the hook links no
# branch by name there (the repository does not use the pipeline); lm_prefixes keeps `features/` (the script is called explicitly).
target_prefix() { # <repo> <base ref, URI-encoded> <stderr file>
  local query text seen=0
  for query in "?ref=$2" ""; do
    if text="$(gh api "repos/$1/contents/.claude/pipeline.config.json$query" -H 'Accept: application/vnd.github.raw' 2>"$3")"; then
      text="$(printf '%s' "$text" | jq -rs 'if length == 1 and (.[0] | type) == "object" then .[0].branchPrefix | if type == "string" and . != "" then . else "features/" end else empty end' 2>/dev/null)" || return 1
      [ -n "$text" ] || return 1
      seen=1
      printf '%s\n' "$text"
    else
      grep -qF '(HTTP 404)' "$3" || return 1
      [ -n "$query" ] || [ "$seen" = 0 ] || printf 'features/\n'
    fi
  done
  return 0
}
# Judge one merge: kind gh | api | script, the PR number or '-', the repository or '-', the head selector of a bare `gh pr merge` or '-'.
# The directory is the one of the `cd` before the script call: the merge is judged from there. Returns 0 when the merge may go on; exits 2
# (ending the hook) when it may not.
check_merge() { # <kind> <prnum|-> <repo|-> <selector|-> [<directory>]
  local kind="$1" prnum="$2" repo="$3" selector="$4" directory="${5:-}" where=""
  [ "$prnum" != - ] || prnum=""
  [ "$selector" != - ] || selector=""
  cd -- "$SESSION_DIRECTORY" || unreadable "the directory of the session"
  if [ -n "$directory" ]; then
    cd -- "$directory" 2>/dev/null || refused_word "the directory $directory named by the cd before scripts/lead-merge.sh cannot be determined (not a directory)"
    where=" (repository of $directory, the directory of the cd before scripts/lead-merge.sh)"
  fi
  # The reads target the SAME repo as the merge (cross-repo false-block fix, #13); the script reads `repo` of its directory's config first.
  if [ "$kind" = script ] && [ "$repo" = - ]; then repo="$(jq -r '.repo // empty' .claude/pipeline.config.json 2>/dev/null || true)"; fi
  [ "$repo" != - ] && [ -n "$repo" ] || repo='{owner}/{repo}'

  # A merge with no number: the open pull request of the head branch (one read).
  local branch owner pull body head_ref head base_ref prefix prefixes p linked cands m candidate_rc
  if [ -z "$prnum" ]; then
    branch="$selector"; [ -n "$branch" ] || branch="$(git symbolic-ref --short -q HEAD 2>/dev/null || true)"
    [ -n "$branch" ] || unreadable "the pull request of the current branch (no branch)"
    owner="${repo%%/*}"
    case "$repo" in *'{'*) owner="$(git remote get-url origin 2>/dev/null | sed -E 's#^(git@[^:]+:|https?://[^/]+/|ssh://[^/]+/)##; s#/.*##' || true)" ;; esac
    prnum="$(gh api "repos/$repo/pulls?state=open&head=$owner:$branch" --jq '.[0].number' 2>/dev/null || true)"
    case "$prnum" in ''|*[!0-9]*) unreadable "the pull request of branch '$branch'" ;; esac
  fi

  # The pull request (REST): body, head branch, head sha. An empty body is an unreadable one.
  pull="$(gh api "repos/$repo/pulls/$prnum" 2>/dev/null)" || unreadable "pull request #$prnum$where"
  body="$(printf '%s' "$pull" | jq -r '.body // empty' 2>/dev/null)" || body=""
  head_ref="$(printf '%s' "$pull" | jq -r '.head.ref // empty' 2>/dev/null)" || head_ref=""
  head="$(printf '%s' "$pull" | jq -r '.head.sha // empty' 2>/dev/null)" || head=""
  [ -n "$body" ] || unreadable "the body of pull request #$prnum"
  [ -n "$head_ref" ] || unreadable "the head branch of pull request #$prnum"
  GM_PULL="$pull"; GM_READ=0; GM_PREFIXES=""

  # The link to an issue (P-20): a head holding `issue-<digit>` reads the target config (the same prefixes as lm_prefixes in
  # scripts/lib/list-gates.sh; with no configuration on either branch nothing links by name); a forced one reads the comments of each candidate of the body header
  # (`Closes`, `Refs`, `see`), skipping a number that does not exist as the merge script does (lm_candidate_comments).
  if [ -z "$LT_ROOT" ]; then
    LT_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/bmu-link.XXXXXX")" || unreadable "a temporary directory for the link check"
    trap 'rm -rf "$LT_ROOT"' EXIT
  fi
  prefix=""; prefixes=""
  case "$head_ref" in
    *issue-[1-9]*) # only such a head can be `<prefix>issue-<N>`, whatever the prefix
      base_ref="$(printf '%s' "$pull" | jq -r '.base.ref // empty | @uri' 2>/dev/null)" || base_ref=""
      [ -n "$base_ref" ] || unreadable "the base branch of pull request #$prnum"
      prefixes="$(target_prefix "$repo" "$base_ref" "$LT_ROOT/config.err")" || unreadable "the branch prefix of the repository of pull request #$prnum$where"
      GM_READ=1; GM_PREFIXES="$prefixes"
      prefix="${prefixes%%$'\n'*}" ;;
  esac
  linked=unlinked
  if [ -z "$prefixes" ]; then
    linked="$(node "$LC" link "$head_ref" "" 2>/dev/null)" || unreadable "the link of pull request #$prnum to its issue"
  else
    while IFS= read -r p; do
      linked="$(node "$LC" link "$head_ref" "$p" 2>/dev/null)" || unreadable "the link of pull request #$prnum to its issue"
      [ "$linked" = unlinked ] || break
    done <<EOF
$prefixes
EOF
  fi
  if [ "$linked" = unlinked ]; then
    cands="$(printf '%s\n' "$body" | node "$LC" refs 2>/dev/null)" || unreadable "the closing references of pull request #$prnum"
    set -- $cands
    [ "$#" -le 8 ] || unreadable "the closing references of pull request #$prnum (more than 8 candidate issues: their reads could outrun the hook timeout)"
    set -- "$head_ref" "$prefix"
    for m in $cands; do
      candidate_rc=0; lm_candidate_comments "$repo" "$m" "$LT_ROOT/$m.json" 2>/dev/null || candidate_rc=$?
      case "$candidate_rc" in
        0) set -- "$@" "$m:$LT_ROOT/$m.json" ;;
        1) ;;
        *) unreadable "the comments of candidate issue #$m" ;;
      esac
    done
    [ "$#" -eq 2 ] || linked="$(node "$LC" link "$@" 2>/dev/null)" || unreadable "the link of pull request #$prnum to its issue"
  fi
  gate_merge "$kind" "$prnum" "$repo" "$head" "$linked" "$body"
}

# Adoption (#768): the acceptance and review-freshness gates apply only to a repository with a pipeline configuration. Returns 0 when the
# repository is NOT adopted (no .claude/pipeline.config.json on the base or default branch of the pull request: both reads 404), 1 when it is.
# The read is lazy (only where a gate is about to refuse) and reuses the one a head holding `issue-<digit>` already made. Any other read
# error, or a config that is not one JSON object, exits 2 (fail-closed, target_prefix).
not_adopted() { # <repo> <prnum>
  local base
  if [ "$GM_READ" != 1 ]; then
    base="$(printf '%s' "$GM_PULL" | jq -r '.base.ref // empty | @uri' 2>/dev/null)" || base=""
    [ -n "$base" ] || unreadable "the base branch of pull request #$2"
    GM_PREFIXES="$(target_prefix "$1" "$base" "$LT_ROOT/config.err")" || unreadable "the pipeline configuration of the repository of pull request #$2"
    GM_READ=1
  fi
  [ -z "$GM_PREFIXES" ]
}

# The gates of one merge, once its pull request and link are known: the merge path of a linked pull request, then the acceptance block
# and the review freshness of an unlinked one. Returns 0 to let the merge go on; exits 2 otherwise.
gate_merge() { # <kind> <prnum> <repo> <head sha> <linked|unlinked> <body>
  local kind="$1" prnum="$2" repo="$3" head="$4" linked="$5" body="$6" issue block gates comments state
  if [ "$linked" != unlinked ]; then
    issue="${linked#linked }"
    if [ "$kind" != script ]; then
      echo "BLOCKED by merge-path gate: pull request #$prnum is linked to issue #$issue and must merge through scripts/lead-merge.sh $prnum (a direct gh merge skips the verdict and frozen-list checks); see docs/consumer-reference.md (hook messages)." >&2
      exit 2
    fi
    block="$(printf '%s\n' "$body" | acceptance_extract_block 2>/dev/null)" || {
      echo "BLOCKED by pr-acceptance gate: the acceptance block of linked pull request #$prnum is absent or ambiguous; see docs/consumer-reference.md (hook messages)." >&2
      exit 2
    }
    if ! gates="$(printf '%s\n' "$block" | node "$LC" gates 2>/dev/null)"; then
      if [ -n "$gates" ]; then
        echo "BLOCKED by pr-acceptance gate: human gate ac:$(printf '%s' "$gates" | tr '\n' ' ' | sed 's/ $//; s/ /, ac:/g') of linked pull request #$prnum is not ticked; a person ticks it in the PR description, section Acceptance checklist; see docs/consumer-reference.md (hook messages)." >&2
      else
        unreadable "the human gates of pull request #$prnum"
      fi
      exit 2
    fi
    return 0
  fi

  # Unlinked: no acceptance section in the body -> nothing to gate, as before.
  printf '%s' "$body" | acceptance_has_markers || return 0

  # Refuse merge only if an unchecked box remains INSIDE the acceptance block.
  if ! printf '%s' "$body" | acceptance_check_body 2>/dev/null; then
    if not_adopted "$repo" "$prnum"; then return 0; fi
    echo "BLOCKED by pr-acceptance gate: the PR acceptance checklist still has unchecked items (- [ ])." >&2
    echo "Morgan must verify + tick every box (with proof) before merge — see .claude/rules/pr-acceptance.md; see docs/consumer-reference.md (hook messages)." >&2
    exit 2
  fi

  # Review freshness (#157), a direct merge only: `lead-merge.sh` runs the same check itself (and tolerates its own bump/merge commits on a
  # re-run). The latest sha-bearing review marker must name the PR head. The head and the comments must be readable (fail-closed).
  if [ "$kind" != script ]; then
    [ -n "$head" ] || unreadable "the head sha of pull request #$prnum"
    comments="$(gh api "repos/$repo/issues/$prnum/comments" --paginate 2>/dev/null)" || unreadable "the review comments of pull request #$prnum"
    [ -n "$comments" ] || unreadable "the review comments of pull request #$prnum"
    state="$(printf '%s' "$comments" | review_fresh_state "$prnum" "$head" 2>/dev/null)" || unreadable "the review comments of pull request #$prnum (not parseable)"
    case "$state" in
      none)
        if not_adopted "$repo" "$prnum"; then return 0; fi
        echo "BLOCKED by review-stale gate: PR #$prnum has no review marker carrying a head sha ('<!-- pipeline-review-round pr=$prnum sha=<40hex> -->'). Relaunch the review (Workflow with entryStage:\"review\" and prNumber:$prnum), then merge again; see docs/consumer-reference.md (hook messages)." >&2
        exit 2 ;;
      stale*)
        if not_adopted "$repo" "$prnum"; then return 0; fi
        echo "BLOCKED by review-stale gate: PR #$prnum was last reviewed on ${state#stale } but its head is $head. Relaunch the review (Workflow with entryStage:\"review\" and prNumber:$prnum), then merge again; see docs/consumer-reference.md (hook messages)." >&2
        exit 2 ;;
    esac
  fi
  return 0
}

# Every merge the command holds must pass; a refusal ends the hook (exit 2) at the first merge that fails.
while IFS= read -r line; do
  case "$line" in
    "refuse "*) refused_word "${line#refuse }" ;;
    "merge "*)
      # Split by expansion, not `read`: the last field, a directory, may hold spaces and keeps its trailing blanks.
      rest="${line#merge }"; kind="${rest%% *}"; rest="${rest#* }"; prnum="${rest%% *}"; rest="${rest#* }"
      repo="${rest%% *}"; selector=""; directory=""
      case "$rest" in *" "*) rest="${rest#* }"; selector="${rest%% *}"; case "$rest" in *" "*) directory="${rest#* }" ;; esac ;; esac
      check_merge "$kind" "$prnum" "$repo" "$selector" "$directory" </dev/null ;;
  esac
done <<EOF
$found
EOF
exit 0
