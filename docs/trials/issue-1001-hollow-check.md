# Real-environment trial of the hollow check before the review (#1001)

Status: run on 2026-12-18 inside the sandbox of the pipeline session (`printenv SANDBOX_RUNTIME` printed `1`), on head 8c47388ad57568da5deedf335001f8b20f30c55d of `feat/issue-1001`, base 6190e5647c45be5ed260ab0659f97f7f411a37b5.

sandbox-runtime: set

## A. The real engine on a real repository with a local origin

A bare clone of the branch served as `origin`, a second clone of it as the working repository, the settings read by `node scripts/lib/proof-replay.cjs config < .claude/pipeline.config.json`. Three `change` boxes: ac:1 `test -f tests/scripts/test-ready-replay.sh` expecting 0 (the file exists on the old version: hollow), ac:2 `test -f scripts/lib/hollow-codes.cjs` expecting 0 (the file is new: not hollow), ac:3 expecting 1 (not judged inside a sandbox).

```
node scripts/lib/proof-replay.cjs run <list> <settings> main <base-sha> <head-sha> <results> --source "$PWD" --all-reds --hollow-only
```

Exit 1 after 10 s, output `replay-hollow	change box ac:1 already gives its expected code 0 on the old version`, results `{"boxes":{"1":{"old":0},"2":{"old":1},"3":{}},"unjudged":[3],"red":[1]}`.

## B. The real ready replay on the pull request

```
bash scripts/ready-replay.sh 1005 --hollow-only -R Zigzag968/claude-code-lgtmgate --dir <worktree> --token 2026-12-18T09:00:00Z
```

Exit 0. The SSH origin could not be read from the sandbox, so the script read it over HTTPS with the GitHub CLI, then printed `ready-replay: hollow check green on 8c47388ad57568da5deedf335001f8b20f30c55d (list of issue #1001): no change box passes on the old version; nothing written`. Result file `.pipeline/ready-replay-1005`: `REPLAY 2026-12-18T09:00:00Z 0 yes 0 -`. Nothing was posted, ticked or undrafted.

trial-seconds: 49

Declared limit: a real workflow run's trace (`hollow-check:*`) cannot be shown here, since the run that delivers this change executes the engine of its dispatch time (self-reference); the first real runs are read in #1002.

trial-result: pass
