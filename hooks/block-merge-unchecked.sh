#!/usr/bin/env bash
# PreToolUse(Bash) — the merge gate of a session with the plugin loaded (#74, #157, #755). Enforces .claude/rules/pr-acceptance.md.
# Known limits (written in the rule, section Merge preconditions): a repository without the plugin, a merge from the web and a command
# typed by a person keep working; the hook only sees a session that has the plugin loaded.
#
# The command is read as shell words by scripts/lib/merge-command.cjs, the only reader (no regex or prefilter over the raw text): every
# merge it holds is judged (chained, in a subshell or a substitution, `-R` anywhere, the number after a flag). A pull request number,
# repository or method that is not a literal word (quoted, `$var`, glob) and a GraphQL merge are refused (`BLOCKED by merge-read gate`);
# a command that cannot be lexed, or a missing node or parser, refuses too. Wrappers are not parsed (`bash -c`, `eval`, `env`, `xargs`,
# a script that calls `gh`): a merge hidden in one is outside the guarantee. A direct merge after `cd`, `pushd` or `git -C` with no `-R`
# is refused too (the hook's own repository is not the merge's); the script path after a `cd` keeps working (the Lead's gesture).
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
# Reads, per merge found: the pull request (body, head branch, head sha) and, for an unlinked direct merge, the PR comments; a forced head
# branch with a `Closes #M` candidate adds one read of the comments of M; a bare `gh pr merge` first resolves its number with one read.
#
# Adapted for this repo: only the block delimited by <!-- acceptance:start --> ... <!-- acceptance:end --> is inspected. The PR template
# carries other `- [ ]` boxes (remoteconfig section) that must NOT block merge. A body with no acceptance section is not gated (PRs
# without an acceptance checklist), as before.
set -uo pipefail

command -v jq >/dev/null 2>&1 || { echo "BLOCKED: jq is required to inspect the PR body but is not on PATH — fail-closed (a merge that could not be checked is never silently allowed). Install jq: https://jqlang.github.io/jq/." >&2; exit 2; }

input="$(cat)"
cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null || true)"

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HOOK_DIR/../scripts/lib/acceptance-check.sh"
[ -f "$LIB" ] || LIB="${CLAUDE_PLUGIN_ROOT:-}/scripts/lib/acceptance-check.sh"
# shellcheck source=../scripts/lib/acceptance-check.sh
. "$LIB" 2>/dev/null || { echo "BLOCKED: cannot source scripts/lib/acceptance-check.sh — fail-closed." >&2; exit 2; }
REVLIB="$HOOK_DIR/../scripts/lib/review-check.sh"
[ -f "$REVLIB" ] || REVLIB="${CLAUDE_PLUGIN_ROOT:-}/scripts/lib/review-check.sh"
# shellcheck source=../scripts/lib/review-check.sh
. "$REVLIB" 2>/dev/null || { echo "BLOCKED: cannot source scripts/lib/review-check.sh — fail-closed." >&2; exit 2; }
LC="$HOOK_DIR/../scripts/lib/list-check.cjs"
[ -f "$LC" ] || LC="${CLAUDE_PLUGIN_ROOT:-}/scripts/lib/list-check.cjs"

unreadable() { # <what>
  echo "BLOCKED by merge-read gate: $1 could not be read — fail-closed (a merge that could not be checked is never allowed); see docs/consumer-reference.md (hook messages)." >&2
  exit 2
}
refused_word() { # <reason from the parser>
  echo "BLOCKED by merge-read gate: $1 — fail-closed (a merge that could not be judged is never allowed); see docs/consumer-reference.md (hook messages)." >&2
  exit 2
}

# The merge commands of the text, read as shell words by scripts/lib/merge-command.cjs (the only reader: no regex over the raw text, no
# prefilter). One line per merge: `merge <gh|api|script> <N|-> <repo|-> <selector|->`, or `refuse <reason>`.
MC="$HOOK_DIR/../scripts/lib/merge-command.cjs"
[ -f "$MC" ] || MC="${CLAUDE_PLUGIN_ROOT:-}/scripts/lib/merge-command.cjs"
command -v node >/dev/null 2>&1 || unreadable "the merge command (node is missing)"
[ -f "$MC" ] || unreadable "the merge command (scripts/lib/merge-command.cjs is missing)"
found="$(printf '%s' "$cmd" | node "$MC" 2>/dev/null)" || unreadable "the merge command"
[ -n "$found" ] || exit 0
[ -f "$LC" ] || unreadable "the link of the pull request to its issue (scripts/lib/list-check.cjs is missing)"

LT_ROOT=""
# Judge one merge: kind gh | api | script, the PR number or '-', the repository or '-', the head selector of a bare `gh pr merge` or '-'.
# Returns 0 when the merge may go on; exits 2 (ending the hook) when it may not.
check_merge() { # <kind> <prnum|-> <repo|-> <selector|->
  local kind="$1" prnum="$2" repo="$3" selector="$4"
  [ "$prnum" != - ] || prnum=""
  [ "$selector" != - ] || selector=""
  # The reads target the SAME repo as the merge (cross-repo false-block fix, #13).
  [ "$repo" != - ] && [ -n "$repo" ] || repo='{owner}/{repo}'

  # A merge with no number: the open pull request of the head branch (one read).
  local branch owner pull body head_ref head cfg prefix linked cands m
  if [ -z "$prnum" ]; then
    branch="$selector"; [ -n "$branch" ] || branch="$(git symbolic-ref --short -q HEAD 2>/dev/null || true)"
    [ -n "$branch" ] || unreadable "the pull request of the current branch (no branch)"
    owner="${repo%%/*}"
    case "$repo" in *'{'*) owner="$(git remote get-url origin 2>/dev/null | sed -E 's#^(git@[^:]+:|https?://[^/]+/|ssh://[^/]+/)##; s#/.*##' || true)" ;; esac
    prnum="$(gh api "repos/$repo/pulls?state=open&head=$owner:$branch" --jq '.[0].number' 2>/dev/null || true)"
    case "$prnum" in ''|*[!0-9]*) unreadable "the pull request of branch '$branch'" ;; esac
  fi

  # The pull request (REST): body, head branch, head sha. An empty body is an unreadable one.
  pull="$(gh api "repos/$repo/pulls/$prnum" 2>/dev/null)" || unreadable "pull request #$prnum"
  body="$(printf '%s' "$pull" | jq -r '.body // empty' 2>/dev/null)" || body=""
  head_ref="$(printf '%s' "$pull" | jq -r '.head.ref // empty' 2>/dev/null)" || head_ref=""
  head="$(printf '%s' "$pull" | jq -r '.head.sha // empty' 2>/dev/null)" || head=""
  [ -n "$body" ] || unreadable "the body of pull request #$prnum"
  [ -n "$head_ref" ] || unreadable "the head branch of pull request #$prnum"

  # The link to an issue (P-20): the canonical branch needs no read; a forced one reads the comments of each `Closes #M` candidate.
  cfg="$(git rev-parse --show-toplevel 2>/dev/null || pwd)/.claude/pipeline.config.json"
  prefix="$(jq -r 'if (.branchPrefix | type) == "string" and .branchPrefix != "" then .branchPrefix else "features/" end' "$cfg" 2>/dev/null || true)"
  [ -n "$prefix" ] || prefix="features/"
  linked="$(node "$LC" link "$head_ref" "$prefix" 2>/dev/null)" || unreadable "the link of pull request #$prnum to its issue"
  if [ "$linked" = unlinked ]; then
    cands="$(printf '%s\n' "$body" | node "$LC" refs 2>/dev/null)" || unreadable "the closing references of pull request #$prnum"
    if [ -z "$LT_ROOT" ]; then
      LT_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/bmu-link.XXXXXX")" || unreadable "a temporary directory for the link check"
      trap 'rm -rf "$LT_ROOT"' EXIT
    fi
    set -- "$head_ref" "$prefix"
    for m in $cands; do
      gh api "repos/$repo/issues/$m/comments" --paginate > "$LT_ROOT/$m.json" 2>/dev/null || unreadable "the comments of candidate issue #$m"
      set -- "$@" "$m:$LT_ROOT/$m.json"
    done
    [ "$#" -eq 2 ] || linked="$(node "$LC" link "$@" 2>/dev/null)" || unreadable "the link of pull request #$prnum to its issue"
  fi
  gate_merge "$kind" "$prnum" "$repo" "$head" "$linked" "$body"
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
        echo "BLOCKED by review-stale gate: PR #$prnum has no review marker carrying a head sha ('<!-- pipeline-review-round pr=$prnum sha=<40hex> -->'). Relaunch the review (Workflow with entryStage:\"review\" and prNumber:$prnum), then merge again; see docs/consumer-reference.md (hook messages)." >&2
        exit 2 ;;
      stale*)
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
    "merge "*) set -- $line; check_merge "$2" "$3" "$4" "$5" </dev/null ;;
  esac
done <<EOF
$found
EOF
exit 0
