#!/usr/bin/env bash
# Merge gate 1a2 of scripts/lead-merge.sh (#755, P-10/P-12/P-20/P-26): the verdict on the head and the frozen acceptance list.
# Sourced by it. bash 3.2 safe. Defines functions only; no side effect on source.
#   lm_gate_list <tmp dir> <pr body> [gates-open]   needs $tmp/comments.json (the PR comments read by step 1a), the globals PR, REPO, SCRIPT_DIR
#                                      and die(), acceptance_extract_block and review_verdict_state from the libs.
#     1. verdict (every PR): the latest sha-bearing review marker must read LGTM (scripts/lib/review-check.sh review_verdict_state);
#        the tick state of the body never enters.
#     2. link (P-20, scripts/lib/list-check.cjs link): the head branch is `<branchPrefix>issue-<N>`, or a candidate issue M (a closing,
#        `Refs #M` or `see #M` reference of the body header) whose latest frozen list records this head branch. A candidate number that
#        does not exist (HTTP 404) is skipped; any other read error refuses. Unlinked: nothing more, the PR merges as before.
#     3. linked: the list of the issue must be published, the highest version unique, unedited, not newer than the last LGTM,
#        conforming (the engine's plan-check refusals, run by list-check.cjs), and every human-gate box ticked in the body with the
#        id and text of the list. An `exception:` line changes none of this (P-26). Any read error refuses (fail-closed).
# With `gates-open` (scripts/ready-replay.sh, #822: only human gates remain open in the body) the verdict and the human-gate ticks are
# not checked; the date of the latest review marker still bounds the list.
# With `hollow-only` (scripts/ready-replay.sh --hollow-only, #1001: before the first review, so no LGTM exists) it stops after the link and
# the read of the issue comments: no verdict, no list verification. The caller reads the list itself (list-check.cjs list).
# It sets the global LM_ISSUE (the linked issue, '' when unlinked). The branch prefixes are lm_prefixes (#756, #862); r2Scope is read from origin/$LM_DEFAULT.
# All reads are REST (`gh api`), never `gh pr view`/GraphQL. Each refusal prints one `FAIL: list-check:` line.

lm_list_fail() { echo "${LM_PREFIX:-lead-merge}: FAIL: list-check: $1; see docs/consumer-reference.md (merge-list refusals)" >&2; }
lm_list_refuse() { lm_list_fail "$1"; die "PR #$PR refused by the list check; nothing bumped, nothing merged"; }

# lm_config_value <ref> <python expression over the dict cfg, printing a value>: that ref's copy of the config (never the PR's own copy)
lm_config_value() {
  git show "$1:.claude/pipeline.config.json" 2>/dev/null | python3 -c '
import json, sys
try:
    cfg = json.load(sys.stdin)
except ValueError:
    cfg = {}
if not isinstance(cfg, dict):
    cfg = {}
'"$2" 2>/dev/null || true
}

# lm_prefixes: the branch prefixes that link a head `<P>issue-<N>` to issue N (#862), one per line; the merge hook reads the same ones
# (target_prefix in hooks/block-merge-unchecked.sh). A head links when it is `<P>issue-N` for any P of the set:
#   - the `branchPrefix` of origin/$LM_BASE (the base branch of the pull request) when .claude/pipeline.config.json exists there;
#   - the `branchPrefix` of origin/$LM_DEFAULT, always (`features/` when that file is absent);
#   - `features/` for a `branchPrefix` that is unset, empty or not a string.
# With no configuration on either branch, `features/` is kept as the default here (the script is called explicitly), whereas the hook links
# nothing (target_prefix in hooks/block-merge-unchecked.sh).
# A malformed config reads as `{}` here (`features/`); the hook refuses it instead (stricter, fail-closed).
lm_prefixes() {
  local expr='print(cfg.get("branchPrefix") if isinstance(cfg.get("branchPrefix"), str) and cfg.get("branchPrefix") else "features/")' v
  if [ -n "${LM_BASE:-}" ] && git cat-file -e "origin/$LM_BASE:.claude/pipeline.config.json" 2>/dev/null; then
    v="$(lm_config_value "origin/$LM_BASE" "$expr")"; printf '%s\n' "${v:-features/}"
  fi
  v="$(lm_config_value "origin/$LM_DEFAULT" "$expr")"; printf '%s\n' "${v:-features/}"
}

# lm_candidate_comments <repo> <issue> <out-file>: the one reader of a candidate issue's comments (this gate and the merge hook).
# 0 read into <out-file>; 1 no such issue (`(HTTP 404)` on gh's stderr, kept in <out-file>.err); 2 any other failure, stderr passed on.
lm_candidate_comments() {
  if gh api "repos/$1/issues/$2/comments" --paginate > "$3" 2> "$3.err"; then return 0; fi
  if grep -qF '(HTTP 404)' "$3.err"; then return 1; fi
  cat "$3.err" >&2
  return 2
}

lm_gate_list() {
  local tmp="$1" body="$2" gates_open="${3:-}" lc="$SCRIPT_DIR/lib/list-check.cjs" state verdict lgtm_at prefix prefixes p head_ref cands m out rc issue refusals r2 found
  export LM_ISSUE=""
  command -v node >/dev/null 2>&1 || lm_list_refuse "node is missing, so the list check cannot run"
  [ -f "$lc" ] || lm_list_refuse "$lc is missing"
  state="$(review_verdict_state "$PR" < "$tmp/comments.json")" || lm_list_refuse "the comments of PR #$PR cannot be parsed"
  verdict="${state%% *}"
  [ -n "$gates_open" ] || [ "$verdict" = lgtm ] || lm_list_refuse "the latest review verdict of PR #$PR is '$verdict', not LGTM"
  set -- $state; lgtm_at="${3:-}"
  prefixes="$(lm_prefixes)"; prefix="${prefixes%%$'\n'*}"
  head_ref="$(gh api "repos/$REPO/pulls/$PR" --jq .head.ref)" || lm_list_refuse "the head branch of PR #$PR cannot be read"
  [ -n "$head_ref" ] || lm_list_refuse "the head branch of PR #$PR is empty"
  out=unlinked
  while IFS= read -r p; do
    out="$(node "$lc" link "$head_ref" "$p")" || lm_list_refuse "the link of PR #$PR to an issue cannot be decided (list-check failed)"
    [ "$out" = unlinked ] || break
  done <<EOF
$prefixes
EOF
  if [ "$out" = unlinked ]; then
    cands="$(printf '%s\n' "$body" | node "$lc" refs)" || lm_list_refuse "the issue references of PR #$PR cannot be read"
    set -- "$head_ref" "$prefix"
    for m in $cands; do
      found=0; lm_candidate_comments "$REPO" "$m" "$tmp/issue-$m.json" || found=$?
      case "$found" in
        0) set -- "$@" "$m:$tmp/issue-$m.json" ;;
        1) ;;
        *) lm_list_refuse "the comments of candidate issue #$m cannot be read, so the link of PR #$PR cannot be decided" ;;
      esac
    done
    out="$(node "$lc" link "$@")" || lm_list_refuse "the link of PR #$PR to an issue cannot be decided (list-check failed)"
  fi
  [ "$out" != unlinked ] || return 0
  issue="${out#linked }"
  LM_ISSUE="$issue"
  if [ ! -f "$tmp/issue-$issue.json" ]; then
    gh api "repos/$REPO/issues/$issue/comments" --paginate > "$tmp/issue-$issue.json" || lm_list_refuse "the comments of issue #$issue cannot be read (a linked PR needs its frozen list)"
  fi
  [ "$gates_open" != hollow-only ] || return 0 # #1001: the hollow check before the review reads the list as published; no LGTM exists yet to bound it
  printf '%s\n' "$body" | acceptance_extract_block > "$tmp/block.txt" || lm_list_refuse "the acceptance block of PR #$PR cannot be read"
  r2="$(lm_config_value "origin/$LM_DEFAULT" 'print(json.dumps(cfg.get("r2Scope")))')"; [ -n "$r2" ] || r2=null
  rc=0; refusals="$(node "$lc" verify "$issue" "$tmp/issue-$issue.json" "$lgtm_at" "$tmp/block.txt" "$r2" "$gates_open")" || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) while IFS= read -r m; do lm_list_fail "$m"; done <<EOF
$refusals
EOF
       die "PR #$PR is linked to issue #$issue and its frozen list does not hold; nothing bumped, nothing merged" ;;
    *) lm_list_refuse "the list check of issue #$issue could not run (list-check exit $rc)" ;;
  esac
}
