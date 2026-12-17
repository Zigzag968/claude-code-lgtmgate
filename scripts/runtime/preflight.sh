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
#   bash preflight.sh review --worktree DIR --pr N --issue N --base BRANCH [--repo OWNER/REPO] [--env-symlink required|forbidden|ignore] [--ban LITERAL]... [--deadline SECONDS] [--stamp S]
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
# review -> {"mode":"review","checkFailed":false,"pass":B,"issues":[..],"failedChecks":[{"name","step","logTail"}],
#            "check3":"pass|red|pre-existing|not-run|timeout|tls-deps|skipped","check3Seconds":N}
#   or {"mode":"review","checkFailed":true,"error":"tls|auth|rate-limit|not-found|other"} when the script cannot judge (#613).
#   The checks that ran before Morgan as an agent call (preflight-<issue>-<pr>-<n>), now one script, never a model:
#   1 .env per --env-symlink (HARD; ignore skips it)  2 stray staged files (HARD)  3 the unit suite, run ONLY through
#   run-configured.cjs (test, then baseline when the suite is red and regressionGuard.baselineCmd is set) (HARD)
#   4 --ban literals in the PR body, case-insensitive fixed strings (advisory)  5 failed CI checks with the last 40 log
#   lines (advisory). pass = checks 1-3 pass (2-3 with ignore) and no advisory check that ran found a hit; a gh failure on
#   4-5 is an advisory skip, never pass:false. Check 3 is never a pass unless it ran: a refusal is `check-3-not-run:`, a
#   suite over the SHARED --deadline (default 540 s for the test and the baseline together, under the 600 s Bash call) is
#   `check-3-timeout:`, a red suite that is a missing module after a sandbox TLS signature is `sandbox-tls-deps-missing:`.
#   A red suite passes only against a baseline: every failure-looking line of the suite output (fail, error, not ok or a cross
#   mark, any case) must have an identical line in the baseline output, isolated numbers (durations, counters) normalised to N
#   (a digit glued to a letter, _ or - or inside brackets is kept), and no line may appear more often in the suite output than in
#   the baseline; the baseline output is what the command prints plus the *.log files it wrote under <wt>/.pipeline/ during its
#   run. None may name a file the PR adds; otherwise `check-3-red:` (it says the red could not be matched to the base, never
#   that a test regressed). Declared limit: a new crash that prints no line with fail or error, next to failures already on
#   the base, is not seen here; Morgan's guard does the exact by-name diff.
#   Past 570 s since the script started (env PREFLIGHT_REVIEW_CI_LOG_CUTOFF, for the test), check 5 downloads no CI log
#   (the check name stays): the 600 s probe call must not be killed for an advisory check.
#   The script reads no config key but regressionGuard.baselineCmd; preflight.envNote is a hint for agents, never read here.
# Requires jq and git (gh for the sub-issue / head-ref / already-done / review reads). bash 3.2 compatible. Never uses rm.

script_t0="$(date +%s)"
MODE="${1:-}"
[ $# -gt 0 ] && shift
WORKTREE=""; ISSUE=""; BASE=""; REPO=""; TARGETS=""; PR=""; ENGINE=""; BRANCH=""; ENV_SYMLINK="required"; DEADLINE="540"
BANS=()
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
    --env-symlink) ENV_SYMLINK="${2:-}" ;;
    --ban) BANS+=("${2:-}") ;;
    --deadline) DEADLINE="${2:-}" ;;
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

# review (#613): the helpers below read and write the locals of review() (shell dynamic scope).
# review_run_cfg <key> <out> <err> <args...> -> RC; sets REFUSED_MSG / TIMEOUT_MSG when the script refused or timed out
review_run_cfg() {
  local key="$1" o="$2" e="$3"; shift 3
  local left=$(( DEADLINE - ( $(date +%s) - t0 ) ))
  REFUSED_MSG=""; TIMEOUT_MSG=""
  if [ "$left" -lt 1 ]; then TIMEOUT_MSG="check-3-timeout: $key was not started: the ${DEADLINE}s deadline shared by the test and the baseline was spent (the probe call limit is 600s); the suite was not judged. See docs/consumer-reference.md, entry check-3-timeout."; RC=124; return 0; fi
  node "$SD/run-configured.cjs" "$key" --worktree "$wt" "$@" --timeout "$left" > "$o" 2> "$e"; RC=$?
  first="$(head -n 1 "$e" 2>/dev/null)"
  case "$first" in
    "run-configured: refused"*)
      inst="$(grep -m1 -F 'run-configured: instruction:' "$e" 2>/dev/null)"
      REFUSED_MSG="check-3-not-run: $first"
      [ -n "$inst" ] && REFUSED_MSG="$REFUSED_MSG ($inst)"
      REFUSED_MSG="$REFUSED_MSG. See docs/consumer-reference.md, entry check-3-not-run."
      ;;
  esac
  if [ "$RC" -eq 124 ] && grep -qF "run-configured: timeout: $key exceeded" "$e" 2>/dev/null; then
    TIMEOUT_MSG="check-3-timeout: $key exceeded ${left}s (the probe call limit is 600s, the test and the baseline share ${DEADLINE}s); the suite was not judged. See docs/consumer-reference.md, entry check-3-timeout."
  fi
}

# check 3: the unit suite (HARD), only through run-configured.cjs, one deadline shared by the test and the baseline.
review_check3() {
  review_run_cfg test "$tout" "$terr" --pr "$PR"
  if [ -n "$REFUSED_MSG" ]; then hard_ok=0; check3="not-run"; add_issue "$REFUSED_MSG"
  elif [ -n "$TIMEOUT_MSG" ]; then hard_ok=0; check3="timeout"; add_issue "$TIMEOUT_MSG"
  elif [ "$RC" -eq 0 ]; then check3="pass"
  elif grep -qF -e 'OSStatus -26276' -e 'problem confirming the ssl certificate' -e 'tls: failed to verify certificate' -e 'x509' -e 'SSLCertVerificationError' "$tout" "$terr" 2>/dev/null \
    && grep -qF -e 'ModuleNotFoundError' -e 'No module named' -e 'Cannot find module' -e 'ImportError' "$tout" "$terr" 2>/dev/null; then
    hard_ok=0; check3="tls-deps"
    add_issue "sandbox-tls-deps-missing: the suite fails on a missing module (ModuleNotFoundError, No module named, Cannot find module or ImportError) and its output carries a sandbox TLS signature (OSStatus -26276, problem confirming the ssl certificate, tls: failed to verify certificate, x509 or SSLCertVerificationError): the dependency install was blocked by the sandbox, so the dependencies are missing. Nothing to fix in the code; the Lead decides about the environment. See docs/consumer-reference.md, entry sandbox-tls-deps-missing."
  else
    # a red suite: no baseline -> fail; baseline -> the conservative match of the failure lines
    local suite_rc="$RC" baseline_cmd="" config="$wt/.claude/pipeline.config.json" tail20
    tail20="$(cat "$tout" "$terr" 2>/dev/null | tail -n 20)"
    [ -f "$config" ] && baseline_cmd="$(jq -r '.regressionGuard.baselineCmd // ""' "$config" 2>/dev/null)"
    if [ -z "$baseline_cmd" ]; then
      hard_ok=0; check3="red"
      add_issue "check-3-red: the unit suite failed (exit $suite_rc) and no regression baseline is configured (regressionGuard.baselineCmd is empty). See docs/consumer-reference.md, entry check-3-red. last 20 lines:
$tail20"
    else
      local bmark="$errd/preflight-review-baseline.marker"
      : > "$bmark"
      review_run_cfg baseline "$bout" "$berr" --base "$BASE" --pr "$PR"
      if [ -n "$REFUSED_MSG" ]; then hard_ok=0; check3="not-run"; add_issue "$REFUSED_MSG"
      elif [ -n "$TIMEOUT_MSG" ]; then hard_ok=0; check3="timeout"; add_issue "$TIMEOUT_MSG"
      else
        local esc norm_h norm_b added unmatched nfail lf
        esc="$(printf '\033')"
        # Isolated numbers (durations, counters) become N; a digit glued to a letter, _ or - or inside [..] stays (case_1 is not case_2).
        norm() {
          sed -e "s/${esc}\[[0-9;]*[A-Za-z]//g" -e 's/[[:space:]]*$//' -e 's/^[[:space:]]*//' \
            | sed -E -e 's/(^|[^A-Za-z0-9_.[-])[0-9]+(\.[0-9]+)?(ms|s)?([^]A-Za-z0-9_-]|$)/\1N\4/g' \
                     -e 's/(^|[^A-Za-z0-9_.[-])[0-9]+(\.[0-9]+)?(ms|s)?([^]A-Za-z0-9_-]|$)/\1N\4/g' \
            | grep -v '^$'
        }
        norm_h="$errd/preflight-review-head.norm"; norm_b="$errd/preflight-review-base.norm"
        # head: the failure-looking lines, case-insensitively (a runner prints `failed`, `FAILED`, `Error`, ...)
        cat "$tout" "$terr" | grep -iE 'fail|error|not ok|✗|✖|✘' | norm > "$norm_h"
        # base: its output, plus the *.log files the baseline command wrote under .pipeline/ (the documented "file that writes the baseline log")
        { cat "$bout" "$berr"
          while IFS= read -r lf; do [ -n "$lf" ] && cat "$lf"; done < <(find "$errd" -maxdepth 1 -type f -name '*.log' ! -name 'preflight-review-*' -newer "$bmark" 2>/dev/null)
        } | norm > "$norm_b"
        nfail="$(wc -l < "$norm_h" | tr -d ' ')"
        added="$errd/preflight-review-added.txt"
        if git -C "$wt" diff --name-only --diff-filter=ACR "origin/$BASE...HEAD" > "$added" 2>/dev/null; then
          # a line may not appear more often in the head than in the base (counts, not a set)
          unmatched="$(LC_ALL=C awk 'NR==FNR { b[$0]++; next } { h[$0]++ } END { for (l in h) if (h[l] > b[l]) print l }' "$norm_b" "$norm_h" 2>/dev/null | sort)"
          if [ "${nfail:-0}" -gt 0 ] && [ -z "$unmatched" ] && ! { [ -s "$added" ] && grep -qFf "$added" "$tout" "$terr"; }; then
            check3="pre-existing"
            while IFS= read -r l; do [ -n "$l" ] && add_issue "pre-existing failure: $l"; done < <(sort -u "$norm_h" | head -n 20)
          else
            hard_ok=0; check3="red"
            add_issue "check-3-red: the unit suite failed (exit $suite_rc) and its failures could not be matched to the base (no baseline line matched, none could be extracted, or one names a file the PR adds); the baseline run shows no identical failure line for it. See docs/consumer-reference.md, entry check-3-red. last 20 lines:
$tail20"
          fi
        else
          hard_ok=0; check3="red"
          add_issue "check-3-red: the unit suite failed (exit $suite_rc) and its failures could not be matched to the base (the files the PR adds could not be listed against origin/$BASE). See docs/consumer-reference.md, entry check-3-red. last 20 lines:
$tail20"
        fi
      fi
    fi
  fi
}

# check 4: banned strings in the PR body (advisory); a gh failure is a skip.
review_bans() {
  local body lit cls
  if [ "${#BANS[@]}" -gt 0 ]; then
    if body="$(cd "$wt" && gh pr view "$PR" ${REPO:+-R "$REPO"} --json body -q .body 2>"$gh_err")"; then
      for lit in "${BANS[@]}"; do
        [ -n "$lit" ] || continue
        if printf '%s' "$body" | grep -qiF -e "$lit"; then adv_ok=0; add_issue "banned string in the PR body: $lit"; fi
      done
    else
      cls="$(gh_read_class "$(head -c 4000 "$gh_err" 2>/dev/null)")"; [ -n "$cls" ] || cls="other"
      add_issue "advisory: gh PR body check skipped ($cls)"
    fi
  fi
}

# check 5: CI check failures (advisory): stdout is parsed whatever the exit code (gh pr checks exits 8 on pending checks).
review_ci() {
  local checks_json rid logs step tail40 n name link cls
  checks_json="$(cd "$wt" && gh pr checks "$PR" ${REPO:+-R "$REPO"} --json name,state,link 2>"$gh_err")"
  if printf '%s' "$checks_json" | jq -e 'type == "array"' >/dev/null 2>&1; then
    n="$(printf '%s' "$checks_json" | jq '[.[] | select((.state // "") | ascii_upcase == "FAILURE")] | length')"
    local i=0
    while [ "$i" -lt "${n:-0}" ]; do
      name="$(printf '%s' "$checks_json" | jq -r "[.[] | select((.state // \"\") | ascii_upcase == \"FAILURE\")][$i].name // \"?\"")"
      link="$(printf '%s' "$checks_json" | jq -r "[.[] | select((.state // \"\") | ascii_upcase == \"FAILURE\")][$i].link // \"\"")"
      adv_ok=0; add_issue "check '$name' is in FAILURE state"
      rid="$(printf '%s' "$link" | jq -Rr 'capture("/actions/runs/(?<id>[0-9]+)") | .id' 2>/dev/null)"
      step=""; tail40=""
      if [ -n "$rid" ] && [ $(( $(date +%s) - script_t0 )) -gt "${PREFLIGHT_REVIEW_CI_LOG_CUTOFF:-570}" ]; then
        add_issue "advisory: CI log of '$name' not downloaded (more than ${PREFLIGHT_REVIEW_CI_LOG_CUTOFF:-570}s spent: the 600s probe call must not be killed for an advisory check)"
      elif [ -n "$rid" ] && logs="$(cd "$wt" && gh run view "$rid" ${REPO:+-R "$REPO"} --log-failed 2>/dev/null)"; then
        step="$(printf '%s\n' "$logs" | head -n 1 | awk -F'\t' '{ if (NF >= 2) print $2; else print $1 }')"
        tail40="$(printf '%s\n' "$logs" | tail -n 40)"
      fi
      fcs="$(printf '%s' "$fcs" | jq -c --arg n "$name" --arg s "$step" --arg t "$tail40" '. + [{name:$n, step:$s, logTail:$t}]')"
      i=$((i + 1))
    done
  else
    cls="$(gh_read_class "$(head -c 4000 "$gh_err" 2>/dev/null)")"; [ -n "$cls" ] || cls="other"
    add_issue "advisory: gh checks skipped ($cls)"
  fi
}

# review (#613): the checks that stand before Morgan, as a script. Judgment-free: every refusal is a fixed rule.
review() {
  local wt="$WORKTREE" errd issues="[]" fcs="[]" hard_ok=1 adv_ok=1 check3="skipped" c3secs=0
  local staged
  fail() { jq -nc --arg e "${1:-other}" '{mode:"review", checkFailed:true, error:$e}'; }
  add_issue() { issues="$(printf '%s' "$issues" | jq -c --arg i "$1" '. + [$i]')"; }

  if [ -z "$wt" ] || [ ! -d "$wt" ] || [ -z "$PR" ] || [ -z "$BASE" ]; then fail other; return 0; fi
  case "$PR" in ''|*[!0-9]*|0*) fail other; return 0 ;; esac
  case "$ENV_SYMLINK" in required|forbidden|ignore) ;; *) fail other; return 0 ;; esac
  case "$DEADLINE" in ''|*[!0-9]*|0*) DEADLINE=540 ;; esac
  command -v jq >/dev/null 2>&1 || { printf '{"mode":"review","checkFailed":true,"error":"other"}\n'; return 0; }
  errd="$wt/.pipeline"
  mkdir -p "$errd" 2>/dev/null || { fail other; return 0; }

  # 1. .env (HARD)
  case "$ENV_SYMLINK" in
    required) if [ ! -L "$wt/.env" ]; then hard_ok=0; add_issue ".env is not a symlink in the worktree (preflight.envSymlink is required)"; fi ;;
    forbidden) if [ -e "$wt/.env" ]; then hard_ok=0; add_issue ".env is present in the worktree but this project runs envless (preflight.envSymlink is forbidden)"; fi ;;
  esac

  # 2. stray staged files (HARD)
  if staged="$(git -C "$wt" diff --cached --name-only 2>/dev/null)"; then
    if [ -n "$staged" ]; then
      hard_ok=0
      add_issue "staged-files: $(printf '%s\n' "$staged" | head -5 | paste -sd ',' - | sed 's/,/, /g')"
    fi
  else
    fail other; return 0
  fi

  local t0 first inst tout="$errd/preflight-review-test.out" terr="$errd/preflight-review-test.err"
  local bout="$errd/preflight-review-baseline.out" berr="$errd/preflight-review-baseline.err"
  : > "$tout"; : > "$terr"; : > "$bout"; : > "$berr"
  t0="$(date +%s)"
  review_check3
  c3secs=$(( $(date +%s) - t0 ))
  local gh_err="$errd/preflight-review-gh.err"
  review_bans
  review_ci

  local pass=false
  if [ "$hard_ok" -eq 1 ] && [ "$adv_ok" -eq 1 ]; then pass=true; fi
  jq -nc --argjson p "$pass" --argjson i "$issues" --argjson f "$fcs" --arg c "$check3" --argjson s "$c3secs" \
    '{mode:"review", checkFailed:false, pass:$p, issues:$i, failedChecks:$f, check3:$c, check3Seconds:$s}'
}

case "$MODE" in
  dev) dev 2>/dev/null ;;
  branch) branch 2>/dev/null ;;
  already-done) already_done 2>/dev/null ;;
  review) review 2>/dev/null ;;
  *) printf '{"mode":null}\n' ;;
esac
exit 0
