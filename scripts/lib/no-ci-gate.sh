#!/usr/bin/env bash
# No-CI repositories for scripts/lead-merge.sh step 6 (#771): sourced, functions only. Bash 3.2 safe.
# A repository without CI never reports a check, so the "at least one reported check" wait can only time out. The repository SAYS
# so: `"noCi": true` in .claude/pipeline.config.json on the BASE commit. The engine only refuses the declaration when a fact
# contradicts it; every doubt is rc 1 and the caller keeps the wait. Needs $REPO, $LM_BASE_SHA, $LM_DEP, $pushed_sha and
# $LM_REVIEWED_SHA (shared-gates.sh), and `base_requires_checks` of lead-merge.sh.
#   lm_no_ci_repo   rc 0 only when ALL hold: not a dependency update; the base config (git show of the base sha, never the PR copy)
#                   is an object with noCi equal to true and no ciChecks; no file under .github/workflows on the pushed sha nor on the base
#                   (git ls-tree, local); no required check (base_requires_checks rc exactly 1); no check run and no commit status
#                   on the pushed sha and on the reviewed head (lm_no_ci_silent)
#   lm_no_ci_hint   prints the refusal hint when the pushed sha holds no workflow file, nothing otherwise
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
  local rc=0 t out sha="${pushed_sha:-}"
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
  base_requires_checks || rc=$?
  [ "$rc" -eq 1 ] || return 1
  lm_no_ci_silent "$sha" && lm_no_ci_silent "$LM_REVIEWED_SHA"
}
lm_no_ci_hint() {
  local out
  out="$(git ls-tree -r --full-tree --name-only "${pushed_sha:-}" -- .github/workflows 2>/dev/null)" || return 0
  [ -z "$out" ] || return 0
  printf '%s' ' (no workflow here: a repository without CI declares "noCi": true on its base branch, docs/consumer-reference.md, noCi)'
}
