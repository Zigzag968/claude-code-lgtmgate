## Where the engine is going (6-12 months)
- One gate to the world: outside reads and writes run through `scripts/runtime/probe-run.cjs`, checked by digest; bar hooks and `lgtmgate-ready-replay`.
- One state registry: every run outcome is a typed status, and the Lead's table and the hooks are checked against it.
- The checklist is data: acceptance items carry ids, are rendered by the engine, ticked after a green replay by the ready or merge script, proven per id.
- Repo-neutral: the engine knows no stack, path or rule of its own; each repo's config and docs say what matters there.
## Today
- The Lead runs `/lgtmgate:deliver` (five agents, issue's worktree, one status); consumers get the engine, `agents/`, `skills/`, `hooks/` and init templates.
- The workflow has no filesystem or shell: it launches agents; git, gh and file reads run as scripts, via a probe or a hook expansion, each checked by digest.
## Technical doctrine, ranked (the higher one wins a conflict)
1. Determinism over judgment: a script does the mechanical work; a model only judges.
2. Proof over trust: every claim is a command output or an artifact; an engine bug ships with a replayed fixture.
3. Ratchet over thresholds: model calls outside `callAgent`, `simulate.*` seams and regex parsers never increase.
4. Root cause over patch: the smallest change that removes the cause class; a shortcut is a declared `DEBT(#N)` exception.
5. Fit over foresight: build what the issue needs, for every valid input, clean and tested; nothing speculative, never a shortcut that only passes the example.
6. Say it where the consumer reads it: every consumer-facing key, refusal and run reason has one entry with its remedy in
   `docs/consumer-reference.md`, a guard fails on a name without one, and a refusal message ends with a pointer to its entry.
## One-way doors (the run stops for the maintainer)
- A new status, agent call, hook or seam (`oneWayDoorKinds`), or a change to a path listed in `oneWayDoorPaths`.
## How agents use this
- Sam plans toward the destination and names the doctrine line he trades off; Morgan blocks on the checklist, CI, repo conventions and regression guard.
