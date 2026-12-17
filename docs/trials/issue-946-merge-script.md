# Trial record: base merge and bump commit of the merge script (#946)

Real-environment trial (`.claude/rules/slice-trial.md`), redone after the independent re-read of the first round. What really ran: the real `scripts/lead-merge.sh` of this branch (the one a merge runs), the real git of this machine, a scratch repository under `$TMPDIR` (a bare origin, a clone, a `feat/x` branch, a `main` that moves), and the fake `gh` of `tests/scripts/lib/lead-merge-fixture.sh` (the only stub: the forge). Nothing of this repository, its issues or its pull requests was touched.

The first run of this trial merged through `lm_merge_base_in` on a file where a plain merge and the replay agree, so it proved nothing about `diff.algorithm`. This one uses a file where they really differ (section 1 is the control), and runs the whole script (section 2), with `diff.algorithm=patience` and `core.abbrev=5` set locally. Section 3 runs the whole script with a `git` shim first on PATH that reports `git version 2.37.1`.

## Run: `bash trial946.sh <worktree>` (kept under `$TMPDIR`; the file is quoted below)

```
git version 2.54.0 (Apple Git-157)
--- 1. control: a plain git merge under diff.algorithm=patience vs the replay
diff.algorithm=patience
Auto-merging f
plain merge tree: 9bad4b6c345142f80c496ed3e72470be9f12fec7
merge-tree tree : 1ff44d587e9f97e4d88dc88d13e7a06b145d9eba
review_is_base_merge rc=1
--- 2. the real scripts/lead-merge.sh under the same patience setting
lead-merge rc=0
lead-merge: bumped 0.8.80 -> 0.8.81
lead-merge: PR #7 merged. Next manual step: in the main checkout run 'git fetch origin && git merge --ff-only origin/main'.
const BUILD = { plugin: 'lgtmgate', version: '0.8.81', cutFrom: '00bdd' }
review_is_base_merge (merge commit) rc=0
review_is_bump_commit rc=0
--- 3. the real scripts/lead-merge.sh with a git 2.37.1 shim first on PATH
lead-merge rc=1
lead-merge: FAIL: git-too-old: git 2.37.1 has no git merge-tree --write-tree; git 2.38 or newer is needed; see docs/consumer-reference.md (git-too-old)
FAIL lines: 1
HEAD unchanged: yes; pushes: 0 bytes
```

Reading: (1) a plain `git merge` under `diff.algorithm=patience` gives tree 9bad4b6, the replay's `git merge-tree --write-tree` gives 1ff44d5 and `review_is_base_merge` answers rc 1: the divergence is real on this git. (2) The real script merges the same branch under the same setting (it runs the merge with `diff.algorithm=histogram`), the pushed merge commit is recognised by `review_is_base_merge` (rc 0), the bump with a 5-hex `cutFrom` (`core.abbrev=5`) by `review_is_bump_commit` (rc 0), and the PR is merged. (3) With the 2.37.1 shim the script stops before any merge with exactly one `FAIL` line naming `git-too-old`, the 2.38 needed and the `docs/consumer-reference.md` entry; HEAD is unchanged and nothing was pushed.

Expected: section 1 rc 1, section 2 rc 0 with both replays rc 0, section 3 rc 1 with one `FAIL: git-too-old` line, HEAD unchanged, 0 bytes pushed. Held.

## The script

```bash
#!/usr/bin/env bash
# trial946.sh <worktree>: the real scripts/lead-merge.sh of the branch, the real git, a scratch repo under $TMPDIR (fake gh and bare origin of
# tests/scripts/lib/lead-merge-fixture.sh), diverging file under diff.algorithm=patience, core.abbrev=5, a git 2.37.1 shim.
set -uo pipefail
ROOT="$1"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/trial946.XXXXXX")"
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"
export CLAUDE_CONFIG_DIR="$BASE/uc"; mkdir -p "$BASE/uc"
. "$ROOT/scripts/lib/review-check.sh"
printf 'Reviewed.\n\n<!-- acceptance:start -->\n- [x] done\n<!-- acceptance:end -->\n' > "$BASE/ord.md"
lines() { printf '%s' "$1" | tr '|' '\n'; }
P_BASE='}|b|x|{|{||{|a||{||}|{|{|b|b|{|}|{||b|{||{|}|'
P_OURS='}|}|b|}|}|b|x|{|{|}|b|x|{|{||n4||{|a||{||}|{|{|b|b|{|{||b|{||{|}|'
P_THEIRS='}|b|x|}|b|x|{|{||{|a||{||}|{|{|b||}|{|{|b|b|{|}|{||b|{||{|}|'
export GIT_CONFIG_GLOBAL=/dev/null
echo "$(git --version)"
echo "--- 1. control: a plain git merge under diff.algorithm=patience vs the replay"
D="$(setup t1)"; w="$D/work"
( cd "$w" && git checkout -q main && lines "$P_BASE" > f && git add -A && git commit -qm base && git push -q origin main \
    && git checkout -q feat/x && git merge -q --no-edit main && lines "$P_OURS" > f && git add -A && git commit -qm ours && git push -q origin feat/x ) >/dev/null 2>&1
main_commit "$D" 0 f "$(lines "$P_THEIRS")"
( cd "$w" && git fetch -q origin && git config diff.algorithm patience ) >/dev/null 2>&1
pre="$(git -C "$w" rev-parse HEAD)"
echo "diff.algorithm=$(git -C "$w" config diff.algorithm)"
( cd "$w" && git merge -q --no-edit origin/main; echo "plain merge tree: $(git rev-parse 'HEAD^{tree}')"; echo "merge-tree tree : $(git merge-tree --write-tree --no-messages "$pre" origin/main | sed -n 1p)"; review_is_base_merge HEAD origin/main; echo "review_is_base_merge rc=$?" )
git -C "$w" reset -q --keep "$pre"
echo "--- 2. the real scripts/lead-merge.sh under the same patience setting"
git -C "$w" config core.abbrev 5
run "$D" "$BASE/ord.md"; echo "lead-merge rc=$?"
grep -E 'FAIL|bumped|PR #7 merged' "$D/out"
git --git-dir="$D/origin.git" show feat/x:workflows/deliver-pipeline.js
( cd "$w" && git fetch -q origin && git merge -q --ff-only origin/feat/x && review_is_base_merge HEAD~1 origin/main; echo "review_is_base_merge (merge commit) rc=$?"; review_is_bump_commit HEAD; echo "review_is_bump_commit rc=$?" )
echo "--- 3. the real scripts/lead-merge.sh with a git 2.37.1 shim first on PATH"
D="$(setup t3)"; main_commit "$D" 0 m.txt main
mkdir -p "$BASE/shim"
printf '#!/bin/sh\ncase "$1" in\n  --version) echo "git version 2.37.1"; exit 0 ;;\n  merge-tree) exit 129 ;;\nesac\nexec "%s" "$@"\n' "$(command -v git)" > "$BASE/shim/git"; chmod +x "$BASE/shim/git"
pre="$(git -C "$D/work" rev-parse HEAD)"
RUN_ENV="PATH=$BASE/shim:$BASE/bin:$PATH" run "$D" "$BASE/ord.md"; echo "lead-merge rc=$?"
grep -E 'FAIL' "$D/out"; echo "FAIL lines: $(grep -c FAIL "$D/out")"
echo "HEAD unchanged: $([ "$(git -C "$D/work" rev-parse HEAD)" = "$pre" ] && echo yes || echo no); pushes: $(wc -c < "$D/pushes" | tr -d ' ') bytes"
```

trial-result: pass
