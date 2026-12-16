# Trial record: the replay command the Lead types, with two versions installed (#964)

Real-environment trial (`.claude/rules/slice-trial.md`): the real `bin/lgtmgate-ready-replay` of the branch, the real `gh` (authenticated, real network). An older install is a real copy of `bin/` and `scripts/` under `<tmp>/trial964/old` whose `.claude-plugin/plugin.json` says `1.0.0`. The command is typed as the run's `leadAction` gives it (`lgtmgate-ready-replay <pr> --engine-version <loaded version>`, built by `readyReplayLeadCommand`). No issue, pull request or merge was created anywhere.

Loaded version: `1.7.0-beta.69`. PR number 5 is arbitrary: the version check runs before any read.

## (a) Two versions: the older bin/ first on the PATH

Command: `PATH="<tmp>/trial964/old/bin:<plugin root>/bin:$PATH" lgtmgate-ready-replay 5 --engine-version 1.7.0-beta.69`

```
ready-replay: REFUSED replay-version-mismatch: the script is lgtmgate 1.0.0 but the engine that called it is lgtmgate 1.7.0-beta.69 (an older bin/ comes first on the PATH); put the bin/ of the engine's plugin version first on the PATH, or call that version's scripts/ready-replay.sh by its absolute path, or restart the session that holds the old PATH, then run lgtmgate-ready-replay --engine-version 1.7.0-beta.69 5 again; see docs/consumer-reference.md (replay-version-mismatch)
rc=3
```

Expected: refusal naming both versions, rc 3, and a rerun hint that keeps the flag. Held.

## (b) Control, single install (no older copy first)

Command: `PATH="<plugin root>/bin:$PATH" lgtmgate-ready-replay 5 --engine-version 1.7.0-beta.69`

```
gh: Not Found (HTTP 404)
ready-replay: cannot read .state of PR #5
```

Expected: no version refusal; the script goes on to read the pull request (PR 5 does not exist in the repository, so it stops there). Held.

trial-result: pass
