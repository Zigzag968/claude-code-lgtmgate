# Guardrails that came from real use

Most of the guardrails of the pipeline were not designed up front. Each exists because a real run hit a real problem, and the fix became a permanent rule.

- A chained Bash command (`a && b`) once froze a session for the better part of an hour under non-interactive mode, slipping past both auto-approve and auto-deny. Sam, Nick, Morgan and Mia are now instructed to run one plain command per call (`agents/sam.md`, `agents/nick.md`, `agents/morgan.md`, `agents/mia.md`).
- The destructive-git denials (`reset --hard`, `push --force`, `worktree remove`) are not a generic threat model: they block moves an agent genuinely attempted, once, for real. `hooks/deny-destructive-git.sh` denies `git worktree remove` outright; the sanctioned route is `scripts/cleanup-worktree.sh`.
- Morgan re-reviewing a fix round used to mean "look again." It now means citing grep proof of the requested change against the new diff; Morgan's prompt treats a verdict without that citation as invalid, not just weak (`agents/morgan.md`, fix rounds).
- The `Stop` hook's watchdog does not only catch a run gone silent. It also detects a specific Claude Code harness bug (stale message injection into a subagent) when the run's state file carries a `runId`, and the engine pins the original request into the agent prompts against it. The wiring is to be removed once the upstream fixes ship. The open Claude Code issues behind it are listed under [Known harness issues](supervision.md#known-harness-issues).
