<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset=".github/assets/header-static.png">
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/header-dark.svg">
  <source srcset=".github/assets/header.svg">
  <img src=".github/assets/header-static.png" width="100%" alt="lgtmgate: merge gate for agent-generated pull requests. Animated illustration: GitHub issues ride two assembly lines through plan, dev and review. A pull request sent back by review is fixed and checked again. The LGTM gate opens only when CI and every checklist item are green, and after a human's merge go-ahead the Lead's arm sets each approved pull request onto main.">
</picture>

# Done means proven.

**Test-first delivery for Claude Code agents**. For each GitHub issue, the plan writes the **checks before the code**: every testable change becomes a command that **fails** on the old version and **passes** on the new one. Agents code and review; **a script replays the checks**, and a **green replay**, plus any **human sign-off**, makes the pull request ready.

[![Tests](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FZigzag968%2Fclaude-code-lgtmgate%2Fbadges%2Ftests.json)](#engineering-highlights)
[![guards](https://github.com/Zigzag968/claude-code-lgtmgate/actions/workflows/guards.yml/badge.svg?branch=main)](https://github.com/Zigzag968/claude-code-lgtmgate/actions/workflows/guards.yml)
[![CodeQL](https://github.com/Zigzag968/claude-code-lgtmgate/actions/workflows/dynamic/github-code-scanning/codeql/badge.svg)](https://github.com/Zigzag968/claude-code-lgtmgate/security/code-scanning)
[![Latest release](https://img.shields.io/github/v/release/Zigzag968/claude-code-lgtmgate)](https://github.com/Zigzag968/claude-code-lgtmgate/releases)
[![Maturity](https://img.shields.io/badge/maturity-beta-orange)](#status)
[![HOL trust score](https://img.shields.io/endpoint?url=https%3A%2F%2Fhol.org%2Fapi%2Fregistry%2Fbadges%2Fplugin%3Fslug%3Dzigzag968%252Flgtmgate%26metric%3Dtrust%26style%3Dflat)](https://hol.org/registry/plugins/zigzag968%2Flgtmgate)
[![License](https://img.shields.io/github/license/Zigzag968/claude-code-lgtmgate)](LICENSE)

## Why lgtmgate

For developers who hand GitHub issues to AI agents and want to know that the planned work is done.

- **The criteria come first.** The plan holds the acceptance criteria, each testable one with a command and the exit code it must give. The list is published on the issue before the code is written, and stays frozen: it changes through a new plan.
- **Agents judge, scripts verify.** An agent can report that a task is done. lgtmgate has a script run the planned commands and read their exit codes.
- **Checked twice.** After the reviewer agent approves, the commands are replayed on your machine. A green replay ticks the command boxes, sets the commit status `lgtmgate/proof-replay` on the head and takes the pull request out of draft; with a human gate still open, it stays a draft. The merge reuses that green record when nothing has changed, and replays otherwise.
- **Your calls stay yours.** You settle the criteria only a person can judge, and you give the merge order.

## What a replay looks like

An excerpt of a replay run at merge, on [pull request 813 of this repository](https://github.com/Zigzag968/claude-code-lgtmgate/pull/813#issuecomment-7440340446):

```text
Proof replay posted by scripts/lead-merge.sh: GREEN
List used: issue #812 version 1. Replayed SHA: 00b09479ecded3db5d268dfb983a075651cf8881. Base: main at 76b62b5fdfd7c7af3db6c07bbe2812ffb57e4a39.
Boxes (command, expected, final code, old version):
[...]
- ac:5 change: `bash tests/scripts/test-lead-merge-list.sh verdict-attribution` expected 0, got 0, old version 1
[...]
- ac:8 non-regression: `bash -c 'export PATH="$PWD/.venv/bin:$PATH" && bash tests/templates/test-canonical-guards.sh > /dev/null && node scripts/run-flow-suite.cjs > /dev/null && node scripts/guards.cjs > /dev/null'` expected 0, got 0
[...]
Human gates: none
```

A `change` criterion is also run on the code from before the pull request, where it has to give a different result (`old version 1`): so a command that already passed before the change is refused. A `non-regression` criterion checks that what worked still works. A red proof stops the pull request from becoming ready, and stops the merge.

## Install

Read [Use at your own risk](#use-at-your-own-risk) first.

```
claude plugin marketplace add Zigzag968/claude-code-lgtmgate
claude plugin install lgtmgate@zigzag-plugins
```

1. Restart Claude Code, then run `/lgtmgate:init` in your project. It writes `.claude/pipeline.config.json` (your build, test and format commands, base branch, worktree root) and stubs for your project rules. **Commit and push them to the base branch before the first run.**
2. Run `/lgtmgate:doctor`: a read-only check of the setup, with the command that fixes each finding.
3. From your main checkout, start a session for the issue with `claude -w issue-142`, then type:

```
/lgtmgate:deliver 142 "Login page shows a stale error after a successful retry"
```

Requirements:

- Claude Code 2.1.294 or later, with [dynamic workflows](https://code.claude.com/docs/en/workflows) turned on (on Pro: the Dynamic workflows row in `/config`).
- `gh`, signed in, and `git` with a GitHub remote.
- Node.js, `jq`, Python 3.7 or later, and `bash`.
- At least one CI check on your pull requests: the merge script waits for it.

The proof replay runs in a fresh clone with nothing installed: a project with dependencies sets `replayPrepare` ([keys](docs/consumer-reference.md#proof-replay-keys)). Unattended runs need the permission `Bash(lgtmgate-ready-replay:*)` ([prerequisites](docs/consumer-reference.md#prerequisites)).

Details, manual install and updates: [docs/configuration.md](docs/configuration.md).

## How a run goes

Your Claude Code session becomes the **Lead**. It launches a workflow, a script that runs the stages in a fixed order, each with its own agent, in a git worktree dedicated to the issue.

<picture>
  <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset=".github/assets/run-workflow-still-dark.svg">
  <source media="(prefers-reduced-motion: reduce)" srcset=".github/assets/run-workflow-still.svg">
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/run-workflow-dark.svg">
  <source srcset=".github/assets/run-workflow.svg">
  <img src=".github/assets/run-workflow-still.svg" width="100%" alt="One lgtmgate run, one diagram with three paths. ADVANCE (solid dark lines, numbered): 1, You to Lead: issue to deliver, human gates, merge order; 2, Lead to Theo: run launched; 3, Theo to Sam: issue confirmed; 4, Sam to Nick: plan conforms; 5, Nick to Morgan: PR open, checks green; 6, Morgan to replay script: LGTM; 7, replay script to Lead: green: ticked, status set, out of draft; 8, Lead to You: PR ready to merge; 9, Lead to merge script: merge on your order; 10, merge script to merge script: nothing changed: reuse the green replay, else replay; CI green, tick, merge. CORRECT (solid red lines): Sam to Sam: plan to redo (once, then not conforming escalates); Nick to Nick: mechanical check failed (once, then preflight stuck escalates); Morgan to Nick: changes requested (up to three rounds, then review unresolved escalates); replay script to Nick: red replay, fixed in the same three rounds; replay script to Sam: wrong proof, back to the plan (once); merge script to Lead: merge refused: red proof, box, verdict, list, CI, base. ESCALATE (dashed red lines): Theo to Lead: issue refuted, design decision, agent died; Sam to Lead: plan rejected, one-way door, agent died; after the redo: not conforming; Nick to Lead: no PR, agent died; after the fix: preflight stuck; Morgan to Lead: PR conflicting, agent died; after the rounds: review unresolved; replay script to Lead: human gate open, red in sandbox, cannot replay; after the rounds: still red; after the return to the plan: wrong proof twice; Lead to Lead: agent died, no PR, preflight stuck; Lead to You: issue refuted, plan refused, design decision, review unresolved, human gates left; merge script to Lead: human gate unticked. Agents judge, the script routes: each return of Theo, Sam, Nick and Morgan passes an if of the workflow script.">
</picture>

[View the static diagram (light)](.github/assets/run-workflow-still.svg?raw=true) · [View the static diagram (dark)](.github/assets/run-workflow-still-dark.svg?raw=true)

| Stage | Who | What happens |
|---|---|---|
| Qualify | **Theo** | reproduces a claimed bug, or checks that a feature or chore is justified, on every new run |
| Frame (optional) | **Mia** | states the feature in product terms, when the issue's `pm_review` box is checked |
| Plan | **Sam** | reads the codebase and posts on the issue the files to change, the steps and the acceptance criteria |
| Code | **Nick** | implements the plan and its tests, opens a draft pull request carrying the criteria |
| Review | **Morgan** | reviews against the plan and your conventions, checks for regressions and CI, proves each criterion |
| Replay | a script | runs the criteria's commands on your machine; green ticks the command boxes, sets the commit status `lgtmgate/proof-replay` on the head and takes the pull request out of draft, unless a human gate is open |
| Merge | the Lead, on your order | the merge script reuses the green replay when nothing changed, otherwise replays, then waits for CI and merges |

When Morgan requests changes, Nick fixes and Morgan reviews again, up to three rounds, then the run comes to you. Outside a sandbox, a red replay is fixed like a review round; a proof that is itself wrong goes back to the plan once, then comes to you. A run that changes a pull request puts it back in draft first. The replay and this return to draft apply when the issue holds a published list of criteria. Nick and Morgan are separate agents with separate contexts: the author and the reviewer of the code differ, though both default to the same model.

### Where you decide

| Mode | The run stops | Ask for it |
|---|---|---|
| `auto` | for the cases listed below | the default |
| `semi` | also after Sam's plan, and when Morgan requests changes | `--mode semi` after the brief |
| `manual` | also after the plan, dev and review stages | `--mode manual` after the brief |

In every mode the run comes to you for:

- an escalation: the issue is refuted, the plan is rejected, the review rounds run out, an agent still dies after the Lead has resumed it a few times;
- a design decision the plan raises, including the one-way doors (changes hard to undo) you declare in the config;
- a criterion tagged `[human-gate]`: a decision, an action or a judgement that is yours to settle. You tick it in the pull request description, and the next review verdict takes it into account.

The merge waits for your order.

### Several issues at once

Run one session per issue, each in its own worktree. The Lead follows its run, resumes it when an agent dies, and brings you the decisions. Details: [docs/supervision.md](docs/supervision.md).

### Your project, your tools

The agents run your build, test and format commands, and read your project rules from files you commit. The plugin works on any stack. Models, rules per role and the other settings: [docs/configuration.md](docs/configuration.md).

## Known limitations

What the replay covers:

- It proves the criteria that have a command. Whether those criteria describe the right work, and whether the code is correct beyond them, remains a judgement.
- The replay runs the pull request's code on your machine, with your access: during the run, and again at merge unless a green record is reused. The merge replay runs outside the Claude Code sandbox. The replay of the run stays in the sandbox when the session has one, with the proxy credentials it injects; if it goes red there, the run stops (`replay-sandbox-red`) and the Lead replays it outside ([entry](docs/consumer-reference.md#run-reasons)). A `sandbox.excludedCommands` entry for `lgtmgate-ready-replay` takes the replay of the run out of the sandbox. In a sandbox, which hides the SSH keys, an SSH `origin` that cannot be fetched is read over HTTPS with the GitHub CLI credential helper, for that run only. Read the diff and the list of commands, not only the results ([SECURITY.md](SECURITY.md), [docs/proof-replay.md](docs/proof-replay.md)).
- The list of criteria is an issue comment written from an agent's plan, and is not authenticated.
- At merge, the base branch is read again just before merging, and a race remains between that read and the merge. A branch ruleset that requires an up-to-date branch narrows it.

What guards the merge:

- The merge hook refuses a direct `gh pr merge` of a pull request linked to an issue, or with an open acceptance box, only in a session where the plugin is loaded. It does not parse a merge hidden in a wrapper (`bash -c`, `eval`, `env`, `xargs`). A merge from the GitHub web page or typed by a person is not intercepted. Treat the hook as a speed bump, not a wall.
- The merge script refuses to merge while a `[human-gate]` box is unchecked.
- The Lead waiting for your order before merging is a prompt-level convention; nothing in the tooling enforces it.
- Nothing technically prevents an edit of the pull request description, where `[human-gate]` boxes are ticked. The engine and the replay scripts do not tick them; an agent is allowed to only with your agreement.

Other limits:

- GitHub only: issues, pull requests and `gh`.
- `.claude/pipeline.config.json` and your rule files are trusted input: review a change to them like a change to code ([trust warning](docs/configuration.md#trust-warning-trusted-operator-input)).
- The offline tests call no model, so an agent's judgement (a plan, a review verdict) is not covered by them. The probe evals run locally, outside CI.
- A macOS session open for more than about three days can fail on TLS errors with `git` and `gh`; restart it ([details](docs/long-lived-sessions.md)).
- Claude Code bugs the plugin works around: [Known harness issues](docs/supervision.md#known-harness-issues).

## Use at your own risk

lgtmgate is MIT-licensed and comes with no warranty. Try it first on a disposable repository, read the commands you put in the config before a run executes them, and review each pull request before you merge it.

## What a run costs

On this repository's own issues (62 that reached a reviewed pull request, 12 October to 7 December 2026, pre-release builds, one maintainer's machine), the pipeline's agents, mostly Sonnet 5.5 and Haiku 5.5, cost a median of about $2 per issue at API list prices, relaunches included. One issue in ten cost more than $7. The session that launches the runs is not counted.

Cost grows with the size of the issue and the number of review rounds. Runs count toward your plan's usage limits; see [how workflows behave at a usage limit](https://code.claude.com/docs/en/workflows).

## Status

[![Last commit](https://img.shields.io/github/last-commit/Zigzag968/claude-code-lgtmgate)](https://github.com/Zigzag968/claude-code-lgtmgate/commits/main)

- **Maturity**: beta. The pipeline runs real issues end to end, and its interfaces (config keys, statuses, hooks) can still change between releases.
- **Channels**: install `stable`, the published release served by `zigzag-plugins`. `beta` follows `main` through `zigzag-plugins-beta`, for testing ahead of a release. Enable one of the two per repository ([MAINTAINING.md](MAINTAINING.md), section 12).

## Engineering highlights

[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/Zigzag968/claude-code-lgtmgate/badge)](https://scorecard.dev/viewer/?uri=github.com/Zigzag968/claude-code-lgtmgate)

- 1038 offline test cases across 5 suites: `scripts/run-flow-suite.cjs` (426 pipeline-logic cases), `plugins/backlog/tests/` (514 Python unit tests of the separate `backlog` plugin), `tests/templates/test-blocked-by-check.sh` (9), `tests/hooks/test-Stop-supervise-runs.sh` (27), `tests/hooks/test-deny-destructive-git.sh` (62). You can reproduce every number by running `node scripts/count-tests.cjs`; the `readme-contract` guard fails when a number here differs, and the Tests badge is produced by the same script on every push to main. The canonical guard net `tests/templates/test-canonical-guards.sh` runs the guards and is not part of this count.

## Learn more

- [Configuration](docs/configuration.md): keys, environment variables, requirements, updates.
- [Consumer reference](docs/consumer-reference.md): every key, refusal, run reason and hook message, with its remedy.
- [Proof replay](docs/proof-replay.md) · [Supervision of runs](docs/supervision.md) · [Guardrails that came from real use](docs/guardrails-from-real-use.md)
- [Vision](VISION.md) · [Architecture](ARCHITECTURE.md) · [Repository layout](docs/layout.md)
- [Contributing](CONTRIBUTING.md) · [Maintaining](MAINTAINING.md) · [Security](SECURITY.md) · [Code of conduct](CODE_OF_CONDUCT.md)
- This repository also ships a separate plugin for GitHub backlog filing and triage: [`backlog`](plugins/backlog/README.md).

## License

MIT
