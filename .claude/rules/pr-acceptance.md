## A PR's acceptance checklist is a living gate

> Hard rule. A PR's acceptance checklist (its **Acceptance checklist** section) is an **executable
> gate**, not decoration. A checked box is a verification claim ; an unchecked or stale box blocks
> the merge.

### Who writes it — Sam
Sam drafts the checklist in the plan (posted on the issue). Every item MUST be :
- **Relevant** — an acceptance criterion that actually matters for what the PR ships.
- **Verifiable by Morgan** — every item that is not a human gate carries `command` (the command Morgan runs to
  prove it), `expectedExit` (the exit code, 0 to 255, it must give on the final tree) and `type` (`change`: it
  must fail on the base; `non-regression`). A file or screenshot the item claims is checked by that command, not
  in place of it. The plan is refused when one of the three is missing, or when the command hides its exit code
  (a last `;` or `||` branch that is `true`, `:`, `echo` or
  `exit 0`, as in `cmd; exit 0` or `cmd || exit 0`) or holds a `<placeholder>`. The plan check also refuses a box whose result is read in the output of its command, a `change` box whose command would succeed
  without the work, and a `non-regression` box whose command names a path the pull request adds. Remedy: the plugin's
  `docs/consumer-reference.md`, entry `plan-not-conforming`. Never an item Morgan cannot verify (no "looks
  good", no manual step out of his reach).
- **Marked `[human-gate]` only for a decision, an authorization or an action to perform, or a judgement no
  read-only command can confirm.** A human-gate item carries no `command`; a command written in its text is
  judged by the plan check (a command that could decide the item is not conforming; a judgement about
  wording, layout or taste is).
- **Literal-safe** — a proof command that searches for a literal pattern writes `command grep -F '<literal>'`: a plain `grep` can be a shell shim with another pattern dialect, and the same pattern then exits with the opposite status, so a box is proven or refused wrongly. A pattern that must be a regex uses `command grep -E`.

**When `[human-gate]` applies.** Before tagging an item `[human-gate]`, ask whether the box asks someone to decide, authorize or perform an action (tag it), or only to confirm that an action already happened (do not tag it). A confirmation has a read-only command (a run-status query, a policy read, a log read): write that command as a normal Morgan-verifiable box and cite the earlier human decision inline in the item text. Default to a normal box whenever a read-only command exists; tag only a genuine judgment call or an action no read-only command can confirm.

Each item is a `- [ ]` line. Nick copies the checklist **verbatim** into the PR body when it opens,
**between the markers** `<!-- acceptance:start -->` and `<!-- acceptance:end -->`.

An issue filed by an agent declares its dependencies (`backlog_cli.py file --blocked-by N`) or states `depends-on: none` in its body.

### Who proves & checks it — Morgan
Morgan runs / inspects each item, then :
- Checks the box `- [x]` in the PR body (`gh pr edit <N> --body ...`) **only** after having seen
  the proof.
- Cites that proof (command + output, or the artifact) in his review comment.
- Only renders **LGTM once every box is checked** (with ids: once every box is proven in `boxes`;
  only the replay scripts, the ready replay and the merge script, tick command boxes of a linked pull request). A single remaining `- [ ]` (with ids: a box not proven), or a box that
  contradicts the diff, is **REQUIRED_CHANGES** — never LGTM.
- An absent or empty acceptance block (no `acceptance:start`/`acceptance:end` marker pair, or no
  `- [ ]`/`- [x]` line between them) is **REQUIRED_CHANGES**, never LGTM; Morgan's `items` carries the
  literal line `Acceptance block absent or empty`.
- With ids (an `<!-- ac:N -->` comment after each checkbox) Morgan does not edit the body: she returns
  `boxes` (`{id, proven, proof}` for EACH box, one that already reads `[x]` included: she proves every box
  again at every round, and a box with no proven entry this round is not proven whatever the body shows) and
  the engine ticks nothing: the ready replay and the merge script replay each command box of a linked pull request and tick it. A `[human-gate]` box is never ticked by the
  script or the engine and is settled only by the body showing it checked by a person (her `proven` means nothing for it).
  A proven box whose command is not in the review record is informative: the verdict is unchanged, the replay at merge
  judges the command. A run without ids keeps the manual tick: Morgan checks the box
  after the proof, and a refused edit is left open for the Lead to check by hand.

### Markers (mandatory)
The acceptance block lives between two HTML markers in the body :

```
<!-- acceptance:start -->
- [ ] <verifiable criterion>
- [ ] <verifiable criterion>
<!-- acceptance:end -->
```

The hook (below) inspects **only** the `- [ ]` boxes located between these two markers. The
template's other checkboxes (remoteconfig section) are out of scope and never block the merge.

Each line carries an id comment, `- [ ] <!-- ac:N --> <criterion>` (N = the 1-based position; a
human-gate box reads `- [ ] <!-- ac:N --> [human-gate] <criterion>`). The workflow renders the lines
from the `acceptanceItems` Sam returns, Nick pastes them verbatim and Morgan returns a `boxes` entry
(`id`, `proven`, `proof`) per id, repeating the `<!-- ac:N -->` comment wherever he quotes a box. A
body without ids (opened before this format) still parses.

The rendered line also shows the id as bold text after the comment, `- [ ] <!-- ac:N --> **ac:N** <criterion>`:
this is the visible id for the human reader (a human gesture names the PR description, section Acceptance
checklist, item ac:N, as the place to act); hooks and the merge script read the comment only. Morgan's posted comment
never renders a checkbox line: it references boxes by id in plain bullets, ends with the line
`tick in the PR description, not here`, and a human gate reads `Human gate ac:N: act in the PR description,
section Acceptance checklist, item ac:N`.

### Body order (artifact-first)
The PR body follows a fixed, artifact-first order : `Closes #N` on the first line ->
`## What this ships` (bullet summary of the diff) -> optional `## <Human> — N gestures`
(ONLY IF a `[human-gate]` item exists in the checklist, otherwise omit the H2 — never ship
an empty stub section) -> `## Acceptance checklist` (the block between the markers
`<!-- acceptance:start -->`/`<!-- acceptance:end -->`) -> an EMPTY pair
`<!-- decision-log:start -->`/`<!-- decision-log:end -->` (workflow-owned, never hand-filled) ->
fold `<details><summary>Technical detail</summary>` (test plan / feature flag / risk). This is the
order the `pr-body-structure` invariant (`tests/templates/test-canonical-guards.sh`) mechanically checks
against Nick's Dev-phase prompt and against `agents/nick.md`.

### Scope pivots
The checklist is a frozen, versioned artifact: the engine publishes it as one issue comment per version
when a plan is approved, and it changes only through a new plan — never through a review amendment, a
relaunch or an edit of the PR description; a run reads the latest published version back. A new plan
that removes or modifies a box gives a written reason for each such box (`listChangeReasons`), refused
by script otherwise; adding a box needs none. If the scope changes mid-PR, Sam writes a new plan and
the checklist follows it (the engine writes the new list into the pull request description before the review; a human gate unchanged in the list keeps its tick). A checklist that contradicts the diff blocks the merge —
a stale criterion is a defect, not a detail.

### Human gates and the declared limit
The engine never ticks a `[human-gate]` box; an agent ticks one only with the maintainer's agreement.
Declared limit: nothing prevents an agent from editing the PR description or the published list
comment, which is not authenticated; a mechanism (signature, protected tag, separate identity) is built
at the second occurrence of such an edit.

### Enforcement
- **Morgan is the primary gate** (above) — no LGTM with an open or unproven box.
- A `PreToolUse` hook (`hooks/block-merge-unchecked.sh`) refuses `gh pr merge`, a `gh api` PUT on
  `pulls/<N>/merge` and `scripts/lead-merge.sh <N>` as long as the body's acceptance block contains a
  `- [ ]` (an unlinked pull request) and sends a linked pull request through `scripts/lead-merge.sh`
  only (see Merge preconditions). It reads over REST only and is fail-closed: a body, a comments
  list or a pull request it cannot read refuses the merge. **Known limitation** : see the limit of the
  merge hook below; Morgan's gate remains the real control.

### Merge preconditions
> Enforced by `scripts/lead-merge.sh` (`scripts/lib/list-gates.sh`, `scripts/lib/list-check.cjs`) and
> by the merge hook; the refusals are listed in `docs/consumer-reference.md` (merge list refusals).

- **Proof replay (P-15).** For a linked pull request the script replays the commands of the frozen list in a
  fresh clone of the pushed SHA, rewrites the acceptance block from the list, ticks the command boxes it proved and
  posts the codes as a comment; any refusal ticks nothing and merges nothing (`docs/consumer-reference.md`, Proof
  replay refusals). Only the replay scripts (the ready replay and the merge script) tick command boxes; a human gate stays a person's.
- **Verdict, not ticks (P-10).** Every merge needs the latest sha-bearing review marker to read LGTM
  on the head, read by script from the first non-blank line after the marker and any
  leading attribution lines (a line starting `Agent note` or `Lead note`, Markdown decoration aside):
  `LGTM`, or the squash note's `Ready to merge`. A blocking word written in a skipped line still
  refuses. A later `REQUIRED_CHANGES` or `REGRESSION_DETECTED` refuses, whatever the
  ticks of the body say. The review-freshness check of the head (P-11: the script's own base merge and
  bump commits do not count as a head change) stays as delivered.
- **The latest list wins (P-12).** A pull request linked to an issue needs that issue's frozen
  acceptance list: published, the highest version unique, never edited after its publication
  (`updated_at` equal to `created_at`), not newer than the last LGTM, and conforming to the plan check
  (the engine's own refusals, run by script: command, expected exit, type, no hidden exit code, no
  placeholder; the engine's fixture box, last and command-less, is exempt by its text). A human-gate
  box counts as ticked only when the body shows it checked with the same id and text as the list.
  Limit written: an agent diverted by an injected comment is outside the guarantee (the published list
  comment is not authenticated).
- **Link rule (P-20).** A pull request is linked to issue N when its head branch is exactly
  `<branchPrefix>issue-N`, or when the latest frozen list of an issue it names (a closing keyword,
  `Refs #M` or `see #M`, header of the body) records that head branch (`expectedBranchName`, for a
  forced branch). The script skips a number that does not exist. A body block alone never links;
  `issue-75` is never issue 755. A list published before this field existed records no branch: a forced
  branch is then unlinked. An unlinked pull request merges as before.
- **Exception lines (P-26).** An `exception:` line dispenses nothing in the list check: a linked pull
  request still needs its list.
- **The merge hook (P-27).** In a session with the plugin loaded, a linked pull request is merged by
  `scripts/lead-merge.sh` only: a direct `gh pr merge` or `gh api` PUT on `pulls/<N>/merge` is
  refused, and a hook that cannot read whether the pull request is linked refuses: a header reference
  to a number that does not exist (HTTP 404) is skipped, any other read failure refuses. Limit written: a
  repository without the plugin, a merge from the web or a command typed by a person keeps working;
  the hook sees a session that has the plugin loaded only.
  The hook reads the command as shell words and checks every merge it finds (chained, `-R` anywhere, the number after a flag).
  A PR number, repository or method that is not a literal word, and a GraphQL merge, are refused.
  A direct merge after `cd`, `pushd` or `git -C` with no `-R` is refused (the hook cannot tell which repository it targets).
  The script path after a `cd` is judged in the directory it moves to: only leading `cd <literal absolute path>` commands (followed by `&&`, `;` or a newline, the last one wins) determine it; any other directory change before the script call refuses unless the call names `-R`.
  Limit written: a directory change inside a wrapper or `source` is not seen; a deliberate bypass is a written limit (anti-cheat epic).
  Limit written: wrappers are not parsed (`bash -c`, `eval`, `env`, `xargs`, a script that calls `gh`).
  A merge hidden in a wrapper is outside the guarantee, like a repository without the plugin or a command typed by a person.
  Limit written: a `GH_REPO=o/r` prefix, `command gh` or `exec gh`, and a shell alias or variable standing for `gh` (`$G`) are not resolved to a repository or a merge.
  Limit written: only a `gh api` path starting `repos/<o>/<r>/` names the repository the hook reads; a URL or relative form is judged on the working directory's repository.
  Limit written: a fake `scripts/lead-merge.sh` (another file with that name) is taken for the script path; the hook does not check which file runs.
  Limit written: the branch prefix that links a pull request is read from the repository the merge targets (its `.claude/pipeline.config.json` on the base branch of the pull request when the file is there, and on the default branch, `features/` when the file is absent), never from the working directory's configuration; a head links when it is `<P>issue-<N>` for any of these prefixes, and the script (`lm_prefixes` in `scripts/lib/list-gates.sh`) and the hook read the same ones (#862); with no configuration on either branch the hook links no branch by name and refuses nothing on the merge path, whereas `scripts/lead-merge.sh` keeps its `features/` default (#862); a branch recorded in a frozen list links whatever the prefix, and a `branchPrefix` of `pipeline.config.local.json` is not read.
  Limit written: tools other than Bash (a file write, an MCP call) are not seen by the hook; follow-up #774.
  Limit written: `sudo` and `nohup` are wrappers like `env` and `xargs`: `sudo gh pr merge 5` and `nohup gh pr merge 5` are not parsed.
  Limit written: a query string on the merge path (`pulls/5/merge?x=y`) is not read as the merge path; the hook sees no merge there.
  The candidate reads are bounded so they cannot outrun the hook timeout (30 s, `hooks/plugin-hooks.json`; a hook that runs past it is not a refusal): a header with more than 8 candidate issues refuses (`BLOCKED by merge-read gate`, "more than 8 candidate issues"); remedy: cut the header references (move them below the first `## `).
  Limit written: without node (or `scripts/lib/merge-command.cjs`) nothing is parsed and only a command matching `*lead-merge*`, `*gh*merge*` or `*/merge*` refuses: `gh api graphql` with `enablePullRequestAutoMerge` passes, `GH pr merge` is not detected on a case-insensitive file system, and `*/merge*` refuses a harmless `git merge feature/merge-fix`.
  Limit written: `noglob`, `nocorrect`, `chdir` and `time -p` before a `cd` make the directory unknown (the script call refuses unless `-R`; a direct merge after them must name `-R`); a quoted `cd` target keeps its trailing blanks.
  Limit written: a hook crash (any exit code other than 0 or 2) lets the call through.
  The verdict line (after the marker and the leading attribution lines): `Ready to merge` counts only as its start (`Not ready to merge` reads as unknown).

## Autonomy in unsupervised sessions (hard rule)

> Applies to any pipeline session with no human present to answer a prompt (a scheduled runner,
> an unattended long-running session, etc.) — Sam, Nick, Morgan, Mia, Theo are all held to it
> equally.

- **Deletions**: `git rm <file>` for any tracked file, never a bare `rm`/`rm -rf`. Untracked
  temporary files -> the session scratchpad or `$TMPDIR`, never deletion in place.
- **Renames**: `git mv <src> <dst>`, never a bare `mv` on a tracked file.
- **Zero interactive commands**: never a shell prompt (no `-i`, no interactive editing, no
  blocking pager) — everything must run fully non-interactively.
- **Zero sudo, zero global install**: no privilege elevation, no `npm install -g` /
  `pip install --user` / `brew install` outside the project's `.venv`/`node_modules`.
- **Stay inside the worktree**: every read/write stays under the worktree assigned to the issue
  (`$WT_PATH`) ; never crossing into another worktree, another repo, or outside the assigned tree.
- **A refused/blocked command: work around it first, within bounds** — try an alternative within
  the allowed surface (e.g. `rm` refused -> `git rm` ; missing tool -> an equivalent already
  available). Maximum **2-3 DIFFERENT approaches** per blocker ; NEVER re-run the identical command
  hoping for a different result ; never loop on the same obstacle. Alternatives exhausted ->
  explicit failure status — an external orchestrator translates it into `no-go`/`escalate`/error and
  then into a blocking label for human handling (see also the `Stop` in-flight run guard hook,
  which detects a non-terminal run gone silent past a configurable threshold).
- **TLS/certificate failure on a dependency install under sandbox** (`OSStatus -26276`,
  `problem confirming the ssl certificate`, `tls: failed to verify certificate`, `x509`) is a
  **known tooling limitation**, not a broken environment : never bypass the sandbox for it
  regardless — explicit failure status, blocker reported to the Lead/human. Never `sudo` nor a
  global install ; stay inside the project's `.venv`/`node_modules`.
- **Strict prohibitions, even as an attempted alternative**: an interactive command, `sudo`, a
  global install, bypassing a guard (hook, merge assert), disabling or bypassing the tooling
  sandbox. These limits are never one of the 2-3 approaches — they fail the blocker immediately.
- **Never push to the base branch outside a feature branch**: the merge is a gesture external to
  the pipeline (a dedicated merge script), never a direct `gh pr merge` by an agent.

## Relationship with `code-review-impartial.md`

The two rules complement each other, **zero overlap** :

| Rule | Nature | What it guarantees |
|-------|--------|---------------------|
| **pr-acceptance** (this rule) | **Mechanical** gate | Criteria are checked + proven, enforced by the hook. Binary objective: every box checked with proof, otherwise merge refused. |
| **code-review-impartial** | **Human** process | The reviewer is **impartial** (distinct from the Sam/Nick fixers), re-reviews after every substantial update. Objective: a cold-eyed judgment of the code, free of complacency bias. |

**Morgan applies both**: he checks the acceptance boxes (mechanical gate) AND conducts the
impartial review (qualitative judgment of the diff). A PR only merges when both converge —
checklist fully proven AND the reviewer's YES with no blocking reservation (or the <Human>
decides).

## Why
A checklist nobody runs or maintains is a *false verification signal*. This rule forces every box
to be either proven-and-checked, or removed — never decorative.

## Self-reference false positive (`self-reference-preflight`, legacy#83)

> PR class: the diff modifies the pipeline's own preflight/gate-generation surface
> (`workflows/deliver-pipeline.js`, the preflight prompt, or a project's preflight support
> script). A PR of this class can wrongly fail the very HARD-check it fixes.

- **Mechanism** — the running `Workflow()` executes the script snapshot read at DISPATCH time ; it
  therefore observes a POST-PR branch with PRE-PR gate logic.
- **Rule** — when the requirement stated by a HARD-check failure is literally what the diff
  removes/changes AND the worktree state matches the post-merge state the PR targets (verified
  independently, never by re-running the stale check), this is a known false positive ->
  escalate to the Lead, never mutate the worktree to satisfy the check.
- **Consequence on acceptance** — for this PR class, every checklist item must be verifiable
  **offline against the branch's files** (grep/diff/scripts run against the branch), never "the
  live preflight passes".
