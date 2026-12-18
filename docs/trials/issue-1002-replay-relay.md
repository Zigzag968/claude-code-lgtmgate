# Trial record: an older bin/ first on the PATH hands the replay call to the engine's version (#1002)

Real-environment trial (`.claude/rules/slice-trial.md`): the real `bin/lgtmgate-ready-replay` and `scripts/ready-replay.sh` of the branch, run through a real nested `claude -p` session (claude `2.1.352 (Claude Code)`, model haiku, one allowed Bash call that runs the commands below and prints their output). Two plugin copies of the branch sit as siblings in one scratch cache, `<scratch>/cache/1.0.0/` (its `.claude-plugin/plugin.json` says `1.0.0`) and `<scratch>/cache/1.7.0-beta.87/` (the branch, version `1.7.0-beta.87`), with `PATH="<scratch>/cache/1.0.0/bin:<scratch>/cache/1.7.0-beta.87/bin:$PATH"` (the older first) and the bare command name. Nothing was written in the real plugin cache; no issue, pull request or merge was created. PR number 5 is arbitrary: it does not exist in the repository (the relay and the version check run before any read).

Tested head: `e03f6d5ea69005d18afb802476be417dff9aaf68` (the relay with one physical target and the same-plugin check; the trial was run again on it after the correction round of the review). The nested session's first Bash call failed at sandbox start-up without running the script; the session ran the same command once more and the output below is that second run.

Limits: the trial covers the relay of a `--hollow-only` call only. It does not cover a full replay through the relay (the test case `relay` does, offline), nor the `excludedCommands` sandbox exception of `lgtmgate-ready-replay` (the session ran sandboxed with the default exception state). The neighbour of another plugin name and the symlinked version folder are covered by the cases of `relay-refused`, not by this trial.

Sandbox: the nested session printed `SANDBOX_RUNTIME=1`, and the result line below carries `yes` as its sandbox field: the session ran sandboxed. A write probe outside the scratch folder was allowed (the sandbox allows the worktree root), so it does not tell the two states apart; the environment variable and the result line do.

## (1) The older copy hands the call over

Command: `lgtmgate-ready-replay 5 --engine-version 1.7.0-beta.87 --hollow-only --dir <scratch> --token t.1002`

```
first on PATH: <scratch>/cache/1.0.0/bin/lgtmgate-ready-replay
ready-replay: lgtmgate 1.0.0 hands the call over to lgtmgate 1.7.0-beta.87
gh: Not Found (HTTP 404)
ready-replay: cannot read .state of PR #5
rc=3
result line (<scratch>/.pipeline/ready-replay-5): REPLAY t.1002 3 yes 0 -
```

The script that answered first is the older one (1.0.0); it handed the call to 1.7.0-beta.87, which went on to read the pull request (PR 5 does not exist, so it stops there, as in the trial of #964) and wrote the result line of its token. Before the relay the older script would have died on `unknown option: --hollow-only` with no result line.

## (2) No sibling folder of the requested version

Command: `lgtmgate-ready-replay 5 --engine-version 2.0.0 --hollow-only`

```
ready-replay: REFUSED replay-version-mismatch: the script is lgtmgate 1.0.0 but the engine that called it is lgtmgate 2.0.0 (an older bin/ comes first on the PATH); put the bin/ of the engine's plugin version first on the PATH, or call that version's scripts/ready-replay.sh by its absolute path, or restart the session that holds the old PATH, then run lgtmgate-ready-replay --engine-version 2.0.0 5 again; see docs/consumer-reference.md (replay-version-mismatch)
rc=3
```

Expected: no hand over, refusal by name, rc 3. Held.

trial-result: pass
