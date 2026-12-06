<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset=".github/assets/header-static.png">
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/header-dark.svg">
  <source srcset=".github/assets/header.svg">
  <img src=".github/assets/header-static.png" width="100%" alt="lgtmgate: merge gate for agent-generated pull requests. Animated illustration: GitHub issues ride two assembly lines through plan, dev and review. A pull request sent back by review is fixed and checked again. The LGTM gate opens only when CI and every checklist item are green, and after a human's merge go-ahead the Lead's arm sets each approved pull request onto main.">
</picture>

**You hand a GitHub issue to agents and get back a pull request ready to merge, with its acceptance checklist proven.**

[![License](https://img.shields.io/github/license/Zigzag968/claude-code-lgtmgate)](LICENSE)
[![Claude Code Plugin](https://img.shields.io/badge/Claude_Code-plugin-blueviolet)](https://code.claude.com/docs/en/plugins)
[![guards](https://github.com/Zigzag968/claude-code-lgtmgate/actions/workflows/guards.yml/badge.svg?branch=main)](https://github.com/Zigzag968/claude-code-lgtmgate/actions/workflows/guards.yml)
[![CodeQL](https://github.com/Zigzag968/claude-code-lgtmgate/actions/workflows/dynamic/github-code-scanning/codeql/badge.svg)](https://github.com/Zigzag968/claude-code-lgtmgate/security/code-scanning)
[![Latest release](https://img.shields.io/github/v/release/Zigzag968/claude-code-lgtmgate)](https://github.com/Zigzag968/claude-code-lgtmgate/releases)
[![Last commit](https://img.shields.io/github/last-commit/Zigzag968/claude-code-lgtmgate)](https://github.com/Zigzag968/claude-code-lgtmgate/commits/main)
[![Maturity](https://img.shields.io/badge/maturity-beta-orange)](#status)
[![Tests](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FZigzag968%2Fclaude-code-lgtmgate%2Fbadges%2Ftests.json)](#engineering-highlights)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/Zigzag968/claude-code-lgtmgate/badge)](https://scorecard.dev/viewer/?uri=github.com/Zigzag968/claude-code-lgtmgate)

- **You** run one command: `/lgtmgate:deliver 142 "Login page shows a stale error after a successful retry"`.
- **The agents** check the issue is real, write the plan, write the code and review it, in the run's own git worktree. A workflow drives them. A workflow is a script, so the order of the steps is deterministic.
- **You get back** a pull request where each checklist item was checked against proof, a command's output or an artifact. An item tagged `[human-gate]` is left for you (see [Known limitations](#known-limitations)).
- **The merge stays yours.** By design no agent step merges (`SECURITY.md`); the one technical gate against a direct merge is the merge hook, with the limits listed under [Known limitations](#known-limitations). The Lead, the session you launched the run from, merges only on your explicit go-ahead. At that moment the merge script replays the proofs (**Since 1.6**), for a pull request linked to an issue: see [Proof replay at merge](#proof-replay-at-merge).

<picture>
  <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset=".github/assets/run-workflow-still-dark.svg">
  <source media="(prefers-reduced-motion: reduce)" srcset=".github/assets/run-workflow-still.svg">
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/run-workflow-dark.svg">
  <source srcset=".github/assets/run-workflow.svg">
  <img src=".github/assets/run-workflow-still.svg" width="100%" alt="One lgtmgate run, one diagram with three paths. ADVANCE (solid dark lines, numbered): 1, You to Lead: issue to deliver, human gates, merge order; 2, Lead to Theo: run launched; 3, Theo to Sam: issue confirmed; 4, Sam to Nick: plan conforms; 5, Nick to Morgan: PR open, checks green; 6, Morgan to Lead: PR ready; 7, Lead to You: PR ready to merge; 8, Lead to merge script: merge on your order; 9, merge script to merge script: proof replay, CI green, tick, merge. CORRECT (solid red lines): Sam to Sam: plan to redo (once, then not conforming escalates); Nick to Nick: mechanical check failed (once, then preflight stuck escalates); Morgan to Nick: changes requested (up to three rounds, then review unresolved escalates); merge script to Lead: merge refused: red proof, box, verdict, list, CI, base. ESCALATE (dashed red lines): Theo to Lead: issue refuted, design decision, agent died; Sam to Lead: plan rejected, one-way door, agent died; after the redo: not conforming; Nick to Lead: no PR, agent died; after the fix: preflight stuck; Morgan to Lead: PR conflicting, agent died, human gates left; after the rounds: review unresolved; Lead to Lead: agent died, no PR, preflight stuck; Lead to You: issue refuted, plan refused, design decision, review unresolved, human gates left; merge script to Lead: human gate unticked. Agents judge, the script routes: each return of Theo, Sam, Nick and Morgan passes an if of the workflow script.">
</picture>

[View the static diagram (light)](.github/assets/run-workflow-still.svg?raw=true) · [View the static diagram (dark)](.github/assets/run-workflow-still-dark.svg?raw=true)

## Status

- **Channels**: `stable` is the commit pinned by `sha` in `.claude-plugin/marketplace.json`, served through the `zigzag-plugins` marketplace; `beta` is every merge on `main`, served through `zigzag-plugins-beta`, for testing ahead of a release, not the way to install. Enable one channel per repo: two enabled `lgtmgate` plugins shadow each other. Setup and switching: `MAINTAINING.md` section 12. The Latest release badge above shows the last published release.
- **Maturity**: beta. The pipeline runs real issues end to end, but its interfaces (config keys, statuses, hooks) can still change between releases.
- **Version**: this README describes 1.6, which is on `main` and not published yet. The install command below serves stable 1.5.5. A passage marked **Since 1.6** does not apply to 1.5.5.
- The second plugin of this repository, `backlog`, is versioned separately (see [the backlog plugin](#this-repo-is-also-a-marketplace-the-backlog-plugin)).

## Use at your own risk

lgtmgate is MIT-licensed and comes with no warranty. Try it first on a disposable repository, read the commands you put in the config before a run executes them, and review each pull request before you merge it.

## Install

```
claude plugin marketplace add Zigzag968/claude-code-lgtmgate
claude plugin install lgtmgate@zigzag-plugins
```

1. Check the requirements below.
2. Restart the session, then in your target project run `/lgtmgate:init`. It generates `.claude/pipeline.config.json` (your build/test/format commands, base branch, worktree root), creates the `.claude/lgtmgate/` stubs for your project rules and copies the optional `blocked-by-check.sh`. **Commit and push what it produces to the base branch before the first run**: a new worktree is cut from a committed ref.
3. Run `/lgtmgate:doctor`: one read-only verdict on the setup (plugin installs, config, template drift, certificate bundle, disk space, agents context), with the exact command for each finding.
4. Deliver a feature: `/lgtmgate:deliver <issue> "<brief>"`. [How a run goes](#how-a-run-goes) shows what happens next.

**Requirements** that stop a first run when missing:

- **Claude Code 2.1.294 or later** (every run is a `Workflow`): 2.1.294 is the version this repository's tests and devcontainer pin (`.devcontainer/package.json`). Check: `claude --version`.
- **Dynamic workflows available and turned on**: they are available on all paid plans, with Anthropic API access, and on Amazon Bedrock, Google Cloud's Agent Platform and Microsoft Foundry; on Pro, turn them on from the Dynamic workflows row in `/config`. Check: `/config` shows the row switched on, and `/workflows` opens.
- **`gh` CLI, installed and authenticated** (`gh auth login`; scope `repo`, plus `project` when you configure `ghProject`): required structurally by nearly every hook, script and agent in this pipeline.
- **`git`** with a `github.com` remote, or `repo` set in the config: the remote resolves the repository and feeds the session-start reminder.

<details>
<summary>More requirements, with a check for each</summary>

- **Workflows not disabled**: the `disableWorkflows` setting (in `~/.claude/settings.json`, or in your organization's managed settings), or `CLAUDE_CODE_DISABLE_WORKFLOWS=1`, turns them off. Check: `jq '.disableWorkflows' ~/.claude/settings.json` does not print `true`, and `echo "$CLAUDE_CODE_DISABLE_WORKFLOWS"` prints nothing; for an organization setting, ask your admin or look for the Dynamic workflows row in `/config`.
- **`jq`**: the plugin's hooks read JSON with it. Without it, `hooks/block-merge-unchecked.sh` fails closed (exit 2) on a merge command only (**Since 1.6**: in 1.5.5 it refused every Bash call), `hooks/deny-destructive-git.sh` refuses every command of a pipeline session (**Since 1.6**: in 1.5.5 it refused every Bash call of every session where the plugin is enabled), and **Since 1.6** `hooks/worktree-create.sh` refuses to create a worktree.
- **Node.js**: it runs the plugin's `.cjs` scripts, `scripts/run-flow-suite.cjs` and the flow suite template it loads (`templates/test-deliver-pipeline.js`, no consumer copy); no consumer minimum is documented. 22.13 (`engines` in `package.json`, which comes from `eslint-plugin-unicorn`) is needed to run this repository's own dev tooling, which is not shipped to consumers. Claude Code's own runtime runs `workflows/deliver-pipeline.js`.
- **Python 3.7 or newer** (`subprocess.run(capture_output=True, text=True)` in `hooks/SessionStart/inject_stub.py`): runs that hook and the inline readers of `scripts/lead-merge.sh`.
- **`bash`** (3.2 floor, see the `bash-3.2-floor` invariant in `tests/templates/test-canonical-guards.sh`).

</details>

<details>
<summary>Manual install (settings.json, no CLI)</summary>

```json
{
  "extraKnownMarketplaces": {
    "zigzag-plugins": {
      "source": { "source": "github", "repo": "Zigzag968/claude-code-lgtmgate" }
    }
  },
  "enabledPlugins": {
    "lgtmgate@zigzag-plugins": true
  }
}
```

`source` is a nested object and `enabledPlugins` is a map; both forms above are required, not shorthand.

</details>

<details>
<summary>Update</summary>

```
claude plugin marketplace update zigzag-plugins
claude plugin update lgtmgate
```

Restart Claude Code to apply. The marketplace's `lgtmgate` entry carries `ref: "main"` **and** a pinned `sha`: an unbumped `plugin.json` version is never delivered, and only a maintainer moving that `sha` on `main` publishes a new release. See `MAINTAINING.md` for the full release/rollback runbook. Run the two commands above explicitly rather than relying on a background refresh: auto-update timing isn't guaranteed even for a public marketplace.

</details>

## How a run goes

For the command in the first bullet above:

1. **Theo** reproduces the stale-error state, confirms it's real, hands off to Sam (who runs when: [Agents](#agents)).
   - **Mia** (optional) frames the feature in product terms, before Sam.
2. **Sam** posts an anchored plan on issue #142: impact table, implementation steps, an acceptance checklist Morgan can verify.
   - An adversarial plan audit (`planAudit`, off by default) can challenge the plan before Nick starts: if the audit finds it not sound, Sam amends it. The rounds are capped, so a disagreement cannot spawn agents indefinitely.
   - `plan-ready`: in the default `auto` mode the run continues to Nick; in `semi` and `manual` it stops here.
3. **Nick** implements it and opens a draft PR with the checklist copied into the body, unticked.
   - `dev-done`: only `manual` stops here.
4. **Morgan** runs the regression guard, checks conventions, checks each box against real proof, posts a verdict:
   - `REQUIRED_CHANGES` → Nick fixes, Morgan re-reviews, up to three rounds, then the run escalates.
   - `LGTM` → status `ready`. The Lead takes the PR out of draft (`gh pr ready`) just before the merge script, on your order.

### Modes

| Mode | The run stops | Ask for it |
|---|---|---|
| `auto` | at no checkpoint | the default |
| `semi` | after Sam's plan, and when Morgan requests changes, until you tell the Lead to continue | `--mode semi` after the brief |
| `manual` | at every step | `--mode manual` after the brief |

Example: `/lgtmgate:deliver 142 "<brief>" --mode semi`.

What still stops an `auto` run: a plan with one-way-door hits that is not approved (`architectureDecisionApproved:true`), an `escalate` or `*-died` status, a `[human-gate]` box a person must settle, and an explicit `proceedThrough` (honoured in every mode).

Resuming, parallel runs and the watchdog: [Supervision of runs in flight](#supervision-of-runs-in-flight).

## Proof replay at merge

**Since 1.6**, for a pull request linked to an issue, `scripts/lead-merge.sh` runs the proof replay: the commands of the frozen acceptance list run again, in a fresh clone of the pushed commit merged with its base, each `change` box is also run on the old version, and the codes are posted on the pull request. Only the merge script ticks command boxes, and the merge hook refuses a direct `gh pr merge` of a pull request linked to an issue: it must go through this script. A red or hollow proof refuses the merge and ticks nothing. Details and limits: [docs/proof-replay.md](docs/proof-replay.md).

For a pull request not linked to an issue, the merge hook refuses `gh pr merge` while any acceptance box is open. This repository merges its own pull requests through the same script. For every pull request, the script refuses to merge while a `[human-gate]` box is unchecked: a person ticks it in the pull request body (see [Known limitations](#known-limitations)).

The guarantee holds on the merge path, with these limits:

- A deliberate circumvention is outside it: a merge from the web or typed by a person, or a repository without the plugin (see the first limitation under [Known limitations](#known-limitations)).
- A repository with no CI check at all cannot merge through the script: it waits for at least one check on the pushed commit and refuses to merge when none is reported.
- **Since 1.6**, for a linked pull request: the base is read again just before the merge, and a remaining race stays between that read and the merge. An up-to-date ruleset with a required check narrows it.
- **Since 1.6**: the replay runs the commands of the list on your machine, outside the harness sandbox, and they run the code of the pull request: review the diff, not only the list (`SECURITY.md`).

## Known limitations

- The merge hook refuses `gh pr merge` only inside a session where it is wired in, and does not parse a merge hidden in a wrapper (`bash -c`, `eval`, `env`, `xargs`) (**Since 1.6**: in 1.5.5 the hook searched the whole command text, so a wrapper did not hide a `gh pr merge`); a merge from the GitHub web UI is not intercepted. Treat the hook as a speed bump, not a wall.
- The Lead waiting for a go-ahead before merging is a prompt-level convention; nothing in the tooling enforces it.
- An acceptance-checklist item tagged `[human-gate]` is not ticked on Morgan's proof: the engine and the merge script never tick it; an agent ticks it only with the maintainer's agreement, and nothing technically prevents an edit of the pull request body. Once it is ticked in the PR body, the engine settles it on the next verdict; the run then no longer waits on it.
- Probe evals run locally and are not part of CI: in `.github/workflows/guards.yml` the eval results and canary runs report SKIP.
- The offline tests call no model, so an agent's judgement (a plan, a review verdict) is not covered by them.
- GitHub only: issues, pull requests and `gh`.
- `.claude/pipeline.config.json` is trusted-operator input, not sandboxed against injected prompt content (see [the trust warning](#trust-warning-trusted-operator-input) and `SECURITY.md`).
- A macOS session open for more than about three days can lose the certificate bundle of its sandbox, so that `git` and `gh` over HTTPS fail with TLS errors; restart it (details in #251).

## Known harness issues

Open Claude Code issues this repository works around:

- [anthropics/claude-code#96640](https://github.com/anthropics/claude-code/issues/96640): a Workflow launched mid-turn can relay a stale chat message to every agent. The Lead makes `Workflow` the first tool call of a turn (`skills/deliver/SKILL.md`, section 4), and the engine opens every agent prompt with a request pin that tells the agent to ignore an unrelated relayed message. The `Stop` hook watchdog also detects it when the run's state file carries a `runId` ([docs/supervision.md](docs/supervision.md)).
- [anthropics/claude-code#95369](https://github.com/anthropics/claude-code/issues/95369): the harness relays chat into subagents and demotes the computed task; the same `Stop` hook detection applies ([docs/supervision.md](docs/supervision.md)).

## Agents

- **Theo**: qualifies the issue before Sam plans on it, actually reproducing a claimed bug (never a code read as proof), or sanity-checking that a feature/chore is justified. Runs on every dispatch, no opt-out. Never proposes a fix. (sonnet)
- **Mia**: frames the feature (acceptance criteria + success metrics tied to existing analytics events). Runs only when the issue's `pm_review` box is checked. (haiku)
- **Sam**: scouts the codebase, produces an *anchored* impact table + implementation plan + acceptance checklist, posts it on the issue. Never writes app code. (sonnet)
- **Nick**: implements the change and the tests Sam's plan specifies (Sam's impact table names what needs testing, not just what to build), opens a draft PR, copies the acceptance checklist into the body. (sonnet)
- **Morgan**: impartial reviewer, running the regression guard, the convention review, the acceptance-checklist gate and CI verification, then posting a verdict. Never commits. (sonnet)

The Lead (you, or the orchestrator) creates a shared git worktree and launches the Workflow. The step order, checkpoints, and resume logic are scripted inside the plugin's `workflows/deliver-pipeline.js`, not decided by the Lead turn by turn: the Lead's job is to launch it and, in `semi` or `manual` mode, relay your decision to continue at each checkpoint. Theo, Sam, Nick and Morgan work inside that same worktree, cut from the fetched base branch, so plan, code and review sit on one frozen base.

## Why lgtmgate

- lgtmgate is a complete pipeline built on Claude Code's `Workflow` tool: fixed roles (Theo, Sam, Nick, Morgan), an acceptance checklist whose command boxes are replayed before they are ticked (**Since 1.6**), a `[human-gate]` item no script ticks, and a run isolated in its own git worktree, all wired together out of the box.
- Review and implementation are split across two different agents (Morgan and Nick), so neither one reviews its own work.
- The human maintainer stays in the loop without babysitting the run: Sam posts the plan on the issue before Nick writes any code, so anyone watching can weigh in early.
- [Guardrails that came from real use](docs/guardrails-from-real-use.md): most of them exist because a real run hit a real problem.

## Supervision of runs in flight

Each run is an independent Claude Code `Workflow` (the plugin component `lgtmgate:deliver-pipeline`), launched by the Lead rather than executed as a script the session blocks on. A step that dies from an agent crash or an empty response comes back with a `resumable: true` status, and the Lead retries that exact run with `resumeFromRunId` and the same args. Moving the run forward instead, past a semi-mode checkpoint or into a different stage, means launching a fresh Workflow run with args rebuilt from the plan and PR already persisted on the issue, since `resumeFromRunId` alone replays the original call's cached inputs. Several issues can be in flight at the same time, one session per issue (**Since 1.6**: `claude -w issue-<N>` starts it and a `WorktreeCreate` hook creates its worktree; in 1.5.5 the Lead creates the worktree with `git worktree add`).

The pipeline is built to need you as little as possible. A `resumable` run is resumed by the Lead, bounded to 2 or 3 different attempts; a run silent past the threshold is marked blocked and escalated to you. A run blocked on another repo's issue is read by a read-only probe (`templates/blocked-by-check.sh`), which reports `resolved` once that issue's label flips; the orchestrator then unblocks the run. A decision that needs a human, such as any `[human-gate]` item, also comes to you.

The engine records per-run state in `.pipeline/**/<id>.json`, and a `Stop` hook watchdog detects a run that has gone silent past a configurable threshold and blocks and re-prompts instead of letting it die unnoticed. **Full mechanism, state-file schema, and the cross-repo `blockedBy` protocol: [docs/supervision.md](docs/supervision.md).**

## What a run costs

Token cost is not measured here, so this README gives no figure. It is driven by the number of agent spawns (Theo, Sam, Nick, Morgan, plus Mia and the plan audit when enabled), the number of review rounds (each `REQUIRED_CHANGES` sends Nick back and Morgan again), and the size of the issue: a well-scoped issue means fewer rounds. Runs count toward your plan's usage limits. In an interactive session signed in with a claude.ai subscription (Claude Code 2.1.271 or later), a run that reaches the usage limit pauses until it resets and then continues; with `claude -p`, in a background session, or after the second wait, the affected agent fails instead. Model per role is set in [Configuration & overrides](#configuration--overrides).

## Configuration & overrides

The default behavior is deliberately conservative, but most of it can be tuned per project or per run through `.claude/pipeline.config.json`:

- **Model per role** (`models`): run Sam/Morgan/the plan auditor on a cheaper or faster model than the sonnet default, or a stronger one for a codebase where the plan quality matters more than the cost. Theo and Nick stay fixed: diagnosis and implementation are where a weaker model costs the most downstream.
- **Adversarial plan audit** (`planAudit`, off by default): for changes where a bad plan is expensive to unwind; see [How a run goes](#how-a-run-goes).
- **Plan-freshness gate** (`planFreshness`): `advisory` (warn and continue), `gate` (stop and wait), or `off`, controlling how strictly the pipeline reacts when a file Sam's plan targeted has moved on the base branch before Nick starts.
- **Regression guard** (`regressionGuard`): point `baselineCmd` at your own baseline-capture command so "did this change break something else" means something specific to your suite, not a generic re-run.
- **`.env` policy** (`preflight.envSymlink`): `required`, `forbidden`, or `ignore`, matching projects that assume a `.env`, projects that forbid one by design, and everything in between.

The key-by-key reference, including precedence rules and edge cases, is the folded table below.

<details>
<summary>Configuration reference</summary>

Nothing stack-specific lives in the plugin. Everything project-dependent is read from `.claude/pipeline.config.json` and passed into the workflow + agent prompts. The agents (`agents/*.md`) are fully de-specialized and reusable on any stack: Swift/iOS, Node, Python, Rust, etc.

| Config key | Used for |
|------------|----------|
| `commands.{build,test,format}` | exact commands Nick/Morgan run |
| `baseBranch`, `branchPrefix` | branching for the shared worktree + PR target; `baseBranch` absent becomes `develop` in the engine, so `/lgtmgate:init` always writes it |
| `worktreeRoot` | where the Lead creates the shared worktree (logical/versioned default); precedence `$LGTMGATE_WORKTREE_ROOT` > `.claude/pipeline.config.local.json` (gitignored) > this value > worktreePath's parent dir for the Dev-phase prompt context. Only an absolute value counts: a relative winning value is not used, the lookup stops at that layer and the parent directory of the worktree is used. `/deliver` itself still needs a root set, by any of the three layers, to CREATE the worktree |
| `ciChecks` | check-run names (as `gh pr checks` prints them, matrix suffix included) Morgan must see green before LGTM; a name GitHub does not report keeps the run from `ready`; unset or empty, the ready gate counts every check the PR head reports and, when it reports none, Morgan's own CI report decides (her prompt then names every check the PR head reports); also what `scripts/lead-merge.sh` waits on at merge time when the base branch has no required status checks (unset or empty: every reported check) |
| `regressionGuard.{testGlob,testFnPattern,baselineCmd}` | Morgan's regression guard: `baselineCmd` is the exact baseline-capture command run for the SET-DIFF (empty: any failing or erroring test fails check 3); `testGlob` and `testFnPattern` are read by the engine and reach no prompt today |
| `ghProject` | optional GH Project "Pipeline Status" updates |
| `planAudit` | adversarial plan-soundness audit before Dev, default `false`; worst case per plan phase is `maxAuditRounds × maxPlanAttempts` scout spawns (4 by default), the same number of plan checks and `maxAuditRounds` audits |
| `branchOverride` (arg, else `config.branchOverride`) | exact branch name used verbatim instead of `<branchPrefix>issue-<N>` (numbered slices, or any branch you must force); chars limited to `[A-Za-z0-9._/-]`; skips the config-prefix reconcile. A top-level `branchPrefix` arg that differs from the config is ignored (config wins) and logs a warning + trace `branch-prefix-arg-ignored`; a config.branchPrefix absent or blank falls back to the default prefix and traces `branch-prefix-fallback-default` (no trace when `branchOverride` is set) |
| `planFreshness` | plan-freshness check before Dev: `advisory` (default) warns Nick + traces `plan-stale:<n>` when a plan-declared target file moved on `origin/<baseBranch>`; `gate` escalates before Nick is spawned; `off` skips the probe entirely |
| `minPluginVersion` | optional, default absent (no check): the oldest engine version the repo accepts, `x.y.z` or `x.y.z-pre.N` (numeric per field, a prerelease below its release). An engine below it returns `escalate` with `reason: plugin-version-too-old` before provisioning, nothing ran; an unusable value throws `Invalid minPluginVersion`. `scripts/plugin-versions.sh` lists the installed versions of the plugin (read-only) so the Lead sees a stale install before launching |
| `oneWayDoorPaths` | optional, default `[]` (no path-based stop): the repo's own one-way-door paths. A plan whose `targetFiles` match one ends in `design-step-required` before dev. Entry styles: `dir/` prefix, glob (`*` within a segment, `**` across segments, `?`), exact path; a leading `!` excludes (wins over any match) |
| `oneWayDoorKinds` | optional, default `[]` (no kind question, no kind stop): the change kinds, among `status`, `agent`, `hook` and `seam`, that are one-way doors in the repo. Sam is asked to announce only these (`one-way-door: <kind> — <what>`); an announced one ends the run in `design-step-required` before dev, any other word is ignored. How lgtmgate applies both keys to itself (R3): `ARCHITECTURE.md` |
| `engineRepo` | optional, default absent = consumer; `true` only in the lgtmgate repository's own config. It turns on the engine-only rules: Sam's layer rule (the engine's own vocabulary) and Nick's R2 fixture item and `scripts/lead-merge.sh`'s R2 waiver gate (`FAIL: r2-waiver`: a pull request that names a `type:bug` issue and changes the `r2Scope` paths needs a valid-JSON fixture file, and merge replays it offline with the runner on `origin/<base of the PR>`, green on the branch and red on base, unless a valid `exception:` line waives it; the merge is refused when that base has no runner; **Since 1.6**: in 1.5.5 the runner is read on `origin/main` and, when `origin/main` has none, the replay is skipped with a NOTE). Any other value, or no key, is a consumer: Sam gets the neutral plan rule (smallest change, `patch-avoided:`) and Nick no R2 item |
| `r2Scope` | optional, engine repository only (next to `engineRepo`, absent from the consumer template): `{"issueType":"bug","paths":["workflows/"],"fixtureDir":"fixtures/incidents"}`, the one definition of the R2 scope. Dispatch (`r2Applies`, on Sam's planned targets) and the merge gate (`lm_gate_r2_waivers`, on the real diff, config read from the default branch; **Since 1.6**: in 1.5.5 the config is read on `origin/main`) both read it: `issueType` is the `type:*` label name, `paths` the path prefixes that put a PR in scope, `fixtureDir` the folder holding `<N>-*.json`. Each field must be a non-empty string, `paths` a non-empty array of them; with `engineRepo: true` and an invalid or missing `r2Scope`, merge refuses and dispatch logs one line and skips the R2 item. Consumers never set it |
| `projectSpecifics` | optional, default absent = off: a folder holding `shared.md`, `<role>.md` and `<role>.*.md` (e.g. `.claude/lgtmgate`), read from the base ref at launch by `scripts/runtime/agent-context.cjs`. The Lead passes the assembler output as the Workflow arg `projectSpecifics`; the engine verifies its digests and inserts each role's text in every prompt of that role, inside a `<project_specifics>` block. A project file does not replace `lgtmgate:<Role>`: it is appended to the role's prompt, the agent files are never copied or edited. `/lgtmgate:context [role]` shows what each agent will receive. |
| `agentContext` | optional, default absent: `{"*": [paths], "<Role>": [paths]}`, a key being `*` or one of `Mia`, `Sam`, `Nick`, `Morgan`, `Theo` (exact case; any other key stops `scripts/runtime/agent-context.cjs` with `unknown role`), extra files read from the base ref for every role (`*`, sent once, inside the shared block, so shared's recommended 2048 bytes covers them: a longer shared only warns) or for one role. Turns the same injection on with or without the folder. A listed file is plain text and takes no frontmatter; to scope rules to a lane, use a lane file `<role>.<lane>.md` in the specifics folder. |
| `specifics.acceptOversize` | sizes the owner accepted per role, `{"<Role>": bytes}`, written by `agent-context.cjs --accept-oversize <Role>` into `.claude/pipeline.config.local.json` of the clone's main tree; the question is asked again above +25 %. |
| `repo` | optional `owner/repo` of the code repository for cross-repo runs; absent, it is resolved from the working directory |
| `classifierOutage` | optional `{retries, backoffMs}`: bounded retry of a turn cut off by an auto-mode classifier outage; defaults 1 retry and 15000 ms times the attempt |
| `commitHygiene` | optional, off by default: `{squashBeforeHandoff, maxCommits}`, `maxCommits` defaults to 3 |
| `commentHygiene` | optional, off by default: `true` collapses superseded review comments; the decision log keeps the history |
| `conventionsRule` | retired: ignored, with the trace `conventionsRule-ignored:<path>`; list the file under `agentContext["*"]` instead |
| `probeRunPath` | optional path of `scripts/runtime/probe-run.cjs`; it wins over the `pluginRoot` arg, and with neither set the probes fail with `probe-run-not-found` |
| `models` | per-role model override `{ scout?, planAudit?, morgan? }`, default `sonnet` for all three; resolution is `arg > config.models > 'sonnet'` (same precedence as `planAudit`); Theo/Nick are not overridable |
| `stack` | target stack string handed to the plan auditor; empty → inferred from the worktree |
| `preflight.envNote` | free-form operator note injected verbatim ahead of every preflight check, notably the HARD test-command check (see the trust warning below) |
| `preflight.envSymlink` | `required` (default, current behavior) / `forbidden` (envless-by-contract projects: preflight asserts `.env` is ABSENT) / `ignore` (check omitted; the template written by init ships `ignore`, and init sets `required` when a `.env`/`.env.example` exists); enum-validated, the value is never interpolated into agent text |
| `provision.extraLinks` | `[{ "src": "<path>", "dst": "<path>" }]`: links from the main checkout into the worktree. `src` and `dst` are relative paths made of `[A-Za-z0-9._/-]` only, with no leading `-` or `/` and no empty, `.` or `..` segment; an entry that breaks this throws `Invalid provision.extraLinks entry` before anything runs |
| `provision.extraLinks[].optional` | marks a configured link as soft: it reaches the script after a `--soft` marker; absent at provision time it is skipped with a warning (`WARN optional src missing:`) instead of a hard `provision-failed` escalate, present it is linked; a config with only optional links and no script skips loudly. A run with a plugin root uses the plugin's own script, so there is nothing to refresh; a worktree copy of `scripts/provision-worktree.sh` is read only on a run without one (an older copy fails with a usage error when an optional link is configured) |

A dependency install blocked by sandbox TLS is reported as a blocker, never bypassed. The two
levers that make the install unnecessary in the first place are (a) pre-linking the project's
`.venv`/`node_modules` into the worktree via `provision.extraLinks` (consumed by the
plugin's `templates/provision-worktree.sh`) and (b) `preflight.envNote` for run-specific environment
constraints.

</details>

### Trust warning: trusted-operator input

Every value in `.claude/pipeline.config.json` reaches an
agent as command text or as authoritative instruction: `commands.build`, `commands.test`,
`commands.format`, `regressionGuard.baselineCmd`, `baseBranch`, `branchPrefix`,
`preflight.envNote`, `stack`, `repo`, `worktreeRoot` (its only check is that it is absolute) and the `ciChecks` names are all interpolated raw into strings an agent is instructed to run or
treat as authoritative, with no quoting or validation, except `provision.extraLinks`, the only one of
these keys with a path and metacharacter guard in code (`safeLinkPath` in
`workflows/deliver-pipeline.js`). A pull request touching only `pipeline.config.json` is therefore
a **code-review surface, not data**: review it with the same scrutiny as a change to the workflow
script itself. The `.claude/lgtmgate/*.md` files read from the base, and the files listed in `agentContext`, are an operator instruction channel (same trust as `commands.*`): they reach the agents as project rules. See `SECURITY.md` for the full threat model.

## Local overrides and environment variables

- `.claude/pipeline.config.local.json` is a per-machine file, never versioned (your `.gitignore` keeps it out of git, as `/lgtmgate:init` asks, or the clone's exclude file when `scripts/runtime/agent-context.cjs --accept-oversize` writes it), read from the clone's main tree by every worktree. The workflow reads only `worktreeRoot` from it; the `worktree-create` hook (**Since 1.6**) also reads `baseBranch` and `branchPrefix` from it first; `specifics.acceptOversize` is read and written there by `scripts/runtime/agent-context.cjs --accept-oversize`.
- Precedence for the worktree root: environment variable, then the local file, then the versioned `.claude/pipeline.config.json`, then the parent directory of the worktree.

| Variable | Read by | Default | Effect |
|----------|---------|---------|--------|
| `LGTMGATE_WORKTREE_ROOT` | the Lead at launch, the engine when `process` exists (`resolveWorktreeRoot`), `hooks/lib-worktree-root.sh` (every hook that sources it), `scripts/cleanup-worktree.sh`, `scripts/worktree-inventory.sh`, `scripts/doctor.cjs` | unset | absolute worktree root that wins over both config files; a relative value is not used and does not fall through to the config files: the parent directory of the worktree is used (the hooks only from a linked worktree) |
| `LGTMGATE_TEMPLATES` | set by `scripts/runtime/probe-run.cjs` for the command it runs (read by the probe commands of `session-root.cjs` and, **Since 1.6**, `frozen-list.cjs` and `plan-digest.cjs`) | set by the gate | the plugin `templates` directory of the running probe-run, so a probe command carries no plugin path; never set it by hand |
| `LGTMGATE_CONFIG_FILE` | `templates/gh-pipeline-status.sh` | `<repo root>/.claude/pipeline.config.json` | the config file the board-status script reads |
| `LEAD_MERGE_POLL_MAX` | `scripts/lead-merge.sh` | 30 | number of polls while waiting for the checks of the pushed sha |
| `LEAD_MERGE_POLL_SLEEP` | `scripts/lead-merge.sh` | 10 | seconds between two polls |
| `PROBE_EVALS_IMAGE` | `scripts/run-probe-evals-docker.sh` | `lgtmgate-probe-evals` | Docker image name |
| `PROBE_EVALS_MAX_COST_USD` | `scripts/run-probe-evals.sh` | 3 | cost cap passed as `--max-cost-usd` to `claude plugin eval` |
| `PROBE_EVALS_RESULTS_DIR` | `scripts/run-probe-evals.sh`, `scripts/gate-check.sh` | `<repo>/evals/results` | where eval results are written and read |

## Engineering highlights

- 1035 offline test cases across 5 suites: `scripts/run-flow-suite.cjs` (423 pipeline-logic cases), `plugins/backlog/tests/` (514 Python unit tests), `tests/templates/test-blocked-by-check.sh` (9), `tests/hooks/test-Stop-supervise-runs.sh` (27), `tests/hooks/test-deny-destructive-git.sh` (62). You can reproduce every number by running `node scripts/count-tests.cjs`; the `readme-contract` guard fails when a number here differs, and the Tests badge is produced by the same script on every push to main. The canonical guard net `tests/templates/test-canonical-guards.sh` runs the guards and is not part of this count.
- A regression guard based on a SET-DIFF, when `regressionGuard.baselineCmd` is set: Morgan captures the failing-test set on the base branch, runs the suite on the branch, and diffs the two sets by test name, so a test that fails only on the branch is the regression. Without `baselineCmd`, any failing or erroring test blocks.

## This repo is also a marketplace: the backlog plugin

This repository plays two roles at once. At its root, it's the `lgtmgate` plugin. Its `.claude-plugin/marketplace.json` also makes it a Claude Code plugin **marketplace**, `zigzag-plugins`, a catalog that other plugins can be listed in, each with its own install command and version.

`plugins/backlog/` is the second entry in that catalog: a separate, independently versioned plugin (`backlog@zigzag-plugins`) that happens to live in a subdirectory of this same repo instead of its own. It ships `/backlog:file`, `/backlog:triage` (propose-only) and `/backlog:next`, driven by a per-repo `.claude/backlog.yml`, and does nothing in a repo without that file. One repo to maintain, two independently versioned plugins to install: `marketplace.json` pins each one to its own commit `sha`, so bumping `lgtmgate`'s version never touches `backlog`'s, and vice versa.

Install it on its own: `claude plugin install backlog@zigzag-plugins --scope user`. See `plugins/backlog/README.md` for its modes and config, and `MAINTAINING.md` section 10 for its release sequence.

## Contributing & learn more

- **Direction**: [VISION.md](VISION.md) (product direction and doctrine) and [ARCHITECTURE.md](ARCHITECTURE.md) (engine direction, technical doctrine, one-way doors).
- **Contributing**: see [CONTRIBUTING.md](CONTRIBUTING.md) for the dev loop, conventions, and PR expectations.
- **Maintaining / releasing**: see [MAINTAINING.md](MAINTAINING.md) for the `--plugin-dir` dev loop, naming (`lgtmgate:deliver-pipeline`), the release/rollback runbook, and the trust-root of the marketplace pin.
- **Security**: see [SECURITY.md](SECURITY.md) for the threat model and how to report a vulnerability privately.
- **Code of conduct**: see [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
- **Structure**: where each kind of file lives, and what is enforced, is in [docs/layout.md](docs/layout.md).
- **Reference**: every key, refusal, run reason and hook message a consumer can meet, with its remedy, is in [docs/consumer-reference.md](docs/consumer-reference.md).

## License

MIT
