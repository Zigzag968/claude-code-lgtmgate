# Real-environment trial of `replayPath` (#791)

Status: run on 2026-12-16 outside the sandbox by the Lead (result below). The trial needs the network (`npm ci`, `pip install`) and a clone of `origin`; the pipeline agent cannot run outside its sandbox (`replay-network` inside it, and the hook refuses `dangerouslyDisableSandbox`). A person or the Lead runs it outside the sandbox and appends the result below. The result line is written only after the trial has run.

## Command (from the pushed branch checkout, outside the sandbox)

```
node scripts/lib/proof-replay.cjs config < .claude/pipeline.config.json > <scratch>/settings.json
# <scratch>/list.json: one non-regression box, command: ruff --version | command grep -F 0.16.10
PATH="$(dirname "$(command -v node)"):/usr/bin:/bin:/usr/sbin:/sbin" node scripts/lib/proof-replay.cjs run <scratch>/list.json <scratch>/settings.json main <base-sha> <head-sha> <scratch>/results.json --source "$PWD"
```

The settings are those of the branch (with `replayPath: [".venv/bin"]`) and the real `replayPrepare`. Expected: exit 0, the box passes.

## Result

Run 2026-12-16 outside the sandbox, from the branch checkout, head 4fa6e7f, base ad88410, real `replayPrepare` (`npm ci`, venv, pinned ruff), PATH reduced to node and the system folders. With that PATH alone `command -v ruff` finds nothing (exit 1). The one box `ruff --version | command grep -F 0.16.10` passed: exit 0, results `{"boxes":{"1":{"first":0,"code":0}},"green":true}`.

trial-result: pass

Attempt in the sandbox, 2026-12-16: exit 3, `replay-network	origin cannot be reached` (expected under the sandbox; not a trial result).
