# backlog

Config-driven backlog discipline for GitHub repos, shipped as a plugin of the `zigzag-plugins` marketplace. It generalizes reference tooling proven in production: one label taxonomy, an intake that cannot create a malformed issue, a propose-only triage and a deterministic "what is next" picker.

**Inert by default.** The plugin does nothing in a repo that has no `.claude/backlog.yml`: no `gh` call is reachable, the hook exits before reading anything, and the skills are user-invoked only.

## Install (once, user scope)

Install it ONCE for your user, at a pinned version. There are no per-repo copies.

```bash
claude plugin marketplace update zigzag-plugins
claude plugin install backlog@zigzag-plugins --scope user
```

Restart Claude Code, then confirm the install path ends with `/backlog/0.5.0`. A repo opts in by adding `.claude/backlog.yml` (copy `templates/backlog.template.yml`); until then nothing happens there. Publication of a new pin is the maintainer's gesture, see `MAINTAINING.md` section 10.

## Skills

All three are user-invoked (`disable-model-invocation: true`): nothing about them is loaded into a session until you type the command.

| Skill | What it does |
|-------|--------------|
| `/backlog:file` | Validates one new issue (exactly one `type:`, status forced to the intake one, no protected or human flag, caps, duplicate title, labels that exist in the repo). Dry run first; creates only as the repo mode allows. |
| `/backlog:triage` | Lists the issues awaiting triage, validates a proposals file and prints the review table. Propose-only: there is no apply path. |
| `/backlog:next` | Prints the next issue an agent may pick up (ready, agent executor, small, not blocked, no open PR). Read-only. |

`/backlog:file` also accepts `--blocked-by N` (repeatable) to declare GitHub native dependencies of the new issue. The dry run prints one `[backlog-file] planned blocked-by: #N` line per link and creates nothing; the sorted list is part of the payload digest, so `--confirm` covers it. After a successful create, each link is written through the REST dependencies endpoint (`DepGh`, never GraphQL; needs mode `write-supervised` or `free` AND `repo:`, checked BEFORE the create). A link that fails after the create prints an error naming the created issue and the missing links, exit 1. At most 10 links per call.

They run `python3 -B "${CLAUDE_PLUGIN_ROOT}/scripts/backlog_cli.py" <subcommand>` (subcommands: `config`, `next`, `lint`, `file`, `inbox`, `triage-check`, `label-sync`, `snapshot`, `rollback`, `catchup`, `set`, `promote-pass`, `guard`). Python 3.9+, standard library only: no PyYAML, no pip install.

## Modes

Set in `.claude/backlog.yml`. A missing file, a missing or invalid `mode`, a missing `contract`, an unknown key or any invalid value all resolve to `off`.

| Mode | Reads (`next`, `lint`, `inbox`, `triage-check`, dry runs) | `/backlog:file` creation |
|------|------|------|
| `off` | none: nothing runs, no `gh` call | never |
| `propose` | yes | never: always a proposal, "nothing created" |
| `write-supervised` | yes | only with `--apply --confirm <payload-digest>` (the digest printed by the dry run) |
| `free` | yes | with `--apply` |

The plugin's GitHub writes are exactly six: `gh issue create` (through `Gh`, `/backlog:file`), through the separate `ApplyGh` class and only behind the gate of the catch-up tooling or of the single-issue `set` below, `gh issue edit --add-label/--remove-label`, `gh label create` and `gh label edit --color` (the recolor of a drifted label by `label-sync --apply`), and, through the third sibling `DepGh`, REST writes of the native "Blocked by" dependencies (`file --blocked-by`, `set --blocked-by/--unblock`), and, through the fourth sibling `StatusGh`, one REST PATCH of the native issue status (`set --status ready|inbox`, `status_source: native` only). `snapshot` and `catchup propose --out` write local files outside any repo (the apply journals are local files too). Nothing closes, comments on or deletes an issue, and nothing renames or deletes a label (the only label edit is the color change of `label-sync --apply`). **The mode is a ceiling**: `off` and `propose` never write anything to GitHub, and `write-supervised` and `free` write only when every condition of the apply gate holds (`free` waives none of them).

## The `gh` chokepoint

`scripts/backlog_gh.py` is the only module that spawns a process. It holds four classes. `Gh` refuses everything outside four reads (`issue list`, `issue view`, `pr list`, `label list`) and one write (`issue create`), builds the argv itself (a caller cannot pass a repo override, a browser/editor flag or an assignment), injects the configured `repo`, applies the mode rules and enforces a call cap and a write cap; `Gh.WRITE_ALLOW` stays exactly `{("issue", "create")}`. With `status_source: native`, `Gh` also runs two fixed REST GETs through `gh api` (`planning-statuses` and the open issues): the path is built there, with no caller flag, no method flag and no field. Reads fail closed: a failing call, an unparsable payload or a possibly truncated list is an error, never an empty queue.

`ApplyGh` is a sibling class (not a subclass) used only by the catch-up apply path and by the single-issue `set`. It allow-lists three verbs with their flags (`issue edit` with `--add-label` / `--remove-label`; `label create` with `--color` / `--description`; `label edit` with `--color` only), injects `-R <repo>` itself, validates every issue number and label name (`^[A-Za-z0-9][\w.:-]*$`, a trailing newline is refused), a 6-hex color, at most 50 issues per batch, and refuses to build without an `ApplyGrant`. Only `scripts/backlog_apply.py` mints a grant, after the whole gate passed, and a test enforces that it is the only constructor. There is no delete or rename verb (`label edit` takes no name flag), and no skill names or calls the applier.

`StatusGh` is the fourth sibling, built only by `backlog_apply.py` and only in `write-supervised` or `free` with `status_source: native`. It runs ONE REST shape, `gh api -X PATCH repos/OWNER/NAME/issues/N -f status=NAME`, for two names only (the configured `roles.intake` and `roles.ready`), with one call per instance. It never reads the answer of the PATCH: the write is checked by a separate read of the issue (`Gh.fetch_native_status`). `Gh.WRITE_ALLOW` and the `ApplyGh` allow-lists are unchanged.

## Config reference (`.claude/backlog.yml`, contract 1)

`templates/backlog.template.yml` writes every default out. Only `contract` and `mode` are required.

| Key | Meaning |
|-----|---------|
| `contract` | must be `1` |
| `mode` | `off`, `propose`, `write-supervised`, `free` |
| `repo` | optional `OWNER/NAME`, injected as `-R`; default: `gh` resolves it from the working directory |
| `labels` | axis to value list; the `<axis>:` prefix is implied. Axes are fixed by the contract: `type`, `status`, `priority`, `exec`, `size`, `area`. List order is the rank for `priority` and `size`. An empty `area` list means a free axis that is never validated. |
| `roles` | which values play which role: `intake`, `waiting`, `ready`, `epic`, `bug`, `split` (sizes that must be split before ready), `candidate_sizes`, `agent` and `human` (executors) |
| `executor_flags` | bare labels that count as an Executor (default `nightly`) |
| `exclusions` | bare labels that keep an issue out of the queue and that intake refuses to set |
| `protected` | labels a proposal or an intake must never touch; a trailing `*` is a prefix (`auto:*`) |
| `caps` | open-issue cap per full label, e.g. `"priority:0-now": 2` |
| `legacy_map` | optional block `legacy label: axis:value`; the target must be a label of `labels` and never the `ready` status nor an agent executor (promotion stays a human decision). Keys cannot be protected, axis labels, exclusions or executor flags. Used by `catchup` |
| `legacy_keep` | optional inline list of `legacy_map` keys that stay on the issue next to their canonical label |
| `label_colors` | optional block `axis: hex`, 6 hex characters without `#` (quote all-digit colors, an unquoted `123456` is refused). Default `ededed`. Used by `label-sync` |
| `apply_prompt` | `none` (default, silent) or `ask`. With `ask`, an agent Bash command that runs an apply subcommand of the plugin CLI gets a human confirmation prompt (hook rule H2). Any other value puts the repo in mode `off` |
| `promotion` | `none` (default) or `checked`. With `checked`, the single-issue `set` may add `status:ready` or an agent executor when the deterministic check passes (section "Single-issue changes and promotion"). `none` keeps every promotion a human decision. Any other value puts the repo in mode `off` |
| `promote_cap` | integer 0-1000, default `10`: the most promotions `promote-pass` writes per repo and per UTC day, counted in `set-journal.jsonl` (`0` = the pass promotes nothing). Only `promote-pass` reads it. Any other value puts the repo in mode `off` |
| `exec_gating` | `promotion` (default) or `triage`. `promotion` keeps today's behaviour: `status:ready` OR an agent executor both require the deterministic promotion check. `triage`: an agent-executor add is a plain triage label, only `status:ready` still runs the check. Either way, a labelless issue's first `set --apply` is exempt from promotion as long as it isn't requesting `status:ready` itself (the bootstrap carve-out). Any other value puts the repo in mode `off` |
| `intake_required` | inline list of axes (default `[type]`); `/backlog:file` refuses to create an issue (dry run and apply) missing any of them. `status` is always covered by `lint()`'s own check regardless of this list. Any entry outside `type`/`status`/`priority`/`exec`/`size`/`area` puts the repo in mode `off` |
| `status_source` | `labels` (default) or `native`. With `native`, `next`, `inbox` and `lint` read intake and ready from the native issue status (section "Native statuses") and `set --status ready|inbox` writes it. Any other value puts the repo in mode `off` |
| `guard_issue_create` | `true` (default) or `false`. With the default, the hook denies a bare `gh issue create` in modes `write-supervised` and `free` (the only qualified creation path is `/backlog:file`); `false` opts a repo out of that denial. Any other value puts the repo in mode `off` |

The reader is a deliberately small YAML subset: comments, `key: scalar`, `key: [a, b]` and one nested level of two-space-indented `key: value` lines. Anchors, tags, tabs, block lists, flow maps, duplicate keys and deeper nesting are refused (mode `off`). Values are plain strings; the label values `in-review` and `done` are reserved and refused.

## Native statuses (`status_source: native`)

Opt-in. `next`, `inbox` and `lint` read the native issue status instead of the `status:inbox` and `status:ready` labels. `set --status ready|inbox` writes the status and `file` creates the issue in Backlog (below). Issue statuses are a GitHub public preview and subject to change.

**Roles.** `roles.intake` and `roles.ready` are status names (default `Backlog` and `Todo`), they must differ. `roles.waiting` and every other role stay labels.

**`next`.** A candidate has the ready status, no `status:*` label, passes the same queue filters as with labels (executor label, size, not an epic, no exclusion, no open blocker, no open PR) and passes the promotion checks of `set` at read time (the checkbox, size, type, exclusion, blocker, human and protected codes of "Single-issue changes and promotion"; `promotion` itself is not needed to read). A ready status set by hand is never enough: an executor label is still required. With `--executor nightly`, `nightly` does not refuse its own queue.

**Skips.** Each open issue that is left out for a reason is printed as `[next-item] skipped=#N reasons=a,b` (`skipped` in `--json`): `status-label:<label>`, a promotion code, or `no-native-status` (no status at all, but it would otherwise be picked). An issue with another status is silent.

**`inbox`** lists the intake status, no status at all and the waiting label, with `nativeStatus` on each entry. **`lint`** flags `status:inbox`, `status:ready` (`status-legacy`) and a second `status:*` label (`status-multiple`), and accepts an issue without any.

**Fail closed.** A repository without statuses (404), a configured status it does not have, or an unexpected payload is an error with exit 1, never an empty queue. The reads use `gh api` with `--paginate --slurp`, so your `gh` must support `api --slurp`.

**Status write.** With `status_source: native`, `set --issue N --status ready` or `--status inbox` writes the native status `Todo` or `Backlog` (the names of `roles.ready` and `roles.intake`) instead of a label. It refuses a closed issue first (a status write can reopen it), reads the current status, removes every live `status:*` label (the stop labels too), then sends ONE `PATCH` of the status through `StatusGh` and checks it with a second read: a status that does not read back as requested is an error. `--status ready` is always a promotion: it needs `promotion: checked`, the same checks as in the label mode, and an Executor, since the issue would be ready. `needs-info`, `needs-decision` and `run-failed` stay labels. `file` sets no status label: GitHub creates a new issue in Backlog, so `file` refuses (`intake-status-not-backlog`) when `roles.intake` is not `Backlog`, and any `status:*` label is `status-not-intake`. The REST `status` parameter is a public preview (REST reference, "Update an issue"; the names come from `planning-statuses`) and is ignored when statuses are unavailable on the repository. Limit: GitHub also changes statuses on its own (assigning a person to an issue in Backlog or with no status moves it to Todo, for example); the plugin writes once and never re-asserts.

**Status rollback.** The `set` journal (`.claude/.backlog-snapshots/set-journal.jsonl`) records a status write as lines with `"kind": "status"`: the `intent` line first (with `status_before`, `status_after` and the label change), then `applied`, `failed`, `partial` or `rolled-back`. The labels are changed first; when the PATCH fails, the label change of that call is reversed in the same call and journaled `rolled-back` (`partial` when the reversal itself fails). When the PATCH succeeded but the follow-up read fails or shows another name, the state is uncertain (the status may have been written): only the labels are put back, the message says so and the outcome is `partial`, never `rolled-back`. The bulk `rollback` covers labels only, not the native status (follow-up #967).

**Limits.** `triage-check` does not see the native status. Only the labels `status:inbox` and `status:ready` are flagged as replaced. An issue template that applies an executor label on its own is the repository's choice and is outside these checks.

## Catch-up tooling (dry run first, then a gated apply)

Bring a repo that carries legacy labels onto the configured taxonomy. Every command is a dry run until you pass `--apply` and the whole apply gate below holds. The target repo is always the `repo:` of the config (`--repo OWNER/NAME` on any of these commands is an assertion that must match it, never a selector); `snapshot` and `rollback` refuse to run without `repo:`.

| Subcommand | What it does |
|------------|--------------|
| `label-sync` | Derives one label per `axis:value` of the config (colored by `label_colors`) and prints `create`, `ok` or `recolor` (live color differs from the declared one, case-insensitive) per label, then a `dry-run: create=N ok=N recolor=N unmanaged=N` summary. Reads the live labels with `gh label list`. `--apply` creates the missing labels and recolors the drifted ones with `gh label edit --color`, under the same gate (the confirm digest covers both lists); descriptions and names are never touched. |
| `snapshot` | Freezes the labels of every issue (all states) into `snapshot.json` + `snapshot.sha256` + an executable `rollback.sh`. |
| `rollback --snapshot-dir DIR --expect-sha SHA` | Recomputes from the snapshot which labels would have to be added or removed to restore it and prints the table with a `table-digest`. Checks the sha, the snapshot version and that the snapshot belongs to the config's repo. `--apply` restores the labels of the issues that were open in the snapshot AND are still open; a closed or absent issue is skipped with a `skip:` line, and the run ends with `restored=N skipped=M`. |
| `catchup propose` | Builds baseline proposals from `legacy_map` (`--issues-file` for offline use, `--out FILE` to save them). |
| `catchup check --proposals FILE` | Validates a proposals file with the triage rules plus the catch-up rules and prints the review table and a `table-digest` bound to the repo (the same table gives another digest for another repo). `--strict` exits 1 on any rejection. `--apply` applies the accepted proposals. |

**The apply gate.** `label-sync --apply`, `catchup check --apply` and `rollback --apply` write to GitHub only when ALL six conditions hold. Each missing one is exit 1 with `refused: <code>` and ZERO write call:

| Code | Condition |
|------|-----------|
| `mode` | the mode is `write-supervised` or `free` (`propose` and `off` never write; `free` waives none of the other five) |
| `repo` | `repo:` is present in the `.claude/backlog.yml` of the target |
| `apply` | `--apply` is passed (`--confirm` alone is refused) |
| `confirm` | `--confirm` equals the `table-digest` printed by the dry run. It is bound to the repo, to the table and, for `label-sync` and `catchup`, to the snapshot sha: pass the same `--snapshot-dir` and `--expect-sha` to the dry run |
| `snapshot` | a verified snapshot: `--snapshot-dir` (outside any repo) and `--expect-sha` match its sha256, its version and its repo, and it covers every proposed issue with the labels the proposal starts from (`labels_before`); otherwise take a fresh snapshot |
| `rejected` | the validation of the FRESH live data rejects nothing (`stale-before`, `issue-not-open`, `unknown-label`, `role-add-refused`, caps...) |

Typical run: `snapshot`, then the dry run with `--snapshot-dir DIR --expect-sha SHA` (read the table, note the digest), then the same command with `--apply --confirm <digest>`. There is no tty gate: the barrier is that digest bound to the repo and to the snapshot, the hook rule below (opt-in through `apply_prompt: ask`), and the fact that no skill can reach the applier.

**What an apply does.** It re-reads the live issues and re-validates at apply time, then, per issue, diffs against the live labels and runs two sequential calls: add, then remove. It refuses to ADD the `ready` status or an agent executor label (`role-add-refused`): promotion stays a human triage decision for every bulk path, and that includes a `rollback` that would re-add them (the line is skipped, restore it by hand). The only path that may promote is the single-issue `set` below, one issue at a time, behind `promotion: checked`. It never deletes or renames a label (`label-sync` alone creates and recolors), and never touches a protected label.

**Journals and batches.** After EVERY issue the run rewrites a journal next to the snapshot, atomically (temp file, `fsync`, `os.replace`): `applied.json` (catch-up), `rollback-applied.json`, `label-sync-applied.json`. A journal belongs to one table and one snapshot (another one is refused). The run stops at the first failure (exit 1, journal current, a half-done issue is `partial`) and works in batches of at most 50 issues: when more remain it prints `batch limit reached ... re-run the same command to resume` and exits 0; the same command line resumes without re-validating or re-editing the journaled issues.

**Local state.** `snapshot` writes ONLY local files, in a NEW directory outside any repo: by default `~/.backlog-snapshots/<OWNER>__<NAME>/<UTC yyyymmddThhmmssZ>/` (`--snapshot-dir` overrides it). The target is refused when it is under the project, under the plugin or under any directory that holds a `.git` (a `.git` directly in your home does not count), and an existing `snapshot.json` is never overwritten. The directory is `0700`, the files `0600`, `rollback.sh` `0700`. `catchup propose --out` follows the same rules for its one file. **The plugin never deletes state**: clean up old snapshots yourself with `rm -r`.

**Mapping rules (`catchup`).** Per axis except `area`, the labels an issue already has plus the mapped targets must resolve to ONE label, else the issue is `unresolved` with `<axis>-conflict`. Exception: `type` with no `type:` label yet and several mapped targets picks the FIRST one in the order of `labels.type` (confidence `medium`); this differs from the reference's fixed order (epic, bug, feature, chore). No type at all is `type-unmapped`. A missing status becomes the intake status (with `status_source: native` no status label is added). Mapped legacy labels are dropped unless they are in `legacy_keep`. Adding the `ready` status or an agent executor label is always refused (`role-add-refused`).

**Limits.** Labels have no description (the config carries none, `label-sync` never compares descriptions). The reference's `P3-parked` (a human decision) and `nightly` with `triage:interactive` (an executor conflict) cases are not expressible in the mapping. There is no rename path, and no description sync.

## Single-issue changes and promotion (`set`)

`backlog_cli.py set --issue N` changes the axis labels of ONE issue. Each of `--status`, `--type`, `--size`, `--exec`, `--priority` and `--area` takes a value of the config and REPLACES the labels of its axis on the issue (`--status needs-info` removes the live `status:*` label and adds `status:needs-info`); at least one flag is required (an axis flag, `--blocked-by` or `--unblock`). `--area` accepts any value when the axis is free (the default, empty `labels.area`). Adding a capped label (`--priority` by default) fetches the open issues and counts it the same way `label-sync`/`catchup` do: `cap-exceeded:<label>` refuses it, otherwise it is admitted. There is no way to name a raw label. With `status_source: native`, `--status ready` and `--status inbox` write the native issue status instead of a label (section "Native statuses"); `--status needs-info` is still a label. `--reason` is written to the journal only, `--repo OWNER/NAME` is an assertion that must match `repo:`.

It is a dry run unless `--apply`. The change is validated like a triage proposal (owned axes only, protected labels never touched, labels that exist in the repo, the lint of the resulting state, a fresh read), then printed:

```
[set] #123 status:inbox -> status:needs-info (+status:needs-info -status:inbox)
[set] dry-run only: nothing was written (add --apply)
```

`--apply` writes only when the mode is `write-supervised` or `free` (for `set` the two behave the same: there is no digest to confirm), `repo:` is present, the fresh live read validates and the **journal line of the intent could be written BEFORE the write**: no journal, no write. The write is the same add-then-remove pair of `issue edit` calls as the catch-up, through `ApplyGh`. The journal is `<project>/.claude/.backlog-snapshots/set-journal.jsonl` (directory `0700`, file `0600`, INSIDE the project, gitignored, append-only): an `intent` line with the labels before, the change and the verdict counts, then an `applied`, `partial` or `failed` line. The plugin never deletes it. Unlike the bulk `snapshot`/`catchup`/`rollback` tooling above (which stays outside any repo on purpose, so a bulk mistake is recoverable even if the checkout is gone), the single-issue `set` journal lives in-project so it writes under a sandboxed Claude Code session's default scope (CWD + temp dir) without a harness-level config change — trade-off: it does not survive deletion of the checkout it was written from, and each worktree of the same repo gets its own journal.

**Dependencies.** `--blocked-by M` and `--unblock M` (both repeatable, alone or combined with axis flags) add or remove the native "Blocked by" links of the issue, REST only (`DepGh`, never GraphQL). Dry run prints `[set] #N planned blocked-by: +#M` / `-#M`; a `--blocked-by` already in the live `blockedBy` (or an `--unblock` of a link that is not there) is a noop for that link. `--blocked-by` on the issue itself, and a number in both lists, are refused before any call. `--apply` needs the same conditions as the label write (mode `write-supervised` or `free`, `repo:`), and each dependency change is journaled in `set-journal.jsonl` (an `intent` line with `"kind": "dependencies"` BEFORE the write, then `applied`, `partial` or `failed`). With axis flags, the label write runs first, then the dependencies.

**Promotion.** Adding `status:ready`, or an agent executor when `exec_gating: promotion` (the default — see `exec_gating` above), is refused (`promotion-off`, before any read) unless the repo opted in with `promotion: checked`. Then, on the same fresh read, a pure check (`scripts/backlog_promote.py`) must find none of these misses; all of them are listed at once:

**Bootstrap carve-out (fixes legacy#259).** A labelless issue's first `set --apply` that picks up its type/status/size/exec labels together (e.g. `--status inbox --type feature --size S --exec agent`) is a triage bootstrap, not a readiness promotion, as long as it does not itself request `status:ready`: it is exempt from the check above (no acceptance checklist required) in either `exec_gating` value. Requesting `status:ready` too, or a non-empty `before` state, falls back to the ordinary check.

| Code | Miss |
|------|------|
| `no-acceptance` | fewer than one checkbox line (`- [ ] text`) in the issue text |
| `size-not-candidate` | no size of `roles.candidate_sizes` after the change (`L` is not one by default) |
| `no-type` | no `type:` label after the change, or the epic type |
| `exclusion:<label>` | a label of `exclusions` (`cross-repo`, `money-path`) |
| `open-blocker:<n>` | an open issue blocks this one |
| `blockers-unknown` | the blocker data is missing or truncated (fail closed) |
| `human-executor` | the issue carries a human executor: the plugin never converts one |
| `protected-present:<label>` | a protected label (`nightly`, `cross-repo`, `auto:*`) is on the issue |

`nightly` is never set by any path of the plugin, so a promotion queues an issue for an interactive `/backlog:next` session, never for unattended overnight work. The bulk paths (`catchup`, `rollback`, `label-sync`) still refuse `ready` and agent executors, as before.

**What changed about reading issue text.** Until 0.3.0 the write path never read the free text of an issue. Now exactly one module, `backlog_promote.py`, interprets it. With `status_source: native`, `next` also has it count the checkboxes of the ready (`Todo`) issues. In `set` it does so for one issue per call, and only when that call asks for `status:ready` or an agent executor (a demotion or a lateral change never fetches it; the read is `gh issue view` with a fixed field list, `body` added only for a promotion). The text is never printed, never placed in a command line and never journaled: only the count of checkboxes is. A test keeps the list of modules that name it.

**Residual risk, stated plainly.** A checkbox is typed by whoever wrote the issue: no regex can tell a real acceptance list from a forged one, so the checkbox condition can be satisfied by an author who wants it to be. The check strips the cheap forgeries (a checkbox inside a code fence or an HTML comment, an empty item, a `[ ]` with no list marker, text beyond 65536 characters) and it is one condition of seven (`promote-pass`, below, adds seasoning, an author guard and a daily cap around it); the others read structured data an author cannot forge by typing. What remains: an agent that files or edits an issue and then promotes it in the same session passes the check by writing its own checkboxes. The opt-in default, the mode ceiling, the human prompt of rule H2 (when enabled), the journal and the fact that `nightly` is never set bound the damage; they do not remove it. No skill names or calls `set`: an agent reaches it only through a Bash command.

## The hook

One `PreToolUse` hook on `Bash`. Its first line tests for `.claude/backlog.yml` (resolved from `CLAUDE_PROJECT_DIR`, else the working directory) and exits 0 when it is absent: no stdin read, no `jq`, no Python. With a config it exits fast unless the command mentions `gh`, then applies five rules:

* **Deny, namespace-touch** (exit 2): RAW label writes naming an owned-axis label (`type:`, `status:`, `priority:`, `exec:`, `size:`) in modes `propose` and `write-supervised`. Modes `off` and `free` never deny here; `nightly`, `cross-repo`, `auto:*` and `area:*` are never blocked.
* **Deny, bare issue creation** (exit 2, modes `write-supervised` and `free`, opt-out `guard_issue_create: false`): a raw `gh issue create` is denied — the only qualified creation path is `/backlog:file`.
* **Deny, doctrine (taxonomy)** (exit 2, every mode but `off` — including `free`, which the first rule never gates): a label naming a declared axis (`type`/`status`/`priority`/`exec`/`size`) with a value NOT in `.claude/backlog.yml` is denied, naming the axis, the offending value and the declared values. A free axis (no declared values, e.g. the default `area: []`) and any bare flag are out of scope. This also covers the REST bypass: `gh api repos/OWNER/REPO/issues/N/labels` (or `/labels`) with a `-f`/`-F`/`--raw-field`/`--field` naming an undeclared value.
* **Deny, raw status PATCH** (exit 2, modes `propose` and `write-supervised`): a raw `gh api -X PATCH repos/OWNER/REPO/issues/N` that sets a `status` field (`-f`/`-F`/`--raw-field`/`--field`) is denied, since the native status is written only by `set --status ready|inbox --apply` through `StatusGh`. Modes `off` and `free` never deny here. Written limit: the guard reads the command text, so a JSON `--input` payload (or a command built from a variable) is not read.
* **Ask, rule H2, opt-in** (`apply_prompt: ask` in `.claude/backlog.yml`; default `none`, silent, so normal work raises no permission prompt): when enabled, an agent Bash command that runs `backlog_cli.py` with `label-sync`, `catchup`, `rollback` or `set` and `--apply` (or the generated `rollback.sh --apply`) gets the human confirmation prompt (exit 0 with `permissionDecision: "ask"`), in every mode except `off`. The human validation already happens on the dry-run table, whose digest `--confirm` must equal (for `set`, on the printed plan of the dry run). `PreToolUse` supports `allow`, `deny`, `ask` and `defer` (Claude Code hooks reference). **Unverified**: what an `ask` does in a session with no human (`dontAsk`, a nightly runner) is not documented; the expected outcome is a refusal, but do not rely on it. All four deny rules and the ask rule are best effort (a regex over the command string, not a shell parser): the real gate is the applier's own conditions. The doctrine rule in particular does not parse a piped/`--input -` JSON body of a `gh api` call — a known gap, not full coverage.

The hook injects no context, fails open on any error and registers no other event.

## Context cost (measured)

Measured offline by `tests/test_skills.py` (`test_context_cost_report`). The always-loaded figure is the sum of the description characters of every skill that is NOT `disable-model-invocation: true`, i.e. what would ride in every request.

`[context-cost] always-loaded-description-chars=0 skills=3`

| Skill | Description chars (loaded only when invoked) |
|-------|------|
| `file` | 87 |
| `next` | 61 |
| `triage` | 71 |

## Promotion pass (`promote-pass`)

`backlog_cli.py promote-pass` is the one place where qualified inbox issues become ready without a person typing each `set`. It is a dry run unless `--apply`, needs `promotion: checked`, and `--apply` needs mode `write-supervised` or `free` plus `repo:` (mode `propose` may run the dry run, never `--apply`; mode `off` reaches nothing). It writes no label and no status by itself: each promotion is the existing `set --issue N --status VALUE --apply` call, where VALUE is the configured `roles.ready` (with `status_source: native` it is `ready`, which writes the native status), so the journal line still comes before the write and the mode gate is unchanged. It sets no `nightly`, posts no comment, and prints the digest only.

**What it reads (REST only, never GraphQL).** The open issues (pull requests skipped), the open pull requests, the native blockers of each issue that reaches the check, the events of an issue touched today, and the login the CLI is authenticated as. `set` keeps its own single-issue read (`gh issue view`) when it promotes.

**What an issue must satisfy** (every miss is listed, nothing is forced):

| Code | Miss |
|------|------|
| `no-agent-executor` | no label of `roles.agent` on the issue |
| `open-pr:<n>` | an open pull request names the issue (`#N` in its title or text, or `issue-N` in its branch; deliberately wide) |
| the codes of the table above | `check_promotion` of `set`, on the issue as it would read ready |
| `author-guard:*` | see below |
| `set-refused: <line>` | `set` refused at apply time; the issue stays inbox |

Epics, `L` issues and issues waiting for information are refused by that check or are not inbox, and stay where they are.

**Anti-forgery guards.** They raise the cost of a forged checklist; they do not remove it.

- **Seasoning.** A local state file `<project>/.claude/.backlog-snapshots/promote-pass-state.json` (`0600`, gitignored) keeps `{body_sha256, first_seen}` per issue. An issue is promotable only when a pass of an EARLIER UTC day recorded it with the same body hash. First sight, a changed body, or a record made today only records (`recorded` in the digest, or `deferred: seasoning:recorded-today`). An issue created or edited and promoted the same day is therefore impossible; an urgent issue waits for the next day. A dry run records nothing; a missing or malformed state file means everything is a first sight.
- **Author.** REST gives the creator, `updated_at` and the actor of each event, but no history of body edits. The pass refuses an issue (`author-guard:touched-today-by-actor`) updated today while the authenticated login created it or made its last event, an issue the local `set-journal.jsonl` shows as touched today (`author-guard:journal-touched-today`), and any issue when the login cannot be read (`author-guard:actor-unknown`). Limit: when people and agents share one GitHub account, this reads as "no activity today" and cannot tell two sessions of that account apart; only a separate account or app for the agents can. A body edit is caught by the seasoning hash, not by this guard.
- **Daily cap.** At most `promote_cap` promotions per repo and per UTC day, counted in `set-journal.jsonl` (an `intent` line with a promotion record followed by `applied`; manual promotions count). Past it, issues are `deferred: cap` and listed. The journal is per checkout, so the cap is per checkout and day.

**Digest.** A text block (promoted or `would-promote`, refused with codes, deferred, newly recorded, counts, actor) and one line of JSON (`[promote-pass] json: {...}`); `--format text|json|both` picks (default `both`). Issue numbers and codes only: never any issue text. At most 300 inbox issues are examined per pass (the rest is `deferred: scan-limit`).

The pass does not decide when it runs: the caller (a daily routine, or a parent before it launches a run on one issue) runs it. The pass-through hook of a pipeline still only reads the ready label; the provenance is the journal.

## Reserved: cadence contract (not implemented)

A later phase may add an iteration cadence. It is reserved, not built: the `cadence` key is accepted only when empty (any content puts the repo in mode `off`), and the status values `in-review` and `done` are refused. The reserved contract is a `Status` field including `in-review` and `done`, a `Size` field, an empty `Iteration` field and `contract: 1`.

## Integration with lgtmgate: deferred (follow-up)

The pipeline's Sam and Morgan agents file non-blocking findings with a raw `gh issue create --title "tech-debt: ..."`. Routing that through `/backlog:file` is intentionally NOT part of this release: the plugin is not installed yet, and the skills are user-invoked, so an agent cannot call them through the Skill tool. The raw call carries no labels, so the guard above does not block it in the meantime.

## Follow-ups (not in this release)

1. Route the `tech-debt:` issue creation of the pipeline agents through `/backlog:file` once the plugin is published and an agent-callable path is decided.
2. Triage apply (label edits from `/backlog:triage` proposals) behind `write-supervised`, journaled. The catch-up write path shipped in 0.3.0 and the single-issue `set` in 0.4.0; triage still has none.
3. Optional hardening of promotion, not built: an author allow-list (the issue author must be listed). The per-day promotion cap shipped with `promote-pass`.

## Development

```bash
python3 -B -m unittest discover -s plugins/backlog/tests
```

Offline: a fake `gh` shim records every invocation and no test touches the network or a real repo. `bash tests/templates/test-canonical-guards.sh` runs this suite as its `backlog-suite` invariant.
