#!/usr/bin/env bash
# Base-branch status check reads for scripts/lead-merge.sh step 6 (#962): sourced, functions only. Bash 3.2 safe.
# Needs $REPO, ${base_branch:-} and $REPLAY_STATUS of lead-merge.sh, and lm_branch_protected (lib/no-ci-gate.sh).
#   api_probe              one `gh api repos/$REPO/<path>` read, with the 403/404 answers kept apart from the other errors
#   base_requires_checks   does the base require status checks (classic protection and rulesets), rc 0 / 1 / 2
#   required_check_names   the names of the required checks, one per line
# api_probe <path> [pages]: GET repos/$REPO/<path>. rc 0 + body on stdout; rc 1 on HTTP 403/404 (feature off, nothing set; the
# captured text is on stdout so the caller can tell the answers apart); rc 2 on anything else, a rate-limit 403 included (message
# on stderr). With `pages` (#962) the read follows every page (`--paginate` prints one JSON array per page, one after the other):
# stdout is ONE array of them all; text that is not arrays is rc 2.
api_probe() {
  local out rc=0 flag=""
  [ "${2:-}" != pages ] || flag="--paginate"
  out="$(gh api "repos/$REPO/$1" $flag 2>&1)" || rc=$?
  if [ "$rc" -eq 0 ]; then
    [ -n "$flag" ] || { printf '%s' "$out"; return 0; }
    printf '%s' "$out" | python3 -c '
import json, sys
text, dec, i, rows, n = sys.stdin.read(), json.JSONDecoder(), 0, [], 0
while text[i:].strip():
    page, i = dec.raw_decode(text, len(text) - len(text[i:].lstrip()))
    assert isinstance(page, list)
    rows += page
    n += 1
assert n > 0
print(json.dumps(rows))' 2>/dev/null && return 0
    echo "lead-merge: gh api repos/$REPO/$1 gave a page that is not a JSON array" >&2; return 2
  fi
  # A read that stopped after a page was printed (#962) is half read: rc 2 whatever the error, never 403/404.
  if [ -n "$flag" ]; then
    local first="${out#"${out%%[![:space:]]*}"}"
    case "$first" in "["*) echo "lead-merge: gh api repos/$REPO/$1 stopped after a page: $out" >&2; return 2 ;; esac
  fi
  case "$out" in *"rate limit"*) ;; *"(HTTP 403)"*|*"(HTTP 404)"*) printf '%s' "$out"; return 1 ;; esac
  echo "lead-merge: gh api repos/$REPO/$1 failed: $out" >&2; return 2
}
# base_requires_checks: rc 0 = ${base_branch:-} requires status checks, 1 = none, 2 = probe inconclusive. Two sources, the two
# `gh pr checks --required` reads: classic protection (200 only with required status checks enabled) and rulesets (every page of
# `rules/branches/<base>`, a rule of type required_status_checks). The replay status alone is none; an unreadable body is required.
# Classic 403/404 (#962): only the exact lines `gh: Branch not protected (HTTP 404)` and `gh: Required status checks not enabled
# (HTTP 404)` (observed, not documented; the second: https://github.com/pr0d1r2/pklith/issues/116, a protection with no
# required status check) are "none", the rules
# then decide (yes 0, else 1); any other is "not readable": readable rules decide (yes 0, no 1 + one notice line); no rule or an
# unreadable list: `branches/<base>` .protected exactly false = 1, else 2. Limit: a classic protection hidden from the token
# next to a readable ruleset with no status check reads as none (GitHub refuses the merge, only the wait is wrong).
base_requires_checks() {
  local body rc=0 verdict classic=none
  body="$(api_probe "branches/${base_branch:-}/protection/required_status_checks")" || rc=$?
  case "$rc" in
    0) printf '%s' "$body" | STATUS="$REPLAY_STATUS" python3 -c '
import json, os, sys
d = json.load(sys.stdin)
names = list(d.get("contexts") or []) + [c.get("context") for c in d.get("checks") or []]
sys.exit(0 if names and all(n == os.environ["STATUS"] for n in names) else 1)' 2>/dev/null || return 0 ;;
    1) case "$body" in *"gh: Branch not protected (HTTP 404)"|*"gh: Required status checks not enabled (HTTP 404)") ;; *) classic=unreadable ;; esac ;;
    *) return 2 ;;
  esac
  rc=0
  body="$(api_probe "rules/branches/${base_branch:-}?per_page=100" pages)" || rc=$?
  case "$rc" in 0) ;; 1) body="[]"; verdict=unreadable ;; *) return 2 ;; esac
  [ "$rc" -ne 0 ] || verdict="$(printf '%s' "$body" | STATUS="$REPLAY_STATUS" python3 -c '
import json, os, sys
rules = json.load(sys.stdin)
required = [c for r in rules if r.get("type") == "required_status_checks" for c in (r.get("parameters") or {}).get("required_status_checks") or []]
print("yes" if any(c.get("context") != os.environ["STATUS"] for c in required) else ("no" if rules else "empty"))' 2>/dev/null)" || verdict=""
  case "$verdict" in
    yes) return 0 ;;
    no) [ "$classic" = none ] || echo "lead-merge: the classic protection of ${base_branch:-} could not be read; judged on its rules"; return 1 ;;
    empty|unreadable) [ "$classic" != none ] || return 1
      [ "$(lm_branch_protected)" = false ] && return 1; return 2 ;;
    *) return 2 ;;
  esac
}
# required_check_names: print the required check names of ${base_branch:-}, one per line, from both sources of
# base_requires_checks, without the replay status. rc 2 when a probe is inconclusive.
required_check_names() {
  local body rc=0
  body="$(api_probe "branches/${base_branch:-}/protection/required_status_checks")" || rc=$?
  case "$rc" in
    0) printf '%s' "$body" | STATUS="$REPLAY_STATUS" python3 -c '
import json, os, sys
d = json.load(sys.stdin)
names = list(d.get("contexts") or []) + [c.get("context") for c in d.get("checks") or []]
print("\n".join(sorted({n for n in names if n and n != os.environ["STATUS"]})))' || return 2 ;;
    1) ;;
    *) return 2 ;;
  esac
  rc=0
  body="$(api_probe "rules/branches/${base_branch:-}?per_page=100" pages)" || rc=$?
  case "$rc" in 0) ;; 1) return 0 ;; *) return 2 ;; esac
  printf '%s' "$body" | STATUS="$REPLAY_STATUS" python3 -c '
import json, os, sys
rules = json.load(sys.stdin)
names = [c.get("context") for r in rules if r.get("type") == "required_status_checks" for c in (r.get("parameters") or {}).get("required_status_checks") or []]
print("\n".join(sorted({n for n in names if n and n != os.environ["STATUS"]})))' || return 2
}
