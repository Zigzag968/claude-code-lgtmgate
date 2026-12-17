# Real-environment trial of the replay fixes (#974)

Status: run on 2026-12-17 outside the sandbox by the Lead session (not by a pipeline agent, which cannot leave its sandbox). The trial needs the network (`npm ci`, `pip install`) and a clone of `origin`. Recipe: `fixtures/replay-path-trial.md` (#791).

## Command (from the pushed branch checkout, outside the sandbox)

```
node scripts/lib/proof-replay.cjs config < .claude/pipeline.config.json > <scratch>/settings.json
# <scratch>/list.json: one non-regression box, command: ruff --version | command grep -F 0.16.10
PATH="$(dirname "$(command -v node)"):/usr/bin:/bin:/usr/sbin:/sbin" node scripts/lib/proof-replay.cjs run <scratch>/list.json <scratch>/settings.json main <base-sha> <head-sha> <scratch>/results.json --source "$PWD"
```

## Result

Run 2026-12-17 outside the sandbox, from the branch checkout, head 94c792cfef09ab31b6cd8575851c6cfda4ab400d (pushed, the branch merged with main after #981 and #983), base bca3a16d2283ea79706c2a990895afccfcd36014, settings of the branch: `replayPrepare` = `npm ci && python3 -m venv .venv && .venv/bin/pip install ruff==0.16.10` and `replayPath` = `[".venv/bin"]`, PATH reduced to node and the system folders. The one box `ruff --version | command grep -F 0.16.10` passed: exit 0, results `{"boxes":{"1":{"first":0,"code":0}},"green":true}`. The shell that ran the box was resolved before the folders were put on PATH; the folders were resolved once after `replayPrepare`.

trial-result: pass
