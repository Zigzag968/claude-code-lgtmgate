# Proof replay at merge

For a pull request linked to an issue, `scripts/lead-merge.sh` runs the commands of the issue's frozen acceptance list again, on the code that is about to be merged, and ticks the command boxes it proved. The keys and the refusals, with their remedies, are in [consumer-reference.md](consumer-reference.md) (Proof replay keys, Proof replay refusals).

## Order

1. Before any push: refuse inside a detected harness sandbox, read the replay keys from the default branch, read the frozen list, check that every id box of the pull request body is a line of the list (same id, tag and text, each list line once).
2. Merge the base of the pull request into the branch, bump, push.
3. Rewrite the acceptance block of the pull request body from the list, command boxes unticked. A human gate keeps its tick when its id and text are identical. The body id boxes are checked against the list before every rewrite. Then read the pull request comments again: a valid replay record (below) stands for steps 4 to 8, so no command runs and no comment is posted.
4. Make a full clone of `origin` in a temporary folder (2 GiB free required), fetch the base as `origin/<base>`, check out the pushed SHA, run `replayPrepare`.
5. Run each command box with `bash -o pipefail`. A command that does not give its expected exit code runs once more on the same tree; a second mismatch refuses.
6. Check out the old version (the base that was merged, overlaid with the `testPaths` of the pull request when set) and run each `change` box there: giving its expected code there refuses it as hollow.
7. Prove the engine's fixture box with the red/green fixture replay, or accept an `exception:` line naming the fixture.
8. Post the comment (no command output). `GREEN` states the replay result only, not a merge.
9. Wait for CI.
10. Read the base tip again.
11. Tick the proven boxes. The ticked body is checked by the merge gate before it is written: no box may stay open, the waived fixture line apart (`replay-body`).
12. Merge the replayed head.

## Replay record

A replay comment whose verdict states a proof outcome starts with one machine line:

```
<!-- pipeline-proof-replay pr=7 sha=<40hex> base=<40hex> tree=<40hex> list=1 keys=<16hex> sandbox=no verdict=green red=none fixture=none -->
```

- `sha`: the commit proved. `base`: the base tip merged into it. `tree`: the git tree of `sha`. `list`: the frozen list version.
- `keys`: the first 16 hex digits of the sha256 of the JSON array of `replayPrepare`, `replayEnv`, `replayTimeout` and `testPaths`, defaults applied.
- `sandbox`: `no` when the replay ran outside the harness sandbox.
- `verdict`: `green`; `red` (`replay-red`, `replay-timeout`, `replay-fixture`); `proof-wrong` (`replay-hollow`). `red`: the refused box ids, or `none`.
- `fixture`: `proven`, `waived`, `none` or `unproven`.

Any other outcome (an environment refusal, `base-moved`, `replay-body`) keeps the bare `pr= sha=` line, which is not a record and cancels none.

The merge uses a record instead of replaying only when all of this holds, and only the latest remaining record is judged:

- the comment was never edited and was posted by the account that merges;
- `verdict` is `green`;
- `base`, `list` and `keys` are those of this merge;
- `tree` is the tree of the head with the base merged in, without the merge script's version bump;
- with `sandbox` other than `no`, no box has a non-zero expected exit or the word `!` in its command;
- the fixture box, when the list has one, is `proven`, or an `exception:` line of the current body waives it.

Any doubt, an unreadable input included, replays. The refusal names are in [consumer-reference.md](consumer-reference.md) (Replay record). The merge replay writes the same line, so its red cancels an earlier green. A re-run in a repository with no plugin manifest (no version bump) on the same base, list, keys and tree reuses its green; in a repository that bumps, it replays again.

## Ready replay

`scripts/ready-replay.sh <N> [-R owner/repo]` replays the same list before the pull request is ready for review. It runs in one call, outside the harness sandbox, from a checkout of the repository. It pushes and merges nothing and does not write that checkout.

1. Refuse inside a sandbox; the pull request must be open.
2. Clone the local repository into a temporary folder, point its `origin` at the repository and check out the PR head.
3. Pre-checks, which write nothing: review freshness, the verdict and the frozen list, the link to an issue, open boxes without id, declared exceptions, R2 waivers, the replay keys and body boxes, the base merged into the head, the fixture box.
4. Untick the command boxes.
5. On the merged commit, in a fresh clone of `origin` to which only that commit is added (branches and tags are those the merge replay sees): `replayPrepare`, the audit of the merged tree when the repository holds one, every command box, then the old version. Every refused box is reported, not only the first.
6. A red posts one record and changes nothing else.
7. On green, in this order: the PR head is read again, the record is posted, the proven boxes are ticked, the commit status `lgtmgate/proof-replay` is set on the PR head, the pull request is taken out of draft.

When a human gate is unticked at the start, the verdict and the gates are not checked, and the pull request stays in draft.

In its record, `sha` is the pull request head, `base` is the base tip merged with it and `tree` is the tree of that merge, so `scripts/lead-merge.sh` reads it by the rules above.

Exit codes: 0 green; 1 a refusal (a proof or a pre-check); 3 the environment or a failed write. The names are in [consumer-reference.md](consumer-reference.md) (Ready replay, Proof replay refusals).

The status `lgtmgate/proof-replay` is set by this script and by the merge script on the commit it pushes. Requiring it on GitHub is optional; once required it also blocks the Merge button.

## Exit classes

- Exit 1: a red proof (`replay-red`, `replay-hollow`, `replay-timeout`, `replay-fixture`), a body box the list does not hold (`replay-body`) or a moved base (`base-moved`).
- Exit 3: the environment (`replay-sandbox`, `replay-config`, `replay-disk`, `replay-network`, `replay-clone`, `replay-prepare`, `replay-write`). No retry.

On any refusal nothing is ticked and nothing is merged.

## Environment of the commands

Only these variables of the launching session reach a command: `HOME`, `PATH`, `USER`, `LOGNAME`, `SHELL`, `LANG`, `LC_ALL`, `LC_CTYPE`, `TERM`, `GH_TOKEN`, `GITHUB_TOKEN`, `GH_CONFIG_DIR`, `SSH_AUTH_SOCK`, plus the names listed in `replayEnv`. `TMPDIR` is a folder of the replay.

What is not cleaned: the tools found on `PATH`, the caches under the real `HOME`, the credentials those give access to, and the files a box leaves in the clone for the next box.

## Limits

- An unstable test that fails once and passes on the retry passes; the comment shows both codes.
- A box that exits with code 141 usually means a pipe reader stopped before its writer, which `bash -o pipefail` reports. Write the command so that the reader consumes the whole input.
- A network failure inside a box reads as a red proof, not as an environment refusal.
- On the old version, a run that fails for any reason, a missing dependency included, counts as not hollow.
- A pull request that is not linked to an issue is not replayed.
- A failed `gh pr merge` leaves the boxes ticked; the next run unticks them before it replays.
- After the replay the verdict and the list are not read again.
- The link rule reads `#N` after a closing keyword, `Refs` or `see` only: a URL, `owner/repo#N`, another word, or the next numbers of a list with no space after the comma are not read (#796).
- The merge gate reads a box as `- [ ]`: a `*` or numbered list marker, a quoted box, or two blanks inside the brackets are not read (#796).
- The red/green fixture replay runs outside the cleaned clone, with the environment of the session and no timeout.
- The old version is not a clean base: ignored files stay, `replayPrepare` is not run again, and test files the pull request deletes stay.
- A background process survives: the process group is killed at the timeout only, and a detached process or a killed replay process leaves the clone behind.
- The sandbox detection reads the `SANDBOX_RUNTIME` variable only.
- A waived fixture box stays open.
- A tool installed by `replayPrepare` is not on `PATH` of the commands (#791).
- The replay has no global duration bound.
- A required check that reads the ticks of the body cannot pass before the merge.
- A record is a pull request comment, not a signed statement: a record forged under the merging account is not covered.
- In a sandbox record, an inverted box written another way than a non-zero expected exit or the word `!` is not seen.
- When the tree of the head is taken, a hand commit with the subject of the bump that touches only the version files is skipped like the bump.
- A record taken on a head that already holds the version bump is not reused.
- The merge still refuses to run inside the harness sandbox (`replay-sandbox`), record or not.
- The commit status `lgtmgate/proof-replay` is not a CI check: a `ciChecks` entry naming it is never satisfied, and the reviewer's own `gh pr checks` reading is not filtered.
- A pull request already out of draft stays out when the ready replay refuses (#831).
- With an open human gate the ready replay does not read the verdict, a blocking one included; the pull request stays in draft.
- A head pushed between the ready replay's second read of the head and the undraft is not seen; that head lacks the status.
- A red after a green on the same head keeps the success status `lgtmgate/proof-replay`: the merge replays (`record-red`), but a required status does not block the Merge button on it.
- In the ready replay `origin/<head branch>` is the pull request head, not the commit that carries the base merge (nothing is pushed); in the merge replay it is the commit replayed.

## What the review record does and does not say

The review stage records which commands the reviewer ran. It is informative; the replay at merge judges the commands.

- The record holds one key per command and no exit code, so a recorded code that differs from the claim cannot be read.
- The record resists forgery only under an enabled sandbox with the unsandboxed retry denied.
- Nothing checks the authenticity of the output quoted in review; the replay at merge is what proves a command box.
