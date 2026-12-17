# Trial record: the Workflow input-rewriting hook under the server-side auto mode check (#844)

Real-environment trial (`.claude/rules/slice-trial.md`): real `claude -p --permission-mode auto --setting-sources project,local --plugin-dir <plugin root>` sessions in a test repository, `dryRun:true`, no user-level allow rule (user settings excluded), so only the server-side check applies. The hook under test is `workflow-args-expand` (`hooks/plugin-hooks.json`, `Workflow` matcher): it rewrites a short-form launch (`configRef`, `projectSpecificsRef`) and answers `updatedInput`, never a permission decision other than `deny`. The hook was not changed in either measurement. The raw session traces are kept outside the repository; the figures below are the ones observed, nothing was re-run to write this record.

claude-code-version: 2.1.350 (matrix, 2026-12-16, plugin 1.7.0-beta.72) and 2.1.351 (later turn, 2026-12-17, plugin 1.7.0-beta.73, model claude-sonnet-5-5)
active-check: server-side
launch-outcome: denied
relaunch-later-turn: denied

The active check is the server-side auto mode classifier: the denial text names it.

## Measurement A: launch matrix (2026-12-16, Claude Code 2.1.350, plugin 1.7.0-beta.72)

| Launch | Rewritten by the hook | Result |
|---|---|---|
| short form (`configRef`, `projectSpecificsRef`), no allow rule, alone | yes | denied |
| the same next to an untouched Bash call in one response | yes | the Workflow call is denied, the Bash call runs |
| short form, with a `Workflow` allow rule | yes | launched |
| full form (`launch-args.cjs --mode full`), no allow rule | no | launched |
| short form through the `deliver` skill (its `allowed-tools` names `Workflow`), no allow rule, same turn | yes | launched |

## Measurement B: relaunch in a later turn (2026-12-17, Claude Code 2.1.351, plugin 1.7.0-beta.73)

- Turn 1 (`claude -p`, invoking the `lgtmgate:deliver` skill, one `Workflow` call, short form, no allow rule): LAUNCHED (`Workflow launched in background`, then status `dry-run-ok`, buildStamp `lgtmgate@1.7.0-beta.73`, 0 agent).
- Turn 2 (`--resume` of the same session, the skill not invoked in that turn, the same short-form `Workflow` call): DENIED, `is_error`, same denial text.

Conclusion: the grant the skill gives through `allowed-tools` does not carry to a later turn of the same session; a short-form relaunch in a later turn is denied when no allow rule exists.

## Denial text, verbatim

```
The server-side auto mode classifier gave no verdict for Workflow: a hook changed this call's input after auto mode reviewed it, so the review does not cover what would run.
```

In measurement B the text goes on: `This is not a judgment that the action is unsafe.`, then the input the hook produced, then `do not retry; continue with other tasks and tell the user that auto mode could not check this Workflow call because a hook or plugin changes it, and that they can turn that hook or plugin off (or ask their administrator to) or switch out of auto mode to approve it themselves.`

## Remedies measured to work (all in the first turn of a session)

- The full form (`launch-args.cjs --mode full`): no hook rewrite, launched with no allow rule.
- A `Workflow` permission rule chosen by the consumer: launched. It bypasses the check for every Workflow call; the plugin ships none.
- Launching through the `deliver` skill in the turn it is invoked.

## Not measured

- The full form in a later turn.
- A later turn in which the skill is invoked again.
- The behaviour once the built-in auto mode safety check ends (Claude Code 2.1.339 warns of it; the active check in both measurements is the server-side one).
- A user-level allow rule (both measurements excluded user settings).
- A plan-gate relaunch with `resumeFromRunId`.
- Claude Code versions other than 2.1.350 and 2.1.351.
- The plugin hook answer itself was not changed in either measurement.

A change of hook behaviour is a one-way door and is left to the maintainer.

trial-result: pass
