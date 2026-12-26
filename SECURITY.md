# Security Policy

## Reporting a vulnerability

Please report security vulnerabilities using **GitHub's private vulnerability reporting**, not a
public issue:

1. Open the [private vulnerability report form](https://github.com/Zigzag968/claude-code-lgtmgate/security/advisories/new)
   (or the Security tab of this repository, then **"Report a vulnerability"**).
2. Describe the issue, its impact, and steps to reproduce.

This opens a private advisory visible only to the maintainer and you, so the issue isn't disclosed
before a fix ships. Private vulnerability reporting is enabled on this repository.

We don't currently have a bug bounty program. We'll credit reporters in the fix's release notes
unless you ask not to be named.

## Threat model: this is an agent orchestrator, not a passive library

`lgtmgate` gives Claude Code agents the ability to run shell commands, write files, open pull
requests, and (per your `pipeline.config.json`) merge or push in some workflows. That's a materially
different risk profile than installing a typical dependency, and it's worth understanding before you
install it on a repository with anything sensitive in it:

- **`.claude/pipeline.config.json` is trusted-operator input, not inert data.** Several config keys
  — `commands.{build,test,format}`, `regressionGuard.baselineCmd`, `baseBranch`, `branchPrefix`,
  `preflight.envNote`, `stack` — are interpolated **unescaped** into text an agent is instructed to
  run or follow (`preflight.envNote` only as an advisory hint line). `provision.extraLinks`, by contrast, has a
  path/metacharacter guard in code. **Practically: a pull request that only touches
  `pipeline.config.json` is a code-review surface, not a docs change** — review it with the same
  scrutiny you'd give a change to the workflow script itself. Never merge a config change from an
  untrusted source without reading exactly what it sets.
- **The proof replay runs the commands of the frozen acceptance list on the maintainer's machine.**
  `scripts/lead-merge.sh` runs them outside the harness sandbox, with the real `HOME` and `PATH` and, among
  the allowed variables, the GitHub token and the SSH agent socket (`docs/proof-replay.md`). The list is a
  comment written from an agent's plan. It is read only from an account tied to the repository (owner,
  organization member or collaborator) and is not authenticated beyond that: read it before you merge, as you
  would a script you are about to run. The command boxes and `replayPrepare` also run the code of the pull request,
  with open network and your credentials: review the diff, not only the list.
  `replayPrepare` and `testPaths` are read on the default branch; when it leaves one unset, the replay reads it on
  the base branch of the pull request. Protect that base branch, or set both keys on the default branch.
  `scripts/ready-replay.sh` runs the same commands with the same access, before any merge order. Inside a
  harness sandbox it stays in it, and those commands also receive the proxy credentials and the credential
  helper setting the sandbox injects.
  The workflow runs that replay itself after the reviewer's LGTM, through the plugin command
  `lgtmgate-ready-replay`. Outside a sandbox (none enabled, or the command listed in
  `sandbox.excludedCommands`), the code of the pull request then runs with your access before any merge
  order. A rule or an exception for that command covers every agent of the session: any of them can call it
  with any `-R` and `--dir`, and the commands of the list it points at run with your access.
- **Agents run with the permissions of the session that invokes them.** The plugin's own hooks deny
  a few specific destructive patterns (see `hooks/plugin-hooks.json` and
  `hooks/block-merge-unchecked.sh`), but that is a safety net for the *intended* use of this plugin,
  not a sandbox against a malicious config or a malicious prompt injected through issue/PR content
  the agents read.
- **This plugin never merges its own publish PR, and neither should any automation you build on
  it for your own repos** — Nick and Morgan never merge, in this codebase or in yours. Merging is
  the Lead orchestrating the run, not one of the pipeline's worker agents. If you build unattended
  automation on top of `lgtmgate` (a scheduled runner, etc.), keep that boundary: let agents
  prepare and open PRs, and if the Lead itself merges unattended, that's a deliberate choice you
  made and are accountable for, not something this plugin's own agents will ever do on their own.
- **CI implications**: this repository's own CI (`.github/workflows/guards.yml`) executes
  branch-authored code by design (see the workflow's header comment) and therefore triggers only on
  `pull_request`, never `pull_request_target` — if you fork this plugin or adapt its CI pattern,
  preserve that distinction; using `pull_request_target` with untrusted branch code would leak your
  base branch's secrets to it.

If you find a way to make an agent take an action outside what its prompt and your config
authorized — a prompt-injection bypass of the acceptance-checklist gate, a way to make Nick or Sam
write outside the worktree, a way to make the `pull_request` CI job exfiltrate secrets it shouldn't
have — that's exactly what we want reported privately.

## Supported versions

Security fixes are provided for two versions of the Claude Code plugin (the `version` in
`.claude-plugin/plugin.json`):

- the latest stable release (the newest release on the
  [Releases page](https://github.com/Zigzag968/claude-code-lgtmgate/releases) not marked as a pre-release);
- the latest beta (the `version` in `.claude-plugin/plugin.json` on `main`).

Older releases get no fixes, and there are no maintained release branches. Update via
`claude plugin update lgtmgate` (or `backlog`) to get them.
