# Proof replay

For a pull request linked to an issue, the commands of the issue's frozen acceptance list run again, on the code that is about to be merged, and the command boxes they prove are ticked. This happens twice: before the pull request is ready (`scripts/ready-replay.sh`) and at merge (`scripts/lead-merge.sh`), which reuses a valid green record when nothing changed. The sections below describe the merge replay first, then the ready replay. The keys and the refusals, with their remedies, are in [consumer-reference.md](consumer-reference.md) (Proof replay keys, Proof replay refusals).

## Order

1. Before any push: refuse inside a detected harness sandbox, read the replay keys (Where the keys come from), read the frozen list, check that every id box of the pull request body is a line of the list (same id, tag and text, each list line once).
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

## Where the keys come from

The keys are read from `.claude/pipeline.config.json`:

| key | default branch | base branch of the pull request | pull request branch |
|---|---|---|---|
| `replayPrepare`, `testPaths` | wins when set | used when the default branch leaves it unset (absent, blank or empty) | never read |
| `replayEnv`, `replayPath`, `replayTimeout` | read | never read | never read |

The base values are those of the base commit merged into the head (a resumed slice keeps its pinned base). The replay comment and the output of the run name the keys taken from the base, and those of the base ignored because the default branch sets another value.

Limit: when the default branch leaves a key unset, whoever can push to the base branch without review chooses a command the replay runs with the maintainer's access. Set `replayPrepare` and `testPaths` on the default branch to close this, or protect the base branch.

## Replay record

A replay comment whose verdict states a proof outcome starts with one machine line:

```
<!-- pipeline-proof-replay pr=7 sha=<40hex> base=<40hex> tree=<40hex> list=1 keys=<16hex> sandbox=no verdict=green red=none fixture=none -->
```

- `sha`: the commit proved. `base`: the base tip merged into it. `tree`: the git tree of `sha`. `list`: the frozen list version.
- `keys`: the first 16 hex digits of the sha256 of the JSON array of `replayPrepare`, `replayEnv`, `replayTimeout`, `testPaths` and `replayPath`, defaults applied.
- `sandbox`: `no` when the replay ran outside the harness sandbox, `yes` inside it (the ready replay only).
- `verdict`: `green`; `red` (`replay-red`, `replay-timeout`, `replay-fixture`); `proof-wrong` (`replay-hollow` on the merge replay; a wrong proof on the ready replay, Ready replay). `red`: the refused box ids, or `none`; a refused fixture box is named too.
- `codes`: `id:expected:first:final:old` per red box, comma separated, `-` for a code that does not exist; the field is there when `red` names a box.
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

`scripts/ready-replay.sh <N> [-R owner/repo] [--record-only]` replays the same list before the pull request is ready for review. It runs from a checkout of the repository, inside a harness sandbox or outside it, and stays where it is started. It pushes and merges nothing and does not write that checkout. Without `--slice` it runs to its end in one call.

1. The pull request must be open.
2. Clone the local repository into a temporary folder, point its `origin` at the repository and check out the PR head. Inside a sandbox, which hides the SSH keys, an SSH `origin` that cannot be fetched is read over HTTPS with the GitHub CLI credential helper, for this run only.
3. Pre-checks, which write nothing: review freshness, the verdict and the frozen list, the link to an issue, open boxes without id, declared exceptions, R2 waivers, the replay keys and body boxes, the base merged into the head, the fixture box.
4. A valid green record of this pull request (Replay record) stands for the proofs: no box runs and no comment is posted; the head is read again, then the proven boxes are ticked, the status is set and, with no open human gate, the pull request is taken out of draft. With `--record-only` and no such record the script writes nothing and exits 1. Otherwise, untick the command boxes.
5. On the merged commit, in a fresh clone of `origin` to which only that commit is added (branches and tags are those the merge replay sees): `replayPrepare`, the audit of the merged tree when the repository holds one, every command box, then the old version. Every refused box is reported, not only the first.
6. A red posts one record and changes nothing else. Outside a sandbox, a red whose proof is at fault is recorded `proof-wrong` (`replay-proof-wrong`), in three cases: a `change` box already passes on the old version; a box is red on two heads of one list version; or, with `--after-no-change` (the caller's fix round changed nothing), it is still red on the same head. A second wrong proof on the pull request prints `replay-proof-wrong-twice`. A missing fixture posts one `red` record.
7. On green, in this order: the PR head is read again, the record is posted, the proven boxes are ticked, the commit status `lgtmgate/proof-replay` is set on the PR head, the pull request is taken out of draft.

When a human gate is unticked at the start, the verdict and the gates are not checked, and the pull request stays in draft.

### Hollow check before the review (`--hollow-only`, #1001)

The workflow runs `lgtmgate-ready-replay <N> --hollow-only` once after Dev and before the first review, so a `change` box that already gives its expected code on the old version ends the run before a reviewer is spent (the final replay would find it only after the LGTM). It runs only that check, on the same old version (the base overlaid with `testPaths`) and with the same refusal name `replay-hollow`, never on the final tree. It needs no LGTM, no review freshness and no fixture box. It writes nothing: no comment, no tick, no commit status, no undraft, no body edit. Its slice folder is its own (`ready-replay-slice.<repo>.<N>.hollow`), apart from the final replay's. The final replay, the merge script and their records are unchanged and stay the gate.

- Exit 0: no `change` box passes on the old version, or the check could not judge some (below); exit 1 names `replay-hollow` and the boxes (`id:expected:-:-:old` on the result line); exit 3 and 4 as the ready replay.
- Inside a sandbox (`SANDBOX_RUNTIME` set) only a `change` box that expects 0 and holds no `!` is judged: the sandbox only denies, so a command that exits 0 there exits 0 outside too, but a denial can turn a box that expects a failure into a false "already passes". Any other `change` box is not run: the result line lists it (exit 0), and the workflow goes on to the review with the trace `hollow-check:unjudged:<ids>`. Declared limit: a command that behaves differently in a sandbox while exiting 0 on both sides (a suite that skips network tests, say) can be called hollow wrongly, and so can a command that inverts a failure with no `!` word (`if curl -sf ...; then exit 1; fi`, `test -z "$(...)"`): the sandbox denies something and the box gives the expected 0 there; the reason `hollow-change-box` says to confirm outside the sandbox first (`lgtmgate-ready-replay <pr> --hollow-only`) when the trace says `sandbox`. The `excludedCommands` exception of `lgtmgate-ready-replay` removes the limit.
- A check that did not run (no result line, `replay-network`, `replay-prepare`, `replay-timeout`, `replay-slice`, `ready-unlinked`, a missing permission rule) does not stop the run: it goes on to the review with the trace `hollow-check:not-run:<refusal, no-result-line or unnamed-refusal>` (`no-result-line`: the call answered no line, usually because an older `bin/` first on the PATH ran an older script that died before writing one; `unnamed-refusal`: a line came back that names no refusal; `no-clock`: the run could not read its clock), and the final replay returns to the Lead for the same cause after the LGTM.
- Duration: one clone, `replayPrepare`, then the old-version run of each `change` box and nothing else. Measured: 10 s for prepare and a trivial box, 166 s for one box running `bash tests/scripts/test-lead-merge.sh --part gate`. Bound: `replayTimeout` per box (a longer one refuses `replay-timeout`, which is `not-run`), `replayPrepare` at most 2 attempts of a third of `replayTimeout`; each call is a slice of 540 s and the workflow repeats it while it makes progress. Worst case: prepare plus N `change` boxes times `replayTimeout`.

The engine passes its own plugin version as `--engine-version`; a script of another version first hands the call over to the sibling version folder of the engine in the same plugin cache (exact manifest match, one hop, before any option is read) and refuses with `replay-version-mismatch` naming both versions, before any read or write, when there is none (the neighbour must carry the same plugin `name`); a script published up to 1.7.0-beta.86 answers `unknown option: --hollow-only` and one of 1.7.0-beta.87 refuses `replay-version-mismatch`, neither having a relay (#1002), and the final line of a green run ends with `(script <version>)` (#889).

In its record, `sha` is the pull request head, `base` is the base tip merged with it and `tree` is the tree of that merge, so `scripts/lead-merge.sh` reads it by the rules above.

Exit codes: 0 green; 1 a refusal (a proof or a pre-check); 3 the environment or a failed write; 4 a slice ended, run the same call again. The names are in [consumer-reference.md](consumer-reference.md) (Ready replay, Proof replay refusals).

The status `lgtmgate/proof-replay` is set by this script and by the merge script on the commit it pushes. Requiring it on GitHub is optional; once required it also blocks the Merge button.

### Run by the workflow

A run that holds a frozen list replays it before it answers `ready` (after the reviewer's LGTM) or `ready-pending-human` (only human gates are left: the pull request stays in draft and nothing is squashed), by the bare plugin command `lgtmgate-ready-replay <N> [-R owner/repo] --dir <worktree> --slice 540 --token <t>`, which runs `scripts/ready-replay.sh`; the command the Lead retypes by hand carries `--engine-version <version>` too, so an older `bin/` first on the PATH refuses (#964). `ready` then means the replay was green (`replay: green`). A run with no frozen list, or a pull request the script finds unlinked, is `ready` with `replay: none`: nothing was replayed. A red (`replay-red`, `replay-timeout`, `replay-fixture`) is a fix round: Nick gets the red boxes, then the reviewer reads the new head and the replay runs again; when Nick changes nothing, the same head is replayed with `--after-no-change`. A wrong proof ends the run `needs-revision` (back to the plan) and a second one `escalate`. A review relaunch on a head whose standing record is red calls Nick first; a red seen in a sandbox only leaves no standing record. Any other outcome ends the run `escalate` and starts no fix round (reasons in [consumer-reference.md](consumer-reference.md), Run reasons). The permission and sandbox settings are in [consumer-reference.md](consumer-reference.md) (Prerequisites).

The token of the call comes from the clock of the merge-state read, else from one read of the clock. After the person ticked the gate, the relaunched review reuses the record: when a squash is due, the run first asks with `--record-only`, and a valid record means nothing is squashed or replayed again.

A run that changes a pull request puts it back in draft first: before its first call to Nick, a run that inherited a published list puts the open pull request of the branch back in draft and unticks its command boxes (a human gate keeps its tick), and so does the publication of a new list, before it posts it. When that write fails twice the run ends `escalate` (`redraft-failed`) and Nick is not called. `scripts/lead-merge.sh` refuses a draft pull request that has a frozen list (`replay-draft`).

With `--dir <checkout>` the script moves into that checkout and writes one result line in `<checkout>/.pipeline/ready-replay-<N>`, which the workflow reads back:

```
REPLAY <token> <exit> <yes|no sandbox> <steps done> <refusal names, or -> [<box codes>]
```

A line whose token is not the one of the call is not read as its result.

### In a sandbox

The record says `sandbox=yes`, which the merge refuses to reuse for a list with an inverted box (`record-sandbox`); `scripts/lead-merge.sh` itself still refuses to run inside a sandbox (`replay-sandbox`). The variables the sandbox injects reach git and the commands (Environment of the commands). Every line the script prints goes to standard output with each injected value of 12 characters or more, and each proxy password, replaced by `[NAME_OF_THE_VARIABLE]`.

### In slices

`--slice <seconds>` (1 to 540) is for a caller whose call is capped at 10 minutes; give that call a timeout of 600 s. The clone and the exit code of each finished step (`replayPrepare`, the audit, each run of each box) are kept in `${TMPDIR:-/tmp}/ready-replay-slice.<owner>.<repo>.<pr>`.

- A step cut by the end of the slice ends the call with exit 4 and `ready-replay: PAUSED replay-resume:`; nothing is posted, ticked or set. The same call again runs the cut step on a clean tree (ignored files stay, except when the cut step is `replayPrepare`) and goes on.
- When a step other than `replayPrepare` was cut, `replayPrepare` runs again first, since the clean tree drops the files it wrote that are not ignored. One attempt runs at most a third of `replayTimeout` (rounded up); a timeout is retried once on a clean tree, a non-zero exit is not, and a retry that does not fit the remaining slice is not made. It must therefore be idempotent: one that fails on a second run ends `replay-prepare`, and a `replayPrepare` plus a cut box that together exceed a slice end `replay-slice`.
- The replay keeps the base it started with, also when the base moved between two calls. A new PR head, list or replay keys, or another sandbox state of the call, start again from zero.
- A step that does not finish within a whole slice refuses (`replay-slice`).
- One replay at a time per folder (`replay-lock`). The folder is removed when the replay concludes (green, red or refusal).

## Exit classes

- Exit 1: a red proof (`replay-red`, `replay-hollow`, `replay-timeout`, `replay-fixture`), a body box the list does not hold (`replay-body`) or a moved base (`base-moved`).
- Exit 3: the environment (`replay-sandbox`, `replay-config`, `replay-disk`, `replay-network`, `replay-clone`, `replay-prepare`, `replay-write`, and for a sliced ready replay `replay-slice`, `replay-lock`). No retry.
- Exit 4 (sliced ready replay only): `replay-resume`, not a refusal.

On any refusal nothing is merged, and nothing is ticked unless the commit status or the undraft fails: both come after the ticks.

## Environment of the commands

Only these variables of the launching session reach a command: `HOME`, `PATH`, `USER`, `LOGNAME`, `SHELL`, `LANG`, `LC_ALL`, `LC_CTYPE`, `TERM`, `GH_TOKEN`, `GITHUB_TOKEN`, `GH_CONFIG_DIR`, `SSH_AUTH_SOCK`, plus the names listed in `replayEnv`. `TMPDIR` is a folder of the replay.

Inside a sandbox (ready replay), these reach the commands too: `SANDBOX_RUNTIME`; the certificate variables `NODE_EXTRA_CA_CERTS`, `SSL_CERT_FILE`, `CURL_CA_BUNDLE`, `REQUESTS_CA_BUNDLE`, `PIP_CERT`, `GIT_SSL_CAINFO`, `AWS_CA_BUNDLE`, `CARGO_HTTP_CAINFO`, `DENO_CERT`, `CLOUDSDK_CORE_CUSTOM_CA_CERTS_FILE`, `NIX_SSL_CERT_FILE`; the proxy variables `HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY`, `ALL_PROXY`, `FTP_PROXY`, `RSYNC_PROXY`, `GRPC_PROXY`, `http_proxy`, `https_proxy`, `no_proxy`, `all_proxy`, `ftp_proxy`, `grpc_proxy`, `DOCKER_HTTP_PROXY`, `DOCKER_HTTPS_PROXY`, `CLOUDSDK_PROXY_ADDRESS`, `CLOUDSDK_PROXY_PORT`, `CLOUDSDK_PROXY_TYPE`, `CLOUDSDK_PROXY_USERNAME`, `CLOUDSDK_PROXY_PASSWORD`; and `GIT_SSH_COMMAND`, `SRT_SSH_PROXY_COMMAND`, `GIT_CONFIG_PARAMETERS`.

After `replayPrepare`, the existing folders of `replayPath` (relative to the clone) come first on `PATH` of every command, so a tool the preparation installed there is found (a Python venv: `.venv/bin`). With the key absent, `PATH` is unchanged. The folders are resolved once, after `replayPrepare`, and reused by every slice of a sliced run. The shell that runs the boxes is found on the launcher's `PATH` before it is changed, so a `bash` in a declared folder does not replace it (`replay-config` when the launcher has none). An absolute path, a `..` segment or an entry holding the `PATH` separator is refused by the config reader, a folder that resolves outside the clone (a symbolic link) is the refusal `replay-config`. Like the other replay keys it is read from the default branch, so the pull request that adds the key does not use it in its own replay.

What is not cleaned: the tools found on `PATH`, the caches under the real `HOME`, the credentials those give access to, and the files a box leaves in the clone for the next box.

## Empty `replayPrepare`

When `replayPrepare` is empty and every command box is red, the replay refuses `replay-prepare` (exit 3) instead of posting a red record: a fresh clone with nothing installed says nothing about the code. This holds for the ready replay only; the merge replay does not apply it.

## Limits

- With `--slice`, after a cut step the files that earlier boxes wrote and that are not ignored are removed, and those boxes do not run again: a box that reads a file an earlier box wrote can turn red, and a box that expects a failure can also turn green wrongly.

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
- The old version is not a clean base: ignored files stay, `replayPrepare` is not run again, and test files the pull request deletes stay. A declared `replayPath` folder that git neither ignores nor tracks in the pull request's commit is missing there: the replay refuses `replay-config` (`replayPath folder <entry> is missing on the old version`) instead of judging a change box without its tool. The remedy for a folder git does not ignore: ignore it on the base branch through a pull request with no change box, or drop the key for the time of this merge if no box uses the tool (dropping the key is not enough when a box uses the tool; a pull request that adds the folder to `.gitignore` is refused the same way). A folder a tracked path of the pull request adds is no refusal. A box that deletes the folder itself gets the same message. With `--all-reds` this refusal still stops the replay, so the red boxes already found are not shown.
- A declared folder that stays but is emptied of its tool is not seen: only a missing folder is refused on the old version.
- A folder tracked by git in the pull request whose tool comes from `replayPrepare` (untracked, not ignored) is not seen as missing on the old version: a hollow `change` box can pass there, as before this change.
- A green trace made before this version stays accepted while the base, the list and the tree have not moved.
- A background process survives: the process group is killed at the timeout only, and a detached process or a killed replay process leaves the clone behind.
- The sandbox detection reads the `SANDBOX_RUNTIME` variable only.
- A waived fixture box stays open.
- The folders of `replayPath` are checked once, after `replayPrepare`: a folder missing at that moment stays out for the whole replay, and a link a box creates later is not seen.
- A declared folder is first on `PATH`: a declared folder shadows any tool a box calls by name (`bash tests/x.sh` inside a command, `node`, `git` in a box). Only the shell that runs the boxes is resolved before `PATH` changes.
- The replay has no global duration bound.
- A required check that reads the ticks of the body cannot pass before the merge.
- A record is a pull request comment, not a signed statement: a record forged under the merging account is not covered.
- In a sandbox record, an inverted box written another way than a non-zero expected exit or the word `!` is not seen.
- When the tree of the head is taken, a hand commit with the subject of the bump that touches only the version files is skipped like the bump.
- A record taken on a head that already holds the version bump is not reused.
- The merge still refuses to run inside the harness sandbox (`replay-sandbox`), record or not.
- The commit status `lgtmgate/proof-replay` is not a CI check: a `ciChecks` entry naming it is never satisfied, and the reviewer's own `gh pr checks` reading is not filtered.
- A pull request already out of draft stays out when the ready replay refuses, until the next call to Nick or a new list puts it back.
- A commit pushed by hand does not put the pull request back in draft.
- A run on an issue with no published list never puts a pull request back in draft.
- With an open human gate the ready replay does not read the verdict, a blocking one included; the pull request stays in draft.
- A head pushed between the ready replay's second read of the head and the undraft is not seen; that head lacks the status.
- A red after a green on the same head keeps the success status `lgtmgate/proof-replay`: the merge replays (`record-red`), but a required status does not block the Merge button on it.
- In the ready replay `origin/<head branch>` is the pull request head, not the commit that carries the base merge (nothing is pushed); in the merge replay it is the commit replayed.
- In a sandbox, a command of the pull request receives the proxy credentials and the credential helper setting of the sandbox, as every command of that session does.
- In a sandbox, a box that needs a host outside the sandbox allow-list reads as red.
- The redaction sees whole values and proxy passwords only: a transformed or partial value is not replaced.
- With `--slice`, the pre-checks and the fixture replay run again at each call and are not cut; a step longer than a slice needs the run without `--slice`.
- With `--slice`, the branches and tags of the kept clone are those read at the first call.
- With `--slice`, the folder stays when a pause is never resumed, its state is not authenticated (a command of the pull request could write it) and its step logs hold raw output until the replay concludes.
- With `--slice`, a lock whose process id was reused by another process reads as held.
- A code that is wrong in a way the first fix round does not repair reads as a wrong proof: a bad fix and a wrong proof each cost one new plan.
- A box whose result depends on an action done after the LGTM cannot be proven: it stays red until it is read as a wrong proof.
- The replay records are not authenticated beyond the account and the edit time of the comment.
- A red record posted by the merge replay is not judged when it is posted; the next ready replay reads it.

## What the review record does and does not say

The review stage records which commands the reviewer ran. It is informative; the replay at merge judges the commands.

- The record holds one key per command and no exit code, so a recorded code that differs from the claim cannot be read.
- The record resists forgery only under an enabled sandbox with the unsandboxed retry denied.
- Nothing checks the authenticity of the output quoted in review; the replay at merge is what proves a command box.
