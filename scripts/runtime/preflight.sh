#!/usr/bin/env bash
# preflight.sh — the grouped pre-Dev / branch-guard reads of the engine, as ONE script (E2.4, #83).
#
# Run through probe-run.cjs (--parser preflight): the script EXECUTES the reads, an LLM only copies the
# PROBE line, a hook attests it. Always exits 0 and prints exactly ONE compact JSON line on stdout
# (nothing else on stdout, stderr silenced). A read that fails is reported as null, never as an error.
#
# Usage:
#   bash preflight.sh dev    --worktree DIR --issue N --base BRANCH [--repo OWNER/REPO] [--targets 'a b c'] [--engine true] [--stamp S]
#   bash preflight.sh branch --worktree DIR [--pr N] [--repo OWNER/REPO] [--stamp S]
#   bash preflight.sh already-done --worktree DIR --issue N --branch BRANCH [--repo OWNER/REPO] [--stamp S]
# --stamp is ignored: it only makes the command text differ per launch (probe-run record reuse).
#
# dev    -> {"mode":"dev","planStale":[..]|null,"openSubIssues":["12",..]|null,"gitDir":"<abs>"|null,"writable":true|false|null[,"writeError":"<touch stderr, 300 bytes max, only with writable false>"],
#            "layout":{"verdict":"CONFORMING"|"NOT_CONFORMING","issues":[..]}|null}
#   layout (#307): with --engine true, empty files are created at the planned --targets in <wt>/.pipeline/layout-probe and
#   ls-lint runs on that tree WITHOUT file arguments (the folder and exists rules only fire so). null = not checked.
# branch -> {"mode":"branch","headRef":"<name>"|null,"branchPrefix":"<string>"|null[,"readFailed":"<class>"][,"replay":{..}]}
#   replay (#824): with --pr, the standing red replay record of the PR as scripts/lib/replay-history.cjs `standing` prints it
#   ({verdict, current, list, boxes, proofWrong}). No key when the PR holds none or a read of it fails.
#   readFailed (#239): the PR head-ref read failed AND its `gh` stderr was readable; the CAUSE as one word of a closed
#   set (tls|auth|rate-limit|not-found|other, scripts/runtime/gh-read-class.sh). The stderr goes to a file under
#   <wt>/.pipeline/ and is classified; only the class leaves the script, never the text. A silent failure keeps
#   today's exact line (no key).
# already-done -> {"mode":"already-done","isAlreadyDone":B,"isIssueClosed":B,"issueState":"OPEN|CLOSED","issueCreatedAt":"<iso>",
#            "isMerged":B,"mergedAt":"<iso>"|"","mergedPr":N|null,"mergedHeadRef":"<ref>"|"","mergedPrClosesIssue":B,"checkFailed":false}
#   or {"mode":"already-done","checkFailed":true,"error":"tls|auth|rate-limit|not-found|other"} (#585). Two REST reads (the
#   issue, the closed PRs of the branch), each tried twice; a failed read is a tool failure, never an answer. The newest
#   merged PR of the branch is judged; mergedPrClosesIssue is whether ITS body has a closing keyword before #<issue>.
#   The verdict (acceptAlreadyDone) stays in the engine. Only the class of a gh failure leaves the script, never the text.
# Requires jq and git (gh for the sub-issue / head-ref / already-done reads). bash 3.2 compatible. Never uses rm.

MODE="${1:-}"
[ $# -gt 0 ] && shift
WORKTREE=""; ISSUE=""; BASE=""; REPO=""; TARGETS=""; PR=""; ENGINE=""; BRANCH=""
while [ $# -gt 0 ]; do
  case "$1" in
    --worktree) WORKTREE="${2:-}" ;;
    --issue) ISSUE="${2:-}" ;;
    --base) BASE="${2:-}" ;;
    --repo) REPO="${2:-}" ;;
    --targets) TARGETS="${2:-}" ;;
    --pr) PR="${2:-}" ;;
    --engine) ENGINE="${2:-}" ;;
    --branch) BRANCH="${2:-}" ;;
    --stamp) ;;
    *) ;;
  esac
  [ $# -ge 2 ] && shift 2 || shift
done

SD="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"
# The cause classifier (#239). A missing sibling means "no class", never a broken probe.
if [ -f "$SD/gh-read-class.sh" ]; then . "$SD/gh-read-class.sh"; else gh_read_class() { return 0; }; fi

# Compact JSON array of strings from stdin lines (empty input -> []).
lines_json() { jq -Rsc 'split("\n") | map(select(length > 0))'; }

dev() {
  local plan_stale="null" subs="null" gitdir="null" writable="null" layout="null" out raw total repo gd probe d bin t lout lrc tlist werr=""
  local -a target_paths

  # planStale: files of the plan targets that moved on origin/<base> since the frozen base.
  if [ -n "$TARGETS" ] && [ -n "$WORKTREE" ] && [ -n "$BASE" ]; then
    git -C "$WORKTREE" fetch origin "$BASE" -q >/dev/null 2>&1
    IFS=' ' read -r -a target_paths <<< "$TARGETS"
    if out="$(git -C "$WORKTREE" diff --name-only "HEAD...origin/$BASE" -- "${target_paths[@]+"${target_paths[@]}"}" 2>/dev/null)"; then
      plan_stale="$(printf '%s\n' "$out" | lines_json)"
    fi
  fi

  # layout (#307): the planned paths, as empty files in a scratch tree, against the repo's ls-lint rules.
  if [ "$ENGINE" = "true" ] && [ -n "$TARGETS" ] && [ -n "$WORKTREE" ] && [ -f "$WORKTREE/.ls-lint.yml" ]; then
    bin=""
    if [ -x "$WORKTREE/node_modules/.bin/ls-lint" ]; then bin="$WORKTREE/node_modules/.bin/ls-lint"; else bin="$(command -v ls-lint 2>/dev/null)"; fi
    d="$WORKTREE/.pipeline/layout-probe"
    if [ -n "$bin" ] && mkdir -p "$d" 2>/dev/null && find "$d" -mindepth 1 -delete 2>/dev/null; then
      IFS=' ' read -r -a tlist <<< "$TARGETS"
      for t in "${tlist[@]}"; do
        case "$t" in /*|..|../*|*/..|*/../*) continue ;; esac
        mkdir -p "$d/$(dirname "$t")" 2>/dev/null && : > "$d/$t" 2>/dev/null
      done
      lout="$(cd "$d" && "$bin" -config "$WORKTREE/.ls-lint.yml" 2>&1)"; lrc=$?
      if [ "$lrc" = "0" ]; then
        layout='{"verdict":"CONFORMING","issues":[]}'
      elif [ "$lrc" = "1" ]; then
        layout="$(printf '%s\n' "$lout" | jq -Rsc 'split("\n") | map(select(length > 0)) | .[:10] | {verdict:"NOT_CONFORMING", issues:.}')" || layout="null"
      fi
    fi
  fi

  # openSubIssues: open sub-issue numbers of the epic (as strings). The run's own follow-up (body marker
  # pipeline-followup:issue-<N>:, trailing colon so 8 never matches 83) is not a child left uncovered (#685).
  # Every page is read (#730); a failed page leaves null, never a partial list.
  if [ -n "$ISSUE" ]; then
    repo="$REPO"
    if [ -z "$repo" ] && [ -n "$WORKTREE" ]; then
      repo="$(cd "$WORKTREE" 2>/dev/null && gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)"
    fi
    if [ -n "$repo" ] && total="$(gh issue view "$ISSUE" -R "$repo" --json subIssuesSummary --jq '.subIssuesSummary.total // 0' 2>/dev/null)"; then
      if [ "$total" = "0" ]; then
        subs="[]"
      elif raw="$(gh api --paginate "repos/$repo/issues/$ISSUE/sub_issues?per_page=100" 2>/dev/null)" \
        && out="$(printf '%s' "$raw" | jq -sc --arg m "pipeline-followup:issue-$ISSUE:" \
          'if length == 0 then error("empty listing") else [.[][] | select(.state=="open") | select(((.body // "") | contains($m)) | not) | .number | tostring] end' 2>/dev/null)"; then
        subs="$out"
      fi
    fi
  fi

  # gitDir / writable: touch + unlink a marker in the real git dir (never rm: #99).
  if [ -n "$WORKTREE" ] && gd="$(git -C "$WORKTREE" rev-parse --absolute-git-dir 2>/dev/null)" && [ -n "$gd" ]; then
    gitdir="$(jq -nc --arg g "$gd" '$g')"
    probe="$gd/.pipeline-write-probe-${ISSUE:-0}-$$"
    # The touch stderr is captured (never printed) and reported, bounded, as writeError (#643).
    if werr="$(touch "$probe" 2>&1)" && unlink "$probe" 2>/dev/null; then
      writable="true"; werr=""
    else
      writable="false"
      [ -z "$werr" ] && werr="unlink refused"
      werr="$(printf '%s' "$werr" | head -c 300 | tr '\n' ' ')"
    fi
  fi

  jq -nc --argjson ps "$plan_stale" --argjson si "$subs" --argjson gd "$gitdir" --argjson w "$writable" --argjson ly "$layout" --arg we "$werr" \
    '{mode:"dev", planStale:$ps, openSubIssues:$si, gitDir:$gd, writable:$w, layout:$ly} + (if $w == false and $we != "" then {writeError:$we} else {} end)'
}

# The standing red replay record of the PR (#824). Three REST reads at most; the login and the head are read only when a
# comment carries a record line.
standing_replay() {
  local repo="$REPO" dir comments login sha out=""
  if [ -z "$repo" ] && [ -n "$WORKTREE" ]; then
    repo="$(cd "$WORKTREE" 2>/dev/null && gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)"
  fi
  [ -n "$repo" ] || return 0
  comments="$(gh api "repos/$repo/issues/$PR/comments" --paginate 2>/dev/null)" || return 0
  case "$comments" in *'<!-- pipeline-proof-replay '*) ;; *) return 0 ;; esac
  login="$(gh api user --jq .login 2>/dev/null)" || return 0
  sha="$(gh api "repos/$repo/pulls/$PR" --jq .head.sha 2>/dev/null)" || return 0
  [ -n "$login" ] && [ -n "$sha" ] || return 0
  dir="$(mktemp -d "${TMPDIR:-/tmp}/preflight-replay.XXXXXX")" || return 0
  printf '%s' "$comments" > "$dir/comments.json"
  out="$(node "$SD/../lib/replay-history.cjs" standing "$PR" "$dir/comments.json" "$login" "$sha" 2>/dev/null)" || out=""
  unlink "$dir/comments.json"
  rmdir "$dir"
  printf '%s' "$out"
}

branch() {
  local head="null" prefix="null" ref config errf="/dev/null" cls="" replay=""

  # The stderr of the head-ref read, kept in a file so a failure can be NAMED (never printed).
  if [ -n "$WORKTREE" ] && [ -d "$WORKTREE" ] && mkdir -p "$WORKTREE/.pipeline" 2>/dev/null; then errf="$WORKTREE/.pipeline/preflight-branch.err"; fi

  # headRef: the PR head branch, straight from gh.
  if [ -n "$PR" ]; then
    if [ -n "$REPO" ]; then
      ref="$(gh pr view "$PR" -R "$REPO" --json headRefName --jq .headRefName 2>"$errf")" || cls="$(gh_read_class "$(head -c 4000 "$errf" 2>/dev/null)")"
    else
      ref="$(gh pr view "$PR" --json headRefName --jq .headRefName 2>"$errf")" || cls="$(gh_read_class "$(head -c 4000 "$errf" 2>/dev/null)")"
    fi
    [ -n "$ref" ] && head="$(jq -nc --arg r "$ref" '$r')"
  fi

  # branchPrefix: the worktree's own config ("" when the key is absent, null when unreadable).
  config="$WORKTREE/.claude/pipeline.config.json"
  if [ -n "$WORKTREE" ] && [ -f "$config" ] && ref="$(jq -r '.branchPrefix // empty' "$config" 2>/dev/null)"; then
    prefix="$(jq -nc --arg p "$ref" '$p')"
  fi

  [ -z "$PR" ] || replay="$(standing_replay)"

  jq -nc --argjson h "$head" --argjson p "$prefix" --arg rf "$cls" --argjson rp "${replay:-null}" \
    '{mode:"branch", headRef:$h, branchPrefix:$p} + (if $rf == "" then {} else {readFailed:$rf} end) + (if $rp == null then {} else {replay:$rp} end)'
}

# already-done (#585): the issue state and the newest merged PR of the branch, over REST. The verdict stays in the engine.
already_done() {
  local repo="$REPO" errf="/dev/null" cls="" issue_json="" pulls_json="" state created
  fail() { jq -nc --arg e "${1:-other}" '{mode:"already-done", checkFailed:true, error:$e}'; }

  if [ -z "$repo" ] && [ -n "$WORKTREE" ]; then
    repo="$(cd "$WORKTREE" 2>/dev/null && gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)"
  fi
  if [ -z "$repo" ] || [ -z "$ISSUE" ] || [ -z "$BRANCH" ]; then fail other; return 0; fi
  if [ -n "$WORKTREE" ] && [ -d "$WORKTREE" ] && mkdir -p "$WORKTREE/.pipeline" 2>/dev/null; then errf="$WORKTREE/.pipeline/preflight-already-done.err"; fi

  # The issue: one plain retry of the same command, then a tool failure (never an answer).
  for _ in 1 2; do
    cls=""
    issue_json="$(gh api "repos/$repo/issues/$ISSUE" 2>"$errf")" && break
    cls="$(gh_read_class "$(head -c 4000 "$errf" 2>/dev/null)")"; [ -n "$cls" ] || cls="other"
    issue_json=""
  done
  if [ -z "$issue_json" ]; then fail "${cls:-other}"; return 0; fi

  # The closed PRs whose head is the branch (same-repo heads: head=<owner>:<branch>).
  for _ in 1 2; do
    cls=""
    pulls_json="$(gh api -X GET "repos/$repo/pulls" -f state=closed -f "head=${repo%%/*}:$BRANCH" -f per_page=100 2>"$errf")" && break
    cls="$(gh_read_class "$(head -c 4000 "$errf" 2>/dev/null)")"; [ -n "$cls" ] || cls="other"
    pulls_json=""
  done
  if [ -z "$pulls_json" ]; then fail "${cls:-other}"; return 0; fi

  state="$(printf '%s' "$issue_json" | jq -r '(.state // "") | ascii_upcase')" || { fail other; return 0; }
  created="$(printf '%s' "$issue_json" | jq -r '.created_at // ""')" || { fail other; return 0; }
  printf '%s' "$pulls_json" | jq -c --arg state "$state" --arg created "$created" --argjson n "$ISSUE" '
    ([.[] | select(.merged_at != null)] | sort_by(.merged_at) | last) as $m
    | ($state == "CLOSED") as $closed
    | ($m != null) as $merged
    | (if $merged then (($m.body // "") | test("(?<![A-Za-z0-9_])(close[sd]?|fix(e[sd])?|resolve[sd]?):?[ \t]+#" + ($n|tostring) + "(?![0-9])"; "i")) else false end) as $closes
    | {mode:"already-done",
       isAlreadyDone: ($closed or ($merged and $closes)),
       isIssueClosed: $closed,
       issueState: $state,
       issueCreatedAt: $created,
       isMerged: $merged,
       mergedAt: (if $merged then $m.merged_at else "" end),
       mergedPr: (if $merged then $m.number else null end),
       mergedHeadRef: (if $merged then ($m.head.ref // "") else "" end),
       mergedPrClosesIssue: $closes,
       checkFailed: false}' || fail other
}

case "$MODE" in
  dev) dev 2>/dev/null ;;
  branch) branch 2>/dev/null ;;
  already-done) already_done 2>/dev/null ;;
  *) printf '{"mode":null}\n' ;;
esac
exit 0
