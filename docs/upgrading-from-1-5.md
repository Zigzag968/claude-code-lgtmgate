# Upgrading from 1.5.x

What a repository that runs lgtmgate 1.5.x has to do, and what behaves differently in 1.6. At the time of writing 1.6 is served by the beta channel only; the stable channel moves when 1.6.0 is released.

Keys, refusals and their remedies: [consumer-reference.md](consumer-reference.md). Replay details: [proof-replay.md](proof-replay.md).

## What changes

| Topic | 1.5.x | 1.6 |
|---|---|---|
| Acceptance list | The boxes of the plan and of the pull request body | A **frozen list**: one issue comment per version, published at plan approval, changed only by a new plan |
| Plan check | Items need no command | Each non-human-gate item needs `command`, `expectedExit` and `type` (`change` or `non-regression`), else the plan is refused |
| Who ticks command boxes | The engine, or the Lead with `--tick-from-review` / `--tick-ids` | Only the merge script, after the **proof replay**. Both flags are removed, and so is the `verified-untickable` status |
| Merge condition | Boxes ticked, review fresh | Review fresh, latest verdict `LGTM`, and for a linked pull request a published, unedited, conforming list not newer than that verdict, then a green replay |
| Base branch of the merge script | `origin/main` | The base of the pull request; replay and merge settings are read from the default branch |
| Direct `gh pr merge` of a linked pull request | Allowed once the boxes were ticked | Refused by the merge hook: use the merge script |

A pull request is **linked** to issue N when its head branch is `<branchPrefix>issue-N`, or when the frozen list of an issue it names records that branch. An unlinked pull request is not replayed and needs no list.

### Proof replay at merge

- The merge script clones `origin` into a temporary folder, runs `replayPrepare`, then runs every command of the frozen list. A `change` command also runs on the old version and must fail there.
- A red or hollow box, a timeout or an environment problem refuses the merge. Nothing is ticked, nothing is merged.
- Before the replay the script has already pushed its base merge and rewritten the acceptance block of the body with the command boxes unticked.
- The commands run **outside the harness sandbox**, on your machine, with your real `HOME` and `PATH`, and they execute the code of the pull request. Review the diff and the list first (`SECURITY.md`).
- Inside a sandbox the script refuses (`replay-sandbox`): run it from a terminal, or from a Bash call you let run outside the sandbox.
- Only an allow-list of environment variables reaches the commands. Files that are not in git (`.env`, installed dependencies) are not in the clone.

### Merge hook

- Refuses a direct `gh pr merge`, or a `gh api` PUT on `pulls/<N>/merge`, of a linked pull request.
- Refuses when it cannot read what it needs (pull request, body, comments, link).
- Refuses a merge whose pull request number, repository or method is not a literal word, and a GraphQL merge.
- Refuses a direct merge after `cd`, `pushd` or `git -C` without `-R`.

### Other hooks added since 1.5.x

| Hook | Effect |
|---|---|
| `pii-guard.sh` | Refuses a GitHub write or commit matching a pattern of `.pii-patterns`. No file, no effect |
| `worktree-create.sh`, `worktree-remove.sh` | Handle `claude -w` and sub-agent worktrees. In a repository with a lgtmgate config, only the names `issue-<N>` and `agent-<id>` are accepted |
| `PostToolUse-review-attest.sh` | Records the commands the reviewer runs. Informative; needs `jq` |
| `deny-destructive-git.sh` (changed) | Now does nothing outside a repository with a lgtmgate config |

## Upgrade steps

1. **Finish the pull requests in flight on 1.5.x first.** 1.5.x published no frozen list, so 1.6 refuses to merge a linked pull request opened under it (`list absent`). If one is left: relaunch the plan stage of its issue, then the review, then merge.
2. Update the plugin, then restart the session:
   ```
   claude plugin marketplace update zigzag-plugins
   claude plugin update lgtmgate
   ```
   Use your marketplace and `--scope` if you installed another way. Do not resume a run started on 1.5.x: launch it fresh.
3. In the repository, run `/lgtmgate:doctor`, then `node <plugin root>/scripts/template-drift.cjs`, and act on the lines that ask for it.
4. Set the replay keys you need (below) in `.claude/pipeline.config.json` **on the default branch**, through a pull request.
5. Deliver one small issue end to end, including the merge, before relying on it.

## What to check in your repository

No existing configuration key has to change. The config template is the same as in 1.5.5. The four replay keys are new and optional.

| Check | Why | If it applies |
|---|---|---|
| A fresh clone can run your test commands | The replay starts from a clone | Set `replayPrepare` (for example the dependency install) |
| Commands need variables beyond `HOME`, `PATH`, locale and GitHub/SSH access | Others are removed | List their names in `replayEnv` |
| A command can take more than 600 s | `replay-timeout` | Raise `replayTimeout` |
| A new test should run against the old code | Without it the old version is the base alone | Set `testPaths` to your test folders |
| `replayPrepare` installs a tool the commands call by name | It is not on `PATH` of the commands (#791) | Call it by its path |
| The repository has at least one CI check | The merge script waits for one | Add one |
| A required check reads the ticks of the body | It cannot pass before the merge | Remove or change that check |
| At least 2 GiB free where `TMPDIR` points | `replay-disk` | Free space |
| `node`, `jq`, `gh` and Node.js 22.13 or newer | Used by the merge script and hooks | Install or update |
| Your own scripts or docs call `gh pr merge`, `--tick-from-review` or `--tick-ids` | Refused or removed | Call the merge script of the plugin (`<plugin root>/scripts/lead-merge.sh <N>`, from the pull request worktree) |
| `.claude/rules/pr-acceptance.md` is still present or imported | No code reads it | Follow the `template-drift.cjs` line |

## When the proof replay is red at merge

Nothing was ticked or merged. Read the `lead-merge: REFUSED <name>` line (also posted as a comment on the pull request, except `replay-write`). No flag skips the replay, and ticking a command box by hand does not help: the script rewrites the block.

| Cause | Refusal | What to do |
|---|---|---|
| The code is wrong | `replay-red` | Fix on the branch and push. The head changed, so relaunch the review (`entryStage: "review"`, `prNumber`), then run the merge script again |
| The clone lacks something | `replay-red`, `replay-prepare`, `replay-timeout` | Fix `replayPrepare`, `replayEnv` or `replayTimeout` on the default branch, then run the script again |
| The command is wrong, or passes without the change | `replay-red`, `replay-hollow` | Only a new plan changes the list: relaunch the plan stage (it must give a reason for each removed or modified box), then the review, then merge. Never edit the list comment (`list edited`) |
| Environment (exit 3) | `replay-sandbox`, `-config`, `-disk`, `-network`, `-clone`, `-write` | Apply the remedy printed on the line, then run again |
| The base moved | `base-moved` | Run the script again |
| Unstable test | `replay-red` | A single failure is already retried once. Run again, then fix the test |

## Known limits

The guarantee covers omission and honest mistakes on the merge path, not a deliberate circumvention.

### Outside the merge path

- A merge from the web UI, a command typed by a person, or a repository without the plugin is not checked.
- The merge hook sees the `Bash` tool only: a merge through another tool is not seen (#774).
- The merge hook does not parse wrappers (`bash -c`, `eval`, `env`, `xargs`, `sudo`, `nohup`, a script that calls `gh`). More forms it does not see, directory changes in particular: #802 and the limits in `.claude/rules/pr-acceptance.md` of the plugin repository.
- A hook that times out or crashes lets the call through.
- A person or an agent can edit the pull request body or the list comment; the list comment is not authenticated.
- A race remains between the last read of the base and the merge.

### Frozen list

- A list that cannot be published and read back ends the plan run `plan-died` (`frozen-list-unpublished`).
- A published list that cannot be read stops the run (`frozen-list-unread`): start a fresh plan, never a resume.
- This read still passes the list through an agent, so a very large list may keep failing (#804).
- The merge does not detect a stale list that differs only on `command`, `expectedExit` or `type`: it reads the latest published version.

### Proof replay

- A test that fails once and passes on the retry passes.
- A network failure inside a command reads as a red proof.
- On the old version any failure, a missing dependency included, counts as "not hollow". `replayPrepare` is not run again there.
- The replay has no overall time limit.
- A pull request not linked to an issue is not replayed.
- The review record does not judge exit codes; the replay does.

The full list is in [proof-replay.md](proof-replay.md#limits).
