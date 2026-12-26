# Configuration

How to tune lgtmgate per project, per machine and per run. Every refusal and run reason, with its remedy, is in [consumer-reference.md](consumer-reference.md); the proof replay keys are in its [Proof replay keys](consumer-reference.md#proof-replay-keys) section.

## Requirements in detail

Beyond the requirements listed in the [README](../README.md#install):

- **A paid Claude plan or API access**: [dynamic workflows](https://code.claude.com/docs/en/workflows) are available on all paid plans, with Anthropic API access, and on Amazon Bedrock, Google Cloud and Microsoft Foundry.
- **`gh` scopes** `repo` and `project`: `gh auth login --scopes "repo,project"`.
- **Workflows not disabled**: the `disableWorkflows` setting (in `~/.claude/settings.json`, or in your organization's managed settings), or `CLAUDE_CODE_DISABLE_WORKFLOWS=1`, turns them off. Check: `jq '.disableWorkflows' ~/.claude/settings.json` does not print `true`, and `echo "$CLAUDE_CODE_DISABLE_WORKFLOWS"` prints nothing; for an organization setting, ask your admin or look for the Dynamic workflows row in `/config`.
- **`jq`**: the plugin's hooks read JSON with it. Without it, `hooks/block-merge-unchecked.sh` fails closed (exit 2) on a merge command only, `hooks/deny-destructive-git.sh` refuses every command of a pipeline session, and `hooks/worktree-create.sh` refuses to create a worktree.
- **Node.js**: it runs the plugin's `.cjs` scripts (the merge hook refuses a merge command it cannot parse when `node` is missing), `scripts/run-flow-suite.cjs` and the flow suite template it loads (`templates/test-deliver-pipeline.js`, no consumer copy); no consumer minimum is documented. 22.13 (`engines` in `package.json`, which comes from `eslint-plugin-unicorn`) is needed to run this repository's own dev tooling, which is not shipped to consumers. Claude Code's own runtime runs `workflows/deliver-pipeline.js`.
- **Python 3.7 or newer** (`subprocess.run(capture_output=True, text=True)` in `hooks/SessionStart/inject_stub.py`): runs that hook and the inline readers of `scripts/lead-merge.sh`.
- **`bash`** (3.2 floor, see the `bash-3.2-floor` invariant in `tests/templates/test-canonical-guards.sh`).

Runs count toward your plan's usage limits. In an interactive session signed in with a claude.ai subscription (Claude Code 2.1.271 or later), a run that reaches the usage limit pauses until it resets and then continues; with `claude -p`, in a background session, or after the second wait, the affected agent fails instead ([all conditions](https://code.claude.com/docs/en/workflows#when-a-run-hits-your-usage-limit)).

## Manual install (settings.json, no CLI)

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

## Update

```
claude plugin marketplace update zigzag-plugins
claude plugin update lgtmgate
```

Restart Claude Code to apply. The marketplace's `lgtmgate` entry carries `ref: "main"` **and** a pinned `sha`: an unbumped `plugin.json` version is never delivered, and only a maintainer moving that `sha` on `main` publishes a new release. See [MAINTAINING.md](../MAINTAINING.md) for the full release/rollback runbook. Run the two commands above explicitly rather than relying on a background refresh: auto-update timing isn't guaranteed even for a public marketplace.

## Run options

- `--mode semi` or `--mode manual` after the brief: see [Where you decide](../README.md#where-you-decide).
- `proceedThrough` (`plan`, `dev` or `review`): the last stage the Lead authorized to run; the run pauses before any later one, in every mode.
- `architectureDecisionApproved:true`: records that the design decision a run stopped on was approved, so the relaunch goes past that stop.

## What you can tune

The default behavior is deliberately conservative, but most of it can be tuned per project or per run through `.claude/pipeline.config.json`:

- **Model per role** (`models`): run Sam/Morgan/the plan auditor on a cheaper or faster model than the sonnet default, or a stronger one for a codebase where the plan quality matters more than the cost. Theo and Nick stay fixed: diagnosis and implementation are where a weaker model costs the most downstream.
- **Adversarial plan audit** (`planAudit`, off by default): for changes where a bad plan is expensive to unwind; see the `planAudit` row of the table below.
- **Plan-freshness gate** (`planFreshness`): `advisory` (warn and continue), `gate` (stop and wait), or `off`, controlling how strictly the pipeline reacts when a file Sam's plan targeted has moved on the base branch before Nick starts.
- **Regression guard** (`regressionGuard`): point `baselineCmd` at your own baseline-capture command so "did this change break something else" means something specific to your suite, not a generic re-run.
- **Direction docs**: `/lgtmgate:init` offers to scaffold `VISION.md`, `ARCHITECTURE.md` and `docs/codemap.md`; the agents read them only through the `@VISION.md` and `@ARCHITECTURE.md` imports in `CLAUDE.md`.
- **`.env` policy** (`preflight.envSymlink`): `required`, `forbidden`, or `ignore`, matching projects that assume a `.env`, projects that forbid one by design, and everything in between.

## Configuration reference

Nothing stack-specific lives in the plugin. Everything project-dependent is read from `.claude/pipeline.config.json` and passed into the workflow + agent prompts. The agents (`agents/*.md`) are fully de-specialized and reusable on any stack: Swift/iOS, Node, Python, Rust, etc.

| Config key | Used for |
|------------|----------|
| `commands.{build,test,format}` | exact commands Nick/Morgan run, through `scripts/runtime/run-configured.cjs` by key; a value that is a sentence (an instruction such as `N/A — no build step`) is not run: the script refuses it with `is an instruction, not a runnable command` and prints the text for the agent to follow |
| `baseBranch`, `branchPrefix` | branching for the shared worktree + PR target; `baseBranch` absent becomes `develop` in the engine, so `/lgtmgate:init` always writes it |
| `worktreeRoot` | where the Lead creates the shared worktree (logical/versioned default); precedence `$LGTMGATE_WORKTREE_ROOT` > `.claude/pipeline.config.local.json` (gitignored) > this value > worktreePath's parent dir for the Dev-phase prompt context. Only an absolute value counts: a relative winning value is not used, the lookup stops at that layer and the parent directory of the worktree is used. `scripts/cleanup-worktree.sh` resolves a relative value from the main checkout and accepts the worktrees below it; with no value at all it accepts only `<main>/.claude/worktrees/<name>`. `/deliver` itself still needs a root set, by any of the three layers, to CREATE the worktree |
| `ciChecks` | check-run names (as `gh pr checks` prints them, matrix suffix included) Morgan must see green before LGTM; a name GitHub does not report keeps the run from `ready`; unset or empty, the ready gate counts every check the PR head reports and, when it reports none, Morgan's own CI report decides (her prompt then names every check the PR head reports); also what `scripts/lead-merge.sh` waits on at merge time when the base branch has no required status checks (unset or empty: every reported check); a non-empty list keeps the merge wait for a reported check even with `noCi` |
| `worktreeCleanup` | optional boolean, default true. `false` keeps the merged worktree after `scripts/lead-merge.sh` and prints the offer line naming the command; absent or true removes it through `scripts/cleanup-worktree.sh`. Read by `scripts/lib/post-merge-cleanup.sh`: `.claude/pipeline.config.local.json` first, then `.claude/pipeline.config.json`, the main checkout then the PR worktree (the first file that has the key wins); a config file that cannot be parsed keeps the worktree. The removal deletes the whole directory, files ignored by git (`.env`, `.pipeline/`) included, and a local commit made on an already merged PR stays on the local branch while the directory goes: set `false` to keep a worktree where that matters. |
| `frictionLog` | optional path relative to the worktree. A line starting with an unchecked box (`- [ ]`) is an untreated entry and keeps the worktree (the refusal names the file); key or file absent: no check. A configured key whose check cannot run (`jq` absent, a config file or the log unreadable or unparsable) also keeps the worktree, with the reason stated. Read by `scripts/cleanup-worktree.sh`. |
| `worktreeMinAgeHours` | optional whole number of hours, default 24. Only the class sweep (`scripts/cleanup-worktree.sh --class ...`) reads it: a worktree younger than this is kept and the refusal names it (age = mtime of `<git dir>/gitdir`), except one whose pull request is merged or closed, which the other guards judge whatever its age (the age keeps a worktree with no pull request and no commit of its own, and a detached pushed one). Written limit: a new worktree that reuses the name of a merged branch reads as merged and is removable by the sweep at any age once the other guards pass (a clean tree holds no tracked work, but files ignored by git, `.pipeline/` included, are not read and go with the directory; commits made on it stay on the branch). Written limit: a HEAD reflog file that is there and cannot be read keeps the worktree, but a readable file with corrupt lines is not detected (git then answers the current HEAD only); the single-path call of `lead-merge.sh` and the WorktreeRemove hook has no age. An invalid value (not a whole number, `null`, `false`, `""`, more than 6 digits) warns on stderr and keeps 24, never 0; `08` is eight hours. Read from `.claude/pipeline.config.local.json` then `.claude/pipeline.config.json` of the main checkout (the first file that has the key wins). |
| `worktreeRegenerated` | optional array of file basenames, default `["Package.resolved", "codebase-index.md"]` (`[]` = none; a value that is not an array of strings, or an unreadable file, falls back to the next file then to the default list). A merged worktree whose only change is a tracked, modified file of this list is restored and cleaned up; the same change on an unmerged branch keeps the worktree (class dirty), and an untracked, staged-new, deleted or other file always keeps it. Read from the local config then the shared one of the main checkout (the first file that has the key wins). |
| `noCi` | optional boolean, default absent (false: unchanged). Read only from the base branch of the pull request, by `scripts/lead-merge.sh`, never from the pull request or the working tree. `true` skips the merge wait for a reported check (`mode: no-ci`) when no workflow file exists under `.github/workflows` on the pushed head or the base, the base branch is not protected (one read of `branches/<base>`, `protected` exactly `false`: a protected base, even with no required check, keeps the wait), `ciChecks` is empty, and none of the pushed head, the reviewed head and the head the pull request had before the script push carries a check run or a commit status (the plugin's own `lgtmgate/proof-replay` status apart). Only the declaration of the base counts: a pull request that removes `noCi` or adds `ciChecks` still merges according to the base. Any contradiction, an unreadable read or a dependency update keeps the wait |
| `regressionGuard.{testGlob,testFnPattern,baselineCmd}` | Morgan's regression guard: `baselineCmd` is the exact baseline-capture command run for the SET-DIFF (empty: any failing or erroring test fails check 3); `testGlob` and `testFnPattern` are read by the engine and reach no prompt today |
| `ghProject` | optional GH Project "Pipeline Status" updates |
| `planAudit` | adversarial plan-soundness audit before Dev, default `false`; worst case per plan phase is `maxAuditRounds × maxPlanAttempts` scout spawns (4 by default), the same number of plan checks and `maxAuditRounds` audits |
| `branchOverride` (arg, else `config.branchOverride`) | exact branch name used verbatim instead of `<branchPrefix>issue-<N>` (numbered slices, or any branch you must force); chars limited to `[A-Za-z0-9._/-]`; skips the config-prefix reconcile. A top-level `branchPrefix` arg that differs from the config is ignored (config wins) and logs a warning + trace `branch-prefix-arg-ignored`; a config.branchPrefix absent or blank falls back to the default prefix and traces `branch-prefix-fallback-default` (no trace when `branchOverride` is set) |
| `planFreshness` | plan-freshness check before Dev: `advisory` (default) warns Nick + traces `plan-stale:<n>` when a plan-declared target file moved on `origin/<baseBranch>`; `gate` escalates before Nick is spawned; `off` skips the probe entirely |
| `minPluginVersion` | optional, default absent (no check): the oldest engine version the repo accepts, `x.y.z` or `x.y.z-pre.N` (numeric per field, a prerelease below its release). An engine below it returns `escalate` with `reason: plugin-version-too-old` before provisioning, nothing ran; an unusable value throws `Invalid minPluginVersion`. `scripts/plugin-versions.sh` lists the installed versions of the plugin (read-only) so the Lead sees a stale install before launching |
| `oneWayDoorPaths` | optional, default `[]` (no path-based stop): the repo's own one-way-door paths. A plan whose `targetFiles` match one ends in `design-step-required` before dev. Entry styles: `dir/` prefix, glob (`*` within a segment, `**` across segments, `?`), exact path; a leading `!` excludes (wins over any match) |
| `oneWayDoorKinds` | optional, default `[]` (no kind question, no kind stop): the change kinds, among `status`, `agent`, `hook` and `seam`, that are one-way doors in the repo. Sam is asked to announce only these (`one-way-door: <kind> — <what>`); an announced one ends the run in `design-step-required` before dev, any other word is ignored. How lgtmgate applies both keys to itself (R3): `ARCHITECTURE.md` |
| `engineRepo` | optional, default absent = consumer; `true` only in the lgtmgate repository's own config. It turns on the engine-only rules: Sam's layer rule (the engine's own vocabulary) and Nick's R2 fixture item and `scripts/lead-merge.sh`'s R2 waiver gate (`FAIL: r2-waiver`: a pull request that names a `type:bug` issue and changes the `r2Scope` paths needs a valid-JSON fixture file, and merge replays it offline with the runner on the base branch of the pull request (`origin/<base of the PR>`), green on the branch and red on base, unless a valid `exception:` line waives it; the merge is refused when that base has no runner; an issue named only by `Refs` and already closed is not judged; a closing keyword is always judged, open or closed; an open issue named by `Refs` is judged; the same issue named both ways is judged; a failed read refuses. Limit: an issue closed by hand while the fixing pull request names it by `Refs` only is not judged). Any other value, or no key, is a consumer: Sam gets the neutral plan rule (smallest change, `patch-avoided:`) and Nick no R2 item |
| `r2Scope` | optional, engine repository only (next to `engineRepo`, absent from the consumer template): `{"issueType":"bug","paths":["workflows/"],"fixtureDir":"fixtures/incidents"}`, the one definition of the R2 scope. Dispatch (`r2Applies`, on Sam's planned targets) and the merge gate (`lm_gate_r2_waivers`, on the real diff, config read from the default branch) both read it: `issueType` is the `type:*` label name, `paths` the path prefixes that put a PR in scope, `fixtureDir` the folder holding `<N>-*.json`. Each field must be a non-empty string, `paths` a non-empty array of them; with `engineRepo: true` and an invalid or missing `r2Scope`, merge refuses and dispatch logs one line and skips the R2 item. Consumers never set it |
| `projectSpecifics` | optional, default absent = off: a folder holding `shared.md`, `<role>.md` and `<role>.*.md` (e.g. `.claude/lgtmgate`), read from the base ref at launch by `scripts/runtime/agent-context.cjs`. The Lead passes the assembler output as the Workflow arg `projectSpecifics`; the engine verifies its digests and inserts each role's text in every prompt of that role, inside a `<project_specifics>` block. A project file does not replace `lgtmgate:<Role>`: it is appended to the role's prompt, the agent files are never copied or edited. `/lgtmgate:context [role]` shows what each agent will receive. |
| `agentContext` | optional, default absent: `{"*": [paths], "<Role>": [paths]}`, a key being `*` or one of `Mia`, `Sam`, `Nick`, `Morgan`, `Theo` (exact case; any other key stops `scripts/runtime/agent-context.cjs` with `unknown role`), extra files read from the base ref for every role (`*`, sent once, inside the shared block, so shared's recommended 2048 bytes covers them: a longer shared only warns) or for one role. Turns the same injection on with or without the folder. A listed file is plain text and takes no frontmatter; to scope rules to a lane, use a lane file `<role>.<lane>.md` in the specifics folder. |
| `specifics.acceptOversize` | sizes the owner accepted per role, `{"<Role>": bytes}`, written by `agent-context.cjs --accept-oversize <Role>` into `.claude/pipeline.config.local.json` of the clone's main tree; the question is asked again above +25 %. |
| `repo` | optional `owner/repo` of the code repository for cross-repo runs; absent, it is resolved from the working directory |
| `classifierOutage` | optional `{retries, backoffMs}`: bounded retry of a turn cut off by an auto-mode classifier outage; defaults 1 retry and 15000 ms times the attempt |
| `commitHygiene` | optional, off by default: `{squashBeforeHandoff, maxCommits}`, `maxCommits` defaults to 3 |
| `issueStatus` | optional, off by default: `true` sets the issue's native status to `In progress` when a run starts and again when it stops, and leaves at most one stop label (`status:needs-decision` or `status:run-failed`) at run end; a fresh launch clears them; best effort, never on a closed issue, never moves `In review` back; independent of `ghProject` (see [consumer reference](consumer-reference.md#configuration-keys)) |
| `issueBodyList` | optional, off by default: `true` writes Sam's acceptance lines between the acceptance markers of the issue body when a run ends in `plan-ready` (replaced or appended, rest of the body untouched, never on a closed issue, best effort); no label and no status is set, promotion stays a person's decision |
| `commentHygiene` | optional, off by default: `true` collapses superseded review comments; the decision log keeps the history |
| `conventionsRule` | retired: ignored, with the trace `conventionsRule-ignored:<path>`; list the file under `agentContext["*"]` instead |
| `probeRunPath` | optional path of `scripts/runtime/probe-run.cjs`; it wins over the `pluginRoot` arg, and with neither set the probes fail with `probe-run-not-found` |
| `replayPrepare` | shell command run once in the fresh clone of the proof replay, before the boxes (`npm ci`; `true` when a clone needs nothing); written by init; read on the default branch, else on the base branch of the pull request, never on the pull request branch, so a pull request that adds it does not apply it to its own merge ([consumer reference](consumer-reference.md#proof-replay-keys)) |
| `testPaths` | optional list of test paths of a pull request, overlaid on the base before a `change` box runs on the old version (default empty); the plan gate refuses a `change` box that only reads files under them, which can never fail there (`replay-hollow`); the replay reads it on the default branch, else on the base branch of the pull request |
| `docsPaths` | optional list of the repository's own documents that matter (default empty: nothing is asked); with a list, Sam's plan needs a `docs-touched:` line (`<path> <section>; ...` or `none — <reason>`), refused by the script as `plan-docs-touched-refused`, and Morgan checks it against the diff; an unusable value throws |
| `models` | per-role model override `{ scout?, planAudit?, morgan? }`, default `sonnet` for all three; resolution is `arg > config.models > 'sonnet'` (same precedence as `planAudit`); Theo/Nick are not overridable |
| `stack` | target stack string handed to the plan auditor; empty → inferred from the worktree |
| `preflight.envNote` | free-form operator note about the machine, a hint only: no script reads it and it never makes a check pass or be skipped; it reaches the Nick preflight fix and Morgan's regression guard step as an `ENVIRONMENT HINT` line (contract and remedy: `docs/consumer-reference.md`, entry `preflight.envNote`; see the trust warning below) |
| `preflight.envSymlink` | `required` (default, current behavior) / `forbidden` (envless-by-contract projects: preflight asserts `.env` is ABSENT) / `ignore` (check omitted; the template written by init ships `ignore`, and init sets `required` when a `.env`/`.env.example` exists); enum-validated, the value is never interpolated into agent text; a `.env` link that cannot be created for an existing source fails provisioning unless the value is `ignore` |
| `provision.extraLinks` | `[{ "src": "<path>", "dst": "<path>" }]`: links from the main checkout into the worktree. `src` and `dst` are relative paths made of `[A-Za-z0-9._/-]` only, with no leading `-` or `/` and no empty, `.` or `..` segment; an entry that breaks this throws `Invalid provision.extraLinks entry` before anything runs; a link that no ignore rule matches gets `/<dst>` in the clone's `info/exclude`, shared by all its worktrees |
| `provision.extraLinks[].optional` | marks a configured link as soft: it reaches the script after a `--soft` marker; absent at provision time it is skipped with a warning (`WARN optional src missing:`) instead of a hard `provision-failed` escalate, present it is linked; a config with only optional links and no script skips loudly. A run with a plugin root uses the plugin's own script, so there is nothing to refresh; a worktree copy of `scripts/provision-worktree.sh` is read only on a run without one (an older copy fails with a usage error when an optional link is configured) |

A dependency install blocked by sandbox TLS is reported as a blocker, never bypassed. The two
levers that make the install unnecessary in the first place are (a) pre-linking the project's
`.venv`/`node_modules` into the worktree via `provision.extraLinks` (consumed by the
plugin's `templates/provision-worktree.sh`) and (b) `preflight.envNote` to tell the agents about run-specific
environment constraints (a hint: it does not excuse a failing check).

### worktree limits (#973)

Limits of the worktree cleanup (`scripts/cleanup-worktree.sh`, `scripts/worktree-inventory.sh`), written as they are:

- A relative `LGTMGATE_WORKTREE_ROOT` is ignored by `resolve_worktree_root` (`hooks/lib-worktree-root.sh`, read-only) and falls back to the parent directory of the worktree. `worktree-inventory.sh` stays silent in that case, because the fallback resolves a root.
- `worktreeCleanup` values `0`, `null` and `"no"` are not `false` and still clean up: `lm_cleanup_enabled` of `scripts/lib/post-merge-cleanup.sh` lowercases the value and refuses only `false`.
- A change hidden by `skip-worktree` or `assume-unchanged` is not seen by `git status` and is lost with the directory.
- A git operation in progress in the worktree (`MERGE_HEAD`, also a merge made with `--autostash`) keeps it, whatever its class (refused with the reason `a git operation is in progress`); a finished merge (a merge commit) is cleaned up.
- A local branch is kept (`BRANCH-KEPT`) after a merge when the main checkout is stale, because `git branch -d` checks against the current HEAD.
- The real cleanup refuses on a live process; the dry-run reads the process list only at the moment it runs, so its `reason=live-process` is a snapshot and a process started later is caught only by the real run.
- A detached worktree is cleaned up only when nothing is lost: a clean tree (a `git status` in error counts as dirty), no run in flight (a state file `.pipeline/issue-*.json` in `in-progress|plan|dev|review`, or a fresh file under its `.pipeline`), no git operation in progress (`MERGE_HEAD`, `MERGE_AUTOSTASH`, `CHERRY_PICK_HEAD`, `REVERT_HEAD`, `BISECT_LOG`, `sequencer`, `rebase-merge`, `rebase-apply`), HEAD contained in a branch of `refs/remotes/origin/` that `git ls-remote --heads origin` still shows after `git fetch --prune origin`, and every commit of its HEAD reflog in a branch, a tag or a remote ref. No `origin`, a failed or slow fetch (never a prompt, cut after 10 s: the WorktreeRemove hook has 30 s) keeps it.
- That fetch is `git fetch --prune --no-tags --refmap= origin '+refs/heads/*:refs/remotes/origin/*'`: it writes remote-tracking refs only, also from the inventory, whatever the configured refspec of `origin` (a `+refs/tags/*:refs/tags/*` or `+refs/heads/*:refs/heads/*` refspec deletes no local tag and no unpushed local branch) and whatever `fetch.pruneTags`.
- The run state is read where the engine writes it: `<main checkout>/.pipeline/issue-N.json`, with N taken from the folder name (`issue-N`) of a detached worktree; with no number in the name, any run in flight in the main checkout keeps it. A worktree with another registered worktree under it is refused (`reason=nested-worktree`). The reflog and git-operation checks apply to every removable class. An absent reflog (`core.logAllRefUpdates=false`) proves nothing and is not a refusal. For a worktree with a branch (merged, closed-unmerged, no-pr-empty), the commits of its HEAD reflog that also appear in the reflog of that branch (an amend, a reset) were replaced on purpose and are ignored; a commit made while detached is not in that reflog and still refuses; an unreadable or absent branch reflog refuses as before. An unreadable or unparsable config restores no regenerated file.
- Files ignored by git (a `.env` included) leave with a detached worktree too, as with any other.
- A locked worktree (`git worktree lock`) is refused before any regenerated file is restored (`reason=locked`).
- Just before the removal HEAD and the status are read again: a commit or a change made since the class was read keeps the worktree (`reason=changed`). A commit made between that read and `git worktree remove` is not seen: the window is a few milliseconds.

## Regression guard

- A regression guard based on a SET-DIFF, when `regressionGuard.baselineCmd` is set: Morgan captures the failing-test set on the base branch, runs the suite on the branch, and diffs the two sets by test name, so a test that fails only on the branch is the regression. Without `baselineCmd`, any failing or erroring test blocks.

## Trust warning: trusted-operator input

Every value in `.claude/pipeline.config.json` reaches an
agent as command text or as instruction text: `commands.build`, `commands.test`,
`commands.format`, `regressionGuard.baselineCmd`, `baseBranch`, `branchPrefix`,
`preflight.envNote`, `stack`, `repo`, `replayPrepare` (a shell command the replay runs), `replayEnv` (names of variables the replay exposes to the commands), `worktreeRoot` (its only check is that it is absolute) and the `ciChecks` names are all interpolated raw into strings an agent is instructed to run or
follow (`preflight.envNote` only as a hint line), with no quoting or validation. `provision.extraLinks`, by contrast, has
a path and metacharacter guard in code (`safeLinkPath` in
`workflows/deliver-pipeline.js`). A pull request touching only `pipeline.config.json` is therefore
a **code-review surface, not data**: review it with the same scrutiny as a change to the workflow
script itself. The `.claude/lgtmgate/*.md` files read from the base, and the files listed in `agentContext`, are an operator instruction channel (same trust as `commands.*`): they reach the agents as project rules. See [SECURITY.md](../SECURITY.md) for the full threat model.

## Local overrides and environment variables

- `.claude/pipeline.config.local.json` is a per-machine file, never versioned (your `.gitignore` keeps it out of git, as `/lgtmgate:init` asks, or the clone's exclude file when `scripts/runtime/agent-context.cjs --accept-oversize` writes it), read from the clone's main tree by every worktree. The workflow reads only `worktreeRoot` from it; the `worktree-create` hook also reads `baseBranch` and `branchPrefix` from it first; `specifics.acceptOversize` is read and written there by `scripts/runtime/agent-context.cjs --accept-oversize`.
- Precedence for the worktree root: environment variable, then the local file, then the versioned `.claude/pipeline.config.json`, then the parent directory of the worktree.

| Variable | Read by | Default | Effect |
|----------|---------|---------|--------|
| `LGTMGATE_WORKTREE_ROOT` | the Lead at launch, the engine when `process` exists (`resolveWorktreeRoot`), `hooks/lib-worktree-root.sh` (every hook that sources it), `scripts/cleanup-worktree.sh`, `scripts/worktree-inventory.sh`, `scripts/doctor.cjs` | unset | absolute worktree root that wins over both config files; a relative value is not used and does not fall through to the config files: the parent directory of the worktree is used (the hooks only from a linked worktree) |
| `LGTMGATE_TEMPLATES` | set by `scripts/runtime/probe-run.cjs` for the command it runs (read by the probe commands of `session-root.cjs`, `frozen-list.cjs`, `design-decision.cjs` and `plan-digest.cjs`) | set by the gate | the plugin `templates` directory of the running probe-run, so a probe command carries no plugin path; never set it by hand |
| `LGTMGATE_CONFIG_FILE` | `templates/gh-pipeline-status.sh` | `<repo root>/.claude/pipeline.config.json` | the config file the board-status script reads |
| `LGTMGATE_REPLAY_RELAYED` | `scripts/ready-replay.sh` (`rr_relay`; set by the script itself when it hands the call over) | unset | when set, the script does not hand the call over again (one hop only); never set it by hand |
| `LEAD_MERGE_POLL_MAX` | `scripts/lead-merge.sh` | 30 | number of polls while waiting for the first check of the pushed sha (and the first required check) to be reported |
| `LEAD_MERGE_REQUIRED_POLL_MAX` | `scripts/lead-merge.sh` | 180 | number of polls while waiting for every required check name to be reported on the head (required-checks mode); the refusal names the missing check |
| `LEAD_MERGE_POLL_SLEEP` | `scripts/lead-merge.sh` | 10 | seconds between two polls |
| `PROBE_EVALS_IMAGE` | `scripts/run-probe-evals-docker.sh` | `lgtmgate-probe-evals` | Docker image name |
| `PROBE_EVALS_MAX_COST_USD` | `scripts/run-probe-evals.sh` | 3 | cost cap passed as `--max-cost-usd` to `claude plugin eval` |
| `PROBE_EVALS_RESULTS_DIR` | `scripts/run-probe-evals.sh`, `scripts/gate-check.sh` | `<repo>/evals/results` | where eval results are written and read |
