---
name: init
description: Bootstrap the lgtmgate in this project — copy templates, generate pipeline.config.json, wire GH + settings.
argument-hint: "[--answers <file>]"
allowed-tools: Bash, Read, Write, Edit, AskUserQuestion
---

# /lgtmgate:init — Runbook (Lead)

You are the **Lead**. You install the `lgtmgate` pipeline in the current project. Goal: a ready-to-use `.claude/` and a valid `.claude/pipeline.config.json`, without hardcoding anything stack-specific into the plugin.

Work from the project root (`${CLAUDE_PROJECT_DIR}`). The plugin lives under `${CLAUDE_PLUGIN_ROOT}`. **Bash: absolute path, 1 command/call, no `cd`/`&&`/`|`.**

## 0. Pre-check
- `command -v gh` — confirm the `gh` CLI is installed. Missing -> stop, ask to install it from https://cli.github.com/.
- `gh api user --jq .login` — the check that decides authentication: exit 0 = authenticated, the active account works; non-zero -> stop, ask for `gh auth login --scopes "repo,project"`. The exit code of `gh auth status` is not the decider: it exits 1 when ANY listed account is invalid (a stale keyring account next to a working token account). Read the scopes from the `Active account: true` entry only.
- `command -v jq` — confirm the `jq` CLI is installed (required by hooks/block-merge-unchecked.sh and hooks/deny-destructive-git.sh, which fail closed without it). Missing -> stop, ask to install it from https://jqlang.github.io/jq/.
- `claude --version` — confirm Claude Code is 2.1.294 or later, the version this repository's tests and devcontainer pin (every run is a `Workflow`, which needs a paid plan with dynamic workflows on). Older -> stop, say it is older than the minimum 2.1.294, ask to update Claude Code.
- `git rev-parse --show-toplevel` — confirm we're in a git repo. If not, stop and ask.
- If `.claude/pipeline.config.json` already exists → **AskUserQuestion 3-way**: (a) **complete** — only reinstall the missing machinery artifacts (workflows/rules/scripts), validate the existing config against the template schema, **without overwriting it** (recommended default if the existing config is valid); (b) **re-init** — regenerate everything, overwrites the config; (c) **abort**. (friction F1)
  - With `complete`, a config that lacks `replayPrepare` or `testPaths` gets the absent key only: propose the value as in section 2, add it with Edit on confirmation, never change a present key.
  - Note (legacy#73): `complete` NEVER refreshes a file that's already present (e.g. `.claude/scripts/blocked-by-check.sh`) even if its template has been hardened since the initial provisioning. After every `claude plugin update lgtmgate`, run `node ${CLAUDE_PLUGIN_ROOT}/scripts/template-drift.cjs --root "${CLAUDE_PROJECT_DIR}"`: it lists each copy that differs from the current template with the `diff` command to run. Propagate by hand what you want to keep in sync; a deliberate customisation stays. The three direction docs of section 2ter (`VISION.md`, `ARCHITECTURE.md`, `docs/codemap.md`) are also kept when present.

## 0bis. With `--answers <file>`
No AskUserQuestion at all. In this order:

1. Run the prerequisite checks of section 0, not its 3-way question.
2. Run `node ${CLAUDE_PLUGIN_ROOT}/scripts/runtime/init-specifics.cjs --root "${CLAUDE_PROJECT_DIR}" --propose --plugin-version <version of ${CLAUDE_PLUGIN_ROOT}/.claude-plugin/plugin.json>` and show it, then run without waiting `node ${CLAUDE_PLUGIN_ROOT}/scripts/runtime/init-specifics.cjs --root "${CLAUDE_PROJECT_DIR}" --answers <file> --full`. On exit 2 print the refusal and stop. It writes the config from the file and does the create-if-absent and append-only writes the file asks for (keys and refusals: `docs/consumer-reference.md`, entry "Init answers file").
3. Run section 1 with the `complete` rule (a present file is kept) and section 3bis as written: both are unprompted steps of every init, and 3bis keeps the fast launches by reference (#520).
4. Print the JSON line of step 2, then, without running them: the commit and push commands of section 2quater (add `.gitignore` when 3bis wrote it, and the other paths of `written`), the reminders of sections 4 and 5 (the permission rule of section 4 included), `replayPrepare` when the config holds no value for it, and, when a config existed before, that re-init is by hand. End here: sections 1 to 6 below are the interactive run.

## 1. Copy the templates
Create the target folder if missing (`.claude/scripts`), then copy:

- `${CLAUDE_PLUGIN_ROOT}/templates/blocked-by-check.sh`      → `.claude/scripts/blocked-by-check.sh`

The copy replaces an existing `.claude/scripts/blocked-by-check.sh` that differs from the template, in every mode except `complete` (which keeps present files). A deliberate local customisation is saved aside first (`diff` against the template).

Then: `chmod +x .claude/scripts/blocked-by-check.sh`.

Init no longer copies the acceptance rule, the flow suite or the status helper: the engine and the agents carry them. A project that still holds one of them removes it when `template-drift.cjs` prints an `obsolete:` line.

`blocked-by-check.sh` is not required — a project with no cross-repo dependency works fine without it, this copy is just an optional install slot.

Provisioning needs no copy: when the Lead passes the plugin root, as `/lgtmgate:deliver` always does, the engine runs `${CLAUDE_PLUGIN_ROOT}/templates/provision-worktree.sh`. A project that runs a copied workflow without a plugin root (the workflow copied into the project with `config.probeRunPath`, or the headless runner) still needs the copy, and init does not install it for that case: copy `${CLAUDE_PLUGIN_ROOT}/templates/provision-worktree.sh` to `scripts/provision-worktree.sh` by hand, `chmod +x` it, commit and push it. Without it such a run with a required `provision.extraLinks` entry stops at provisioning with `PROVISION-NO-SCRIPT` (exit 2), and a run with none is skipped with `PROVISION-SKIPPED-NO-SCRIPT` (exit 0).

(1 `cp` command per file — no compounding.)

Do not stage or commit yet: the commit and push step is section 2quater, after sections 2, 2bis and 2ter have written everything it stages.

## 2. Generate `.claude/pipeline.config.json`
Read the template `${CLAUDE_PLUGIN_ROOT}/templates/pipeline.config.template.json`. Detect what you can, ask for the rest via **AskUserQuestion** (lettered options + tradeoff), then write the final JSON with the Write tool.

### Repo introspection (do this BEFORE filling in — friction F13)
The plugin must integrate with the repo's REAL git-flow, not hardcode defaults. Detect:
- **Default branch**: `gh repo view --json defaultBranchRef -q .defaultBranchRef.name`. If a `develop` branch exists (`git show-ref --verify --quiet refs/remotes/origin/develop`), git-flow is likely → propose `develop` as `baseBranch`, otherwise the default branch.
- **Dominant branch prefix**: `git for-each-ref --format='%(refname:lstrip=3)' refs/remotes/origin` (one command, no pipe), then count the prefix before the first `/` yourself, ignoring `HEAD` → take the most frequent prefix (e.g. `feature` → `branchPrefix: "feature/"`). **Do NOT hardcode `features/`.** If a `.claude/rules/git-workflow.md` rule exists, its conventions take precedence.
- **CI base filters**: for each `.github/workflows/*.yml`, read `on.pull_request.branches`. **If `baseBranch` isn't in there, WARN**: "PRs to `<baseBranch>` will not trigger CI `<workflow>` → either target a covered base, or leave `ciChecks: []` (the ready gate then counts every check the PR head reports, and when it reports none Morgan's own CI report decides)". Fill `ciChecks` with the check-run names of the workflows that DO trigger on the chosen base, exactly as `gh pr checks` prints them (matrix suffix included, e.g. `build (ubuntu-latest)`; a reusable workflow reads `caller / callee`).

Fields to fill in:
- **commands**: `build`, `test`, `format` — the exact command for the stack (e.g. Node: `npm run build` / `npm test` / `npx prettier -w`). Detect via the manifests present (`package.json`, `Cargo.toml`, `*.xcworkspace`, `pyproject.toml`, `Makefile`). If ambiguous → ask.
- **preflight.envSymlink**: the template ships `ignore`; set `required` only when `.env` or `.env.example` exists at the repository root, otherwise leave `ignore`. `required` makes the preflight demand a `.env` link in every issue worktree, so a repository without a `.env` would stop its first run there.
- **Retired key**: a leftover `conventionsRule` in a config is ignored and traced `conventionsRule-ignored:<path>`, the path returned in the run payload as `retiredKeyPath`; when it names a readable rule file, propose adding it to `agentContext["*"]` (flow: #267).
- **baseBranch** / **branchPrefix**: from the introspection above (default branch + dominant prefix). Confirm via AskUserQuestion if ambiguous. **Never hardcode `features/`.** Always write `baseBranch`: when it is absent the engine uses `develop`.
- **worktreeRoot**: root where shared worktrees will be created (e.g. `/Users/you/Worktrees/<repo>` or `../worktrees/<repo>`). Ask if not obvious. **Versioned value = LOGICAL default only** (legacy#61): a machine-specific root goes into `$LGTMGATE_WORKTREE_ROOT` (env) or into `.claude/pipeline.config.local.json` (gitignored, precedence `env > local > versioned`) — add this path to the consuming project's `.gitignore`.
- **ciChecks**: check-run names required green before LGTM, written exactly as `gh pr checks` prints them on a PR of this repo (matrix suffix included, e.g. `["build-and-test", "build (ubuntu-latest)"]`); a configured name GitHub does not report keeps the run from `ready` (the blocker names it). Take them from the workflows that trigger on `baseBranch` (cf introspection). If the chosen base is covered by no workflow → **`ciChecks: []`** (the ready gate counts every check the head reports; with none reported Morgan's own CI report decides, so an absent CI does not block; her prompt then names every check the PR head reports).
- **regressionGuard**: `testGlob` (e.g. `*Tests.swift`, `*.test.ts`, `test_*.py`) + `testFnPattern` (e.g. `func test`, `it(`, `def test_`).
- **replayPrepare**: the command a fresh clone needs before the proofs run, since the replay starts with nothing installed (`npm ci`, `pnpm install --frozen-lockfile`, a venv and `pip install`); `true` when it needs none. Detect it from the lockfile, confirm by AskUserQuestion when unsure. Never leave it empty.
- **testPaths**: the repo's test folders or files (e.g. `["tests"]`), overlaid on the old version so that a `change` box running a new test fails there; `[]` when the tests sit beside the sources.
- **ghProject**: `number`, `id`, the "Pipeline Status" field (`fieldId`) + `statusOptions` (name→optionId map). See §5 if the field doesn't exist. If the project doesn't use a GH Project, leave `ghProject` empty — the workflow degrades gracefully (skips updateStatus).
- **planAudit**: adversarial plan-soundness audit before Dev, default `false`. Enable it explicitly if the project wants this gate.
- **stack**: free-text string describing the target stack, passed to the plan auditor (e.g. `Django 5 / Python 3.12`). Empty → the auditor infers it from the worktree.
- **oneWayDoorPaths**: optional key, deliberately absent from `pipeline.config.template.json` and default `[]` (no path-based stop). Add it only for a repo that declares one-way doors (globs, `dir/` prefixes or exact paths, `!` to exclude): a plan touching one stops at the design step before dev.
- **oneWayDoorKinds**: optional key, deliberately absent from `pipeline.config.template.json` and default `[]` (Sam gets no kind question, no kind stops a run). Add it only for a repo whose own change kinds are one-way doors, among `status`, `agent`, `hook` and `seam`: Sam is asked to announce only the listed kinds, and an announced one stops the run at the design step before dev.
- **engineRepo**: optional key, deliberately absent from `pipeline.config.template.json` and default absent = consumer. Never set it in a consumer repo: `true` marks the repo that IS this plugin and turns on the engine-only rules (Sam's engine layer rule, Nick's R2 fixture item); a consumer gets the neutral plan rule and no R2 item. Consumers never set `r2Scope` either (the R2 scope that goes with `engineRepo`, absent from the template).
- **commitHygiene** / **commentHygiene**: optional keys, deliberately absent from `pipeline.config.template.json` (no automatic generation — enable knowingly). `commitHygiene: { squashBeforeHandoff, maxCommits }` only pays off on a repo whose base merges with merge-commits (otherwise a squash merge already does the job for free). `commentHygiene: true` collapses the review-round history in PR comments — the decision-log compositor landed in this copy (0.8.2) and preserves that history in the PR body, so enabling it stays a conscious decision but is no longer blocked by a lack of replacement mechanism.

Validate the written JSON: `python3 -c "import json; json.load(open('.claude/pipeline.config.json'))"`.

## 2bis. Project specifics (stubs the owner completes)
The agents read the owner's rules from `.claude/lgtmgate/` (config key `projectSpecifics`). Init proposes and creates only the stubs; the owner completes them in their own words.

1. **Detect.** `node ${CLAUDE_PLUGIN_ROOT}/scripts/runtime/init-specifics.cjs --root "${CLAUDE_PROJECT_DIR}" --detect` prints JSON: the stacks (manifests), the signals and CI workflows, `.claude/rules/*` with or without `paths:`, `AGENTS.md`, `.mcp.json`, the project agents, and an existing `.claude/lgtmgate/` (`existing`, each stub `pristine` or not).
2. **Ask (AskUserQuestion, a recommendation each, only what cannot be detected).** Name each question with these exact phrases:
   - `docs/issues language`
   - `test policy`
   - `forbidden actions`
   - `tools/CLI allowed`, per role
   - `rules to target`, per role: the answer goes to `agentContext` (`"*"` or a role)
   - `branch protection`: see (7)
   There is no `oneWayDoorPaths` question (documented option only). Lanes are a separate, optional step (8).
   **With `--answers <file>`** this step is not reached: section 0bis runs init without a question.
   **Without the argument** interactive mode is unchanged, except for the write: put the collected answers in a temporary answers file under `$TMPDIR` (same shape) and apply it with that same command instead of an Edit in (4). `rules to target` also goes to `agentContext` by Edit, as before.
3. **Proposal before any write.** `node ${CLAUDE_PLUGIN_ROOT}/scripts/runtime/init-specifics.cjs --root "${CLAUDE_PROJECT_DIR}" --propose --plugin-version <version of ${CLAUDE_PLUGIN_ROOT}/.claude-plugin/plugin.json>` prints what would be created or kept and which config keys would be set. It also runs the assembler's content screen on the rule files and the owner-edited specifics it lists and prints each refusal as `<path>: <rule> at line N` (a line starting with `@` is accepted only inside a closed fenced code block, every other refusal applies everywhere). Show it, tell the owner to fix any refusal first, and wait for the owner's confirmation.
4. **Write.** `node ${CLAUDE_PLUGIN_ROOT}/scripts/runtime/init-specifics.cjs --root "${CLAUDE_PROJECT_DIR}"` creates only the missing stubs and never touches an existing path. The six answers of (2) are written by `--answers` (script, pristine stubs only; a kept file is listed in its output). Anything else the owner adds, in the owner's words, goes with Edit ONLY into a stub that `--detect` reports `pristine: true`. For any other existing file, print the proposed diff and write nothing: the file is project-owned, never overwrite (P-04).
5. **Config keys (script, only when absent or empty).** Right after the config is written in section 2, run `node ${CLAUDE_PLUGIN_ROOT}/scripts/runtime/init-specifics.cjs --root "${CLAUDE_PROJECT_DIR}" --config --plugin-version <version of .claude-plugin/plugin.json>`: it sets `projectSpecifics: ".claude/lgtmgate"` and `minPluginVersion` (together, because an older engine ignores the key), never overwrites or lowers a present value, and prints `{"set":[...],"kept":[...]}`. `agentContext` entries stay an Edit: added, never removed. Validate the JSON afterwards.
6. **Never copy** a file of `${CLAUDE_PLUGIN_ROOT}/templates/` under `.claude/lgtmgate/` (a copy drifts from the plugin).
7. **Security.** The pipeline needs branch protection on `<baseBranch>` plus required CI (threats: a reviewer ticking everything, an agent pushing to the base or disabling a hook, one shared `gh` identity so a forged review marker is indistinguishable). Ask the branch protection question, then verify with `gh api repos/{o}/{r}/branches/<base>/protection` (REST): 200 with required status checks = ok; 404 = warn and record the need in `.claude/lgtmgate/morgan.md` (the reviewer stub that carries the `branch protection` question), written with Edit only when that stub is `pristine: true`, otherwise print the proposed text and write nothing; 403 plan limit = report "cannot verify", never block.
8. **Lanes (optional).** A lane gives a role extra rules and a persona for one part of the repo: files named `<role>.<lane>.md` (`sam.ios.md`, `nick.web.md`), a lane being declared by `lane: <lane>` in the file's frontmatter.
   - Offer it only when `--detect` reports `laneCandidates` with at least 2 entries (distinct stacks), never from the count of project agents. If the owner names an agent they already have (for example an iOS persona), say what it means: without lanes, every file is injected at every run; with lanes, an iOS-only issue receives only the iOS files.
   - AskUserQuestion with a recommendation each: the lane names (`[a-z0-9-]`, 24 characters at most, one per stack), the `paths` globs of each lane (written as `paths: ["glob", "glob"]` or as a block list of strings, at most 8 entries of 80 characters), a `hint` (120 characters at most), an optional `persona` (a single name, unique in the folder, never a role name).
   - Show `--propose --lanes a,b` and wait for the owner's confirmation, then run `node ${CLAUDE_PLUGIN_ROOT}/scripts/runtime/init-specifics.cjs --root "${CLAUDE_PROJECT_DIR}" --lanes a,b`: only the missing lane files are created, an existing path is kept. A bare name (`a`) writes the three roles (sam, nick, morgan); `lane:role` writes that role only, e.g. `--lanes src:sam,web:nick` writes `sam.src.md` and `nick.web.md`.
   - Write the answers (persona, paths and hint in the frontmatter, the owner's rules in the body, for example the iOS persona's rules moved into `sam.ios.md`) with Edit ONLY into a lane file that `--detect` lists in `laneFiles` with `pristine: true`; any other lane file is project-owned: print the proposed diff and write nothing.
   - A lane file with no text once its comments are stripped adds nothing: the SessionStart hook says so until the owner completes it. Commit and push the lane files to the base branch (specifics are read from `origin/<base>`).

## 2ter. Direction docs (optional scaffold)
The agents read the owner's direction from `VISION.md` and `ARCHITECTURE.md` at the project root, plus an optional `docs/codemap.md`. For each of `VISION.md`, `ARCHITECTURE.md` and `docs/codemap.md` at the project root, if the file is absent: AskUserQuestion (recommendation: yes), then `cp` `${CLAUDE_PLUGIN_ROOT}/templates/<name>.template.md` to it, with `<name>` in `vision`, `architecture`, `codemap` (1 `cp` per file; `mkdir docs` first when needed). The templates are comment-guided slots the owner fills in their own words; init writes no content of its own.

Init never overwrites a present VISION.md, ARCHITECTURE.md or docs/codemap.md, in any mode (complete and re-init alike): a present file is project-owned, print the proposed diff and write nothing.

Then offer (AskUserQuestion, confirmation) to append the import lines to the project's CLAUDE.md: `@VISION.md` and `@ARCHITECTURE.md` in a root `CLAUDE.md`, `@../VISION.md` and `@../ARCHITECTURE.md` in `.claude/CLAUDE.md` (imports resolve relative to the importing file). Say why: the agents read the files through that import, there is no other reader. Append only, skip a line already present, never replace the file's content, and never copy a template under `.claude/lgtmgate/` (section 2bis step 6).

## 2quater. Commit + push (after sections 2, 2bis and 2ter)
**Commit + push BEFORE the first run (mandatory — MANDATORY, claude-agent-pipeline#51).** `git worktree add` always clones from a committed ref, not from the working tree of the main checkout that `init` just wrote to: until `.claude/lgtmgate`, `.claude/scripts` and `.claude/pipeline.config.json` are committed + pushed to `baseBranch`, a freshly created worktree does NOT have them and the pipeline fails on the very first task. The direction docs and the CLAUDE.md that imports them must be committed too: an uncommitted import is absent from the worktree, so the agents never read the docs. Project specifics are read from `origin/<baseBranch>`. Before the first `/lgtmgate:deliver`:
```bash
git add .claude/lgtmgate .claude/scripts .claude/pipeline.config.json
```
If section 2ter created any of the direction docs, add them too (1 command, only the paths that exist):
```bash
git add VISION.md ARCHITECTURE.md docs/codemap.md
```
If section 2ter appended the import lines, add the CLAUDE.md that received them (1 command, only the path that exists and changed):
```bash
git add CLAUDE.md .claude/CLAUDE.md
```
```bash
git commit -m "chore(pipeline): bootstrap lgtmgate machinery"
```
```bash
git push origin <baseBranch>
```
(1 command per call, no compounding — same rule as the rest of this runbook.)

## 3. GitHub snippets (optional, propose)
Propose (AskUserQuestion) inserting the snippets to enable pm_review + the acceptance gate:
- `${CLAUDE_PLUGIN_ROOT}/templates/github/feature-pm-review.snippet` → `pm_review` checkboxes block to add to `.github/ISSUE_TEMPLATE/feature.yml`.
- `${CLAUDE_PLUGIN_ROOT}/templates/github/pr-acceptance.snippet` → `## Acceptance checklist` section (with `<!-- acceptance:start/end -->` markers) to add to `.github/pull_request_template.md`.

If the target files exist: insert the block at the right spot (Edit). Otherwise: offer to create the file from the snippet. **Never overwrite** an existing template without confirmation.

## 3bis. Ignore .pipeline/
Run `git check-ignore -q .pipeline/x` (one command per Bash call, no `&&`, no pipe). Exit 0: `.pipeline/` is already ignored, do nothing and ask nothing.

Exit 1: append the line `.pipeline/` to the repository `.gitignore` (create the file when absent; when it exists and does not end with a newline, add a leading newline first). Never touch an existing ignore pattern. Tell the owner to commit the change, and why: a repository that does not ignore `.pipeline/` silently loses the fast launches by reference (#520).

## 4. Settings (reminder)
Remind the user to enable the plugin in `.claude/settings.json` (or global settings):
Ask which channel the project runs on (the installed plugin's marketplace name: `claude plugin list`). Never enable both in one scope. Source for both marketplaces: `github` / `Zigzag968/claude-code-lgtmgate`.
- Stable (default, released versions; pinned by sha in `.claude-plugin/marketplace.json`): `extraKnownMarketplaces` → add `zigzag-plugins`; `enabledPlugins` → add `"lgtmgate@zigzag-plugins"`.
- Beta (follows every merge on main, for testing ahead of a release; marketplace file `.claude-plugin/marketplace-beta.json`): `extraKnownMarketplaces` → add `zigzag-plugins-beta`; `enabledPlugins` → add `"lgtmgate@zigzag-plugins-beta"`.

Offer to do it for them (Edit the settings) after confirmation; otherwise show the diff to paste.

**Permission of the proof replay.** Tell the user that an unattended run needs the rule `Bash(lgtmgate-ready-replay:*)` under `permissions.allow` of `.claude/settings.json`, else a run with a frozen list ends `replay-not-run`; a project allow rule is ignored until the folder is trusted. It lets any agent of the session run the replay, whose commands run with the user's access. In a sandbox, or for the exception that lifts it, give the entry `lgtmgate-ready-replay` under Prerequisites of `${CLAUDE_PLUGIN_ROOT}/docs/consumer-reference.md`. Offer to add the rule (AskUserQuestion); never add it without a yes, and when the edit is refused show the line to paste. An added rule is committed and pushed like the files of section 2quater (`git add .claude/settings.json`, then the same commit and push commands).

## 5. (Optional) Create the GH "Pipeline Status" field
If the project uses a GH Project but doesn't have the field, offer to create it:
```bash
gh project field-create <number> --owner <owner> --name "Pipeline Status" --data-type SINGLE_SELECT --single-select-options "Planning,Dev,Review,Ready,Blocked"
```
Then fetch the `optionId`s (via `gh project field-list ... --format json`) and fill in `ghProject.statusOptions` in the config.

## 6. Final summary
Show: files copied, config path, CI checks retained, `replayPrepare` and `testPaths`, whether the permission rule of section 4 is in place, the `.gitignore` line added (if any), the direction docs created or kept (section 2ter) and whether the CLAUDE.md imports were added, and the next action (`/lgtmgate:deliver <issue> "<brief>"`). If a source template is missing under `${CLAUDE_PLUGIN_ROOT}/templates/`, report it clearly (don't pretend to have copied it).
