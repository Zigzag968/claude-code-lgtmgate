#!/usr/bin/env bash
# Lead merge gesture (#74): scripts/lead-merge.sh <pr> [-R owner/repo] [--cleanup]
# Run from a checkout of the PR head branch. Steps, each exit code checked:
#   0. dependency update (#787, scripts/lib/dependency-update.sh): a pull request by the Dependabot app account (user type Bot, login
#      dependabot[bot], read from the PR) whose commits are all by that account (no script commit at start: a resume after a partial stop is refused) skips steps 1, 1a, 1a2,
#      1a3, 1b, 1b2, 1b2b and the proof replay (no acceptance block, review marker or frozen list); every other step runs, and the checks on
#      the pushed head must all be green. Any other pull request is judged as before. Refusals: `FAIL: dependency-update`.
#   1. acceptance checklist via scripts/lib/acceptance-check.sh (same lib as the merge hook):
#      any `- [ ]` between the acceptance markers, or missing markers, refuses. For a linked PR (1a2) the open id boxes are left
#      to the proof replay; an open box with no `<!-- ac:N -->` id still refuses (no list entry replays it).
#      Then the base branch of the PR (`pulls/<N>` .base.ref) and the default branch of the repository are read over REST: every
#      diff, merge, bump and CI probe uses the base, every configuration read uses the default branch.
#   1a. review freshness (#157, scripts/lib/review-check.sh, same lib as the merge hook): the latest
#      `<!-- pipeline-review-round pr=<N> sha=<40hex> -->` comment (Morgan's verdict; the squash note re-attests the
#      squashed head) must name the PR head as the API reports it before any script commit; refuses `FAIL: review-stale`.
#      A head holding only this script's own bump/merge commits after the reviewed sha (a re-run) is accepted.
#   1a2. verdict and frozen list (#755, scripts/lib/list-gates.sh, REST reads only): the latest review verdict must read LGTM (every PR); a PR
#      linked to an issue (head branch `<branchPrefix>issue-<N>`, or recorded in the issue's frozen list) also needs that list: published,
#      unedited, not newer than the LGTM, conforming, human gates ticked with the list's id and text. Refuses `FAIL: list-check:`.
#   1a3. draft (#831, linked PR only): a pull request that is a draft, or whose draft state cannot be read, refuses (`replay-draft`)
#      before anything is written.
#   1b. declared exceptions (#122): each `exception: <what> — <why> — #N` line between the acceptance markers
#      (optionally prefixed `- ` or `- [x] `; ` -- ` is accepted as separator too) must parse, name an OPEN issue
#      #N labelled `tech-debt` or `type:tech-debt` (REST), and the PR diff (`git diff origin/<base>...<tip>`, added lines only) must hold a
#      `DEBT(#N)` marker. The gates 1b and 1b2 judge the tip that WILL be merged: the remote head of the PR (fetched, checked
#      against the head sha step 1a read) and, when the local branch has commits the remote lacks (step 2 pushes them), the local
#      head: local ahead = the local head, local behind = the remote head, diverged = both, each must pass. Any failure prints one `FAIL: declared-exception: <reason>` line and exits before any
#      fetch-merge, bump, push, checks or merge.
#      The `git fetch origin <base>` of this step is unconditional (the next step needs it too).
#   1b2. R2 waivers (#174): in an engine repo (`engineRepo: true` in .claude/pipeline.config.json on the default branch, never the
#      PR's copy), a PR that names (closing keyword or Refs, `#N`, `GH-N`, `<this repo>#N` or its URL, anywhere in the PR body or in a
#      commit message of the PR) a `type:bug` issue and whose judged tip (1b) changes `workflows/` (renames not detected; the
#      BUILD line the bump commit writes is not a change) must add or modify `fixtures/incidents/<N>-*.json` holding valid
#      JSON, unless a valid `exception:` line (1b) naming `fixtures/incidents/<N>-` declares the waiver. Open issues, and closed ones named by a closing keyword, are judged; a closed issue named only by Refs is not judged; a gh
#      error or an empty answer reading one refuses. Otherwise one `FAIL: r2-waiver: <reason>` line and exit before any fetch-merge, bump, push, checks or merge.
#   1b2b. parent close (#656): a closing keyword (PR body or a commit message of the PR) naming an issue that still has open
#      sub-issues this PR does not close (that issue's own pipeline follow-ups apart) refuses with one `FAIL: parent-close:` line, before
#      any fetch-merge, bump, push, checks or merge.
#   1b3. self-reference (#455): a PR whose judged tip (1b) changes scripts/lead-merge.sh or a file of scripts/lib/ must be merged
#      by the PR's own copy of them (content compared with the running $SCRIPT_DIR); otherwise one `FAIL: self-reference` line
#      naming the command to run from the PR worktree, and exit before any tick, fetch-merge, bump, push, checks or merge.
#   Linked PR only, before any push (#756, scripts/lib/proof-replay.sh): the replay refuses to run inside the harness sandbox or
#      with a wrong replay setting, or with a body id box that is not a line of the frozen list (`replay-body`).
#   2. sync: refuse unless on the PR head branch with a clean tree; fetch the head branch and
#      fast-forward when the remote is ahead (a previous partial run), refuse when diverged.
#   3. bring the base in LOCALLY: fetch origin/<base>, `git merge --no-edit origin/<base>`. On conflict:
#      abort the merge and die. Exception: when only the version files (plugin.json, BUILD line)
#      conflict (the base bumped too), take the base's copy; step 4 recomputes them. No `gh pr update-branch`:
#      the local merge already makes the branch current, and bumping before it always conflicted.
#   3b. project specifics visibility (#265): after the base is merged, the diff of `.claude/lgtmgate/` and the
#      projectSpecifics / agentContext / baseBranch lines of `.claude/pipeline.config.json` against origin/<base> are printed under
#      one `lead-merge: Project specifics changed` line when non-empty. Never blocks, no flag; a custom projectSpecifics folder
#      is visible through the config-key diff only.
#   3c. guard surface visibility (#308): the diff against origin/<base> of eslint.config.js, .ls-lint.yml, ruff.toml,
#      scripts/guards.cjs, scripts/audit.cjs, .github/workflows/guards.yml and tests/templates/test-canonical-guards.sh, and of the
#      `commands` and `oneWayDoorPaths` keys of `.claude/pipeline.config.json`, is printed under one `lead-merge: Guard surface changed`
#      line when non-empty. Never blocks, no flag.
#   3d. audit on the merged tree (#526): `GUARDS_ONLY=audit node scripts/guards.cjs` (the entry CI runs) on the tree just merged from
#      origin/<base>; refuses before the bump and the push, naming the file and the count over. Engine repo only (needs scripts/guards.cjs).
#   3e. recount (#677): the README test counts rewritten from the suites on the merged tree, committed alone as
#      `chore: recount README tests (lead-merge)` before the bump (review_own_commits_only tolerates it). Engine repo only
#      (needs scripts/readme-recount.cjs); a red suite or a README without the count sentence refuses before the push.
#   4. bump from the merged tree: next version over max(branch, origin/<base>) (semver 2.0.0 precedence: X.Y.Z -> patch+1,
#      X.Y.Z-beta.N -> X.Y.Z-beta.(N+1)) in .claude-plugin/plugin.json
#      + BUILD line of workflows/deliver-pipeline.js (cutFrom = origin/<base> short sha), commit
#      `chore: bump X (lead-merge)`. Idempotent: skipped when the branch is already above origin/<base>
#      via such a bump commit. Consumer repos (#145): no .claude-plugin/plugin.json in the merged tree ->
#      log `no plugin manifest, version bump skipped` and continue; BUILD line edited only when present.
#   5. push once (only when local HEAD differs from the remote head).
#   5b. proof replay (#756, linked PR only; docs/proof-replay.md): the acceptance block rewritten from the frozen list with every
#      command box unticked, each command run in a fresh clone of the pushed SHA (`change` boxes also on the old version), the
#      fixture box replayed red/green, one comment posted. Environment refusal: exit 3; red proof: exit 1; nothing ticked on a
#      refusal. A valid green replay record on the same base, list, keys and tree stands for the run (#821): no command, no comment.
#      Either way the commit status `lgtmgate/proof-replay` is then set on the pushed SHA (#822); a failed write only warns (`replay-status`).
#      The commit status `lgtmgate/proof-replay` is not a CI check in any reading of step 6.
#   6. `noCi: true` on the base and nothing contradicting it (mode: no-ci, #771): no wait. Else wait until the PR reports the pushed sha with a check (bounded poll, cli/cli#7401), then ask whether
#      the base requires status checks (#156: classic protection, then rulesets; HTTP 403/404 = none; any other answer
#      refuses). Required (mode: required-checks): bounded wait for them to register, then a separately bounded wait
#      (LEAD_MERGE_REQUIRED_POLL_MAX) until every required name the base lists is reported (a check behind `needs:` registers late), then
#      gh pr checks --watch --fail-fast --required. None (mode: no-required-checks): poll `gh pr checks --json` until
#      the head's checks are green, restricted to config.ciChecks when set. A timeout names the mode.
#   7. linked PR: the base tip must still be the one merged in step 3 (`base-moved`), then the proven boxes are ticked (the body id
#      boxes checked against the list again; only this script ticks command boxes, never a human gate; no box may stay open on
#      the ticked body, the waived fixture box apart: `replay-body`); then gh pr merge --merge
#      --delete-branch --match-head-commit <pushed sha> (never the auto-merge flag).
#   8. read the PR back over REST (merged == true and merged_at set); only then close, with the comment
#      `Fixed by #<PR> (merged).`, each still-open issue named by a closing keyword (Closes/Fixes/Resolves #N or GH-N,
#      same repo, parsed from the body read BEFORE the merge). `Refs #N` is never closed. A failed merge or a
#      PR not read back as merged exits non-zero and touches no issue (#109).
# --cleanup (#168): once the read-back verified the merge, remove the merged worktree via scripts/cleanup-worktree.sh (scripts/lib/post-merge-cleanup.sh);
#   without the flag one offer line is printed. A cleanup refusal never changes the exit code. Afterwards prints the manual main-sync step and, in a
#   plugin repo, updates the local install (#731, scripts/lib/post-merge-install.sh: `claude plugin update <plugin>@<channel> --scope <scope>` for each
#   stale user-scope or main-checkout install found by `scripts/plugin-versions.sh --check`, never `--yes`) and prints the sessions to restart, with the
#   manual command of every install it did not update (other project; a linked-worktree record is informational, no command); a failure prints the old hint (#233) and never changes the exit code.
#   This script bumps, never the PR.
# Env: LEAD_MERGE_POLL_MAX (default 30), LEAD_MERGE_REQUIRED_POLL_MAX (default 180), LEAD_MERGE_POLL_SLEEP seconds (default 10).
set -euo pipefail
# #787 review 3: isolate every python3 call (here and in the sourced libs) from a json.py at the tree root; -I ignores PYTHON* env and cwd.
python3() { command python3 -I "$@"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/acceptance-check.sh
. "$SCRIPT_DIR/lib/acceptance-check.sh"
# shellcheck source=lib/review-check.sh
. "$SCRIPT_DIR/lib/review-check.sh"
# shellcheck source=lib/merge-gates.sh
. "$SCRIPT_DIR/lib/merge-gates.sh"
# shellcheck source=lib/list-gates.sh
. "$SCRIPT_DIR/lib/list-gates.sh"
# shellcheck source=lib/proof-replay.sh
. "$SCRIPT_DIR/lib/proof-replay.sh"
# shellcheck source=lib/shared-gates.sh
. "$SCRIPT_DIR/lib/shared-gates.sh"
# shellcheck source=lib/post-merge-cleanup.sh
. "$SCRIPT_DIR/lib/post-merge-cleanup.sh"
# shellcheck source=lib/post-merge-install.sh
. "$SCRIPT_DIR/lib/post-merge-install.sh"
# shellcheck source=lib/dependency-update.sh
. "$SCRIPT_DIR/lib/dependency-update.sh"
# shellcheck source=lib/no-ci-gate.sh
. "$SCRIPT_DIR/lib/no-ci-gate.sh"

MANIFEST=".claude-plugin/plugin.json"
WORKFLOW="workflows/deliver-pipeline.js"

die() { echo "lead-merge: $*" >&2; exit 1; }

export LM_ARGS="$*" # original arguments, printed by lm_gate_self_reference
PR=""; REPO=""; CLEANUP=0
while [ $# -gt 0 ]; do
  case "$1" in
    -R|--repo) [ $# -ge 2 ] || die "$1 needs a value"; REPO="$2"; shift 2 ;;
    --cleanup) CLEANUP=1; shift ;;
    --tick*) die "unknown option: $1 (the manual tick flags are gone: this script ticks the command boxes itself, after its replay)" ;;
    -*) die "unknown option: $1" ;;
    *) [ -z "$PR" ] || die "unexpected argument: $1"; PR="$1"; shift ;;
  esac
done
case "$PR" in ''|*[!0-9]*) die "usage: scripts/lead-merge.sh <pr-number> [-R owner/repo] [--cleanup]" ;; esac

# Repo resolution: -R flag, else .claude/pipeline.config.json "repo", else gh repo view.
if [ -z "$REPO" ] && [ -f .claude/pipeline.config.json ]; then
  REPO="$(python3 -c "import json; print(json.load(open('.claude/pipeline.config.json')).get('repo',''))" 2>/dev/null || true)"
fi
if [ -z "$REPO" ]; then
  REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)" || die "cannot resolve the repo (pass -R owner/repo)"
fi
[ -n "$REPO" ] || die "cannot resolve the repo (pass -R owner/repo)"

# --- 0. dependency update (#787) ---------------------------------------------------
# Rule: scripts/lib/dependency-update.sh. LM_DEP=1 only for the Dependabot account; its commits (every one by the account) and the clean tree are judged at 1a, before the base merge, audit or recount.
lm_dep_detect

# --- 1. acceptance checklist -------------------------------------------------
acceptance_read_pr_body "$PR" "$REPO" || die "cannot read PR #$PR body (or it holds a NUL byte); nothing bumped, nothing merged"
# header_issue_refs <keyword alternation>: `#N` and `GH-N` references in the body's header block (the issue closing, step 8)
header_issue_refs() { printf '%s\n' "$body" | issue_refs "$1" header; }
rc=0
[ "$LM_DEP" -eq 1 ] || { printf '%s\n' "$body" | acceptance_check_body || rc=$?; }
# open boxes (rc 1) of a linked PR are settled by the proof replay: that refusal waits for the link (step 1a2)
[ "$rc" -le 1 ] || die "PR #$PR acceptance gate failed (rc=$rc); nothing bumped, nothing merged"

LM_BASE="$(gh api "repos/$REPO/pulls/$PR" --jq .base.ref)" || LM_BASE=""
[ -n "$LM_BASE" ] || die "cannot read the base branch of PR #$PR; nothing bumped, nothing merged"
LM_DEFAULT="$(gh api "repos/$REPO" --jq .default_branch)" || LM_DEFAULT=""
[ -n "$LM_DEFAULT" ] || die "cannot read the default branch of $REPO; nothing bumped, nothing merged"
git fetch origin "+refs/heads/$LM_BASE:refs/remotes/origin/$LM_BASE" "+refs/heads/$LM_DEFAULT:refs/remotes/origin/$LM_DEFAULT" >/dev/null 2>&1 \
  || die "git fetch origin $LM_BASE $LM_DEFAULT failed"

# --- 1a. review freshness (#157) -------------------------------------------------
# The latest review verdict must name the PR head as it is NOW (before this script adds its own merge-from-base and bump commits); runs before the
# exceptions and every merge/push. The comments read here are the snapshot of the verdict of step 1a2.
lm_tmp="$(mktemp -d "${TMPDIR:-/tmp}/lead-merge.XXXXXX")"
pr_head="$(gh api "repos/$REPO/pulls/$PR" --jq .head.sha)" || die "cannot read the head sha of PR #$PR"
if [ "$LM_DEP" -eq 1 ]; then
  # a dependency update has no review marker, frozen list, exception, R2 waiver or parent close (#787): its commits are judged instead
  LM_ISSUE=""; export lm_tips=""
  lm_dep_commits "$pr_head"
else
gh api "repos/$REPO/issues/$PR/comments" --paginate > "$lm_tmp/comments.json" || die "cannot read the comments of PR #$PR"
lm_gate_review_fresh "$pr_head"

# --- 1a2. verdict and frozen list (#755) ----
lm_gate_list "$lm_tmp" "$body"
if [ "$rc" -ne 0 ] && { [ -z "$LM_ISSUE" ] || ! lm_open_boxes_replayable "$body"; }; then
  die "PR #$PR acceptance gate failed (rc=$rc); nothing bumped, nothing merged"
fi

# --- 1a3. a draft with a frozen list is not merged (#831): the ready replay takes it out of draft on green proofs ---
if [ -n "$LM_ISSUE" ]; then
  draft="$(gh api "repos/$REPO/pulls/$PR" --jq .draft)" || draft=""
  [ "$draft" = false ] || lm_replay_refuse replay-draft "pull request #$PR has a frozen list and does not read as ready for review (draft: ${draft:-unreadable})" 1
fi

# --- 1b. declared exceptions (#122) -------------------------------------------
# Format: `exception: <what> — <why> — #N` (em dash; ` -- ` also accepted). Only lines inside the acceptance markers.
lm_gate_declared_exceptions "$body" "$pr_head"

# --- 1b2. R2 waivers must be declared (#174) -----------------------------------
# Rule and scope: scripts/lib/merge-gates.sh (lm_gate_r2_waivers).
lm_gate_r2_waivers "$body" "$pr_head" "$lm_tmp"

# --- 1b2b. no closing keyword on an issue with open sub-issues (#656) ----------
# Rule: scripts/lib/merge-gates.sh (lm_gate_parent_close).
lm_gate_parent_close "$body" "$pr_head" "$lm_tmp"
fi

# --- 1b3. self-reference (#455) ---
# Rule: scripts/lib/merge-gates.sh (lm_gate_self_reference).
lm_gate_self_reference "$pr_head"

# --- proof replay preflight (#756; linked PR only, before any push) ------------
[ -z "$LM_ISSUE" ] || lm_replay_preflight

# --- 2. sync with the remote head branch ---------------------------------------
head_branch="$(gh pr view "$PR" -R "$REPO" --json headRefName -q .headRefName)" || die "cannot read PR #$PR head branch"
[ -n "$head_branch" ] || die "empty head branch for PR #$PR"
cur_branch="$(git rev-parse --abbrev-ref HEAD)"
[ "$cur_branch" = "$head_branch" ] || die "checkout is on '$cur_branch', PR #$PR head is '$head_branch': run from the PR worktree"
[ -z "$(git status --porcelain)" ] || die "working tree not clean"
git fetch origin "+refs/heads/$head_branch:refs/remotes/origin/$head_branch" || die "git fetch origin $head_branch failed"
local_sha="$(git rev-parse HEAD)"; remote_sha="$(git rev-parse "refs/remotes/origin/$head_branch")"
# the head the review check (step 1a) read must be the head this script goes on with (a push in between = re-run)
[ "$remote_sha" = "$pr_head" ] || die "FAIL: review-stale: the PR head moved to $remote_sha after the review check read $pr_head; re-run"
if [ "$local_sha" != "$remote_sha" ]; then
  if git merge-base --is-ancestor "$local_sha" "$remote_sha"; then
    git merge --ff-only "origin/$head_branch" || die "fast-forward to origin/$head_branch failed"
  elif git merge-base --is-ancestor "$remote_sha" "$local_sha"; then
    review_own_commits_only "$remote_sha" "$local_sha" "origin/$LM_BASE" \
      || die "FAIL: review-stale: the local branch holds commits above origin/$head_branch that are not this script's own (a bump, a recount or a merge of origin/$LM_BASE); push them and re-review, or drop them; nothing pushed"
    echo "lead-merge: local branch is ahead of origin/$head_branch (will be pushed)"
  else
    die "local $head_branch and origin/$head_branch have diverged; reconcile by hand"
  fi
fi

# --- 3. bring the base in locally (merge only) -----------------------------------
git fetch origin "+refs/heads/$LM_BASE:refs/remotes/origin/$LM_BASE" || die "git fetch origin $LM_BASE failed"
LM_BASE_SHA="$(git rev-parse "origin/$LM_BASE")" || die "cannot resolve origin/$LM_BASE"
lm_merge_base_in "$LM_BASE" \
  || die "merging origin/$LM_BASE conflicts (${LM_CONFLICTS:-unknown}); resolve in the worktree, push, have the new head reviewed, re-run. Nothing pushed."

# --- 3b. project specifics visibility (#265; not blocking) ------------------------------------------------------
# Every later run reads the specifics from the base, so a PR changing them changes every future prompt: print the diff of .claude/lgtmgate/
# and of the projectSpecifics / agentContext / baseBranch config lines, never refuse, no flag (a custom folder shows through the config-key diff alone).
spec_diff="$(git diff "origin/$LM_BASE...HEAD" -- .claude/lgtmgate/ 2>/dev/null || true)"
spec_cfg="$(git diff -U0 "origin/$LM_BASE...HEAD" -- .claude/pipeline.config.json 2>/dev/null | grep -E '^[+-][^+-].*(projectSpecifics|agentContext|baseBranch)' || true)"
if [ -n "$spec_diff" ] || [ -n "$spec_cfg" ]; then
  echo "lead-merge: Project specifics changed (not blocking: every later run reads these rules from the base; review them before the merge lands)"
  [ -n "$spec_cfg" ] && printf '%s\n' "$spec_cfg"
  [ -n "$spec_diff" ] && printf '%s\n' "$spec_diff"
fi

# --- 3c. guard surface visibility (#308; not blocking) ----------------------------------------------------------
# These files and config keys decide what the checks accept: a PR changing them changes the gate that judged it. Print the diff, never refuse, no flag; a missing config reads as {}.
guard_diff="$(git diff "origin/$LM_BASE...HEAD" -- eslint.config.js .ls-lint.yml ruff.toml scripts/guards.cjs scripts/audit.cjs .github/workflows/guards.yml tests/templates/test-canonical-guards.sh 2>/dev/null || true)"
guard_base_cfg="$(git show "origin/$LM_BASE:.claude/pipeline.config.json" 2>/dev/null || true)"
guard_head_cfg="$(git show HEAD:.claude/pipeline.config.json 2>/dev/null || true)"
guard_cfg="$(GUARD_BASE_CFG="$guard_base_cfg" GUARD_HEAD_CFG="$guard_head_cfg" GUARD_BASE_NAME="origin/$LM_BASE" python3 -c '
import difflib, json, os
def load(name):
    try:
        data = json.loads(os.environ.get(name) or "{}")
    except ValueError:
        data = {}
    if not isinstance(data, dict):
        data = {}
    return json.dumps({k: data.get(k) for k in ("commands", "oneWayDoorPaths") if k in data}, indent=2, sort_keys=True).splitlines()
print("\n".join(difflib.unified_diff(load("GUARD_BASE_CFG"), load("GUARD_HEAD_CFG"), os.environ["GUARD_BASE_NAME"] + ":.claude/pipeline.config.json", "HEAD:.claude/pipeline.config.json", lineterm="")))
' 2>/dev/null || true)"
if [ -n "$guard_diff" ] || [ -n "$guard_cfg" ]; then
  echo "lead-merge: Guard surface changed (not blocking: these files and config keys decide what the checks accept; review them before the merge lands)"
  [ -n "$guard_cfg" ] && printf '%s\n' "$guard_cfg"
  [ -n "$guard_diff" ] && printf '%s\n' "$guard_diff"
fi

# --- 3d. audit on the merged tree (#526) ---------------------------------------------------------------------------
# Two PRs green alone can break a per-file ceiling together (each added a line to a file at the ceiling). Run the audit CI runs, on the tree
# just built from main and before the bump and the push; engine repo only (a consumer has no scripts/guards.cjs). Never edits the baseline.
if lm_audit_applies; then
  audit_out="$(eval "$LM_AUDIT_COMMAND" 2>&1)" || { printf '%s\n' "$audit_out" >&2; die "the audit fails on the tree merged from origin/$LM_BASE (lines above: file, rule, count over); fix in the worktree, never raise scripts/audit-baseline.json, commit and push, have the new head reviewed, re-run. Nothing pushed."; }
fi

# --- 3e. README test recount (#677) ----------------------------------------------------------------------------------
# Another PR may have added a test case on the base: the README counts must follow, in a commit of this script (not a hand edit, which a review would refuse).
if lm_recount_applies; then
  lm_recount_readme || die "the README test recount failed on the tree merged from origin/$LM_BASE (a suite is red or the README has no count sentence); fix in the worktree, commit and push, have the new head reviewed, re-run. Nothing pushed."
fi

ver_of() { python3 -c "import json,sys; print(json.load(sys.stdin).get('version',''))"; }
# semver valid V | semver gt A B (rc 0 iff A > B) | semver next V (prints the next version); rc 2 = not a semver.
# Semver 2.0.0 precedence (section 11): a prerelease sorts below its release, numeric identifiers compare as numbers,
# build metadata is ignored. next: X.Y.Z -> X.Y.(Z+1); X.Y.Z-id.N -> X.Y.Z-id.(N+1); X.Y.Z-id (no numeric tail) -> X.Y.Z-id.1.
semver() {
  python3 - "$@" <<'PYSEMVER'
import re, sys
def parse(v):
    m = re.match(r"^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z.-]+)?$", v)
    if not m:
        sys.exit(2)
    return [int(m.group(1)), int(m.group(2)), int(m.group(3))], m.group(4).split(".") if m.group(4) else []
def key(v):
    core, pre = parse(v)
    return (core, 0 if pre else 1, [(0, int(i), "") if i.isdigit() else (1, 0, i) for i in pre])
op = sys.argv[1]
if op == "valid":
    parse(sys.argv[2])
elif op == "gt":
    sys.exit(0 if key(sys.argv[2]) > key(sys.argv[3]) else 1)
elif op == "next":
    core, pre = parse(sys.argv[2])
    if not pre:
        print("%d.%d.%d" % (core[0], core[1], core[2] + 1))
    else:
        pre = pre[:-1] + [str(int(pre[-1]) + 1)] if pre[-1].isdigit() else pre + ["1"]
        print("%d.%d.%d-%s" % (core[0], core[1], core[2], ".".join(pre)))
PYSEMVER
}

# the tree a replay record must name (#821): the base merged in, the version bump left out
LM_PREBUMP_TREE="$(review_prebump_tree)" || die "cannot read the tree of the merged head; nothing pushed"

# --- 4. bump from the merged tree (idempotent; plugin repo only, #145) ----------
# merged_ver / plugin_name: the version this merge lands and its plugin, for the update hint at the end (#233); empty in a consumer repo (no manifest).
merged_ver=""; plugin_name=""
if [ ! -f "$MANIFEST" ]; then
  echo "lead-merge: no plugin manifest, version bump skipped"
else
main_ver="$(git show "origin/$LM_BASE:$MANIFEST" | ver_of)"
branch_ver="$(ver_of < "$MANIFEST")"
plugin_name="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("name", ""))' "$MANIFEST")" || plugin_name=""
[ -n "$main_ver" ] && [ -n "$branch_ver" ] || die "cannot read versions (main='$main_ver' branch='$branch_ver')"
{ semver valid "$main_ver" && semver valid "$branch_ver"; } || die "version is not semver (main='$main_ver' branch='$branch_ver')"
have_build=0
if [ -f "$WORKFLOW" ] && grep -q '^const BUILD' "$WORKFLOW"; then have_build=1; fi

if semver gt "$branch_ver" "$main_ver" && git log -n 50 --format=%s "origin/$LM_BASE..HEAD" | grep -qxF "chore: bump $branch_ver (lead-merge)"; then
  echo "lead-merge: bump commit for $branch_ver already on the branch, skipping bump"
  merged_ver="$branch_ver"
else
  base_ver="$main_ver"
  if semver gt "$branch_ver" "$main_ver"; then base_ver="$branch_ver"; fi
  new_ver="$(semver next "$base_ver")" || die "cannot compute the next version of '$base_ver'"
  cut_from="$(git rev-parse --short "origin/$LM_BASE")"
  # the one bump writer (scripts/lib/review-check.sh): the replay of review_is_bump_commit runs the same function (#931)
  review_bump_write "$new_ver" "$cut_from" "$have_build" "$MANIFEST" "$WORKFLOW" || die "bump edit failed"
  git add "$MANIFEST"
  if [ "$have_build" = 1 ]; then git add "$WORKFLOW"; fi
  git commit -m "chore: bump $new_ver (lead-merge)" || die "bump commit failed"
  echo "lead-merge: bumped $base_ver -> $new_ver"
  merged_ver="$new_ver"
fi
fi

# --- 4b. dependency update (#787): only this run's own commits above the verified head, before any push (scripts/lib/dependency-update.sh) ---
[ "$LM_DEP" -ne 1 ] || lm_dep_before_push

# --- 5. push once --------------------------------------------------------------
pushed_sha="$(git rev-parse HEAD)"
if [ "$pushed_sha" != "$(git rev-parse "refs/remotes/origin/$head_branch")" ]; then
  git push origin "HEAD:$head_branch" || die "push to $head_branch failed"
else
  echo "lead-merge: origin/$head_branch already at HEAD, nothing to push"
fi

# --- 5b. proof replay (#756; linked PR only) -----------------------------------
if [ -n "$LM_ISSUE" ]; then
  lm_replay "$pushed_sha" "$LM_BASE_SHA" "$LM_PREBUMP_TREE"
  lm_set_proof_status "$pushed_sha" \
    || echo "lead-merge: replay-status: the commit status lgtmgate/proof-replay was not set on $pushed_sha; the merge goes on (a repository that requires the status blocks it on GitHub): check that the gh token may write commit statuses; see docs/consumer-reference.md (replay-status)" >&2
fi

# --- 6. CI on the pushed sha ---------------------------------------------------
# cli/cli#7401: right after a push `gh pr checks` can exit 1 ("no checks reported") or show the
# previous sha. Poll until the PR head is the pushed sha and at least one check is reported.
poll_max="${LEAD_MERGE_POLL_MAX:-30}"; poll_sleep="${LEAD_MERGE_POLL_SLEEP:-10}"
req_poll_max="${LEAD_MERGE_REQUIRED_POLL_MAX:-180}"
# The commit status of a replay record is not a CI check (#821): no reading below counts it.
REPLAY_STATUS="lgtmgate/proof-replay"
# #156: `--required` only reports checks the base requires, through classic branch protection or a ruleset. A base with
# neither (e.g. a private repo on GitHub Free: both APIs answer 403) never reports one, so decide the mode first.
# Steps 3-4 merge the PR's base, so the probes ask about it too.
base_branch="$LM_BASE"
# api_probe <path> [pages]: GET repos/$REPO/<path>. rc 0 + body on stdout; rc 1 on HTTP 403/404 (feature off, nothing set; the
# captured text, gh's own last line included, is on stdout so the caller can tell the answers apart); rc 2 on anything else, a
# rate-limit 403 included (message on stderr). gh ends its stderr with "... (HTTP <code>)". With `pages` (#962) the read follows
# every page (`--paginate` prints one JSON array per page, one after the other) and stdout is ONE JSON array of them all; a page
# that is not an array, or text that does not parse, is rc 2.
api_probe() {
  local out rc=0
  if [ "${2:-}" = pages ]; then out="$(gh api "repos/$REPO/$1" --paginate 2>&1)" || rc=$?; else out="$(gh api "repos/$REPO/$1" 2>&1)" || rc=$?; fi
  if [ "$rc" -eq 0 ]; then
    [ "${2:-}" = pages ] || { printf '%s' "$out"; return 0; }
    printf '%s' "$out" | python3 -c '
import json, sys
text, dec, i, rows = sys.stdin.read(), json.JSONDecoder(), 0, []
while True:
    while i < len(text) and text[i].isspace():
        i += 1
    if i >= len(text):
        break
    page, i = dec.raw_decode(text, i)
    if not isinstance(page, list):
        raise ValueError("a page is not an array")
    rows += page
print(json.dumps(rows))' 2>/dev/null && return 0
    echo "lead-merge: gh api repos/$REPO/$1 gave a page that is not a JSON array" >&2; return 2
  fi
  case "$out" in *"rate limit"*) ;; *"(HTTP 403)"*|*"(HTTP 404)"*) printf '%s' "$out"; return 1 ;; esac
  echo "lead-merge: gh api repos/$REPO/$1 failed: $out" >&2; return 2
}
# base_requires_checks: rc 0 = $base_branch requires status checks, 1 = none, 2 = probe inconclusive. Two sources, the
# two `gh pr checks --required` reads: classic protection (200 only with required status checks enabled) and rulesets
# (`rules/branches/<base>`, every page, lists the active rules, one of type required_status_checks with contexts). The replay
# status alone, in either source, is none; an unreadable protection body is required.
# The classic read answers 404 `Branch not protected` when none is set, and 403/404 otherwise when the token may not read it
# (#962). Only the exact line `gh: Branch not protected (HTTP 404)` (observed, not documented) is conclusive; every other 403/404
# is "not readable". Decision (a 404 `Not Found` from a token without the right looks like none):
#   classic none       -> the rules decide: yes = 0, anything else = 1 (as before)
#   classic not read   -> rules readable with rules: yes = 0, no = 1 (one notice line); no rule or unreadable: `branches/<base>`
#                         .protected exactly false = 1, true / failed / empty = 2 (cannot tell, refused)
#   classic 200        -> as before
# Residual limit: a classic protection hidden from the token next to a readable ruleset with no status check reads as none; GitHub
# still refuses the merge, only the wait is wrong. A base name holding `/` goes raw into the protection and rules paths.
base_requires_checks() {
  local body rc=0 verdict classic=none prot
  body="$(api_probe "branches/$base_branch/protection/required_status_checks")" || rc=$?
  case "$rc" in
    0) printf '%s' "$body" | STATUS="$REPLAY_STATUS" python3 -c '
import json, os, sys
d = json.load(sys.stdin)
names = list(d.get("contexts") or []) + [c.get("context") for c in d.get("checks") or []]
sys.exit(0 if names and all(n == os.environ["STATUS"] for n in names) else 1)' 2>/dev/null || return 0 ;;
    1) case "$body" in *"gh: Branch not protected (HTTP 404)") ;; *) classic=unreadable ;; esac ;;
    *) return 2 ;;
  esac
  rc=0
  body="$(api_probe "rules/branches/$base_branch?per_page=100" pages)" || rc=$?
  case "$rc" in 0) ;; 1) body=""; verdict=unreadable ;; *) return 2 ;; esac
  if [ "$rc" -eq 0 ]; then
    verdict="$(printf '%s' "$body" | STATUS="$REPLAY_STATUS" python3 -c '
import json, os, sys
rules = json.load(sys.stdin)
required = [c for r in rules if r.get("type") == "required_status_checks" for c in (r.get("parameters") or {}).get("required_status_checks") or []]
print("yes" if any(c.get("context") != os.environ["STATUS"] for c in required) else ("no" if rules else "empty"))' 2>/dev/null)" || verdict=""
  fi
  case "$verdict" in
    yes) return 0 ;;
    no) [ "$classic" = none ] || echo "lead-merge: the classic protection of $base_branch could not be read; judged on its rules"; return 1 ;;
    empty|unreadable) [ "$classic" = none ] && return 1
      prot="$(lm_branch_protected)" || return 2
      [ "$prot" = false ] && return 1
      return 2 ;;
    *) return 2 ;;
  esac
}
# cli/cli#7401 poll (step 6 header): the PR head is the pushed sha with at least one reported check.
wait_reported_check() {
  local seen=0 n=0
  while [ "$n" -lt "$poll_max" ]; do
    n=$((n + 1))
    if gh pr view "$PR" -R "$REPO" --json headRefOid,statusCheckRollup 2>/dev/null | PUSHED="$pushed_sha" STATUS="$REPLAY_STATUS" python3 -c '
import json, os, sys
d = json.load(sys.stdin)
checks = [c for c in d.get("statusCheckRollup") or [] if c.get("context") != os.environ["STATUS"]]
sys.exit(0 if d.get("headRefOid") == os.environ["PUSHED"] and checks else 1)' 2>/dev/null; then
      seen=1; break
    fi
    sleep "$poll_sleep"
  done
  [ "$seen" -eq 1 ] || die "PR #$PR never reported checks for $pushed_sha after $poll_max polls$(lm_no_ci_hint); not merging"
}
# #771: noCi declared on the base, no workflow, base branch not protected, no check run or commit status (scripts/lib/no-ci-gate.sh): no wait (mode no-ci).
mode=""
if lm_no_ci_repo; then
  mode="no-ci"; echo "lead-merge: $REPO declares noCi, no workflow, $base_branch is not protected (mode: no-ci); not waiting for a reported check"
else
  wait_reported_check
fi
# watch_head_checks (mode no-required-checks): `gh pr checks` has no name filter and rejects --watch with --json, so poll
# the JSON. Scope = config.ciChecks when set (a name not reported yet is "missing", bounded by poll_max like the
# registration race below), else every reported check. fail/cancel dies at once (--fail-fast); pending is waited out.
watch_head_checks() {
  local n=0 out state
  while :; do
    out="$(gh pr checks "$PR" -R "$REPO" --json name,bucket 2>/dev/null || true)"
    state="$(printf '%s' "$out" | STATUS="$REPLAY_STATUS" python3 -c '
import json, os, sys
try:
    names = json.load(open(".claude/pipeline.config.json")).get("ciChecks") or []
except (OSError, ValueError):
    names = []
rows = [r for r in json.load(sys.stdin) if r.get("name") != os.environ["STATUS"]]
have = [r.get("name") for r in rows]
scope = [r for r in rows if not names or r.get("name") in names]
gone = [x for x in names if x not in have] if names else ([] if rows else ["(none)"])
bad = [r.get("name") for r in scope if r.get("bucket") in ("fail", "cancel")]
if bad:
    print("fail " + ",".join(bad))
elif gone:
    print("missing " + ",".join(gone))
elif any(r.get("bucket") not in ("pass", "skipping") for r in scope):
    print("pending")
else:
    print("pass")' 2>/dev/null)" || state="missing (unreadable)"
    case "$state" in
      pass) return 0 ;;
      fail*) die "CI checks failed (${state#fail }); not merging" ;;
      pending) ;;
      *) n=$((n + 1)); [ "$n" -lt "$poll_max" ] || die "PR #$PR never reported its checks (${state#missing }) after $poll_max polls (mode: $mode); not merging" ;;
    esac
    sleep "$poll_sleep"
  done
}
# only_replay_status <`gh pr checks` text: one tab separated row per check, name first>: rc 0 when every row is the replay status
only_replay_status() {
  printf '%s\n' "$1" | awk -F '\t' -v name="$REPLAY_STATUS" 'NF == 0 { next } $1 == name { mine = 1; next } { other = 1 } END { exit !(mine && !other) }'
}
# required_check_names: print the required check names of $base_branch, one per line, from both sources of
# base_requires_checks, without the replay status. rc 2 when a probe is inconclusive.
required_check_names() {
  local body rc=0
  body="$(api_probe "branches/$base_branch/protection/required_status_checks")" || rc=$?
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
  body="$(api_probe "rules/branches/$base_branch?per_page=100" pages)" || rc=$?
  case "$rc" in 0) ;; 1) return 0 ;; *) return 2 ;; esac
  printf '%s' "$body" | STATUS="$REPLAY_STATUS" python3 -c '
import json, os, sys
rules = json.load(sys.stdin)
names = [c.get("context") for r in rules if r.get("type") == "required_status_checks" for c in (r.get("parameters") or {}).get("required_status_checks") or []]
print("\n".join(sorted({n for n in names if n and n != os.environ["STATUS"]})))' || return 2
}
# missing_required_checks <`gh pr checks` text>: print each name of $REQUIRED_NAMES that is not the first column of any row.
missing_required_checks() {
  printf '%s\n' "$1" | NAMES="$REQUIRED_NAMES" awk -F '\t' 'BEGIN { n = split(ENVIRON["NAMES"], a, "\n") } { have[$1] = 1 } END { for (i = 1; i <= n; i++) if (a[i] != "" && !(a[i] in have)) print a[i] }'
}
req=""
if gh pr checks --help 2>&1 | grep -q -- --required; then req="--required"; fi
mode="${mode:-required-checks}"
if [ -n "$req" ] && [ "$mode" != "no-ci" ]; then
  has_rc=0; base_requires_checks || has_rc=$?
  case "$has_rc" in
    0) ;;
    1) req=""; mode="no-required-checks"
       echo "lead-merge: $base_branch requires no status checks (mode: $mode); watching the head's checks (config.ciChecks when set)" ;;
    *) die "cannot tell whether $base_branch requires status checks; not merging (protection-unreadable, see docs/consumer-reference.md)" ;;
  esac
fi
if [ "$mode" = "no-ci" ]; then :
elif [ "$mode" = "no-required-checks" ]; then
  watch_head_checks
else
  # Required checks can register after other workflows (CodeQL): `--required` then exits 1 with
  # "no required checks reported". Keep polling (same bound) until they appear.
  if [ -n "$req" ]; then
    n=0
    # Capture first: under pipefail a `gh ... | grep -q` condition takes gh's exit 1 and never loops.
    while out="$(gh pr checks "$PR" -R "$REPO" --required 2>&1 || true)"; printf '%s' "$out" | grep -q 'no required checks reported' || only_replay_status "$out"; do
      n=$((n + 1))
      [ "$n" -lt "$poll_max" ] || die "PR #$PR never reported its required checks after $poll_max polls (mode: $mode on $base_branch); not merging"
      sleep "$poll_sleep"
    done
    # Completeness: a required check behind `needs:` is not listed yet, and --watch only watches listed checks.
    REQUIRED_NAMES="$(required_check_names)" || die "cannot read the required check names of $base_branch; not merging"
    n=0
    while :; do
      missing="$(missing_required_checks "$out" | paste -sd, -)"
      [ -n "$missing" ] && missing_list="$missing" || break
      n=$((n + 1))
      [ "$n" -lt "$req_poll_max" ] || die "PR #$PR required check(s) $missing_list never reported after $req_poll_max polls (mode: $mode on $base_branch); not merging"
      sleep "$poll_sleep"
      out="$(gh pr checks "$PR" -R "$REPO" --required 2>&1 || true)"
    done
  fi
  if [ -n "$req" ]; then
    gh pr checks "$PR" -R "$REPO" --watch --fail-fast "$req" || die "CI checks failed; not merging"
  else
    gh pr checks "$PR" -R "$REPO" --watch --fail-fast || die "CI checks failed; not merging"
  fi
fi

# --- 6b. dependency update (#787): the proof is CI on the pushed head; `--watch` can return before a late or pending row ---
if [ "$LM_DEP" -eq 1 ] && [ "$mode" = "required-checks" ]; then
  dep_rows="$(gh pr checks "$PR" -R "$REPO" $req 2>&1 || true)"
  lm_dep_rows_green "$dep_rows" || lm_dep_refuse "checks on the pushed head are not all green"
fi

# --- 7. merge ------------------------------------------------------------------
[ -z "$LM_ISSUE" ] || { lm_replay_base_moved; lm_replay_tick; }
gh pr merge "$PR" -R "$REPO" --merge --delete-branch --match-head-commit "$pushed_sha" || die "gh pr merge failed"

# --- 8. verified merge -> close the referenced issues (#109) ---------------------
# Never trust the merge exit code alone: read the PR back (REST, not GraphQL) before closing anything.
merged="$(gh api "repos/$REPO/pulls/$PR" --jq .merged)" || die "cannot read PR #$PR back after merge; no issue closed"
merged_at="$(gh api "repos/$REPO/pulls/$PR" --jq .merged_at)" || die "cannot read PR #$PR merged_at; no issue closed"
{ [ "$merged" = "true" ] && [ -n "$merged_at" ] && [ "$merged_at" != "null" ]; } \
  || die "PR #$PR is not merged (merged=$merged merged_at=$merged_at); no issue closed"
# Closing keywords in the header block ONLY (#119, see header_issue_refs); `Refs #N` never matches.
closing_issues=""   # a Dependabot body quotes upstream `Fixes #N`: it never closes a local issue (#787)
if [ "$LM_DEP" -ne 1 ]; then
  closing_issues="$(header_issue_refs 'close[sd]?|fix(?:e[sd])?|resolve[sd]?')" || die "cannot parse closing references; PR #$PR is merged, close issues by hand"
fi
close_failed=0
for issue in $closing_issues; do
  state="$(gh api "repos/$REPO/issues/$issue" --jq .state)" || { echo "lead-merge: cannot read issue #$issue state" >&2; close_failed=1; continue; }
  [ "$state" = "open" ] || { echo "lead-merge: issue #$issue is $state, left untouched"; continue; }
  if gh api -X POST "repos/$REPO/issues/$issue/comments" -f body="Fixed by #$PR (merged)." >/dev/null \
     && gh api -X PATCH "repos/$REPO/issues/$issue" -f state=closed -f state_reason=completed >/dev/null; then
    echo "lead-merge: closed issue #$issue"
  else
    echo "lead-merge: failed to close issue #$issue" >&2; close_failed=1
  fi
done
# the main checkout, read before a --cleanup removes the worktree this script runs from (used by lm_post_merge_install, #731)
LM_MAIN_CHECKOUT="$(git worktree list --porcelain 2>/dev/null | awk '/^worktree /{sub(/^worktree /,""); print; exit}')" || LM_MAIN_CHECKOUT=""
export LM_MAIN_CHECKOUT
lm_post_merge_cleanup "$CLEANUP" # #168: only here, after the verified read-back; never changes the exit code

echo "lead-merge: PR #$PR merged. Next manual step: in the main checkout run 'git fetch origin && git merge --ff-only origin/$LM_BASE'."
# #233, #731: the merged engine only runs once the installed plugin is updated and the session restarted (a plugin repo only); the update
# itself runs here for the user and main-checkout installs, the rest is printed with its command (scripts/lib/post-merge-install.sh)
if [ -n "$merged_ver" ] && [ -n "$plugin_name" ]; then
  lm_post_merge_install "$plugin_name" "$merged_ver"
fi
[ "$close_failed" -eq 0 ] || die "PR #$PR merged, but some referenced issues could not be closed; close them by hand"
