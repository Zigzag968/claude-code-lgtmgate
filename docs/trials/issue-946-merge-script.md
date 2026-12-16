# Trial record: base merge and bump commit of the merge script (#946)

Real-environment trial (`.claude/rules/slice-trial.md`): the real git of this machine, the real `scripts/lib/review-check.sh` and `scripts/lib/shared-gates.sh` of this branch sourced in a scratch repository under `$TMPDIR` (a bare origin, a clone, a `feat` branch and a moved `main`), `diff.algorithm=patience` and `core.abbrev=5` set locally. The script (kept under `$TMPDIR`, `trial946.sh`) merges the base through `lm_merge_base_in`, replays it with `review_is_base_merge`, writes a bump with `review_bump_write`, replays it with `review_is_bump_commit`, then runs the base replay with a `git` shim first on PATH that reports `git version 2.37.1` and exits 129 on `merge-tree`. No remote of this repository, issue or pull request was touched.

## Run: `bash $TMPDIR/trial946.sh <worktree>`

```
git version 2.54.0 (Apple Git-157)
--- merge under diff.algorithm=patience
patience
lm_merge_base_in rc=0
review_is_base_merge rc=0
--- bump with core.abbrev=5
cutFrom=c6366
const BUILD = { plugin: 'lgtmgate', version: '0.8.81', cutFrom: 'c6366' };
review_is_bump_commit rc=0
--- git shim 2.37.1
FAIL: git-too-old: git 2.37.1 has no git merge-tree --write-tree; git 2.38 or newer is needed; see docs/consumer-reference.md (git-too-old)
review_is_base_merge rc=1
```

Expected: the merge under `diff.algorithm=patience` is recognised (rc 0); a bump with a 5-hex cutFrom (`core.abbrev=5`) and a BUILD line ending with `;` is recognised as the script's own (rc 0); with the 2.37.1 shim the refusal names `FAIL: git-too-old`, the 2.38 needed and `docs/consumer-reference.md (git-too-old)` (rc 1). Held.

trial-result: pass
