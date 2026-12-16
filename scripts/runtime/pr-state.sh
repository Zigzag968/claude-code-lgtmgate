#!/usr/bin/env bash
# pr-state.sh — the review-phase PR-state reads of the engine, as ONE script (E2.5, #84).
#
# Run through probe-run.cjs (--parser pr-state, --no-reuse: live state): the script EXECUTES the reads,
# an LLM only copies the PROBE line, a hook attests it. Always exits 0 and prints exactly ONE compact
# JSON line on stdout (nothing else on stdout, stderr silenced). A read that fails is reported as null,
# never as an error. Writes nothing to the PR or the issues; --mint-nonce writes the local nonce file and attempts one
# empty record file (the forgeable test).
#
# Usage:
#   bash pr-state.sh --pr N [--worktree DIR] [--repo OWNER/REPO] [--since ISO] [--mint-nonce 1] [--nonce HEX]
#
# -> {"now":"<ISO>","headRefName":..,"headRefOid":..,"bodyDigest":"<12 hex>","acceptanceChecked":[N,..]|null,"acceptanceOpen":N|null,
#     "decisionLog":["- round N — ..",..]|null,"mergeable":..,"mergeStateStatus":..,"lastCommitDate":..,"commitCount":N,"ciState":"green|failing|pending|none"|null,"ciChecks":{"<check name>":"green|failing|pending"}|null,"reviewCommentIds":["<id>",..],"reviewMarker":"none"|"<40 hex>"|null,"files":["<path>",..]|null,
#     "openIssues":[{"number":N,"createdAt":..,"url":..}]|null,"openIssuesTruncated":false}
# "now" comes from `date -u` HERE: the workflow script itself may not read the wall clock (harness ban on
# argless new Date(), claude-agent-pipeline#144/#135), and no LLM interprets it any more (incident #14).
# acceptanceChecked (#183): the ids of the acceptance boxes ticked in the body (scripts/runtime/pr-body-splice.cjs, op checked: the
# same fence-aware block reader the tick uses); null when the body or node could not be read. The engine reads it for the
# human-gate boxes only: a gate is settled iff its id is listed here (a person ticked it); any other box needs a proof of the round.
# acceptanceOpen (#405): the number of open `- [ ]` boxes in the acceptance block of the same body (scripts/runtime/pr-body-splice.cjs, op open:
# boxes without an id included, ticked boxes and fenced examples not); null when the body or node could not be read.
# ciState (#184): the state of EVERY check on the PR head, read from the statusCheckRollup of the same `gh pr view` call (no new
# call, no new flag). Per entry: a StatusContext reads its `state`, a CheckRun its `conclusion` once `status` is COMPLETED, else
# PENDING. Only the LATEST entry per check counts (the rollup keeps superseded runs, `gh pr checks` drops them): per (CheckRun name,
# workflowName) the greatest startedAt, an entry with none (or the zero date of a queued run) being the newest attempt; a
# StatusContext per context by createdAt, else the last occurrence. Any value outside SUCCESS/NEUTRAL/SKIPPED/PENDING/EXPECTED -> "failing"; else a PENDING/EXPECTED one -> "pending";
# else "green". No check on the head -> "none"; the rollup absent (gh failed) -> null. The engine's ready gate reads it.
# The commit status `lgtmgate/proof-replay` (a replay record, #821) is not a CI check: it is dropped from ciState and ciChecks.
# ciChecks (#184): the same per-entry classification kept PER CHECK, {"<name>": "green|failing|pending"} (CheckRun .name,
# StatusContext .context; SKIPPED/NEUTRAL are green; one name under two workflows: the worst of the two latest entries). {} when the head has no
# check, null when the rollup is absent. The engine reads it to judge only the checks the repo's config.ciChecks names (an
# optional check, CodeQL for one, must not hold the ready gate); the command line stays the same, so no recorded cmd= changes.
# reviewMarker (#965): the sha of the LATEST sha-bearing `<!-- pipeline-review-round pr=N sha=<40 hex> -->` marker comment on the PR, read from the
# `comments` of the same `gh pr view` call by scripts/lib/review-check.sh review_verdict_state (the reader the replay and the merge script use; no new
# call, the command line is unchanged): "none" when no comment carries that marker, null when it could not be read (gh, jq, python3 or the
# reader failed, or the sha is not 40 lowercase hex). The engine escalates an LGTM whose marker is absent, on another head or unreadable.
# files (#229): the repo-relative paths the PR changes, from the `files` field of the same `gh pr view` call (no new call, the command
# line is unchanged). gh caps that field at 100 entries, so a list of 100 or more may be truncated and is reported null (the engine
# then keeps its previous behaviour); null too when gh failed. The engine cross-checks a reviewer's committedInPr claim against it.
# decisionLog (#164): the round lines (`- round ...`, trimmed) of the real decision-log block of the body (scripts/runtime/pr-body-splice.cjs,
# op entries); [] when the body holds no block; null when the body or node could not be read. The engine seeds its log from it,
# so a relaunch at entryStage review keeps the rounds of the earlier runs in the ONE block.
# bodyFirstLine, bodyHasAcceptance, strayFiles (#786, #789), emitted from data already read (no new gh call, the command line is unchanged):
# bodyFirstLine: the first line of the body, CR stripped; null when no body was read. bodyHasAcceptance: true when both
# `<!-- acceptance:start -->` and `<!-- acceptance:end -->` occur in the body, false when the body was read and they do not, null when unread.
# strayFiles: only with --worktree, the paths `git status --porcelain --untracked-files=all` lists outside `.pipeline/` (`[]` clean; null when
# git fails or the directory is no work tree); it is read with no --pr too. Without --worktree the key is absent.
# openIssues is read only with --since (open issues created at or after ISO). The scan keeps its
# server-side `created:>=` bound; REVIEWER_WINDOW_SCAN_SAFETY_LIMIT is a belt-and-suspenders ceiling:
# a result of exactly that many issues is the truncation signal -> openIssues null, openIssuesTruncated
# true (lgtmgate#18).
# review attestation (#631), keys present only with their flag (every other output stays byte-identical):
# --mint-nonce 1 (needs --worktree) writes 16 lowercase hex to <worktree>/.pipeline/review-nonce and adds
#   "nonce":"<hex>" and "forgeable":true|false (a real attempt to create the window's empty record file in an lgtmgate-* directory
#   of <plugins root>/data, plugins root = $CLAUDE_CODE_PLUGIN_CACHE_DIR or ~/.claude/plugins: true when the probe's own sandboxed
#   process could write it; it cannot see an unsandboxed retry, #636).
# --nonce HEX (16 lowercase hex, else reviewKeys []) adds "reviewKeys":[distinct 16-hex keys] read from review-attest-HEX.jsonl in each
#   lgtmgate-* directory (null when jq fails). The record path is resolved here and nowhere else.
# Requires jq, gh and node (acceptanceChecked). bash 3.2 compatible. Never uses rm.

REVIEWER_WINDOW_SCAN_SAFETY_LIMIT=1000
SD="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"
# review_verdict_state (#965); a source failure leaves the function undefined and reviewMarker reads null.
. "$SD/../lib/review-check.sh" 2>/dev/null || true

PR=""; WORKTREE=""; REPO=""; SINCE=""; MINT=""; NONCE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --pr) PR="${2:-}" ;;
    --worktree) WORKTREE="${2:-}" ;;
    --repo) REPO="${2:-}" ;;
    --since) SINCE="${2:-}" ;;
    --mint-nonce) MINT="${2:-}" ;;
    --nonce) NONCE="${2:-}" ;;
    *) ;;
  esac
  [ $# -ge 2 ] && shift 2 || shift
done

# acceptanceOpen (#405): the count printed by pr-body-splice.cjs op open, digits only, else null.
open_boxes_json() {
  local opened
  if opened="$(printf '%s' "$1" | node "$SD/pr-body-splice.cjs" open - 2>/dev/null)"; then
    case "$opened" in
      ''|*[!0-9]*) ;;
      *) printf '%s' "$opened"; return ;;
    esac
  fi
  printf null
}

# review attestation (#631): the lgtmgate-* plugin data directories under the plugins root.
plugin_data_dirs() {
  local root="${CLAUDE_CODE_PLUGIN_CACHE_DIR:-}" d
  [ -n "$root" ] || { [ -n "${HOME:-}" ] && root="$HOME/.claude/plugins"; }
  [ -n "$root" ] || return 0
  for d in "$root"/data/lgtmgate-*; do
    [ -d "$d" ] && printf '%s\n' "$d"
  done
  return 0
}

mint_nonce() {
  local n
  n="$(od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
  case "$n" in ''|*[!0-9a-f]*) return 1 ;; esac
  [ ${#n} -eq 16 ] || return 1
  mkdir -p "$WORKTREE/.pipeline" 2>/dev/null || return 1
  printf '%s\n' "$n" > "$WORKTREE/.pipeline/review-nonce" 2>/dev/null || return 1
  printf '%s' "$n"
}

# a real write attempt (an empty file named for the window's nonce), never [ -w ]: mode bits do not show a sandbox.
record_writable() {
  local d
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    { : >> "$d/review-attest-$1.jsonl"; } 2>/dev/null && return 0
  done <<EOF
$(plugin_data_dirs)
EOF
  return 1
}

review_keys_json() {
  local d
  case "$1" in *[!0-9a-f]*) printf '{"reviewKeys":[]}'; return ;; esac
  [ ${#1} -eq 16 ] || { printf '{"reviewKeys":[]}'; return; }
  { while IFS= read -r d; do
      [ -n "$d" ] && [ -f "$d/review-attest-$1.jsonl" ] && cat "$d/review-attest-$1.jsonl" 2>/dev/null
    done <<EOF
$(plugin_data_dirs)
EOF
  } | jq -Rsc --arg n "$1" '{reviewKeys: ([split("\n")[] | fromjson? | select(type == "object" and .nonce == $n and (.key | type == "string" and test("^[0-9a-f]{16}$"))) | .key] | unique)}' 2>/dev/null || printf '{"reviewKeys":null}'
}

review_extra_json() {
  local n
  if [ "$MINT" = "1" ] && [ -n "$WORKTREE" ]; then
    n="$(mint_nonce)" || { printf '{}'; return; }
    if record_writable "$n"; then printf '{"nonce":"%s","forgeable":true}' "$n"; else printf '{"nonce":"%s","forgeable":false}' "$n"; fi
  elif [ -n "$NONCE" ]; then
    review_keys_json "$NONCE"
  else
    printf '{}'
  fi
}

# reviewMarker (#965): the sha of the latest sha-bearing review marker of the PR in the `gh pr view` JSON ($1) as a JSON value:
# "none" (no such comment), "<40 lowercase hex>", or null (any read failure, a sha that is not 40 lowercase hex).
review_marker_json() {
  local comments out sha
  comments="$(printf '%s' "$1" | jq -c '.comments // empty' 2>/dev/null)" && [ -n "$comments" ] || { printf null; return; }
  out="$(printf '%s' "$comments" | review_verdict_state "$PR" 2>/dev/null)" || { printf null; return; }
  [ "$out" = "none" ] && { printf '"none"'; return; }
  sha="$(printf '%s' "$out" | cut -d' ' -f2)"
  case "$sha" in *[!0-9a-f]*) printf null; return ;; esac
  [ ${#sha} -eq 40 ] || { printf null; return; }
  printf '"%s"' "$sha"
}

# bodyFirstLine (#786): the first line of the body, CR stripped, as a JSON string (null when jq fails).
first_line_json() {
  local first="${1%%$'\n'*}" out
  out="$(printf '%s' "${first%$'\r'}" | jq -Rsc '.' 2>/dev/null)" && [ -n "$out" ] && { printf '%s' "$out"; return; }
  printf null
}

# bodyHasAcceptance (#786): true when both acceptance markers occur in the body, in that order.
acceptance_flag_json() {
  case "$1" in
    *'<!-- acceptance:start -->'*'<!-- acceptance:end -->'*) printf true ;;
    *) printf false ;;
  esac
}

# strayFiles (#789): the work tree's untracked or modified paths, `.pipeline/` (the engine's own scratch) excluded; null when git fails.
stray_files_json() {
  local porcelain out
  if porcelain="$(git status --porcelain --untracked-files=all -- . ':(exclude).pipeline' 2>/dev/null)"; then
    out="$(printf '%s\n' "$porcelain" | jq -Rsc '[split("\n")[] | select(length > 3) | .[3:]]' 2>/dev/null)" && [ -n "$out" ] && { printf '%s' "$out"; return; }
  fi
  printf null
}

# The three #786/#789 keys: strayFiles only with --worktree (null when git failed), the two body keys always.
more_json() {
  local more
  more="$(jq -nc --argjson bf "$1" --argjson ba "$2" --argjson sf "$3" '{bodyFirstLine:$bf, bodyHasAcceptance:$ba} + (if $sf == null then {} else {strayFiles:$sf} end)' 2>/dev/null)"
  [ -n "$more" ] || more='{}'
  if [ -n "$WORKTREE" ] && [ "$3" = "null" ]; then more="$(printf '%s' "$more" | jq -c '. + {strayFiles:null}')"; fi
  printf '%s' "$more"
}

# The open issues created since --since: sets issues_json and truncated of the caller (main), which holds them as locals.
scan_open_issues() {
  local repo_args="" issues n
  [ -n "$REPO" ] && repo_args="$REPO"
  if [ -n "$repo_args" ]; then
    issues="$(gh issue list --state open --search "created:>=$SINCE" -R "$repo_args" --limit "$REVIEWER_WINDOW_SCAN_SAFETY_LIMIT" --json number,createdAt,url 2>/dev/null)"
  else
    issues="$(gh issue list --state open --search "created:>=$SINCE" --limit "$REVIEWER_WINDOW_SCAN_SAFETY_LIMIT" --json number,createdAt,url 2>/dev/null)"
  fi
  if [ -n "$issues" ] && n="$(printf '%s' "$issues" | jq -e 'if type == "array" then length else empty end' 2>/dev/null)"; then
    if [ "$n" -ge "$REVIEWER_WINDOW_SCAN_SAFETY_LIMIT" ]; then
      truncated="true"
    else
      issues_json="$(printf '%s' "$issues" | jq -c '[.[] | {number, createdAt, url}]' 2>/dev/null)"
      [ -n "$issues_json" ] || issues_json="null"
    fi
  fi
}

main() {
  local now view body digest pr_json issues n checked ac_json dl dl_json open_json extra
  local body_first_json="null" body_acc_json="null" stray_json="null" more marker_json="null"
  local issues_json="null" truncated="false"

  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  extra="$(review_extra_json)"

  pr_json='{"headRefName":null,"headRefOid":null,"bodyDigest":null,"acceptanceChecked":null,"acceptanceOpen":null,"decisionLog":null,"mergeable":null,"mergeStateStatus":null,"lastCommitDate":null,"commitCount":null,"ciState":null,"ciChecks":null,"reviewCommentIds":null,"reviewMarker":null,"files":null}'

  if [ -n "$WORKTREE" ] && ! cd "$WORKTREE"; then
    jq -nc --arg now "$now" --argjson pr "$pr_json" --argjson extra "$extra" '{now:$now} + $pr + {openIssues:null, openIssuesTruncated:false, bodyFirstLine:null, bodyHasAcceptance:null, strayFiles:null} + $extra'
    return
  fi

  [ -n "$WORKTREE" ] && stray_json="$(stray_files_json)"

  if [ -n "$PR" ]; then
    if [ -n "$REPO" ]; then
      view="$(gh pr view "$PR" -R "$REPO" --json headRefName,headRefOid,body,mergeable,mergeStateStatus,commits,comments,statusCheckRollup,files 2>/dev/null)"
    else
      view="$(gh pr view "$PR" --json headRefName,headRefOid,body,mergeable,mergeStateStatus,commits,comments,statusCheckRollup,files 2>/dev/null)"
    fi
    if [ -n "$view" ] && printf '%s' "$view" | jq -e 'type == "object"' >/dev/null 2>&1; then
      body="$(printf '%s' "$view" | jq -r '.body // ""')"
      body_first_json="$(first_line_json "$body")"
      body_acc_json="$(acceptance_flag_json "$body")"
      digest="$(printf '%s\n' "$body" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -c1-12)"
      ac_json=null
      if checked="$(printf '%s' "$body" | node "$SD/pr-body-splice.cjs" checked - 2>/dev/null)"; then
        ac_json="$(printf '%s\n' "$checked" | jq -Rc 'split(",") | map(select(length > 0) | tonumber)' 2>/dev/null)" || ac_json=null
        [ -n "$ac_json" ] || ac_json=null
      fi
      open_json="$(open_boxes_json "$body")"
      marker_json="$(review_marker_json "$view")"
      dl_json=null
      if dl="$(printf '%s' "$body" | node "$SD/pr-body-splice.cjs" entries - 2>/dev/null)"; then
        dl_json="$(printf '%s\n' "$dl" | jq -c 'if type == "array" and all(.[]; type == "string") then . else null end' 2>/dev/null)" || dl_json=null
        [ -n "$dl_json" ] || dl_json=null
      fi
      pr_json="$(printf '%s' "$view" | jq -c --arg digest "$digest" --argjson ac "$ac_json" --argjson ao "$open_json" --argjson dl "$dl_json" --argjson rm "$marker_json" 'def entry_state: if .__typename == "StatusContext" then (.state // "PENDING") elif .status == "COMPLETED" then (.conclusion // "PENDING") else "PENDING" end;
      def entry_class: if IN("SUCCESS","NEUTRAL","SKIPPED") then "green" elif IN("PENDING","EXPECTED") then "pending" else "failing" end;
      def ci_entries: map(select((.__typename == "StatusContext" and .context == "lgtmgate/proof-replay") | not));
      def latest_entries: to_entries | map(.value + {i: .key}) | group_by([.__typename == "StatusContext", (if .__typename == "StatusContext" then .context else .name end), (.workflowName // "")]) | map(sort_by([((.startedAt // .createdAt // "") as $t | if $t == "" or ($t | startswith("0001")) then "9999" else $t end), .i]) | last);
      {
        headRefName: (.headRefName // null),
        headRefOid: (.headRefOid // null),
        bodyDigest: (if $digest == "" then null else $digest end),
        acceptanceChecked: $ac,
        acceptanceOpen: $ao,
        decisionLog: $dl,
        mergeable: (.mergeable // null),
        mergeStateStatus: (.mergeStateStatus // null),
        lastCommitDate: (((.commits // []) | last | .committedDate) // null),
        commitCount: (if .commits == null then null else (.commits | length) end),
        ciState: (if .statusCheckRollup == null then null elif (.statusCheckRollup | ci_entries | length) == 0 then "none" else (.statusCheckRollup | ci_entries | latest_entries | map(entry_state)) as $s | if any($s[]; IN("SUCCESS","NEUTRAL","SKIPPED","PENDING","EXPECTED") | not) then "failing" elif any($s[]; IN("PENDING","EXPECTED")) then "pending" else "green" end end),
        ciChecks: (if .statusCheckRollup == null then null else (.statusCheckRollup | ci_entries | latest_entries | map({k: (if .__typename == "StatusContext" then .context else .name end), v: (entry_state | entry_class)}) | map(select(.k | type == "string")) | group_by(.k) | map({key: .[0].k, value: (if any(.[]; .v == "failing") then "failing" elif any(.[]; .v == "pending") then "pending" else "green" end)}) | from_entries) end),
        reviewCommentIds: (if .comments == null then null else [.comments[] | select(.isMinimized == false) | select((.body // "") | startswith("<!-- pipeline-review-round")) | .id] end),
        reviewMarker: $rm,
        files: (if .files == null then null elif (.files | length) >= 100 then null else [.files[] | .path] end)
      }' 2>/dev/null)"
      [ -n "$pr_json" ] || pr_json='{"headRefName":null,"headRefOid":null,"bodyDigest":null,"acceptanceChecked":null,"acceptanceOpen":null,"decisionLog":null,"mergeable":null,"mergeStateStatus":null,"lastCommitDate":null,"commitCount":null,"ciState":null,"ciChecks":null,"reviewCommentIds":null,"reviewMarker":null,"files":null}'
    fi
  fi

  [ -n "$SINCE" ] && scan_open_issues

  more="$(more_json "$body_first_json" "$body_acc_json" "$stray_json")"
  jq -nc --arg now "$now" --argjson pr "$pr_json" --argjson oi "$issues_json" --argjson tr "$truncated" --argjson extra "$extra" --argjson more "$more" \
    '{now:$now} + $pr + {openIssues:$oi, openIssuesTruncated:$tr} + $more + $extra'
}

main 2>/dev/null
exit 0
