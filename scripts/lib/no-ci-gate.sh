#!/usr/bin/env bash
# No-CI repositories for scripts/lead-merge.sh step 6 (#771): sourced, functions only. Bash 3.2 safe.
# A repository without CI never reports a check, so the "at least one reported check" wait can only time out. The repository SAYS
# so: `"noCi": true` in .claude/pipeline.config.json on the BASE commit. The engine only refuses the declaration when a fact
# contradicts it; every doubt is rc 1 and the caller keeps the wait. Needs $REPO, $LM_BASE_SHA, $LM_DEP, $pushed_sha and
# $LM_REVIEWED_SHA (shared-gates.sh), $pr_head and $base_branch of lead-merge.sh.
#   lm_no_ci_repo   rc 0 only when ALL hold: not a dependency update; the base config (git show of the base sha, never the PR copy)
#                   is an object with noCi equal to true and no ciChecks; no file under .github/workflows on the pushed sha nor on the base
#                   (git ls-tree, local); the base branch is not protected (one read, branches/<base> .protected, exactly false: a
#                   protected base keeps the wait even with no required check; a failed or empty read is a doubt); no check run and no
#                   commit status on the pushed sha, the reviewed head and the head the PR had before the script push (lm_no_ci_silent)
#   lm_branch_protected  prints `true` or `false`: one read of branches/<base> .protected, the base name URL-encoded (a name with a slash
#                   is one path segment); rc 1 on any doubt (unencodable name, failed or empty read, a value other than true/false).
#                   lead-merge.sh base_requires_checks (#962) reads it too, for a protection it cannot read
#   lm_no_ci_hint   prints the refusal hint when the base does not declare noCi and has no workflow file, never for a dependency update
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
lm_branch_protected() {
  local benc prot
  benc="$(printf '%s' "${base_branch:-}" | python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.stdin.read(), safe=""))' 2>/dev/null)" || return 1
  [ -n "$benc" ] || return 1
  prot="$(gh api "repos/$REPO/branches/$benc" --jq .protected 2>/dev/null)" || return 1
  case "$prot" in true|false) printf '%s\n' "$prot" ;; *) return 1 ;; esac
}
lm_no_ci_repo() {
  local t out prot sha="${pushed_sha:-}"
  [ "$LM_DEP" -ne 1 ] || return 1
  [ -n "$sha" ] && [ -n "${LM_BASE_SHA:-}" ] && [ -n "${LM_REVIEWED_SHA:-}" ] || return 1
  # the declaration is read on the base only: the PR's own copy or the working tree would let a PR declare itself CI-free
  git show "$LM_BASE_SHA:.claude/pipeline.config.json" 2>/dev/null | python3 -c '
import json, sys
cfg = json.load(sys.stdin)
sys.exit(0 if isinstance(cfg, dict) and cfg.get("noCi") is True and not cfg.get("ciChecks") else 1)' 2>/dev/null || return 1
  # no workflow on the pushed sha nor on the base: a PR that deletes the workflows must not read as no CI
  for t in "$sha" "$LM_BASE_SHA"; do
    out="$(git ls-tree -r --full-tree --name-only "$t" -- .github/workflows 2>/dev/null)" || return 1
    [ -z "$out" ] || return 1
  done
  # one read, no error text to interpret: only a branch that GitHub says is not protected counts (protection or ruleset alike)
  prot="$(lm_branch_protected)" || return 1
  [ "$prot" = "false" ] || return 1
  lm_no_ci_silent "$sha" && lm_no_ci_silent "$LM_REVIEWED_SHA" || return 1
  if [ -n "${pr_head:-}" ] && [ "$pr_head" != "$sha" ] && [ "$pr_head" != "$LM_REVIEWED_SHA" ]; then lm_no_ci_silent "$pr_head" || return 1; fi
}
lm_no_ci_hint() {
  local out t
  [ "${LM_DEP:-0}" -ne 1 ] || return 0
  # no pipefail dependence: a base with no config file is "not declared", the hint prints
  { git show "${LM_BASE_SHA:-}:.claude/pipeline.config.json" 2>/dev/null || true; } | python3 -c '
import json, sys
try:
    cfg = json.load(sys.stdin)
except ValueError:
    cfg = None
sys.exit(1 if isinstance(cfg, dict) and cfg.get("noCi") is True else 0)' 2>/dev/null || return 0
  for t in "${pushed_sha:-}" "${LM_BASE_SHA:-}"; do
    out="$(git ls-tree -r --full-tree --name-only "$t" -- .github/workflows 2>/dev/null)" || return 0
    [ -z "$out" ] || return 0
  done
  printf '%s' ' (no workflow here: a repository without CI declares "noCi": true on its base branch, docs/consumer-reference.md, noCi)'
}
