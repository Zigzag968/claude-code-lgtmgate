#!/usr/bin/env bash
# No-CI repositories for scripts/lead-merge.sh step 6 (#771): sourced, functions only. Bash 3.2 safe.
# A repository with no workflow and a base that requires no status check never reports a check, so the "at least one reported
# check" wait can only time out. lm_no_ci_repo says rc 0 only on proof of that; every doubt is rc 1 and the caller keeps the wait.
# Needs $REPO, $base_branch, $pushed_sha, $LM_DEP, and `api_probe` + `base_requires_checks` of lead-merge.sh.
#   lm_no_ci_repo   rc 0: not a dependency update, no ciChecks list and a readable config, the workflows directory of the pushed sha answers
#                   HTTP 404 and is absent from the pushed sha and the base (git ls-tree), the base is not protected ("Branch not protected")
#                   and requires no check (probe conclusive) and every ruleset rule type is one of the four observed ones (deletion, non_fast_forward,
#                   required_status_checks, pull_request: a `workflows` rule or any other type is not known to be CI-free: rc 1; 100 rules
#                   or more is a truncated page: rc 1), and the pushed sha, the base head and the reviewed head ($pr_head) carry no check run and no commit status (lm_no_ci_silent)
#   lm_no_ci_silent <sha>  rc 0 only when both reads succeed: check-runs total_count 0, and the commit status list is complete
#                   (len(statuses) == total_count, never the `state`: it reads pending with no status) with no context but $REPLAY_STATUS
lm_no_ci_silent() {
  local sha="${1:-}" n out
  [ -n "$sha" ] || return 1
  n="$(gh api "repos/$REPO/commits/$sha/check-runs?per_page=1" --jq .total_count 2>/dev/null)" || return 1
  [ "$n" = "0" ] || return 1
  out="$(gh api "repos/$REPO/commits/$sha/status?per_page=100" 2>/dev/null)" || return 1
  printf '%s' "$out" | STATUS="${REPLAY_STATUS:-lgtmgate/proof-replay}" python3 -c '
import json, os, sys
d = json.load(sys.stdin)
s = d["statuses"]
ok = len(s) == d["total_count"] and all(x.get("context") == os.environ["STATUS"] for x in s)
sys.exit(0 if ok else 1)' 2>/dev/null
}
lm_no_ci_repo() {
  local out rc=0 body verdict t base="${base_branch:-}" sha="${pushed_sha:-}" cfg=".claude/pipeline.config.json"
  [ "$LM_DEP" -ne 1 ] || return 1
  # a named ciChecks list, or a config that cannot be read, keeps the wait (docs/configuration.md); no config file is fine
  if [ -f "$cfg" ]; then
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
sys.exit(1 if not isinstance(d, dict) or d.get("ciChecks") else 0)' "$cfg" 2>/dev/null || return 1
  fi
  out="$(gh api "repos/$REPO/contents/.github/workflows?ref=$sha" 2>&1)" && return 1
  case "$out" in *"rate limit"*) return 1 ;; *"(HTTP 404)"*) ;; *) return 1 ;; esac
  # the absence is proven on the pushed sha and on the base too: a PR that deletes the workflows must not read as no CI
  for t in "$sha" "${LM_BASE_SHA:-}"; do
    [ -n "$t" ] || return 1
    out="$(git ls-tree -r --name-only "$t" -- .github/workflows 2>/dev/null)" || return 1
    [ -z "$out" ] || return 1
  done
  # a 404 can mean "no right to read": only the observed answer for an unprotected branch is an absence
  out="$(gh api "repos/$REPO/branches/$base/protection/required_status_checks" 2>&1)" || case "$out" in *"Branch not protected"*"(HTTP 404)"*) ;; *) return 1 ;; esac
  base_requires_checks || rc=$?
  [ "$rc" -eq 1 ] || return 1
  rc=0
  body="$(api_probe "rules/branches/$base?per_page=100")" || rc=$?
  case "$rc" in 0) ;; 1) body="" ;; *) return 1 ;; esac
  if [ -n "$body" ]; then
    verdict="$(printf '%s' "$body" | python3 -c '
import json, sys
known = {"deletion", "non_fast_forward", "required_status_checks", "pull_request"}
r = json.load(sys.stdin)
print("yes" if isinstance(r, list) and len(r) < 100 and all(x.get("type") in known for x in r) else "no")' 2>/dev/null)" || verdict=""
    [ "$verdict" = "yes" ] || return 1
  fi
  lm_no_ci_silent "$sha" && lm_no_ci_silent "${LM_BASE_SHA:-}" && lm_no_ci_silent "${pr_head:-}"
}
