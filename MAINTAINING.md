# Maintaining lgtmgate

This file is for whoever maintains this plugin: the release/rollback runbook, the dev loop, and
the trust model of the delivery channel it ships through. Linked from `README.md`.

## 1. Dev loop (`--plugin-dir`)

Edit `workflows/deliver-pipeline.js` (or any component) in a worktree, never on `main` directly.
Create that worktree with `claude -w issue-<N>` from the main checkout (WorktreeCreate hook, `hooks/worktree-create.sh`; never from a linked worktree); for the case without the hook, see `docs/consumer-reference.md, Run reasons, worktree-git-dir-not-writable`.
Local pre-check: `git config core.hooksPath .githooks` runs `tests/templates/test-canonical-guards.sh`
on every commit (a local pre-check only — see §5 Enforcement below for why it is not the real
gate).

Run the edited pipeline without publishing anything, via `--plugin-dir`:

```bash
printf '%s' '<prompt>' | claude --print --model claude-sonnet-5 --plugin-dir <WT> --allowed-tools Workflow
```

The prompt MUST arrive on stdin — a trailing prompt arg after `--allowed-tools` errors *"Input
must be provided"*. Never publish to test: run the
`--plugin-dir` invocation and inspect its own output.

**`--plugin-dir` collision datum (P3, this session).** A `--plugin-dir` tree *contributes*
components under a colliding namespace — proven live: a throwaway plugin named `lgtmgate`
under `--plugin-dir` DID surface its own `workflows/collision-probe.js` under the
`lgtmgate:` namespace. **Precedence when the SAME namespaced name exists in BOTH the dev
tree and the installed cache is NOT proven** — contribution proven, precedence not proven. This is
unambiguous only until human-gate item 18 (below) publishes 0.8.0. From that day the installed
cache also ships `lgtmgate:deliver-pipeline`, so this is a **mandatory disambiguation
procedure, not a caveat**:

1. Before trusting ANY `--plugin-dir` dev run, set a dev-only version in the worktree — **both**
   `BUILD.version` in `workflows/deliver-pipeline.js` **and** `.claude-plugin/plugin.json`'s
   `version` — to the same value, e.g. `1.0.1-dev` (this keeps `test-canonical-guards.sh`'s
   `stamp-parity` invariant green while making the run's origin unambiguous).
2. Run it, then CONFIRM the run's `logs[0]` / `result.buildStamp` (see §9) carries that
   `-dev` string.
3. **A stamp reading the published version (e.g. `lgtmgate@0.8.0` with no `-dev` suffix)
   means the installed cache served the run: the result is VOID.** Discard it and re-check the
   `--plugin-dir` flag actually reached the invocation.

The `-dev` value is never committed — it exists only in the worktree for the duration of the dev
loop. §4 (Release) governs what IS committed.

### Creating the worktree under the tooling sandbox

From Claude Code 2.1.323 the sandbox refuses `git worktree add`, `move` and `remove`, and writes
under `.git/worktrees/`, when the session's starting directory is the repository or one of its linked
worktrees. The remedy is the one in `docs/consumer-reference.md, Run reasons, worktree-git-dir-not-writable`.
The engine reports the case as `worktree-git-dir-not-writable`.

## 2. Names, S2→S4 window

The canonical pipeline component is `lgtmgate:deliver-pipeline` (`workflows/` is a
default-scanned plugin directory). **Always use the namespaced name** — a bare `deliver-pipeline`
can be shadowed by another `--plugin-dir` tree or a different installed plugin of the same
component name.

Until every consumer project migrates (S4), a not-yet-migrated project keeps its own copy at
`.claude/workflows/deliver-pipeline.js`, launched by its explicit `scriptPath`, never by a bare or
namespaced name — see `skills/deliver/SKILL.md` step 1/4 for the resolution logic the Lead runbook
follows.

**Bare-name probe answer, recorded verbatim (this session, `--plugin-dir`, before 0.8.0 was
published) — UNSTABLE across invocations, never a reliable error.** The same headless runner,
invoked with the bare name `"deliver-pipeline"` against this worktree, returned **three different
answers on the same day** depending on invocation context:

1. An isolated `--plugin-dir` capture returned a hard error, the Workflow tool's own message
   verbatim:
   ```json
   {"error": "Workflow \"deliver-pipeline\" not found. Available: deep-research, lgtmgate:deliver-pipeline"}
   ```
2. A re-capture invoked with the CLI's cwd pointed at an **unrelated project's** session
   directory (a mistake made while re-verifying this datum) silently "resolved" — but to a STALE,
   unrelated workflow script cached under that other project's own prior session, not this plugin
   at all: `status: "dry-run-ok"` with `agentCount: 0`, `logs: []`, and **no `buildStamp` field**.
   Wrong, plausible-looking, and not an error — the worse failure mode of the two.
3. A re-capture invoked with the CLI's cwd correctly set to **this worktree** resolved to the
   correct canonical component, `buildStamp` included:
   ```json
   {"logs": ["[pipeline] lgtmgate@0.8.0 cutFrom=c040169 workflow=deliver-pipeline"], "result": {"buildStamp": "[pipeline] lgtmgate@0.8.0 cutFrom=c040169 workflow=deliver-pipeline", "status": "dry-run-ok", "issue": 54, "mode": "semi", "entryStage": "plan"}}
   ```

So the bare name is **not safe to treat as either "always errors" or "always resolves"** — its
resolution depends on invocation state (cwd, concurrent sessions, uncontrolled ambient caches) that
a caller does not fully control. This raises "always use the namespaced name" (above) from a
convenience to a correctness requirement: whichever behavior you observe locally is not a promise
about the next invocation, and answer (2) shows the failure can be **silent and wrong**, not just a
loud "not found".

## 3. Enabling the plugin

This repo's own `.claude/settings.json` registers the `zigzag-plugins` catalog
(`extraKnownMarketplaces`) but does **NOT** ship `enabledPlugins`. This plugin declares
`"hooks": "./hooks/plugin-hooks.json"` — a SessionStart hook (`python3 inject_stub.py`), two
PreToolUse Bash hooks, a SubagentStop hook, and a Stop hook. Per the docs, a marketplace declared
in a repo's shared settings is registered "once they trust the project folder, with no separate
prompt" — trusting a folder must never, by itself, cause code to be fetched from GitHub and
executed on every session start and before every Bash call. Enabling is therefore an explicit,
per-user gesture, never implied by folder trust. Folder trust registers the declaration only, not
the catalog: on a fresh machine, pull the catalog once before installing, or `install` fails with
`Plugin "lgtmgate" not found in marketplace "zigzag-plugins"`:

```bash
claude plugin marketplace update zigzag-plugins
claude plugin install lgtmgate@zigzag-plugins
```

## 4. Release

Bump `.claude-plugin/plugin.json`'s `version` **and** `BUILD.version` in
`workflows/deliver-pipeline.js` together; set `BUILD.cutFrom` to the short SHA the artifact's
content was **cut FROM** — the base commit it was derived from (a commit cannot carry its own SHA
— `cutFrom` is CONTEXT, not the identity key, and it is deliberately **unguarded**,
release-checklist-only; `version` is the guarded identity key). This is a **different** value from
the SHA the artifact is **published AT** — the catalog pin (`.claude-plugin/marketplace.json`
`source.sha`), moved by the human's own publish commit below; the two frequently diverge (0.8.0's
`cutFrom` is `c040169`, its catalog pin moved to `f59e4e0`). `version` is declared rather than omitted, against the docs' own named idiom for an
"internal or actively developed plugin" (which would resolve to the source's commit SHA and
auto-deliver every commit on the pinned SHA), for two reasons: `version` is the stamp's
human-legible identity key (a 40-char SHA is not), and it gives the installed cache a legible
`lgtmgate/<version>` path — what human-gate item 18 below inspects.

**An unbumped release delivers nothing at all** — a github-source plugin only updates a
consumer's cache when the manifest version differs from what they already have.
The bump is NOT part of a PR (#74): `scripts/lead-merge.sh` bumps the version (`plugin.json` + `BUILD`) at merge time: patch+1, or the prerelease counter+1 for `X.Y.Z-beta.N` (a branch already above main through a `chore: bump X (lead-merge)` commit is merged as is); the guards only check the floor (branch >= origin/main, semver precedence, prerelease included) and stamp parity. It never sets a version by itself: a first stable version (1.0.0) or the start of a new prerelease line (for example 1.1.0-beta.1) is set by a dedicated release commit that changes only `plugin.json` `version` and `BUILD.version`. After the first stable release, `main` is moved to the next prerelease line (1.1.0-beta.1) by a dedicated commit, so that the script continues with beta.2, beta.3 and the beta channel stays distinguishable from the stable one.

**No `CHANGELOG.md` file — the version-bump commit subject IS the changelog** (human decision,
2026-09-15, legacy#86). Every paired bump above ships as its own conventional-commit subject (`fix:`,
`feat:`, `chore(publish):`, ...) referencing the issue/PR it closes, e.g. `fix: test-infra/guards
hygiene — stale counts, bash-3.2 floor, headless log pointer, pr-acceptance doctrine (legacy#157) (legacy#166)`.
`git log --oneline -- .claude-plugin/plugin.json` is the canonical, always-current release history
to consult — no separate file to keep in sync.

**`config.preflight.envNote` is TRUSTED-OPERATOR input, interpolated unescaped into the Nick preflight-fix
prompt and Morgan's regression-guard step as an `ENVIRONMENT HINT` (advisory: no script reads it, and it
never makes a check pass or be skipped, #613)** — same exposure class as `commands.test` / `regressionGuard.baselineCmd` (see
the trust warning in `docs/configuration.md` for the full enumeration). A PR touching only
`pipeline.config.json` is a code-review surface, not inert data.

**Enforcement is mechanical since the public switch (2026-09-29).** `.github/workflows/guards.yml`
runs `tests/templates/test-canonical-guards.sh` and the offline flow suite on every PR to `main`; the
`main-protection` ruleset (§5) requires that `guards` check to report success before a merge is
accepted, and `guards.yml` only triggers on `pull_request` — a commit that never went through a PR
has no status for that context, so a direct push to `main` is rejected too. A reviewed
acceptance-checklist line on every PR that touches the shipped surface stays good practice, but it
is now a second layer on top of the mechanical gate, not the sole enforcement; `.githooks/pre-commit`
(per-clone `core.hooksPath` opt-in) remains a local pre-check one layer below both.
(Pre-2026-09-29, while the repo was private, enforcement here was human-only — branch protection
and rulesets were unavailable on the free private plan; see git history of this section for that
state.)

**Publishing (human decision, 2026-08-23, route confirmed 2026-09-12): merging the publish PR
is the human-only gesture — never an agent, never an unattended runner.** A commit
cannot carry its own SHA, so publishing moves `.claude-plugin/marketplace.json`'s `lgtmgate`
entry's `source.sha` forward to the just-merged release commit via a **separate, one-line PR**,
never a raw push to `main`:
1. Prepare the one-line `source.sha` bump on a branch and push **the branch**, not `main`.
2. Open a PR.
3. The human merges it — clicking Merge on GitHub, or running `gh pr merge <N> --squash` himself
   from an interactive session. This is the confirmation point; the squash-merge commit this
   produces on `main` IS the publish commit, there is no separate manual commit step beyond it.

A raw `git push origin main` for this gesture is refused by the Claude Code auto-mode classifier
(confirmed from both the main checkout and a throwaway worktree, `dangerouslyDisableSandbox:true`
in both — ruling out a sandbox-filesystem cause) on top of `.claude/settings.json`'s own
`git push origin main` deny rule — so the branch+PR route is the only working one, for the human's
own session as much as any agent's.

**Non-goal:** an agent must never run `gh pr merge` on this publish PR itself — barred by this
repo's own `.claude/rules/pr-acceptance.md` "Autonomie en session non supervisee" hard rule
("jamais un `gh pr merge` direct par un agent"). Whether an agent should ever be allowed to run
`gh pr merge` on this repo's own publish PR, once the human is comfortable with the pattern, is a
distinct, not-yet-decided policy change — tracked separately at issue legacy#140, not documented as
canonical here.

**Never rely on background auto-update — always run the explicit sequence.** Timing of a
background marketplace refresh isn't guaranteed (it used to be explicitly unreliable while this
marketplace was private, pre-2026-09-29 — see §5). Every release and every rollback is therefore
always the same explicit three-step sequence, never a wait-and-see:

```bash
claude plugin marketplace update zigzag-plugins
claude plugin update lgtmgate
# restart Claude Code — required to apply
```
Followed by a **mandatory stamp verification** (§9) — do not consider a release or a rollback
landed until the installed cache's `buildStamp` / `installPath` actually shows the intended
version.

**GitHub Release (human-only, last step of the publish sequence).** Once the stable pin points at
the release commit and the stamp is verified, the maintainer creates the Release by hand — never an
agent:
`gh release create v<version> --target <release commit> --title "lgtmgate <version>" --notes-file <notes>`.
The tag is the exact `plugin.json` `version` at the release commit (the `v1.2.0` release is the
live example). The hand-written notes name what changed for a user and the PRs. The Release page is
the changelog users read, and no `CHANGELOG.md` is added. A Release makes the SHA of an old version
easy to find, but not installable: there is no `--version` pin (§7).

## 5. Trust root

**Updated 2026-09-30 — the repo went public on 2026-09-29 (open-source cutover, legacy#253/#283);
the analysis below replaces the pre-flip state.** `Zigzag968/claude-code-lgtmgate` is now public
(`private: false`), and a `main-protection` ruleset is active:
`gh api repos/Zigzag968/claude-code-lgtmgate/rulesets` lists it — `deletion` and `non_fast_forward`
denied, `required_status_checks` on context `guards`, enforcement `active`. **`bypass_actors` is
empty and `current_user_can_bypass` is `"never"`** — as of this writing, not even the repo owner
can override a red or missing `guards` check on a merge to `main`; treat that as a deliberate,
un-relaxed default until a human decides otherwise (no emergency bypass path exists today).

The trust root is therefore now **two layers**: (1) push access to `main` — still gated, since
`guards.yml` only runs on `pull_request`, so a commit with no PR behind it has no status to satisfy
the required check and a direct push is rejected; and (2) the `guards` check itself passing on the
merged SHA. The `sha` pin on the marketplace entry (§4) remains a **separate, additional** release
gate on top of both — it stops any merged-but-not-yet-released commit from being auto-delivered,
and keeps "which commit is live" an explicit, reviewable value. The marketplace **catalog** that
carries the pin is still fetched from the mutable `ref: main` (git-based marketplace sources
support `ref`, not `sha`), so one push to `main` still moves the catalog and the pin together in
one gesture — that part of the analysis is unchanged by going public.

The mitigations from the pre-flip era stay in place unchanged: (1) the publish commit is a
human-only interactive gesture (§4), never automatable, and (2) this repo's `.claude/settings.json`
denies any agent session from pushing to `main` outright. Both are now redundant with the ruleset
for the "no unreviewed commit reaches `main`" property, but neither has been removed — belt and
suspenders, not yet reassessed for whether one layer could safely be dropped.

## 6. Post-merge ordering (hard)

After this slice (S2) merges, **publish + update + restart is the FIRST thing done**, before any
further slice (S3a–S5) is launched — those later slices are themselves run BY this pipeline, so
the pipeline must be live on the artifact they touch. Until publish happens, run the pipeline via:

```
Workflow({ scriptPath: '<repo>/workflows/deliver-pipeline.js', args: {...} })
```

**This is also the rollback runbook's end state** (§7) — after any rollback, the repo returns to
exactly this same "publish + update + restart is the first thing done" state, and the same
`scriptPath` interim path applies until the pin is moved forward again.

## 7. Rollback

No `--version` pin exists on install, and there is no downgrade-on-install
(anthropics/claude-code#62446, anthropics/claude-code#33302) — a rollback is always: move the `lgtmgate` entry's
`source.sha` on `main` back to the target commit, push (human-only, §4), then:

```bash
claude plugin marketplace update zigzag-plugins
claude plugin update lgtmgate
# restart — required to apply
```

**Hard warning: any SHA before this slice (S2) has no `workflows/` directory at all.** Pinning
there does not restore an "older pipeline" — it removes the component ENTIRELY. Harmless pre-S4
while every consumer still carries its own `.claude/workflows/deliver-pipeline.js` copy; a dead
plugin pipeline everywhere once S4 retires those copies. Valid rollback targets are therefore
always **>= the S2 merge commit**.

Because this repo ships no `enabledPlugins` (§3), the auto-updating population during a rollback
window is bounded to the human's own machines that have explicitly installed the plugin — a
known, owned window, not the open internet. Move the pin forward again immediately after any
rehearsal; do not leave it pointed backward.

## 8. Emergency override

If the marketplace pin is stuck, broken, or you need to run a patched copy that has not been
published: `Workflow({ scriptPath: '<abs path to a locally patched copy>' })`, and for the flow
suite, `args.fpScriptPath` pointing at the same patched copy. Never re-add a tracked
`.claude/workflows/deliver-pipeline.js` copy to this repo as a workaround — that is exactly the
drift class this slice retired.

## 9. Which artifact served a run (forensics)

To find out which artifact actually served a given run:

- **`logs[0]`** of a headless run's `output_file` (see `scripts/run-workflow-headless.sh`), or
- **`buildStamp`** on any recorded return (every terminal return of the pipeline carries it — see
  the `finish()` wrapper at the top of `workflows/deliver-pipeline.js`).

`version` is the identity key (guarded by `tests/templates/test-canonical-guards.sh`'s `stamp-parity`
invariant); `cutFrom` is context and does **not** contain the artifact — to fetch what actually
served a run, check out the release commit whose `.claude-plugin/plugin.json` version equals the
stamp's `version`.

**`installed_plugins.json`'s `gitCommitSha` is written at first install and is NOT refreshed on
update.** Observed this session: `installPath .../lgtmgate/0.7.1`, `lastUpdated
2026-08-20`, `gitCommitSha 2644c16` — a 2026-06-11 *"bump 0.1.1"* commit, four releases stale.
Never read `gitCommitSha` as "what's currently live" — read the `installPath` version segment and
cross-check the `buildStamp` from an actual run instead.

## 10. The backlog plugin

`plugins/backlog/` is a **second, independent plugin** of this marketplace (`backlog`, issue legacy#218).
The repo root stays the `lgtmgate` plugin root, so `backlog` lives in
a subdirectory and is delivered through a path-scoped catalog source
(`source: git-subdir`, `path: plugins/backlog`) instead of the root. It is inert unless a repo has
`.claude/backlog.yml` (see `plugins/backlog/README.md`), and it has NO effect on the S2→S4 window
(§2): it adds no workflow, agent or command, and the `lgtmgate` catalog pin is untouched.

**Independent version.** `plugins/backlog/.claude-plugin/plugin.json` carries its own `version`
(starts at `0.1.0`). The retired invariant 1 (#74) used to exclude `plugins/backlog/`
by name; invariant 16 (`backlog-bump-required`) applies
the same "unbumped release delivers nothing" rule to that manifest, with `tests/` and `README.md`
exempt. Invariant 17 (`backlog-marketplace-pin`) validates the catalog entry and invariant 18
(`backlog-suite`) runs the plugin's offline unittest suite. Changing anything under `plugins/backlog/`
other than tests/README therefore needs a `backlog` version bump; it does NOT need an `lgtmgate`
bump. (An `lgtmgate` bump is done by `scripts/lead-merge.sh` at merge time, never in the PR.)

**The placeholder pin, and why it fails closed.** The `backlog` catalog entry ships with
`source.sha` set to the `lgtmgate` entry's current pin: a real, resolvable commit that has NO
`plugins/backlog/` directory. Until the human publishes, an install therefore fails instead of
silently tracking `main` (a `git-subdir` source without `sha` would follow `ref: main`, unpinned; per
the marketplace docs, when both `ref` and `sha` are set the `sha` is the effective pin). A relative
`./plugins/backlog` source is not used either: it has no per-plugin pin.

**Publication and install are the human's gestures, never an agent's** — same rule as §4. Order:

1. Merge the PR that adds `plugins/backlog/` (the human, per the acceptance checklist).
2. Prepare a **one-line PR** that moves the `backlog` entry's `source.sha` to the merge commit of
   step 1 (branch + PR, never a raw push to `main`, §4) and merge it. That merge is the publish.
3. Install ONCE, at user scope, then restart Claude Code:
   ```bash
   claude plugin marketplace update zigzag-plugins
   claude plugin install backlog@zigzag-plugins --scope user
   ```
4. Verify the `installPath` in `installed_plugins.json` ends with `/backlog/0.1.0` (never trust
   `gitCommitSha`, §9). A repo then opts in by adding `.claude/backlog.yml`; without it the plugin
   does nothing there.

There is no per-repo copy, no `enabledPlugins` and no repo-level install anywhere (§3: enabling is an
explicit per-user gesture). **Rollback** is the §7 logic for this entry: move the `backlog` entry's
`source.sha` back to the previous release commit (human-only), then run the same marketplace update
and restart; a target commit before the merge of step 1 has no `plugins/backlog/`, which uninstalls it.

**Caveats to settle at install time (only the human can observe them).** `git-subdir` is a newer
marketplace source type: an older Claude Code client that does not know it rejects the whole catalog
(anthropics/claude-code#35805), `lgtmgate` included, so update the client first. The repo is now
public (§5), so the clone no longer needs the user's git credentials.

## 11. Public-switch checklist (closed 2026-09-30 — repo went public 2026-09-29)

The repo was made public as part of the open-source cutover (legacy#253/#283). Disposition of the
three items this section used to defer:

- (a) `README.md`'s "This repo's own marketplace is **private**..." line — corrected in the same
  change that closed this checklist: the marketplace is public now, so the
  "auto-updates may fail intermittently" caveat (which applies to *private* marketplaces per the
  docs) no longer holds; the explicit three-command update-and-restart sequence (§4) is still
  recommended practice regardless, just no longer load-bearing for that specific reason.
- (b) `## 5. Trust root` above — rewritten 2026-09-30 to describe the post-flip state: ruleset
  active, `guards` a required check, zero bypass actors.
- (c) The switch itself is done; anything still open under legacy#253's open-source epic is tracked
  there, not here.

## 12. Release channels: stable and beta

Claude Code has no release-channel concept: one marketplace serves one version of each plugin.
Two marketplaces in this repo therefore serve two channels of the same plugin:

| Channel | File | Source | Who | Moves when |
|---|---|---|---|---|
| stable | `.claude-plugin/marketplace.json` (`zigzag-plugins`) | `github` + pinned `sha` | real consumer repos, user scope | the one-line "move the pin" PR (§4) after a canary run, + tag |
| beta | `.claude-plugin/marketplace-beta.json` (`zigzag-plugins-beta`) | declared as a `url` source (raw file on `main`); entries `github` + `ref: main`, no `sha` | the `lgtmgate-canary` repo and this repo, **local scope** | every merge on `main` (the version bump makes `plugin update` pick it up) |

Declare the beta marketplace with a `url` source pointing at the raw `marketplace-beta.json`, never
with `github` + `path`: observed on 2026-09-30, a `github` source with a custom `path` is registered
but its catalog is read from the default `marketplace.json`, so `lgtmgate@zigzag-plugins-beta`
installs the stable, `sha`-pinned version.

Hard rule: **one `lgtmgate` manifest active per repo**. Two enabled plugins with the same manifest
name shadow each other silently (anthropics/claude-code#45266) and their hooks fire twice; enabling
both channels at the same scope raises no warning in Claude Code (checked on the canary); `scripts/plugin-versions.sh` reports it as `CONFLICT`.
The same marketplace name must carry one source across user, project and local settings; a difference is reported as `MARKETPLACE-CONFLICT`.

After 1.0.0 is published, a dedicated commit moves `main` to 1.1.0-beta.1 so the beta channel stays distinguishable from stable.

Switch a repo to beta (per machine, never committed — `.claude/settings.local.json` is gitignored):

```bash
claude plugin marketplace add https://raw.githubusercontent.com/Zigzag968/claude-code-lgtmgate/main/.claude-plugin/marketplace-beta.json --scope local
claude plugin install lgtmgate@zigzag-plugins-beta --scope local
claude plugin disable lgtmgate@zigzag-plugins --scope local   # only if stable is enabled at user scope
```
then `/reload-plugins`. Back to stable: `enable` stable / `disable` beta at local scope.
Pick up a new beta: `claude plugin marketplace update zigzag-plugins-beta && claude plugin update lgtmgate@zigzag-plugins-beta`, restart, check the `buildStamp` (§9).
If `update` answers "already at the latest version" while `main` moved, uninstall then install the beta
at local scope (anthropics/claude-code#36317).

Migration from the pre-rename plugin name: `marketplace.json` carries `renames: { "agent-pipeline": "lgtmgate" }`;
on a machine still enabling `agent-pipeline@zigzag-plugins`, run `claude plugin marketplace update zigzag-plugins`
then `claude plugin install lgtmgate@zigzag-plugins`.

## 13. Troubleshooting: auto-mode classifier refusing backlog set --apply

- Symptom: `backlog_cli.py set --apply` is refused with a generic "judged this action dangerous" reason, no named category.
- Cause: the platform auto-mode classifier. External to this repo and to the plugin; NOT a code bug.
- Behaviour is INTERMITTENT: observed refused once, then accepted on the first human-approved retry with an identical command; a parallel session resolved it in 2-3 attempts.
- Handling: retry at most 2-3 times, never in a loop; explicit user approval on each attempt beyond the first.
- Not to be confused with deterministic refusals: the `apply_prompt: ask` rule of the backlog plugin (default `none`) and the namespace-touch guard. Those refuse every time, with a named reason.
- Not to be confused with sandbox write-scope failures (the audit log lives outside the repo): those name a denied path.
- `apply_prompt: ask` with no human present is documented as undefined in `plugins/backlog/README.md`.
- No code change: nothing to fix in the plugin; the refusal is reproduced or dismissed by retrying under approval.

## 14. Release freeze and defects found by consumers

- A release candidate is frozen: from the candidate tag to the release, only fixes enter; no feature, no refactor.
- The label `found-by:consumer` marks an issue that reports a defect a consumer met (a consumer repository, its session or its canary run), whatever its `type:` label. It is put by hand, through REST: `gh api -X POST repos/{owner}/{repo}/issues/<n>/labels -f 'labels[]=found-by:consumer'`.
- `bash scripts/consumer-defects.sh` counts them per release (read-only, REST only): one line per window between two tags with the issues created, still open and the date of the last one, then `[consumer-defects] total=<n> open=<k> last=<date>`; exit 2 when the listing cannot be read.
- Release criterion: zero new `found-by:consumer` issue created during the freeze window, that is, once the candidate is tagged (`v<x.y.z>-rc.<n>`), the `unreleased` window of the script has `created=0` when the candidate is promoted. A new one reopens the freeze after its fix.

- Any real end-to-end trial that needs artificial issues or data runs on the `lgtmgate-canary` repository, never on the plugin repository.

### Counter-tests and the real trial rule

- Every test launcher (`test-*.sh|cjs|js`) has a row in `tests/counter-tests.tsv` (`launcher`, `subject`, optional `runner`). `node scripts/lib/counter-tests.cjs run` replaces the subject by a stub that records a hit and exits 97, in a scratch copy: the launcher must run the subject and exit non-zero. A launcher that stays green with its subject broken is vacuous: fix its subject or the suite. `node scripts/lib/counter-tests.cjs check` (and `GUARDS_ONLY=counter-tests`) refuses a launcher without a row. A launcher that cannot be broken from one subject takes `-` as subject and `DEBT(#N): <reason>` as third column.
- The persona rule that a slice touching replay or a hook carries one real-environment trial lives in `agents/sam.md` (guard `slice-trial`).

### Canary re-initialised from scratch before every release candidate

- Before every release candidate, the canary repository is re-initialised from scratch (Scenario B below): a fresh clone at the scenario B folder, no copy of the previous config, `/lgtmgate:init` run in it (commands: `docs/canary-kit.md`).
- Scenario A (update): runs in the canary checkout the maintainer opened once, never a fresh clone; an existing committed configuration and a newly installed plugin version. After the plugin update, check the loaded version with `scripts/plugin-versions.sh` and start a new session; on a `LOADED-ROOT` or `LOADED-CACHE` line, run the printed update in the root checkout, restart, then recheck.
- Scenario B (fresh install): runs in a dedicated folder already trusted, emptied and cloned again at the same path for each release; no configuration; the committed configuration is deleted before `/lgtmgate:init`. A then B are run in that order, without asking which one a consumer is in.
- Trust gesture: a human accepts the `Workspace not trusted` prompt once for a never-opened folder; a fresh clone anywhere else than the two fixed locations needs it (see `docs/canary-kit.md`).
- Findings of the 1.6.0-beta.9 canary: scenario B ran on a branch with the base overridden; the stable plugin is disabled at the local scope before `/lgtmgate:init`; the friction `1 userConfig option not yet set` appears during init. Init answers: `docs/canary-kit.md`.
- It is then given one path-scoped rule file through a lane (`sam.<lane>.md` with `lane:` and `paths:`) and one listed context file.
- First proof of the candidate: `scripts/template-drift.cjs`, `scripts/config-check.cjs` and `scripts/runtime/agent-context.cjs` are run against it; their outputs are posted before the canary run. The canary run itself follows.
- Cost, stated: one more canary run per candidate and per scenario. It is the price of the criterion: a canary that passes as `ready` with a hand-kept config says nothing about a consumer that installs from scratch or upgrades.
- Second consumer: the criterion also needs a complete delivery by two consumers of different stacks, without a gesture from the Lead of this repository.

### Review attestation canary

- Run before the stable pin moves (tracked by #639), by an agent, after the owner's authorization (the human-gate box ac:38 of the PR of #631): in the canary repository with the branch's plugin loaded, one throwaway review round whose issue states three checks (one passing, one failing, one of the git kind).
- Then read the record. One JSON line per window; done when `morganOnly`, `hasSuccess` and `hasFailure` are true and `distinctKeys` is at least 3. Run it from a script file (a shell may error on an unmatched glob):
  `jq -s -c 'group_by(.nonce) | .[] | {nonce: .[0].nonce, entries: length, distinctKeys: (map(.key) | unique | length), agentTypes: (map(.agent_type) | unique), morganOnly: all(.[]; .agent_type | ascii_downcase | . == "lgtmgate:morgan"), hasSuccess: any(.[]; .event == "post" and .exit == 0), hasFailure: any(.[]; .event == "failure" and .exit != 0)}' "${CLAUDE_CODE_PLUGIN_CACHE_DIR:-$HOME/.claude/plugins}"/data/lgtmgate-*/review-attest-*.jsonl`
- The agent also reports, without a gate: the `reviewKeys` of the window-end probe, the `forgeable` value of the window-start probe against the sandbox state of the run (a window-start sample), the absence of a "failed to initialize" sandbox message, and whether a box line run in the background or moved there at its timeout left an entry (the moved case is DEBT(#640)).
- Records older than 30 days are pruned by the hook at each append (#635): a window older than that no longer satisfies the command; the canary round reads only fresh files.
