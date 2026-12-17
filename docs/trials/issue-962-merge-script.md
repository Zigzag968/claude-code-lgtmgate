# Trial record: reads of the merge script (#962)

Real-environment trial (`.claude/rules/slice-trial.md`): the real `gh` (authenticated, real network) against the real repository `Zigzag968/claude-code-lgtmgate`, base `main`. The real functions `api_probe`, `base_requires_checks`, `required_check_names` (from `scripts/lib/base-checks.sh`), `lm_branch_protected` (from `scripts/lib/no-ci-gate.sh`) and `issue_refs` (from `scripts/lib/merge-gates.sh`) are extracted from this branch by a small script kept under `$TMPDIR` and run with `REPO=Zigzag968/claude-code-lgtmgate`, `base_branch=main`. Reads only: no issue, pull request, comment or merge was created or changed anywhere.

Tools: `git version 2.54.0 (Apple Git-157)`, `gh version 2.101.0 (2026-09-15)`.

## Real answers observed before the run (2026-12-16, read only)

`gh api repos/Zigzag968/claude-code-lgtmgate/branches/main/protection/required_status_checks` (exit 1):

```
{"message":"Branch not protected","documentation_url":"https://docs.github.com/rest/branches/branch-protection#get-status-checks-protection","status":"404"}gh: Branch not protected (HTTP 404)
```

`gh api "repos/Zigzag968/claude-code-lgtmgate/rules/branches/main?per_page=100" --paginate --jq 'map(.type)'`:

```
["deletion","non_fast_forward","required_status_checks","pull_request"]
```

## Run: `bash $TMPDIR/trial962.sh`

The classic read answers `Branch not protected` (conclusive none), the rules (read through `--paginate`) carry the two required checks:

```
base_requires_checks rc=0
required_check_names:
guards
smoke-install
issue_refs:
30
31
```

Expected: `base_requires_checks` rc 0 (the base requires status checks through its ruleset), the two names `guards` and `smoke-install`, and `issue_refs` reading `Closes GH-30` and `Closes #31` from the body `Closes GH-30` / `Closes #31`. Held.

trial-result: pass
