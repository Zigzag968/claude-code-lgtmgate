# fixtures/ — record/replay material for `scripts/run-offline.cjs`

This repo is public: every file under `fixtures/` goes through `node scripts/redact-fixture.cjs`
before it is committed, and the `no-private-refs` invariant scans the whole tracked tree.

| Directory | What | Consumed by |
|---|---|---|
| `smoke/` | one nominal run per mode, every `agent()` call answered with a raw value | `run-offline.cjs --all fixtures` (CI) |
| `incidents/` | one file per real incident, named `<issue>-<label>.json`; the replay asserts the status the fix must produce | same, plus the acceptance item of every engine bug fix (doctrine R2) |
| `relaunch/` | harness cases that replay several runs of one issue (`runs`), e.g. a relaunch | `run-offline.cjs --all fixtures` (CI) |
| `specifics/` | project specifics (#265): payloads shaped like the assembler output with a fake ref, asserted through `promptIncludes`/`promptOrder`; the launch refusals end in a `throws` with no agent call | `run-offline.cjs --all fixtures` (CI) |
| `metrics/` | synthetic REST `issues.json` / `pulls.json` payloads, not replay fixtures (`run-offline.cjs --all` skips a directory named `metrics`) | `scripts/test-run-metrics.sh` |
| `probes/` | raw stdout of a real `gh`/`git` command (`*.raw`), consumed by `tests/templates/test-probe-run.sh` once the probe layer exists (E2.2) | `test-probe-run.sh` |
| `hooks/` | raw stdin of a real hook event (`*.raw`, one JSON line), replayed by `tests/hooks/test-worktree-*.sh`; never an engine fixture (`run-offline.cjs` lists only `.json`) | `tests/hooks/test-worktree-create.sh`, `tests/hooks/test-worktree-remove.sh` |
| `config-check/` | a synthetic stale consumer (`stale/`: retired key, refused rule file, `N/A` test command, no `.env`), not a replay fixture | `tests/scripts/test-config-check.sh` |

## Fixture format

```json
{
  "name": "auto-lgtm",
  "args": { "issue": 1, "mode": "auto", "...": "never `simulate`" },
  "calls": {
    "probe-1-provision-provision-r0": { "line": "PROBE name=provision exit=0 sha=... cmd=... json={...}", "verify": "VERIFY ok line=PROBE name=provision ..." },
    "scout-issue-1-1": { "decision": "GO", "plan": "..." },
    "morgan-pr-123-42-r0": [ { "verdict": "LGTM", "items": [] } ]
  },
  "expect": { "status": "ready", "trace": ["Provision"], "logsInclude": [] }
}
```

`expect` keys: `status` (required), `reason` (exact), `trace` (PREFIX match on `result.trace`), `logsInclude`
(substrings of the log), `throws` (the run must throw an error containing it, instead of `status`; no `agent()` call is
allowed before it, unless the fixture also sets `callLabelsAbsent`: a refusal after reads, where calls are allowed, none may
start with a listed prefix and an unanswered one fails the fixture) and two opt-in
exactness keys that change no fixture that does not set them: `traceExact: true` (the trace must have exactly as many
entries as `trace`) and `callLabels` (the ordered labels of the `agent()` calls, exact equality). Two more opt-in keys:
`phases` (the ordered `phase()` titles of the run, exact equality) and `callLabelsAbsent` (a non-empty list of label
prefixes no `agent()` call may start with; an empty list or a non-array is refused).
Prompt assertions (#262, each an object or a non-empty array of objects): `promptIncludes` (`{label, nth?, includes: [...]}`:
the prompt of the nth call carrying that label, 0-based, default 0, must contain every string) and `promptOrder`
(`{label, nth?, order: [a, b, ...]}`, at least 2 strings: their first occurrences in that prompt must be at strictly
increasing offsets). A label repeats only when its `calls` entry is an array. Any other `expect` key fails the fixture
(an unknown key is refused, never ignored).

- `runs` (see `relaunch/dev-after-plan.json`): at least 2 runs, each with its own `args`, `calls` and `expect` (plus `carry`); no other key on a run (a misspelled one is refused), no top-level `args`/`calls`/`expect`.
- `carry` on a run: `{ "<arg>": "<field of the previous run's result>" }`, e.g. `"planText": "plan"`; a field the previous run did not return fails the fixture.
### Function-level fixtures (a bug in one pure engine function)

A bug in a pure function of the engine has no `agent()` call to replay. A function-level fixture replays the function itself, through the same `--fp` swap as any other fixture (so `r2_replay_tip` runs it green on the branch and red on base):

```json
{ "name": "parse-head-ref-prose", "blocks": ["parseHeadRef"], "cases": [
  { "fn": "parseHeadReference", "args": ["PR #776 is on branch `feat/issue-760`.", "feat/issue-760"], "expect": { "returns": "feat/issue-760" } },
  { "fn": "someFn", "args": [1], "expect": { "throws": "substring of the message" } } ] }
```

- Top-level keys are exactly `name`, `blocks`, `cases`; `calls`/`args`/`expect`/`runs` next to them are refused.
- `blocks`: a non-empty list of marker names (`// --- <name>:start ---` .. `// --- <name>:end ---`, line-anchored, exactly one pair each). They are concatenated in the listed order (declare dependencies, e.g. `["base64Utf8", "probeCommands"]`) and evaluated once. A block must not use a module-level value outside its markers (the case then fails with the ReferenceError).
- `cases`: non-empty; each `{ fn, args?, expect }`, `fn` a function of the blocks, `args` an array (default `[]`, deep-cloned per case), `expect` exactly one of `returns` (JSON-equal; a function returning `undefined` is a problem) or `throws` (non-empty substring of the error message). The result is awaited.
- Red on base: a case returns another value, the function throws or is absent, or the block markers are absent. Limit: a base that lacks the block entirely is red for that reason, not for the behavior.
- Name an incident fixture `fixtures/incidents/<issue>-*.json` as usual; `smoke/fn-parse-head-ref.json` is the demo.

- `result.trace` holds engine events, not phase names (`probe:lines:haiku`, ...): assert the path through the phases with `phases`.

- `calls` is keyed by the `label` of each `agent()` call. A migrated probe (#82: provision, provision
  freshness, review-phase behind-count) is keyed `probe-<issue>-<parser>-<label>-r<round>` and answered
  `{ line, verify }`: `line` built with `require('./templates/probe-run.cjs').probeLine(parser, { stdout, exit })`,
  `verify` = `VERIFY ok linesha=<sha256 of the line>` (what `probe-run.cjs --verify` prints since #699; a hand-edited `line` needs its digest recomputed, `publish-fixture.cjs` does it) or the former `VERIFY ok line=<line>`, still accepted. A string answers a schema-less call
  (the engine's own parser runs on it), an object answers a schema call. An array is consumed
  in call order (one entry per round).
- Probe fixtures need `args.pluginRoot` (any absolute string, e.g. `/plugin`) or `config.probeRunPath`; without it
  the run fails closed before any agent call (`probeReason: probe-run-not-found`, see `82-provision-no-probe-run-path`).
  A fixture with `args.pluginRoot` and no `config.probeRunPath` also answers `probe-<issue>-lines-plugin-version-r0`
  (#195: the plugin-version check runs before provisioning; stdout `PLUGIN-VERSION:<version>`, command built by
  `pluginVersionCommand(pluginRoot)`, see `195-stale-plugin-root`). The token `@@ENGINE_VERSION@@`, anywhere in a fixture,
  resolves to the engine's `BUILD` version (refused against an engine with none): use it in that answer's `json=` and in
  any `expect` naming the engine, so the fixture survives the version bump at merge.
  `@@ENGINE_CHANNEL@@` resolves to the channel inferred from that version's shape (pre-release tag = `beta`, plain x.y.z = `stable`),
  for a skew reason that names the engine's channel (`engine is @@ENGINE_VERSION@@ (@@ENGINE_CHANNEL@@ channel)`).
  A `verify` answer of `VERIFY fail reason=no-attestation` reproduces a session whose attest hook is not enabled
  (`probeReason: no-attestation`, see `82-provision-no-attestation`). The VERIFY line is attested by the same hook as
  the PROBE line (bound to the call's label and round), and the probe agent may not stop without the pair (#83). The persona fallback (agent type not found) has no fixture (the harness
  cannot throw); the flow suite pins its wiring (T273).
- A scout call must return `acceptanceItems` (a call without them is refused, trace `plan-items-absent`), and its `plan` must contain their lines (`- [ ] <!-- ac:N --> text`, the id comment optional) and their `proof-command ac:N: <command>` lines: the engine refuses a pointer/summary plan before plan-check (see `153-plan-pointer-return`). A fixture whose plan stage carries items also answers the reads the list brings: `probe-<issue>-lines-plan-artifact-r0`, `probe-<issue>-pr-write-frozen-list-v<N>-r<R>` and, on a `ready` path, `probe-<issue>-lines-ready-replay-r1`; a run with no published list (an older pull request) is a resume at `entryStage:"dev"` with a `planText` that has no ids (see `823-replay-no-list`).
- A label missing from `calls` throws with the label and the prompt head, **and fails the fixture even
  when the engine swallows the error** (fail-open probes, agent-death routing). Nothing is defaulted:
  the harness only proves what the fixture actually feeds.

## Capture a fixture from a real run

```
bash scripts/capture-incident.sh <runId> <issue> <label> [--out DIR]
```

- It reads the run's journal and run record and writes a **private raw capture**
  `.pipeline/captures/<issue>-<label>.json`: git-ignored (the script refuses any output path git
  does not ignore), never committed, and it may hold private data.
- One `calls[<label>]` entry per `agent()` call of the run's final pass, exactly as the agent
  returned it (the final pass of a relaunched run is identified by the record's `agentId` values,
  never by journal order). It fails closed, naming the key, on any layout it does not recognise
  and on a call that died; it then replays the capture and prints the next step.
- A call the engine retried has this shape (measured on a real run): the run record holds ONE
  `workflow_agent` entry for the call, named `<label> (retry N)` and carrying the `agentId` of the LAST
  attempt (the died attempts' ids are not in the record); the journal holds N+1 `started` rows
  labelled `<label>` under ONE key, the N earlier ones with no `result` row. It is captured once
  under `<label>` with the answer of the record's `agentId`, and the status line reports
  `retries=<sum of N>`. N must equal the died attempts of the key (`started` rows beyond the `result`
  rows): otherwise it refuses with `retry count mismatch`, it never guesses. The suffix is exactly
  ` (retry N)`: one space, N from 1 to 999 without a leading zero, lower case, nothing after it.
  A call with no answering attempt, a died attempt of another label, a key shared by two record entries
  (two identical calls, one retried: the attribution is ambiguous), and any other label difference
  refuse, naming the key. A label that is `<label> (retry 1)` in the journal AND the record is a plain
  label and is kept as is. The other suffixes the engine emits for a relaunch, `(throttle-retry)` and
  `(after usage limit)`, are NOT folded: they still refuse as `label mismatch`.
- The plugin version probe answer names the engine version of the run, which the merge bumps: the capture stores it as
  `@@ENGINE_VERSION@@`. It reads the run record's `result.buildStamp` (the engine's own declaration, `[pipeline]
  <plugin>@<version> cutFrom=<sha> workflow=<name>`): an answer equal to the stamp's version is tokenized, so a capture
  of an older engine's run replays against later engines; an answer that differs stays literal (a skew replays as a
  skew). A record without a usable stamp keeps the rule of the checkout BUILD / the `pluginRoot` last segment. The status
  line carries `version-source=<stamp|checkout|pluginRoot|none>`: the name of the source that tokenized an answer, never
  an answer.
- `expect.status` is the OBSERVED status, and publishing requires the replay to reproduce it: leave it
  as captured. For a bug fix the correct outcome is set on the published fixture (see below).
- `node scripts/run-offline.cjs <file> --report-unused` also lists the fixture entries a replay
  never consumed (report only, never a failure).

## Publish a capture as a public fixture

```
bash scripts/publish-fixture.sh <raw capture> [<out name>] [--out-dir DIR]
```

It turns the private capture into `fixtures/incidents/<issue>-<label>.json`, written to a temporary file in the
same directory and linked at its name (an existing file, a symbolic link included, is never overwritten; a kill
never leaves a partial file at the final name). SIGINT and SIGTERM remove the temporary file and the private copy of the
candidate and end with `status=error`; SIGKILL cannot be handled and may leave a hidden `.<name>.json.tmp-*` file in the
output directory (delete it by hand; it is never at the final name). Any step that cannot reach an identical outcome
refuses with its cause and writes nothing.

- Every string value of `args` and `calls` is replaced by a typed neutral token (zeros for a hash, `1` for
  a number, `_` otherwise), and a replacement is kept only if the replay outcome is identical. The outcome is: status,
  reason, exact trace, the ordered `agent()` call labels, the engine's ordered log and phase call sites, the FORM of the
  rest of the result (keys, array lengths, numbers, booleans and nulls exactly; a string only as empty or not) and the
  number of log lines. Free text of the result is outside the oracle. Every `agent()` call resolves to one engine site (`callAgent`), so the ordered labels carry the order of the
  agents and the log and phase sites carry the path through the engine. The baseline is replayed three times and must agree.
- A single-word value is neutralized like any other string: a first name, a short password or a one-word branch name can equal
  a literal of `workflows/deliver-pipeline.js`, so the engine's own words get no exemption (a value the engine switches on
  stays, because replacing it changes the outcome).
- Protected args (`mode`, `entryStage`, `proceedThrough`, `issueType`, `resumeReason`, `planFreshness`,
  `config.planFreshness`, `config.preflight.envSymlink`, `config.oneWayDoorKinds`, `config.oneWayDoorPaths`,
  `probeOnly.name`; a path protects its whole subtree) are never neutralized.
- The `cmd=` hash of a PROBE answer coupled to the args is recomputed after every change.
- The `for` digests of `args.launchFacts` (a capture of a run the skill launched) that matched in the capture are
  recomputed from the redacted paths (`pluginRoot`, `sessionRoot`, `worktreePath`), the version in
  `launchFacts.pluginVersion.lines` becomes `@@ENGINE_VERSION@@`, and a fact that did not match stays unmatched.
- The `reviewKeys` of a `pr-state` answer whose key matched `cd '<worktreePath>' && <command of a box>` in the capture
  (the commands of the `acceptanceItems` answers) are recomputed from the redacted worktree path; a key that matched
  nothing stays as it is, so a real `box-unattested` stays visible in the published trace.
- `scripts/redact-fixture.cjs` runs next (it refuses on residue), then its `--check`, then a strict replay.
- Entries of `calls` the final replay never consumed (a label never asked, the tail of an array) are dropped.
- The published `expect` is rebuilt from the replay: `status`, `reason`, `trace` with `traceExact`, `callLabels`.
- It prints what remains as field names and character counts, never values: every kept string by JSON path, the kept
  fields that hold free text (`free-text`: a plan line, a reason, a file path, a protected field with a path, and a PROBE /
  VERIFY line whose part after `json=` holds a space or a path separator) and the published `expect.reason`, with their
  length (the line `free text: N field(s), T characters`), then the number of key names and of non-string scalars kept
  as they are, and the number of entries pruned.

A capture is published with the engine of its own version: `git archive` of that commit into a temporary folder, then run
that checkout's `scripts/publish-fixture.cjs`; otherwise the version gap stops the replay first.

For a bug fix, the Lead sets `expect` to the CORRECT outcome (and drops or corrects `reason`, `callLabels` and
`traceExact`) before the PR: the fixture must fail on `origin/main` and pass on the fix branch.

Declared limits:
- Key names and non-string values (numbers, booleans, null) are never neutralized: only the count is printed.
- What stays in the published file although it may be private: the PROBE / VERIFY answer lines the engine parses (kept
  whole, with their `json=` payload: a repository path of `planStale`, a `gitDir`, a PR `title`), the folder name of the
  project that follows `/Users/<name>` (the redactor rewrites the user name only), the protected args (for example
  `config.oneWayDoorPaths` such as `src/<product>/**`), the local paths, repo slug and branch names the engine parses, and
  the project folder name after a `.git/worktrees` path. The `free text:` line counts and lists the probe lines and the
  protected fields that hold a space or a path separator; it does not judge them. The first publication of a capture from
  a consumer repository is read by a person before it is committed.
- Free text the engine copies into `result.reason` (Sam's rationale, a target file path) is pinned as `expect.reason`, and
  the plan lines, `targetFiles` and path patterns it keeps stay in `calls` and `args`: the output lists them by path and
  length, it does not judge them. A token outside the patterns of `scripts/redact-fixture.cjs` is not caught by it.
- A minimized fixture reproduces the OBSERVED outcome, not the correct one.
- A weak oracle (status and trace only) silently drops behaviour, hence the strict one.
- A new enum or switch arg in the engine must be added to `PROTECTED_ARGS` in `scripts/publish-fixture.cjs`.

## Honesty note on `smoke/`

`smoke/auto-lgtm.json` is **synthetic-raw**: the strings are the exact shapes the engine's
prompts request (`PROBE` / `VERIFY ok` line pairs built with `probeLine()` from `templates/probe-run.cjs`, `preflight` probe pairs (`probe-<issue>-preflight-dev-r0` / `-branch-r0` / `-review-<pr>-r<n>`, the review preflight since #613; the old agent label `preflight-<issue>-<pr>-<n>` was converted by `scripts/convert-review-preflight-fixtures.cjs`), `<sha> <digest>`, JSON arrays), not a
captured transcript. It exercises the real parsers on the nominal path; it does not prove the
model returns those shapes. The first canary run replaces it with a captured one.
