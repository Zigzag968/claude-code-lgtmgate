export const meta = {
  name: 'test-deliver-pipeline',
  description: 'Flow test suite for deliver-pipeline.js — deterministic cases via simulate mode (live count in the suite\'s own "Results: N/N passed" trailer). Runnable via node scripts/run-flow-suite.cjs (agents, CI) or the Workflow tool (Lead).',
  whenToUse: 'Verify deliver-pipeline flow logic (gate, trace, status) without spawning real agents.',
}

// ---------------------------------------------------------------------------
// Harness
// ---------------------------------------------------------------------------

const results = []

async function testCase(name, function_) {
  try {
    const { ok, msg } = await function_()
    results.push({ name, ok, msg: ok ? 'PASS' : (msg || 'assertion failed') })
    log(`${ok ? 'PASS' : 'FAIL'} — ${name}${ok ? '' : `: ${msg || 'assertion failed'}`}`)
  } catch (error) {
    results.push({ name, ok: false, msg: `threw: ${error.message}` })
    log(`FAIL — ${name}: threw: ${error.message}`)
  }
}

function eq(label, actual, expected) {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    return { ok: false, msg: `${label}: expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}` }
  }
  return null
}

function includes(label, actual, value) {
  if (!actual.includes(value)) {
    return { ok: false, msg: `${label}: expected to include ${JSON.stringify(value)}, got ${JSON.stringify(actual)}` }
  }
  return null
}

// Returns the sorted test IDs (T<n>[a-z]* / F<n>[a-z]*) that occur more than once in `names`.
// Names without a leading ID are ignored; T104 and T104a are distinct IDs.
function duplicateTestIds(names) {
  const seen = new Set()
  const dups = new Set()
  for (const n of names) {
    const m = /^(?:T\d+[a-z]*|F\d+[a-z]*)(?=\s)/.exec(String(n))
    if (!m) continue
    if (seen.has(m[0])) dups.add(m[0])
    else seen.add(m[0])
  }
  return [...dups].sort()
}

// Stack-agnostic fake config — structurally complete so generic interpolation works.
// In simulate mode, callAgent is mocked and updateStatus is best-effort, so none of these
// commands/IDs are ever executed. Values are deliberately bogus.
const CONFIG = {
  ghProject: {
    owner: 'test-owner',
    projectNumber: 1,
    projectId: 'PVT_test',
    fieldId: 'PVTSSF_test',
    statusOptions: {
      'Backlog': 'opt-backlog',
      'Plan': 'opt-plan',
      'Dev': 'opt-dev',
      'Review': 'opt-review',
      'PR Ready': 'opt-pr-ready',
      'Blocked': 'opt-blocked',
      'Merged': 'opt-merged',
    },
  },
  baseBranch: 'develop',
  branchPrefix: 'features/',
  worktreeRoot: '/tmp/lgtmgate-worktrees',
  commands: {
    build: 'echo build',
    test: 'echo test',
    format: 'echo format',
  },
  ciChecks: ['build-and-test', 'lint'],
  regressionGuard: {
    testGlob: 'Tests/',
    testFnPattern: 'func test',
  },
}

// Base args shared across all cases
const BASE = { issue: 1, brief: 'test feature', worktreePath: '/tmp/lgtmgate-test', config: CONFIG }

// Run a pipeline case and return its result.
// `workflow('<name>')` resolves through the workflow REGISTRY — the copy in the checkout the
// session started in, never the branch worktree's. Correct post-merge; PRE-MERGE it silently
// exercises the OLD pipeline, so a gate under test reads as broken when it is merely absent
// from the resolved file (#526: T45/T47 "failed" against a pre-gate pipeline that was never
// the file under review). Validating a branch therefore passes an explicit path:
//   Workflow({ scriptPath: '<worktree>/.claude/workflows/test-deliver-pipeline.js',
//              args: { fpScriptPath: '<worktree>/.claude/workflows/deliver-pipeline.js' } })
// Absent that arg the name resolution stands, which is what a post-merge run wants.
//
// #54 resolution rule, this repo's own copy: the canonical pipeline is now
// `workflows/deliver-pipeline.js` (the plugin's default-scanned workflow-component
// directory — the component resolves as `lgtmgate:deliver-pipeline`), while this suite
// stays at `templates/test-deliver-pipeline.js` (its own migration is S3c's). Validating a
// branch of THIS repo therefore passes scriptPath '<worktree>/templates/test-deliver-pipeline.js'
// and args.fpScriptPath '<worktree>/workflows/deliver-pipeline.js' — `--fp` is ALWAYS passed
// explicitly by `scripts/run-flow-suite.cjs` (which defaults it to `workflows/deliver-pipeline.js`,
// unconditionally setting `suiteArgs.fpScriptPath`), so the `FP_REF` bare-name fallback below is
// UNREACHABLE in this repo. The bare name IS what resolves a CONSUMER project's own copy
// pre-S4 (`skills/init/SKILL.md:21` still copies this suite into every consumer's
// `.claude/workflows/test-deliver-pipeline.js`, where the artifact under test is that
// consumer's own `.claude/workflows/deliver-pipeline.js`) — correct for consumers today, and
// deliberately NOT flipped here: flipping it would silently validate the plugin's pipeline
// instead of the consumer's branch, the same wrong-artifact class inverted. The default flips
// in S4, atomically with the consumer copies it describes.
// The probes below catch a resolution to an OLDER pre-gate copy; they CANNOT catch a
// resolution to a NEWER downstream copy (this suite run unpinned against a newer reference
// copy once read as 44/45, a harness artifact, not a port defect). Always pin
// fpScriptPath pre-merge.
const SUITE_ARGS = (typeof args === 'undefined' ? null
  : (typeof args === 'string' ? JSON.parse(args) : args)) || {}
const FP_REF = SUITE_ARGS.fpScriptPath ? { scriptPath: SUITE_ARGS.fpScriptPath } : 'deliver-pipeline'
// #86 — the engine reads only `simulate.probes` and carries no `??` default on a seam. Cases keep
// writing the flat legacy keys (`simulate: { sam: ... }`); run() translates them into
// `simulate.probes` and applies every static default here, with the same nullish semantics the
// engine `??` had (an explicit null/undefined still falls back). dryRun calls pass through.
// #763: the checklist lines of the default simulated Sam's plan (its one item, then its proof-command line); keep in step with the engine's SIM_SAM_PLAN_LINES.
const SIM_PLAN_ITEMS = '- [ ] <!-- ac:1 --> (simulated acceptance item)\nproof-command ac:1: npm test'
const SIM_DEFAULTS = {
  alreadyDoneCheck: { isAlreadyDone: false, isIssueClosed: false, isMerged: false },
  theo: { confirmed: true, evidence: '(simulated)', actualCause: '' },
  provision: { ok: true, exitCode: 0, linked: [], missing: [] },
  provisionBehindCount: 0,
  planStaleFiles: [],
  openSubIssues: [],
  gitDirWritable: { writable: true, gitDir: null },
  windowStart: '1970-01-01T00:00:00Z',
  artifactFloor: null,
  behindCount: 0,
  mergeState: null,
}
function toProbes(sim) {
  if (!sim) return sim
  const probes = { ...sim }
  for (const k of Object.keys(SIM_DEFAULTS)) probes[k] = sim[k] ?? SIM_DEFAULTS[k]
  return { probes }
}
async function run(overrides) {
  const a = { ...BASE, ...overrides }
  return await workflow(FP_REF, 'simulate' in a ? { ...a, simulate: toProbes(a.simulate) } : a)
}

// Guard: confirm we resolved the NEW, simulate-aware deliver-pipeline — not an older copy.
// Runs in dryRun (zero spawns). If the wrong version is resolved, abort LOUDLY before any
// simulate case runs, so a name mis-resolution can never spawn real Sam/Nick/Morgan agents.
const _probe = await run({ dryRun: true, mode: 'manual' })
if (_probe.status !== 'dry-run-ok' || _probe.mode !== 'manual' || _probe.entryStage === undefined) {
  throw new Error(
    'Wrong deliver-pipeline resolved (dry-run is missing mode/entryStage). Pre-merge, pass ' +
    "args.fpScriptPath = '<worktree>/workflows/deliver-pipeline.js'.")
}

// Capability probe (#526) — the dry-run shape above is satisfied by EVERY pipeline version, so
// it cannot tell a stale resolution from a fresh one: a pre-gate copy slipped through it and
// surfaced as two "failing" cases instead of a wrong-file abort. This probe exercises the
// artifact-proof gate itself (simulate mode, zero spawns). A pipeline that lets an LGTM whose
// declared artifact does NOT exist settle anywhere but the revision pause is either the wrong
// copy or a regressed gate — both must abort the suite, never read as a mere case failure.
const _gateProbe = await run({
  mode: 'semi',
  proceedThrough: 'dev',
  simulate: {
    sam: 'GO',
    morgan: [{
      verdict: 'LGTM',
      artifactProofs: [{ item: 'probe', path: 'probe.md', exists: false, mtime: '2026-01-02T00:00:00Z', bytes: 1 }],
    }],
    artifactFloor: '2026-01-01T00:00:00Z',
  },
})
if (_gateProbe.status !== 'needs-revision') {
  throw new Error(
    `Resolved deliver-pipeline has NO artifact-proof gate (#526): an LGTM declaring a MISSING ` +
    `artifact returned status '${_gateProbe.status}' instead of 'needs-revision'. Either the ` +
    `wrong copy was resolved — pass args.fpScriptPath = ` +
    `'<worktree>/workflows/deliver-pipeline.js' to test a branch — or the gate regressed.`)
}

// ---------------------------------------------------------------------------
// Test cases (see the "Results: N/N passed" trailer above for the live count)
// ---------------------------------------------------------------------------

// --- local-mechanism notes:start ---
// Beyond the mechanisms common to any deployment of this pipeline, this suite covers several
// mechanisms specific to this repo's own dogfooding of the plugin on itself (branch-conformance
// guards, provisioning edge cases, agentType registry-gap replays, etc.) — each LOCAL case below
// is noted with the mechanism it exercises and the issue that introduced it, so a reader can tell
// generic pipeline behavior apart from this repo's own operational hardening.
// LOCAL: T58 nick.branch = dispatch branch → escalate/branch-mismatch, no Review — repo-local mechanism (branch-conformance guard, lgtmgate#29).
// LOCAL: T59/T60/T61 branch-check agent prose normalization (extract a validated bare ref out of free text; ambiguous prose falls back to nick.branch) — repo-local mechanism (lgtmgate#71).
// LOCAL: T61a/T61b/T61c cross-repo re-routed branchPrefix reconciliation (worktree pipeline.config.json re-check before escalating) — repo-local mechanism (lgtmgate#131).
// LOCAL: T44a provision.extraLinks traversal segment rejected before any agent call — repo-local mechanism (claude-agent-pipeline#51 hardening).
// LOCAL: F2 provision missing-script gate: no links → skip and continue; hard link → escalate — repo-local mechanism (claude-agent-pipeline#60 R7).
// LOCAL: F3 provision no-script branch on optional-only links pins the loud skip of an optional-only config without a script, the soft pair travelling after --soft (#313) — repo-local mechanism.
// LOCAL: T54a/T54b/T54c/T54d agentType registry-gap harness signature replays (#54) — repo-local mechanism.
// LOCAL: nick delivers with prNumber:0 + testsPass:true/false (no-PR terminal delivery) — repo-local mechanism.
// LOCAL: T70a/T70b/T70c/T70d preflight.envSymlink gating (required/forbidden/ignore/invalid) — repo-local mechanism (#70).
// LOCAL: T77b/T77f/T77m this repo's own oneWayDoorPaths / oneWayDoorKinds, read from SUITE_ARGS.repoConfig (passed only by this repo's scripts/run-flow-suite.cjs; absent = SKIP) — repo-local config (#77).
// LOCAL: T163c this repo's own engineRepo flag, read from SUITE_ARGS.repoConfig (absent = SKIP) — repo-local config (#163).
// --- local-mechanism notes:end ---

// 1. auto, sam:GO, morgan:[LGTM] → ready, full trace, no pause
await testCase('auto / GO / LGTM → ready with full trace', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  const error = error1 || error2
  return error ? error : { ok: true }
})

// 1b. config.repo set → flow still completes end-to-end. config.repo threads `-R <repo>`
//     into the gh prompts (mocked in simulate); this proves the interpolation never throws
//     and the cross-repo path leaves the flow result unchanged. (#363)
await testCase('config.repo set → ready (cross-repo threading does not break the flow)', async () => {
  const r = await run({
    mode: 'auto',
    config: { ...CONFIG, repo: 'owner/code-repo' },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// 2. auto, sam:GO, morgan:[REQUIRED_CHANGES, LGTM] → ready, rounds:1
await testCase('auto / GO / REQUIRED_CHANGES then LGTM → ready rounds:1', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a'] }, { verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('rounds', r.rounds, 1)
  const error = error1 || error2
  return error ? error : { ok: true }
})

// 3. auto, sam:NO-GO → no-go, trace ends ['Plan','Blocked']
await testCase('auto / NO-GO → no-go, trace ends [Plan,Blocked]', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'NO-GO' } })
  const error1 = eq('status', r.status, 'no-go')
  const traceEnd = r.trace.slice(-2)
  const error2 = eq('trace.slice(-2)', traceEnd, ['Plan', 'Blocked'])
  const error = error1 || error2
  return error ? error : { ok: true }
})

// 4. semi, proceedThrough:null, sam:GO → plan-ready
await testCase('semi / proceedThrough:null → plan-ready', async () => {
  const r = await run({
    mode: 'semi',
    proceedThrough: null,
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = eq('status', r.status, 'plan-ready')
  return error ? error : { ok: true }
})

// 5. semi, proceedThrough:'plan', sam:GO → plan-ready (authorization stops at plan) (#308)
await testCase('semi / proceedThrough:plan → plan-ready (authorization stops at plan)', async () => {
  const r = await run({
    mode: 'semi',
    proceedThrough: 'plan',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = eq('status', r.status, 'plan-ready')
  return error ? error : { ok: true }
})

// 6. semi, proceedThrough:'dev', sam:GO, morgan:[REQUIRED_CHANGES, LGTM] → needs-revision, round:0
await testCase('semi / proceedThrough:dev / REQUIRED_CHANGES → needs-revision round:0', async () => {
  const r = await run({
    mode: 'semi',
    proceedThrough: 'dev',
    simulate: { sam: 'GO', morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['x'] }, { verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'needs-revision')
  const error2 = eq('round', r.round, 0)
  const error = error1 || error2
  return error ? error : { ok: true }
})

// 7. semi, proceedThrough:'review', sam:GO, morgan:[REQUIRED_CHANGES, LGTM] → ready, rounds:1
await testCase('semi / proceedThrough:review / REQUIRED_CHANGES loop → ready rounds:1', async () => {
  const r = await run({
    mode: 'semi',
    proceedThrough: 'review',
    simulate: { sam: 'GO', morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['x'] }, { verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('rounds', r.rounds, 1)
  const error = error1 || error2
  return error ? error : { ok: true }
})

// 8. manual, proceedThrough:null, sam:GO → plan-ready
await testCase('manual / proceedThrough:null → plan-ready', async () => {
  const r = await run({
    mode: 'manual',
    proceedThrough: null,
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = eq('status', r.status, 'plan-ready')
  return error ? error : { ok: true }
})

// 9. manual, proceedThrough:'plan' → plan-ready
await testCase('manual / proceedThrough:plan → plan-ready', async () => {
  const r = await run({
    mode: 'manual',
    proceedThrough: 'plan',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = eq('status', r.status, 'plan-ready')
  return error ? error : { ok: true }
})

// 10. manual, proceedThrough:'dev' → dev-done
await testCase('manual / proceedThrough:dev → dev-done', async () => {
  const r = await run({
    mode: 'manual',
    proceedThrough: 'dev',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = eq('status', r.status, 'dev-done')
  return error ? error : { ok: true }
})

// T187 (#187) — an explicit proceedThrough is honoured in every mode. gate() used to return "no pause" for
// mode:'auto' before it read proceedThrough, so a design-step relaunch (proceedThrough:'plan', the contract of
// the design-step-required runbook row) ran past the plan checkpoint into Dev with no sign-off.
await testCase('T187a auto / proceedThrough:plan → plan-ready, no Dev/Review chained', async () => {
  const r = await run({
    mode: 'auto',
    proceedThrough: 'plan',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'plan-ready')
  const error2 = r.trace.includes('Dev') ? { ok: false, msg: `trace must not include Dev, got ${JSON.stringify(r.trace)}` } : null
  const error3 = r.trace.includes('Review') ? { ok: false, msg: `trace must not include Review, got ${JSON.stringify(r.trace)}` } : null
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

await testCase('T187b auto / design-step trigger + proceedThrough:plan → plan-ready, never Dev', async () => {
  const r = await run({
    mode: 'auto',
    proceedThrough: 'plan',
    simulate: {
      theo: {
        confirmed: true, evidence: 'e', actualCause: '',
        persistentStateSignal: true, authSecurityBoundarySignal: true, deployConfigSignal: false,
        immatureVendorApiSignal: false, designStepSignalEvidence: 'e',
      },
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'plan-ready')
  const error2 = r.trace.includes('Dev') ? { ok: false, msg: `trace must not include Dev, got ${JSON.stringify(r.trace)}` } : null
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

await testCase('T187c auto / no proceedThrough → ready, runs through with no new pause', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

await testCase('T187d semi / proceedThrough:plan → plan-ready (unchanged by #187)', async () => {
  const r = await run({
    mode: 'semi',
    proceedThrough: 'plan',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'plan-ready')
  const error2 = eq('trace', r.trace, ['Plan'])
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

await testCase('T187e auto / proceedThrough:dev / REQUIRED_CHANGES → needs-revision round:0 (same as semi)', async () => {
  const r = await run({
    mode: 'auto',
    proceedThrough: 'dev',
    simulate: { sam: 'GO', morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['x'] }, { verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'needs-revision')
  const error2 = eq('round', r.round, 0)
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

await testCase('T187f auto / proceedThrough:review / REQUIRED_CHANGES loop → ready rounds:1', async () => {
  const r = await run({
    mode: 'auto',
    proceedThrough: 'review',
    simulate: { sam: 'GO', morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['x'] }, { verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('rounds', r.rounds, 1)
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// 11. entryStage:'review', no prNumber → throws with correct message
await testCase('entryStage:review without prNumber → throws', async () => {
  try {
    await run({ entryStage: 'review', simulate: { morgan: [{ verdict: 'LGTM' }] } })
    return { ok: false, msg: 'expected throw, but did not throw' }
  } catch (error) {
    if (error.message.includes('entryStage=review requires prNumber')) {
      return { ok: true }
    }
    return { ok: false, msg: `wrong error message: ${error.message}` }
  }
})

// 12. entryStage:'review', prNumber:42, morgan:[LGTM] → ready, pr:42, trace:['Review','PR Ready']
await testCase('entryStage:review / prNumber:42 → skips Plan+Dev, ready pr:42', async () => {
  const r = await run({
    entryStage: 'review',
    prNumber: 42,
    simulate: { morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('pr', r.pr, 42)
  const error3 = eq('trace', r.trace, ['Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// 13. dryRun:true, mode:'manual' → dry-run-ok, mode:'manual', entryStage:'plan'
await testCase('dryRun:true → dry-run-ok passthrough', async () => {
  const r = await run({ dryRun: true, mode: 'manual' })
  const error1 = eq('status', r.status, 'dry-run-ok')
  const error2 = eq('mode', r.mode, 'manual')
  const error3 = eq('entryStage', r.entryStage, 'plan')
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// T246 (#246) — `auto` is the default mode: a launch that passes no `mode` runs through to ready, and the
// other modes stay an explicit opt-in (an explicit `semi` still stops at plan-ready).
await testCase('T246 no mode arg → auto: dryRun echoes auto, a GO/LGTM run reaches ready, explicit semi still stops at plan-ready', async () => {
  const dry = await run({ dryRun: true })
  const full = await run({ simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const semi = await run({ mode: 'semi', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  return eq('dryRun echoed mode', dry.mode, 'auto')
    || eq('status without mode', full.status, 'ready')
    || eq('trace without mode', full.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
    || eq('explicit semi status', semi.status, 'plan-ready')
    || { ok: true }
})

// 14. auto, sam:GO, morgan[0]:null (session-limit death) → review-died, PR preserved
await testCase('null Morgan round 0 (2026-07-21 crash) → review-died PR preserved', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [null] },
  })
  const error1 = eq('status', r.status, 'review-died')
  const error2 = eq('pr', r.pr, 999)
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// 15. auto, sam:GO, round 0 REQUIRED_CHANGES + round 1 SAME items → escalate
await testCase('no-progress (round 1 items ⊇ round 0) → escalate', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['a', 'b'] },
        { verdict: 'REQUIRED_CHANGES', items: ['a', 'b'] },
      ],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'no-progress')
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// 16. entryStage:'dev', alreadyDoneCheck: substantiated issue-closed → already-done
await testCase('entryStage:dev / already-done guard → already-done', async () => {
  const r = await run({
    entryStage: 'dev',
    simulate: {
      alreadyDoneCheck: { isAlreadyDone: true, isIssueClosed: true, issueState: 'CLOSED', isMerged: false },
    },
  })
  const error = eq('status', r.status, 'already-done')
  return error ? error : { ok: true }
})

// 16b. entryStage:'dev', alreadyDoneCheck: checkFailed + fabricated mergedAt → NOT already-done
// (a gh tool failure must never be trusted into an already-done abort)
await testCase('entryStage:dev / already-done guard checkFailed → flow continues, NOT already-done', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'dev',
    simulate: {
      alreadyDoneCheck: {
        isAlreadyDone: true,
        isMerged: true,
        mergedAt: '2026-07-27T06:53:00Z',
        checkFailed: true,
        error: 'HTTP 401: Bad credentials',
      },
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error = eq('status', r.status, 'ready')
  return error ? error : { ok: true }
})

// 16c. entryStage:'dev', alreadyDoneCheck: bare {isAlreadyDone:true} → NOT already-done
// (unsubstantiated boolean alone must not abort the run)
await testCase('entryStage:dev / already-done guard bare boolean → flow continues, NOT already-done', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'dev',
    simulate: {
      alreadyDoneCheck: { isAlreadyDone: true },
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error = eq('status', r.status, 'ready')
  return error ? error : { ok: true }
})

// 16d. entryStage:'dev', alreadyDoneCheck: substantiated merged row on the expected branch → already-done
// (true-positive path must still work — CONFIG.branchPrefix is 'features/', BASE.issue is 1)
await testCase('entryStage:dev / already-done guard substantiated merge → already-done', async () => {
  const r = await run({
    entryStage: 'dev',
    simulate: {
      alreadyDoneCheck: {
        isAlreadyDone: true,
        isMerged: true,
        mergedAt: '2026-07-31T10:52:36Z',
        mergedPr: 446,
        mergedHeadRef: 'features/issue-1',
        issueCreatedAt: '2026-07-29T07:45:22Z',
      },
    },
  })
  const error = eq('status', r.status, 'already-done')
  return error ? error : { ok: true }
})

// 16e. entryStage:'dev', alreadyDoneCheck: merged row on the expected branch but the merged PR's
// OWN body does not close #issue (lgtmgate#197 — a multi-slice epic reuses the identical
// branch name across slices; slice 1's merged PR must not false-positive slice 2's guard) →
// flow continues, NOT already-done
await testCase('entryStage:dev / already-done guard merged-but-does-not-close-issue -> flow continues, NOT already-done', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'dev',
    simulate: {
      alreadyDoneCheck: {
        isAlreadyDone: true,
        isIssueClosed: false,
        issueState: 'OPEN',
        isMerged: true,
        mergedAt: '2026-09-13T22:38:26Z',
        mergedPr: 167,
        mergedHeadRef: 'features/issue-1',
        mergedPrClosesIssue: false,
        issueCreatedAt: '2026-09-01T00:00:00Z',
      },
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error = eq('status', r.status, 'ready')
  return error ? error : { ok: true }
})

// T585a (#585) — the already-done guard is a probe now: when it is unavailable (probe failed or died) the run
// degrades, never stops. 'DIE' is the plain-death lever of the seam.
await testCase('T585a already-done guard unavailable (DIE) -> flow continues, trace already-done-degraded', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'dev',
    simulate: { alreadyDoneCheck: 'DIE', sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = eq('status', r.status, 'ready')
  if (error) return error
  return r.trace.includes('already-done-degraded') ? { ok: true } : { ok: false, msg: `trace must include already-done-degraded, got ${JSON.stringify(r.trace)}` }
})

// T9031 (#31) — the already-done result carries the guard's own diagnostic, so a false positive is
// diagnosable from the returned JSON without reading the engine source. Merged path: every field is set.
await testCase('T9031 already-done result carries the guard diagnostic (merged path)', async () => {
  const r = await run({
    entryStage: 'dev',
    simulate: {
      alreadyDoneCheck: {
        isAlreadyDone: true,
        isIssueClosed: false,
        issueState: 'OPEN',
        isMerged: true,
        mergedAt: '2026-07-31T10:52:36Z',
        mergedPr: 446,
        mergedHeadRef: 'features/issue-1',
        mergedPrClosesIssue: true,
        issueCreatedAt: '2026-07-29T07:45:22Z',
      },
    },
  })
  const error = eq('status', r.status, 'already-done')
    || eq('guard.reason', r.guard && r.guard.reason, 'merged')
    || eq('guard.mergedPr', r.guard && r.guard.mergedPr, 446)
    || eq('guard.mergedHeadRef', r.guard && r.guard.mergedHeadRef, 'features/issue-1')
    || eq('guard.mergedPrClosesIssue', r.guard && r.guard.mergedPrClosesIssue, true)
    || eq('guard.issueState', r.guard && r.guard.issueState, 'OPEN')
  return error ? error : { ok: true }
})

// T9031b (#31) — issue-closed path: the merged-PR fields are absent on the guard result and read null.
await testCase('T9031b already-done result carries the guard diagnostic (issue-closed path)', async () => {
  const r = await run({
    entryStage: 'dev',
    simulate: {
      alreadyDoneCheck: { isAlreadyDone: true, isIssueClosed: true, issueState: 'CLOSED', isMerged: false },
    },
  })
  const error = eq('status', r.status, 'already-done')
    || eq('guard.reason', r.guard && r.guard.reason, 'issue-closed')
    || eq('guard.issueState', r.guard && r.guard.issueState, 'CLOSED')
    || eq('guard.mergedPr', r.guard && r.guard.mergedPr, null)
    || eq('guard.mergedHeadRef', r.guard && r.guard.mergedHeadRef, null)
    || eq('guard.mergedPrClosesIssue', r.guard && r.guard.mergedPrClosesIssue, null)
  return error ? error : { ok: true }
})

// T183a (#183, resumeReason present) — a mergeable-conflicting-driven entryStage:'dev' resume
// carries the resume reason, the PR number and the escalate-issue number into nickPromptPreview,
// so Nick reasons from the PR's live state instead of concluding "already done".
await testCase('T183a resumeReason:mergeable-conflicting → RESUME REASON note in nickPromptPreview', async () => {
  const r = await run({
    entryStage: 'dev',
    prNumber: 4242,
    resumeReason: 'mergeable-conflicting',
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const p = r.nickPromptPreview
  const error1 = includes('nickPromptPreview', p, 'RESUME REASON (#183)')
  const error2 = includes('nickPromptPreview', p, 'mergeable-conflicting')
  const error3 = includes('nickPromptPreview', p, '4242')
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// T183b (#183, negative control) — an ordinary entryStage:'dev' resume (resumeReason omitted)
// stays byte-identical: no RESUME REASON note leaks in.
await testCase('T183b resumeReason omitted → no RESUME REASON note in nickPromptPreview', async () => {
  const r = await run({
    entryStage: 'dev',
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = r.nickPromptPreview.includes('RESUME REASON')
    ? { ok: false, msg: `expected nickPromptPreview NOT to include "RESUME REASON", got ${JSON.stringify(r.nickPromptPreview)}` }
    : null
  return error ? error : { ok: true }
})

// T174a (#174) — Sam bundles an epic + 2 fully-resolved absorbed issues; Nick's composed
// Closes# line must list every one (root cause: GitHub only auto-closes an issue explicitly
// tagged with a closing keyword in the merging PR body).
await testCase('T174a bundled epic + 2 fully-resolved absorbed issues -> Closes # line lists all three', async () => {
  const r = await run({
    issue: 162,
    mode: 'auto',
    simulate: { sam: 'GO', samAbsorbedIssues: ['91', '123'], morgan: [{ verdict: 'LGTM' }] },
  })
  const error = includes('nickPromptPreview', r.nickPromptPreview, 'Closes #162, Closes #91, Closes #123')
  return error ? error : { ok: true }
})

// T174b (#174, negative control) — an issue Sam's plan flags partial/residual is simply never
// added to absorbedIssues; the composed line must not reference it, while still closing the
// epic and the genuinely fully-resolved sibling.
await testCase('T174b partial/non-absorbed issue is excluded from the Closes # line', async () => {
  const r = await run({
    issue: 162,
    mode: 'auto',
    simulate: { sam: 'GO', samAbsorbedIssues: ['91'], morgan: [{ verdict: 'LGTM' }] },
  })
  const p = r.nickPromptPreview
  const error1 = includes('nickPromptPreview', p, 'Closes #162, Closes #91')
  const error2 = p.includes('Closes #119')
    ? { ok: false, msg: `expected nickPromptPreview NOT to include "Closes #119" (partial issue), got ${JSON.stringify(p)}` }
    : null
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T656a (#656) — the parent of the dispatched issue (`epic`) is named `Refs`, even when Sam declares it absorbed.
await testCase('T656a parent of the issue is referenced, never closed, even when declared absorbed', async () => {
  const r = await run({
    issue: 651,
    epic: 652,
    mode: 'auto',
    simulate: { sam: 'GO', samAbsorbedIssues: ['652', '91'], morgan: [{ verdict: 'LGTM' }] },
  })
  const p = r.nickPromptPreview
  const error1 = includes('nickPromptPreview', p, '`Closes #651, Closes #91, Refs #652`')
  const error2 = p.includes('Closes #652')
    ? { ok: false, msg: `expected nickPromptPreview NOT to include "Closes #652" (parent), got ${JSON.stringify(p)}` }
    : null
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T656b (#656) — the sub-issues gate on the issue itself and the parent reference compose.
await testCase('T656b blocked own issue keeps "(see #N)" and still references the parent', async () => {
  const r = await run({
    issue: 651,
    epic: 652,
    mode: 'auto',
    simulate: { sam: 'GO', openSubIssues: ['9'], morgan: [{ verdict: 'LGTM' }] },
  })
  const error = includes('nickPromptPreview', r.nickPromptPreview, '`(see #651), Refs #652`')
  return error ? error : { ok: true }
})

// T183c (#183, validation) — an unrecognized resumeReason value throws under dryRun, same idiom
// as T70d (zero agent spawns).
await testCase('T183c resumeReason invalid value → throws under dryRun (zero agent spawns)', async () => {
  try {
    await run({
      mode: 'manual',
      dryRun: true,
      resumeReason: 'bogus',
    })
    return { ok: false, msg: 'expected run() to throw, it did not' }
  } catch (error) {
    if (!error.message.includes('Invalid resumeReason')) {
      return { ok: false, msg: `wrong error message: ${error.message}` }
    }
    return { ok: true }
  }
})

// 17. auto, sam:GO, preflight[0] fails then preflight[1] passes → ready, no extra Morgan round
await testCase('preflight fails then passes → ready (no extra Morgan round consumed)', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      preflight: [
        { pass: false, issues: ['Missing .env symlink'] },
        { pass: true, issues: [] },
      ],
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error = eq('status', r.status, 'ready')
  return error ? error : { ok: true }
})

// #182/#183 helpers, defined before the cases that use them (the #228 / human-gate cases below run in id mode).
// The engine's pure `acceptanceItems` block is extracted from its source and run through `new Function` (as T163 does
// for engineRules), so the property and table cases exercise the real functions, never a copy. t182Block() returns null
// only when the suite was not given the pipeline source (the case then logs SKIP); a source without the markers THROWS,
// so the case FAILs instead of passing vacuously.
const t182Block = () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return null
  const block = extractBetween(source, '// --- acceptanceItems:start ---', '// --- acceptanceItems:end ---')
  if (!block) throw new Error('acceptanceItems:start/:end markers not found in the pipeline source')
  return new Function(block + '\nreturn { numberItems, renderLine, renderChecklist, parseChecklist, itemsFromPlan, validateAcceptanceItems, planLacksItems, planLineForId, mapBoxes, reviewLine, proofLinesText, proofLinesOf, commandsFromPlan, withCommands, commandsDigest, bindCommands, contractAbsent, proofCommandIssues, attestDemotions, unboundTraces, windowStartTraces, recordEmptyTraces, reviewAttestNote, nickBlockNote, morganBoxesNote, boxLineId, lineKey, humanGateLine, onlyHumanGateLines, onlyWordingBlockers, morganItemsRule, reviewProgress, ciScope, ciAbsent, ciBlocker, redChecks, verdictProblem }')()
}
const T182_ITEMS = [
  { text: '`node scripts/guards.cjs; echo $?` prints `0` as its last line', humanGate: false },
  { text: 'the maintainer confirms the plan wording reads well', humanGate: true },
  { text: '`node scripts/run-flow-suite.cjs | tail -n 1` ends with `failed=0`', humanGate: false },
]
// What numberItems must make of T182_ITEMS: { id, text, humanGate } in this key order (the suite compares JSON).
const T182_CANON = T182_ITEMS.map((it, index) => ({ id: index + 1, text: it.text, humanGate: it.humanGate }))
// The lines `items` must render to, written BY HAND: an oracle independent of renderChecklist.
// Default = the engine-rendered body form (id comment, then the visible bold id, #236); visible=false = Sam's comment-only form.
const t182Lines = (items, ids = true, visible = true) =>
  items.map((it, index) => `- [ ] ${ids ? `<!-- ac:${index + 1} --> ` : ''}${ids && visible ? `**ac:${index + 1}** ` : ''}${it.humanGate ? '[human-gate] ' : ''}${it.text}`)
const t182BodyLines = (items) => t182Lines(items)
// The #752 contract fields every non-gate entry of a Sam return carries; the entry's own values win.
const t752Contract = (items) => items.map((it) => (it.humanGate ? it : { command: 'bash check.sh', expectedExit: 0, type: 'change', ...it }))
// #638: one `proof-command ac:<position>: <command>` line per non-gate item (item order), as the plan gate now requires.
const t752ProofLines = (contracted) => contracted.map((it, index) => (it.humanGate || !it.command ? null : `proof-command ac:${index + 1}: ${it.command}`)).filter((l) => l !== null).join('\n')
// A Sam return carrying the items as data AND their lines in the plan text, as the contract asks.
const t182Sam = (items, ids = true) => ({
  plan: '## Plan\n1. change it\ntargetFiles: none\n\n## Acceptance checklist\n' + t182Lines(items, ids, false).join('\n') + '\n' + (t752ProofLines(t752Contract(items)) ? t752ProofLines(t752Contract(items)) + '\n' : ''),
  acceptanceItems: t752Contract(items),
})
// A permissive plan-check model: when a plan is refused, only the script can have refused it.
const T182_CONFORMING = { 1: { verdict: 'CONFORMING' }, 2: { verdict: 'CONFORMING' } }
const t182Refusals = (r) => (r.trace || []).filter((t) => String(t).startsWith('acceptance-items-refused:'))
// The body of a PR whose human gate a person already ticked (T182_ITEMS): the gate is settled by the body alone (#183).
const t182GateTickedBody = () => {
  const lines = t182Lines(T182_ITEMS)
  return 'Closes #182\n\n<!-- acceptance:start -->\n' + [lines[0], '- [x] ' + lines[1].slice(6), lines[2]].join('\n') + '\n<!-- acceptance:end -->\n'
}
const t182Skip = (id) => { log(`SKIP — ${id}: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)`); return { ok: true } }

// 18. T18 — human-gate short-circuit at round 0 (#183: an id run, the gate is the item's id, never its text)
// Morgan returns only the HUMAN TEST GATE box → pipeline terminates ready-pending-human
// at round 0 (not a REQUIRED_CHANGES loop). Directly replays the real incident.
await testCase('T18 human-gate short-circuit round 0 → ready-pending-human', async () => {
  const gate = { text: 'HUMAN TEST GATE: human runs `python -m app.render --render-id abc123-... --publish`, verifies the output renders correctly, posts approval on the PR', humanGate: true }
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam([gate]) },
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: t182Lines([gate]) }],
    },
  })
  const error1 = eq('status', r.status, 'ready-pending-human')
  const error2 = eq('round', r.round, 0)
  const error3 = eq('humanGateItems.length', r.humanGateItems?.length, 1)
  const error4 = eq('resumable', r.resumable, true)
  return error1 || error2 || error3 || error4 || { ok: true }
})

// 19. T19 — mixed round loops on real blocker, then terminates
// round0: [human-gate box + real blocker] → loops; round1: [human-gate only] → ready-pending-human
await testCase('T19 mixed round loops on real blocker then human-gate terminates', async () => {
  const items = [{ text: 'human live-render check, post approval on PR', humanGate: true }, { text: '`grep -c FOO file` prints `1`', humanGate: false }]
  const lines = t182Lines(items)
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam(items) },
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: [lines[0], lines[1]] },
        { verdict: 'REQUIRED_CHANGES', items: [lines[0]] },
      ],
    },
  })
  const error1 = eq('status', r.status, 'ready-pending-human')
  const error2 = eq('round', r.round, 1)
  const error3 = eq('humanGateItems.length', r.humanGateItems?.length, 1)
  return error1 || error2 || error3 || { ok: true }
})

// 20. T20 — normalization catches cosmetic rewording (Part 2)
// Two cosmetically-reworded copies of one id-less blocker trigger the no-progress escalate (#183: the key of a line
// without an `<!-- ac:N -->` id is its lowercased, whitespace-collapsed text without trailing punctuation).
// Would fail under an exact-string key, passes under the normalized one.
await testCase('T20 normalization catches cosmetic rewording → no-progress escalate', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['Fix URL validation regex'] },
        { verdict: 'REQUIRED_CHANGES', items: ['fix  url validation regex.'] },
      ],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'no-progress')
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// 21. T21 — genuinely different blockers still loop (no false early-stop from normalization)
// round0 'fix A', round1 'fix B' are distinct → loop continues → LGTM at round2
await testCase('T21 genuinely different blockers loop without false early-stop', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['fix A'] },
        { verdict: 'REQUIRED_CHANGES', items: ['fix B'] },
        { verdict: 'LGTM' },
      ],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('rounds', r.rounds, 2)
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// 22. T22 — human ticks the box → clean LGTM on re-launch (resume path)
// entryStage:'review' with Morgan returning LGTM → status:'ready'. Regression guard
// for the resumable contract: after human ticks, the re-launch must terminate cleanly.
await testCase('T22 human ticks box, re-launch via entryStage:review → ready (resumable contract)', async () => {
  const r = await run({
    entryStage: 'review',
    prNumber: 267,
    simulate: {
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('pr', r.pr, 267)
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// 23. T23 — Nick pushes nothing on a correction round → nick-no-op escalate (no re-review)
//     Opt-in simulate : headSha[1] posé sans headSha[2] => SHA inchangé après le round Nick.

await testCase('T23 Nick no-op on correction round (SHA unchanged) → escalate nick-no-op', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['fix the null guard'] }, { verdict: 'LGTM' }],
      headSha: { 1: 'sha-abc123' },
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'nick-no-op')
  const error3 = eq('round', r.round, 1)
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

// T23b (issue #97) — the no-op gate widens from SHA-only to SHA-OR-body: Nick's fix landed as a
// PR-body-only edit (no new commit — SHA unchanged), so the OLD gate would have falsely
// escalated nick-no-op. headSha[1] posé sans headSha[2] => SHA inchangé (comme T23). prBodySig[1]
// != prBodySig[2] => body CHANGED between the two probes of the same round => continues to
// re-review instead of escalating.
await testCase('T23b Nick body-only fix (SHA unchanged, body changed) → continues to re-review, not no-op', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['fix the acceptance box wording'] }, { verdict: 'LGTM' }],
      headSha: { 1: 'sha-abc123' },
      prBodySig: { 1: 'body-v1', 2: 'body-v2' },
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('trace', r.trace, 'nick-body-only-fix:1')
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T459 (issue #459) — a `nick-no-op` whose every blocker names a configured red check carries the check name and the first
// line of the failure reason (Morgan's own item line); a code-defect blocker leaves `redChecks` absent.
const T459_RED = "Check 'build-and-test' is red: Failed to upload artifact, storage quota exceeded\nsee the job log"
await testCase('T459a nick-no-op with a red check as the only blocker → redChecks names the check and its reason', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: [T459_RED] }, { verdict: 'LGTM' }],
      headSha: { 1: 'sha-abc123' },
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'nick-no-op')
  const error3 = eq('redChecks', r.redChecks, [{ check: 'build-and-test', reason: "Check 'build-and-test' is red: Failed to upload artifact, storage quota exceeded" }])
  const error4 = eq('items', r.items, [T459_RED])
  return (error1 || error2 || error3 || error4) ? (error1 || error2 || error3 || error4) : { ok: true }
})

await testCase('T459b nick-no-op with a code-defect blocker (alone or mixed with a red check) → no redChecks, items kept', async () => {
  const alone = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['fix the null guard'] }, { verdict: 'LGTM' }], headSha: { 1: 'sha-abc123' } },
  })
  const error1 = eq('alone: reason', alone.reason, 'nick-no-op')
  const error2 = eq('alone: redChecks', alone.redChecks, undefined)
  const error3 = eq('alone: items', alone.items, ['fix the null guard'])
  const mixed = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'REQUIRED_CHANGES', items: [T459_RED, 'fix the null guard'] }, { verdict: 'LGTM' }], headSha: { 1: 'sha-abc123' } },
  })
  const error4 = eq('mixed: reason', mixed.reason, 'nick-no-op')
  const error5 = eq('mixed: redChecks', mixed.redChecks, undefined)
  const error6 = eq('mixed: items', mixed.items, [T459_RED, 'fix the null guard'])
  return (error1 || error2 || error3 || error4 || error5 || error6) ? (error1 || error2 || error3 || error4 || error5 || error6) : { ok: true }
})

await testCase('T459c redChecks table: shapes, distinct checks, blank first line, 200-char cut', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T459c')
  const callback = fns.redChecks
  const names = ['build-and-test', 'lint']
  const errors = [
    eq('empty items', callback([], names), []),
    eq('non-array items', callback('build-and-test', names), []),
    eq('empty names', callback(['build-and-test red'], []), []),
    eq('non-array names', callback(['build-and-test red'], null), []),
    eq('empty-string name never matches', callback(['anything'], ['']), []),
    eq('two items, two checks', callback(['build-and-test is red', 'lint is red'], names), [
      { check: 'build-and-test', reason: 'build-and-test is red' },
      { check: 'lint', reason: 'lint is red' },
    ]),
    eq('two items, one check', callback(['build-and-test is red: a', 'build-and-test still red: b'], names), [{ check: 'build-and-test', reason: 'build-and-test is red: a' }]),
    eq('blank first line skipped', callback(['\n  \n  lint failed: rule x\nmore'], names), [{ check: 'lint', reason: 'lint failed: rule x' }]),
    eq('one item naming no check', callback(['lint is red', 'fix the guard'], names), []),
    eq('200-char cut', callback(['lint ' + 'x'.repeat(300)], names)[0].reason.length, 200),
  ]
  const failed = errors.find(Boolean)
  return failed || { ok: true }
})

// ── #756 — the engine writes no tick ───────────────────────────────────────────────────────
// The merge script replays each command box and ticks it. The engine only judges the boxes Morgan returns. Id runs: Sam
// returns the items, Morgan returns `boxes`.
const UNT_ITEMS = [
  { text: '`node scripts/run-flow-suite.cjs` ends `failed=0`', humanGate: false },
  { text: '`diff templates/pr-acceptance.md .claude/rules/pr-acceptance.md` prints nothing', humanGate: false },
]
const UNT_LINES = t182Lines(UNT_ITEMS)
const UNT_PROOF = '$ cmd\n(verbatim output)'
const untBoxes = (...proven) => proven.map((p, index) => ({ id: index + 1, proven: p, proof: p ? UNT_PROOF : '' }))
const nickTrace = (r) => ((r.trace || []).some(t => /^nick/i.test(String(t))) ? { ok: false, msg: `Nick dispatched: trace=${JSON.stringify(r.trace)}` } : null)

await testCase('T756a an LGTM with every box proven is ready: no tick in the trace, the body keeps its open boxes', async () => {
  const body = 'Closes #756\n\n<!-- acceptance:start -->\n' + UNT_LINES.join('\n') + '\n<!-- acceptance:end -->\n'
  const r = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam(UNT_ITEMS) }, prBody: body, morgan: [{ verdict: 'LGTM', boxes: untBoxes(true, true) }] } })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('no tick in the trace', (r.trace || []).filter((t) => String(t).startsWith('acceptance-tick')), [])
  const error3 = eq('no box ticked by the engine', String(r.prBodyPreview || '').includes('- [x]'), false)
  return error1 || error2 || error3 || { ok: true }
})

await testCase('T228e a checklist-wording owner with a whitespace proof is a code blocker: escalate nick-no-op', async () => {
  const line = '- [ ] `grep -c FOO file` prints exactly 1'
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: [line], itemOwners: [{ item: line, itemOwner: 'checklist-wording-defect', proof: '   ' }] }, { verdict: 'LGTM' }],
      headSha: { 1: 'sha-abc123' },
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'nick-no-op')
  return error1 || error2 || { ok: true }
})

await testCase('T228f ciGreen:false keeps the Nick loop even when every blocker is checklist wording', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam([UNT_ITEMS[0]]) },
      morgan: [{ verdict: 'REQUIRED_CHANGES', ciGreen: false, items: [UNT_LINES[0]], boxes: untBoxes(true), itemOwners: [{ item: UNT_LINES[0], itemOwner: 'checklist-wording-defect', proof: UNT_PROOF }] }, { verdict: 'LGTM', boxes: untBoxes(true) }],
      headSha: { 1: 'sha-abc123' },
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'nick-no-op')
  return error1 || error2 || { ok: true }
})

// 24. T24 — plan-verification gate: round-1 NOT_CONFORMING loops back to Sam, round-2
//     CONFORMING proceeds through Dev/Review to ready. simulate.planCheck indexed by
//     planAttempt (1-based).
await testCase('T24 planCheck NOT_CONFORMING then CONFORMING → loops back, proceeds to ready', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      planCheck: {
        1: { verdict: 'NOT_CONFORMING', issues: ['no output contract'] },
        2: { verdict: 'CONFORMING' },
      },
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error = eq('status', r.status, 'ready')
  return error ? error : { ok: true }
})

// 25. T25 — plan-verification gate: NOT_CONFORMING at both attempts (bounded by the default
//     maxPlanAttempts:2) escalates instead of looping forever.
await testCase('T25 planCheck NOT_CONFORMING x2 (maxPlanAttempts) → escalate plan-not-conforming', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      planCheck: {
        1: { verdict: 'NOT_CONFORMING', issues: ['x'] },
        2: { verdict: 'NOT_CONFORMING', issues: ['x'] },
      },
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'plan-not-conforming')
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T624b (#624) — replays a plan-with-an-unneeded-mechanism verdict through the gate (the simulate seam stands in
// for the haiku judge; no new seam): NOT_CONFORMING x2 escalates and the issues name the mechanism.
await testCase('T624b unneeded-mechanism MINIMALITY verdict x2 → escalate plan-not-conforming naming the mechanism (#624)', async () => {
  const verdict = { verdict: 'NOT_CONFORMING', issues: ['MINIMALITY: mechanism "lexicon guard" has no traceable need'] }
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      planCheck: { 1: verdict, 2: verdict },
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'plan-not-conforming')
  const error3 = includes('issues name the mechanism', (r.planCheckIssues || []).join(' '), 'lexicon guard')
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

// 26. T26 (#308) — resumed run: semi + proceedThrough:'plan' MUST stop at plan-ready,
//     never chaining Dev/Review (the #295 incident that opened PR #302).
await testCase('T26 semi / proceedThrough:plan → plan-ready, no Dev/Review chained', async () => {
  const r = await run({
    mode: 'semi',
    entryStage: 'plan',
    proceedThrough: 'plan',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'plan-ready')
  const error2 = r.trace.includes('Dev') ? { ok: false, msg: `trace must not include Dev, got ${JSON.stringify(r.trace)}` } : null
  const error3 = r.trace.includes('Review') ? { ok: false, msg: `trace must not include Review, got ${JSON.stringify(r.trace)}` } : null
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

// 27. Diagnose stage — mandatory, refuted: Theo refutes → diagnosis-refuted, no Sam/Nick/Morgan spent
await testCase('Diagnose (mandatory) / Theo refutes → diagnosis-refuted, trace [Blocked]', async () => {
  const r = await run({
    simulate: {
      theo: { confirmed: false, evidence: 'ran the repro script, symptom did not occur', actualCause: 'stale cache, not the claimed logic bug' },
      // sam/morgan deliberately absent — if the pipeline reached Plan/Review despite the
      // refutation, callAgent('sam'/'morgan', ...) under simulate falls back to its default
      // GO/LGTM fixture, which would mask a bug here (still returning a plausible-looking
      // 'ready'). Asserting status + trace below is the actual regression guard.
    },
  })
  const error1 = eq('status', r.status, 'diagnosis-refuted')
  const error2 = eq('trace', r.trace, ['Blocked'])
  const error3 = includes('evidence', r.evidence, 'did not occur')
  const error4 = includes('actualCause', r.actualCause, 'stale cache')
  return (error1 || error2 || error3 || error4) ? (error1 || error2 || error3 || error4) : { ok: true }
})

// 28. Diagnose stage — mandatory, confirmed: Theo confirms → falls through to normal ready flow
await testCase('Diagnose (mandatory) / Theo confirms → falls through to Plan, ready', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      theo: { confirmed: true, evidence: 'ran the repro script, symptom reproduced as described', actualCause: '' },
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// 29. Diagnose stage — no arg/tag needed at all: default `simFixture('theo')` (confirmed:true)
//     transparently passes through to the normal ready flow. Regression guard that the
//     mandatory gate never requires special-casing by the caller (unattended or interactive).
await testCase('Diagnose (mandatory) / no theo fixture supplied → default-confirms, unchanged ready flow', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// 30. T30 (#333, reopened) — Morgan's window catches an issue created during her round-0
//     window → orchestrator FLAGS it (comment only, trace records reviewer-window-issue-
//     flagged:<n>), terminal status unaffected. No close path exists any more (the fix for
//     #333 the first time round was itself the defect: an unattributed number-diff closed
//     31 issues across 3 repos, including a human-reopened one — see the plan for #333
//     reopened).
await testCase('T30 issue created in round-0 window → flagged, trace records it, status unchanged', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      issueWindow: { 0: { windowEnd: '9999-12-31T23:59:59Z', issues: [{ number: 501, createdAt: '2026-01-01T00:00:01Z', url: 'https://example.test/501' }] } },
      windowStart: '2026-01-01T00:00:00Z',
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('trace', r.trace, 'reviewer-window-issue-flagged:501')
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// 31. T31 (#333) negative control — same run WITHOUT an issueWindow/morganIssues fixture must
//     produce ZERO reviewer-window-issue-flagged:* trace entries (guards T1/T28/T29's exact-trace
//     assertions against a false positive, and guards against a regression that always flags).
await testCase('T31 no issueWindow fixture → trace has zero reviewer-window-issue-flagged entries', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const flagged = r.trace.filter(t => String(t).startsWith('reviewer-window-issue-flagged'))
  if (flagged.length !== 0) {
    return { ok: false, msg: `expected zero reviewer-window-issue-flagged entries, got ${JSON.stringify(flagged)}` }
  }
  return { ok: true }
})

// T32 (#333, reopened) — real-case replay: an issue created INSIDE
// the reviewer window is flagged, and the trace carries NO token matching /close/i anywhere —
// the exact production incident (unattributed number-diff auto-close) must now produce a
// non-destructive flag, never a close.
await testCase('T32 real-case replay (issue created inside reviewer window) → flagged, never closed', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      windowStart: '2026-09-01T17:20:09Z',
      issueWindow: { 0: { windowEnd: '2026-09-01T18:00:29Z', issues: [{ number: 257, createdAt: '2026-09-01T17:38:44Z', url: 'https://github.com/example-org/example-repo/issues/257' }] } },
    },
  })
  const error1 = includes('trace', r.trace, 'reviewer-window-issue-flagged:257')
  const closeTokens = r.trace.filter(t => /close/i.test(String(t)))
  const error2 = closeTokens.length !== 0
    ? { ok: false, msg: `expected zero close-shaped trace tokens, got ${JSON.stringify(closeTokens)}` }
    : null
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T33 (#333, reopened) — a reopen is not a creation: an issue whose createdAt PREDATES the
// review window (it was created long before, then reopened during the window — reopening never
// changes createdAt) must yield ZERO flags. The old number-diff mechanism could not see this and
// wrongly re-closed a human-reopened issue in production.
await testCase('T33 reopened issue (createdAt predates window) → zero flags', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      windowStart: '2026-09-01T17:20:09Z',
      issueWindow: { 0: { windowEnd: '2026-09-01T18:00:29Z', issues: [{ number: 333, createdAt: '2026-07-24T10:00:00Z', url: 'https://example.test/333' }] } },
    },
  })
  const flagged = r.trace.filter(t => String(t).startsWith('reviewer-window-issue-flagged'))
  if (flagged.length !== 0) {
    return { ok: false, msg: `expected zero flags for a reopened (pre-window createdAt) issue, got ${JSON.stringify(flagged)}` }
  }
  return { ok: true }
})

// T34 (#333, reopened) — an issue created AFTER the window closed (post-review, unrelated to
// this round) must yield ZERO flags — the window is bounded on both ends, not just from below.
// Not gated by its own acceptance-checklist box (§5 only cites T32/T33); kept as
// the plan's step-4 third case for completeness.
await testCase('T34 issue created after window end → zero flags', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      windowStart: '2026-09-01T17:20:09Z',
      issueWindow: { 0: { windowEnd: '2026-09-01T18:00:29Z', issues: [{ number: 999, createdAt: '2026-09-01T18:05:00Z', url: 'https://example.test/999' }] } },
    },
  })
  const flagged = r.trace.filter(t => String(t).startsWith('reviewer-window-issue-flagged'))
  if (flagged.length !== 0) {
    return { ok: false, msg: `expected zero flags for a post-window creation, got ${JSON.stringify(flagged)}` }
  }
  return { ok: true }
})

// 33. T119 (#14) — planCheck item 4: an orphan acceptance criterion (in the checklist, no
//     plan step) yields NOT_CONFORMING; bounded to escalate, and the orphan list surfaces in
//     planCheckIssues so the Lead sees exactly what is unaddressed.
await testCase('T119 planCheck orphan criterion → escalate, orphans in planCheckIssues', async () => {
  const orphan = 'orphan criterion: "/v/<id> renders" has no plan step'
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      planCheck: {
        1: { verdict: 'NOT_CONFORMING', issues: [orphan] },
        2: { verdict: 'NOT_CONFORMING', issues: [orphan] },
      },
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'plan-not-conforming')
  const error3 = includes('planCheckIssues', r.planCheckIssues, orphan)
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

// ---------------------------------------------------------------------------
// Real-incident replay — PR comment hygiene (minimizeSupersededReviewComments)
// ---------------------------------------------------------------------------

// T35 — a minimizedComments fixture (round 1, i.e. the scan right after
// Nick's round-1 push-note and BEFORE Morgan's round-1 verdict) → trace records the
// minimized comment id.
await testCase('T35 review-comment hygiene / minimizedComments fixture → trace records review-comment-minimized:<id>', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a'] }, { verdict: 'LGTM' }],
      minimizedComments: { 1: ['IC_x'] },
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('trace', r.trace, 'review-comment-minimized:IC_x')
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T36 negative control — same 2-round REQUIRED_CHANGES→LGTM flow WITHOUT a
// minimizedComments fixture must produce ZERO review-comment-minimized:* trace entries
// (guards against a regression that always "minimizes" regardless of fixture).
await testCase('T36 no minimizedComments fixture → trace has zero review-comment-minimized entries', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a'] }, { verdict: 'LGTM' }],
    },
  })
  const minimized = r.trace.filter(t => String(t).startsWith('review-comment-minimized'))
  if (minimized.length !== 0) {
    return { ok: false, msg: `expected zero review-comment-minimized entries, got ${JSON.stringify(minimized)}` }
  }
  return { ok: true }
})

// ---------------------------------------------------------------------------
// Real-incident replay — deterministic provision-worktree.sh gate (D2)
// ---------------------------------------------------------------------------

// T37 — provisioning fails (simulate.provision.ok=false) → escalate,
// reason 'provision-failed', missing sources surfaced on the result.
await testCase('T37 provision fails → escalate / reason provision-failed', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      provision: { ok: false, missing: ['/x/.venv'], exitCode: 2 },
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'provision-failed')
  const error3 = eq('missing', r.missing, ['/x/.venv'])
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// T38 negative control — provisioning succeeds (default fixture,
// ok:true) → flow completes exactly as before, trace unchanged.
await testCase('T38 provision succeeds (default fixture) → ready, trace unchanged', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// ---------------------------------------------------------------------------
// #384 fixtures + helpers — decision-log body composer + pre-handoff squash gate
// ---------------------------------------------------------------------------

// Synthetic fixture modeling the shape of a real-world PR body at scale (this repo is open
// source; an earlier version of this fixture captured verbatim content from a private
// repository's PR and has been replaced with an equivalent synthetic body of the same
// structure — same section order, same all-checked acceptance block including one
// [human-gate] item, same zero decision-log markers). See buildPaddedBody20k below for the
// ~20 KB real-world size class this models (#87 truncation regression).
const PR385_BODY_REAL = "Closes #292\n\n## Summary\n- Adds `reviewMarker` (`<!-- pipeline-review-round pr=<N> -->`) that the review loop stamps as the first line of Morgan's verdict comments and Nick's push-notes.\n- Adds `minimizeSupersededReviewComments(round)`: best-effort, marker-scoped pass that minimizes (collapses, never deletes) prior-round marked comments before each Morgan spawn (initial + loop re-review), running AFTER Nick's push in the loop so his round-N note is minimized too.\n- Marker-only targeting — all pipeline agents share ONE GitHub token, so author filtering is useless/dangerous; unmarked (human) comments are never touched. Fails safe: scan/mutation errors are caught and logged, never thrown.\n- Scope: directions 1+2 from Sam's plan only. Directions 3 (decision-log body section), 4 (artifact-first body), and the commit-hygiene squash note are deferred to a follow-up.\n\n## Test plan\n- `node scripts/run-flow-suite.cjs` (Lead-run; agents have no Workflow tool) — asserts trace includes `review-comment-minimized:IC_x` on a 2-round REQUIRED_CHANGES→LGTM flow with a `minimizedComments` fixture; negative control is the same flow with no fixture → zero `review-comment-minimized:` trace entries.\n- `python3 -m unittest discover plugins/backlog/tests` — all green.\n- `bash templates/test-canonical-guards.sh` — all green.\n- No Python files touched by this PR (JS-only change to `workflows/`).\n\n## Feature flag\nNone — no-opt-out hygiene pass on the existing review-loop seam, matching the plan's scope table.\n\n## Risk\nLow. Best-effort/non-throwing by construction (mirrors `reconcileMorganIssues`). Worst case on a `gh`/GraphQL hiccup: a comment simply stays visible (fail-safe), never mis-minimized, since targeting requires the literal `<!-- pipeline-review-round` marker prefix that only this pipeline ever writes.\n\n<!-- acceptance:start -->\n- [x] `node scripts/run-flow-suite.cjs` — all cases pass, incl. the 2 new minimize cases (trace assertion + negative control).\n- [x] `grep -n \"pipeline-review-round\" workflows/deliver-pipeline.js` returns >= 4 hits (marker const, helper filter, both Morgan prompts, Nick prompt).\n- [x] `minimizeSupersededReviewComments` filters on marker + `isMinimized==false` ONLY (no author filter) and contains no `throw` — confirm by reading the helper.\n- [x] Call order: minimize runs before BOTH Morgan spawns and, in the loop, AFTER Nick's push — confirm by reading source order.\n- [x] Lint clean and the pre-existing flow cases still green (no exact-trace regression).\n- [x] [human-gate] Dogfood: if THIS PR's review takes >=2 rounds, `gh pr view <pr> --json comments` shows round-0 verdict + Nick push-note as `isMinimized:true` while only the latest verdict stays visible.\n<!-- acceptance:end -->\n\n## Note\nNo further caveats — clean baseline, nothing deferred beyond what's listed in Scope above.\n\n"

function countOccurrences(string_, sub) {
  return String(string_).split(sub).length - 1
}

function countUncheckedBoxes(string_) {
  return (String(string_).match(/^\s*-\s*\[ \]/gm) || []).length
}

// T39 (#384, real named case) — the decision-log composer fed the REAL body of PR #385 through
// a REQUIRED_CHANGES→LGTM flow. Guards: markers stay singular, both round entries land, and the
// pre-existing acceptance boxes are untouched (no unchecked-box count drift).
await testCase('T39 decision-log real-case (PR #385 body) composition', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a'] }, { verdict: 'LGTM' }],
      prBody: PR385_BODY_REAL,
    },
  })
  const body = r.prBodyPreview || ''
  const errs = []
  if (countOccurrences(body, '<!-- acceptance:start -->') !== 1) errs.push('acceptance:start not exactly 1')
  if (countOccurrences(body, '<!-- acceptance:end -->') !== 1) errs.push('acceptance:end not exactly 1')
  if (countOccurrences(body, '<!-- decision-log:start -->') !== 1) errs.push('decision-log:start not exactly 1')
  if (!body.includes('- round 0 — REQUIRED_CHANGES (1 blocker)')) errs.push('missing round 0 entry')
  if (!body.includes('- round 1 — LGTM')) errs.push('missing round 1 entry')
  if (countUncheckedBoxes(body) !== countUncheckedBoxes(PR385_BODY_REAL)) errs.push('unchecked-box count drifted')
  return errs.length ? { ok: false, msg: errs.join('; ') } : { ok: true }
})

// T40 (#384, idempotence) — a 3-verdict flow must still leave exactly ONE decision-log block
// (re-running/re-composing never duplicates the markers).
await testCase('T40 decision-log idempotence (3-verdict flow, single block)', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['fix A'] },
        { verdict: 'REQUIRED_CHANGES', items: ['fix B'] },
        { verdict: 'LGTM' },
      ],
      prBody: PR385_BODY_REAL,
    },
  })
  const body = r.prBodyPreview || ''
  const n = countOccurrences(body, '<!-- decision-log:start -->')
  return n === 1 ? { ok: true } : { ok: false, msg: `expected exactly 1 decision-log:start, got ${n}` }
})

// T41 (#384, no trace regression) — decisionLog is populated as a SEPARATE return field while
// `trace` stays byte-identical to the pre-#384 shape (guards the 36 pre-existing exact-trace cases).
await testCase('T41 decisionLog populated while trace is unchanged (no regression)', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('decisionLog', r.decisionLog, ['- round 0 — LGTM'])
  const error2 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// ---------------------------------------------------------------------------
// Real-incident replay — commit-hygiene squash (squashBeforeHandoff)
// ---------------------------------------------------------------------------

// T42 — squash gate fires at 9 commits (a real observed count) when
// commitHygiene opts in.
await testCase('T42 squashBeforeHandoff fires at 9 commits (real #446 count)', async () => {
  const r = await run({
    mode: 'auto',
    config: { ...CONFIG, commitHygiene: { squashBeforeHandoff: true, maxCommits: 3 } },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }], squashCommits: 9 },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('trace', r.trace, `commit-squashed:${r.pr}`)
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T43 (negative control, two sub-assertions) — (a) below maxCommits with
// commitHygiene ON, (b) 9 commits with NO commitHygiene config at all (this repo's own
// default before opting in): both must yield ZERO commit-squashed: trace entries.
await testCase('T43 squash negative control (below threshold / commitHygiene unset) → zero entries', async () => {
  const rBelow = await run({
    mode: 'auto',
    config: { ...CONFIG, commitHygiene: { squashBeforeHandoff: true, maxCommits: 3 } },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }], squashCommits: 2 },
  })
  const rDefault = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }], squashCommits: 9 },
  })
  const squashedBelow = rBelow.trace.filter(t => String(t).startsWith('commit-squashed'))
  const squashedDefault = rDefault.trace.filter(t => String(t).startsWith('commit-squashed'))
  if (squashedBelow.length !== 0) return { ok: false, msg: `below-threshold: expected zero, got ${JSON.stringify(squashedBelow)}` }
  if (squashedDefault.length !== 0) return { ok: false, msg: `default-config (no commitHygiene): expected zero, got ${JSON.stringify(squashedDefault)}` }
  return { ok: true }
})

// Fixture for T44 (#384 review round 1 fix) — mirrors the EXACT shape Morgan reproduced the bug
// against: an indented/fenced illustrative copy of the decision-log markers inside "## What this
// ships", plus the real, unindented, workflow-owned marker pair at the end of the body.
const FENCED_EXAMPLE_BODY =
  'Closes #384\n\n## What this ships\n\n' +
  '1. **Decision log in the body** — after every Morgan verdict the workflow rewrites a\n' +
  '   marker-delimited block, so the round history survives #292\'s comment collapse:\n' +
  '   ```\n' +
  '   <!-- decision-log:start -->\n' +
  '   ## Decision log\n' +
  '   - round 0 — REQUIRED_CHANGES (2 blockers)\n' +
  '   - round 1 — LGTM\n' +
  '   <!-- decision-log:end -->\n' +
  '   ```\n\n' +
  '## Acceptance checklist\n\n' +
  '<!-- decision-log:start -->\n<!-- decision-log:end -->\n'

// T44 (#384, real defect fixed after Morgan's round-1 REQUIRED_CHANGES) — upsertDecisionLog's
// un-anchored indexOf() matched the INDENTED example inside "## What this ships" instead of the
// real column-0 trailing block, corrupting the example and leaving the real block empty forever.
// PR385_BODY_REAL (used by T39/T40) has ZERO decision-log markers of any kind, so it could never
// catch this — this fixture reproduces the exact indented-example shape that broke.
await testCase('T44 decision-log upsert ignores indented/fenced example, targets real column-0 block', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['x', 'y', 'z'] }],
      prBody: FENCED_EXAMPLE_BODY,
    },
  })
  const body = r.prBodyPreview || ''
  const errs = []
  // The fenced illustrative example must survive byte-for-byte — its made-up entries are untouched.
  if (!body.includes('   - round 0 — REQUIRED_CHANGES (2 blockers)')) errs.push('fenced example round-0 line was mutated/lost')
  if (!body.includes('   - round 1 — LGTM')) errs.push('fenced example round-1 line was mutated/lost')
  // The REAL trailing (column-0) block must carry the ACTUAL verdict just recorded, not the example's.
  const realBlock = body.match(/^<!-- decision-log:start -->\n([\s\S]*?)\n<!-- decision-log:end -->/m)
  if (!realBlock) errs.push('real column-0 decision-log block not found')
  else if (!realBlock[1].includes('- round 0 — REQUIRED_CHANGES (3 blockers)')) errs.push('real block missing the actual round-0 entry')
  // Exactly one REAL (unindented) start marker — the indented fenced copy must not count.
  const realStarts = (body.match(/^<!-- decision-log:start -->$/gm) || []).length
  if (realStarts !== 1) errs.push(`expected exactly 1 column-0 decision-log:start, got ${realStarts}`)
  return errs.length ? { ok: false, msg: errs.join('; ') } : { ok: true }
})

// ---------------------------------------------------------------------------
// #526 fixtures — artifact-proof gate (staleArtifactBlockers, callMorganGuarded)
// ---------------------------------------------------------------------------

// Real #518 incident shape: the acceptance box claimed a fresh parity re-run, but only the
// previous day's report was on disk. Reused across T45/T47 (mode:'semi' + proceedThrough:'dev'
// mirrors case 6's pattern — plan/dev pass through unpaused, review pauses at round 0 on the
// FIRST REQUIRED_CHANGES, which is exactly what the JS-side guard must produce by OVERTURNING
// Morgan's own LGTM — never by the simulate fixture claiming REQUIRED_CHANGES directly).
const ARTIFACT_PROOF_ITEM = '- [ ] LIVE PARITY RUN (executed by me, two real external sources, not mocks)'
const ARTIFACT_PROOF_PATH = '.pipeline/parity-run-2026-08-03T12:50:44.md'
const ARTIFACT_FLOOR = '2026-08-04T09:00:00Z'

// T45 (#526, the real case) — LGTM with a STALE declared proof must be overturned to
// REQUIRED_CHANGES by the workflow, not trusted from Morgan's own verdict.
await testCase('T45 artifact-proof gate overturns LGTM on a stale artifact (#518 replay)', async () => {
  const r = await run({
    mode: 'semi',
    proceedThrough: 'dev',
    simulate: {
      sam: 'GO',
      morgan: [{
        verdict: 'LGTM',
        artifactProofs: [{
          item: ARTIFACT_PROOF_ITEM,
          path: ARTIFACT_PROOF_PATH,
          exists: true,
          mtime: '2026-08-03T12:50:44Z', // predates the floor — stale
          bytes: 4096,
        }],
      }],
      artifactFloor: ARTIFACT_FLOOR,
    },
  })
  const error1 = eq('status', r.status, 'needs-revision')
  const error2 = eq('round', r.round, 0)
  const error3 = includes('items', r.items, ARTIFACT_PROOF_ITEM)
  const error4 = includes('trace', r.trace, 'artifact-proof-rejected:artifact-stale')
  const error = error1 || error2 || error3 || error4
  return error ? error : { ok: true }
})

// T46 (#526, negative control) — same proof, but stamped AFTER the floor: zero blockers,
// the LGTM stands, and the trace is byte-identical to a plain LGTM run (no guard entries).
await testCase('T46 artifact-proof gate negative control (fresh artifact → ready, exact trace)', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{
        verdict: 'LGTM',
        artifactProofs: [{
          item: ARTIFACT_PROOF_ITEM,
          path: ARTIFACT_PROOF_PATH,
          exists: true,
          mtime: '2026-08-04T10:29:49Z', // after the floor — fresh
          bytes: 4096,
        }],
      }],
      artifactFloor: ARTIFACT_FLOOR,
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T9619 (#619) — a timezone-less ISO mtime is read as machine-local time, not rejected no-valid-mtime.
// Dates sit days away from the floor so the result does not depend on the machine timezone.
await testCase('T9619 a timezone-less ISO mtime is parsed as machine-local time, not rejected no-valid-mtime (#619)', async () => {
  const proofWith = (mtime) => ({
    item: ARTIFACT_PROOF_ITEM,
    path: ARTIFACT_PROOF_PATH,
    exists: true,
    mtime,
    bytes: 4096,
  })
  const fresh = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM', artifactProofs: [proofWith('2026-08-10T10:29:49')] }],
      artifactFloor: ARTIFACT_FLOOR,
    },
  })
  const stale = await run({
    mode: 'semi',
    proceedThrough: 'dev',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM', artifactProofs: [proofWith('2026-07-30T12:50:44')] }],
      artifactFloor: ARTIFACT_FLOOR,
    },
  })
  const error1 = eq('fresh status', fresh.status, 'ready')
  const error2 = eq('fresh trace', fresh.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  const error3 = eq('stale status', stale.status, 'needs-revision')
  const error4 = includes('stale trace', stale.trace, 'artifact-proof-rejected:artifact-stale')
  const error5 = stale.trace.some((t) => String(t).includes('no-valid-mtime')) ? 'stale trace carries no-valid-mtime' : null
  const error = error1 || error2 || error3 || error4 || error5
  return error ? error : { ok: true }
})

// T47 (#526) — a declared artifact that does not EXIST on disk must overturn LGTM regardless
// of mtime/floor; the run stays paused, never reaching 'ready'.
await testCase('T47 artifact-proof gate overturns LGTM on a missing artifact', async () => {
  const r = await run({
    mode: 'semi',
    proceedThrough: 'dev',
    simulate: {
      sam: 'GO',
      morgan: [{
        verdict: 'LGTM',
        artifactProofs: [{
          item: ARTIFACT_PROOF_ITEM,
          path: ARTIFACT_PROOF_PATH,
          exists: false,
          mtime: '2026-08-04T10:29:49Z',
          bytes: 4096,
        }],
      }],
      artifactFloor: ARTIFACT_FLOOR,
    },
  })
  const errs = []
  if (r.status === 'ready') errs.push({ ok: false, msg: `status: expected never 'ready', got 'ready'` })
  const error2 = includes('trace', r.trace, 'artifact-proof-rejected:artifact-absent')
  if (error2) errs.push(error2)
  return errs.length ? errs[0] : { ok: true }
})

// T9007 (#7) — an item-less LGTM whose OWN artifact proof entry is unusable (empty artifact, malformed entry)
// is a defect no dev round can repair: the run escalates `artifact-proof-rejected` before any Nick dispatch.
// A stale proof (Nick can regenerate the artifact) keeps the REQUIRED_CHANGES overturn (control).
await testCase('T9007 an item-less LGTM whose own artifact proof is unusable escalates artifact-proof-rejected, no Nick round', async () => {
  const emptyProof = { item: ARTIFACT_PROOF_ITEM, path: ARTIFACT_PROOF_PATH, exists: true, mtime: '2026-08-04T10:29:49Z', bytes: 0 }
  const reasons = (r) => (Array.isArray(r.blockers) ? r.blockers.map((b) => b && b.reason) : r.blockers)
  // 1. initial review: a zero-byte artifact
  const a = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM', artifactProofs: [emptyProof] }], artifactFloor: ARTIFACT_FLOOR },
  })
  const a1 = eq('empty: status', a.status, 'escalate')
  const a2 = eq('empty: reason', a.reason, 'artifact-proof-rejected')
  const a3 = eq('empty: round', a.round, 0)
  const a4 = includes('empty: trace', a.trace || [], 'artifact-proof-rejected:artifact-empty')
  const a5 = eq('empty: blockers', reasons(a), ['artifact-empty'])
  // 2. initial review: a null (malformed) proof entry
  const b = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM', artifactProofs: [null] }], artifactFloor: ARTIFACT_FLOOR },
  })
  const b1 = eq('malformed: status', b.status, 'escalate')
  const b2 = eq('malformed: reason', b.reason, 'artifact-proof-rejected')
  const b3 = eq('malformed: round', b.round, 0)
  const b4 = includes('malformed: trace', b.trace || [], 'artifact-proof-rejected:malformed-proof')
  const b5 = eq('malformed: blockers', reasons(b), ['malformed-proof'])
  // 3. re-review loop: round 1 ran Nick for the first verdict, none after the rejected proof
  const c = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a'] }, { verdict: 'LGTM', artifactProofs: [emptyProof] }],
      artifactFloor: ARTIFACT_FLOOR,
    },
  })
  const c1 = eq('loop: status', c.status, 'escalate')
  const c2 = eq('loop: reason', c.reason, 'artifact-proof-rejected')
  const c3 = eq('loop: round', c.round, 1)
  const c4 = includes('loop: trace', c.trace || [], 'artifact-proof-rejected:artifact-empty')
  // 4. control: a stale proof is still repairable by Nick -> needs-revision, not escalate
  const d = await run({
    mode: 'semi',
    proceedThrough: 'dev',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM', artifactProofs: [{ ...emptyProof, mtime: '2026-08-03T12:50:44Z', bytes: 4096 }] }],
      artifactFloor: ARTIFACT_FLOOR,
    },
  })
  const d1 = eq('control: status', d.status, 'needs-revision')
  const d2 = includes('control: trace', d.trace || [], 'artifact-proof-rejected:artifact-stale')
  return a1 || a2 || a3 || a4 || a5 || nickTrace(a) || b1 || b2 || b3 || b4 || b5 || nickTrace(b)
    || c1 || c2 || c3 || c4 || d1 || d2 || { ok: true }
})

// T9007b (#7) — the escalation needs EVERY blocker to be a defect of Morgan's own proof entry, on an item-less LGTM
// (and only there): each case below pins one of those conditions, so loosening any of them fails the suite.
await testCase('T9007b artifact-proof-rejected escalation: every blocker own-defect, LGTM only, item-less only', async () => {
  const emptyProof = { item: ARTIFACT_PROOF_ITEM, path: ARTIFACT_PROOF_PATH, exists: true, mtime: '2026-08-04T10:29:49Z', bytes: 0 }
  const staleProof = { item: ARTIFACT_PROOF_ITEM + ' (second)', path: ARTIFACT_PROOF_PATH + '.2', exists: true, mtime: '2026-08-03T12:50:44Z', bytes: 4096 }
  const absentProof = { item: ARTIFACT_PROOF_ITEM + ' (third)', path: ARTIFACT_PROOF_PATH + '.3', exists: false, mtime: '2026-08-04T10:29:49Z', bytes: 4096 }
  const reasons = (r) => (Array.isArray(r.blockers) ? r.blockers.map((b) => b && b.reason) : r.blockers)
  const semi = (morgan) => run({ mode: 'semi', proceedThrough: 'dev', simulate: { sam: 'GO', morgan: [morgan], artifactFloor: ARTIFACT_FLOOR } })
  const auto = (morgan, extra = {}) => run({ mode: 'auto', ...extra, simulate: { sam: 'GO', morgan: [morgan], artifactFloor: ARTIFACT_FLOOR } })
  // a. mixed blockers (one own defect + one repairable by Nick) -> back to Nick, never an escalation
  const a = await semi({ verdict: 'LGTM', artifactProofs: [emptyProof, staleProof] })
  const a1 = eq('mixed empty+stale: status', a.status, 'needs-revision')
  const a2 = includes('mixed empty+stale: trace', a.trace || [], 'artifact-proof-rejected:artifact-empty')
  const a3 = includes('mixed empty+stale: trace', a.trace || [], 'artifact-proof-rejected:artifact-stale')
  const a4 = a.reason === 'artifact-proof-rejected' ? { ok: false, msg: 'mixed empty+stale: must not escalate artifact-proof-rejected' } : null
  const b = await semi({ verdict: 'LGTM', artifactProofs: [emptyProof, absentProof] })
  const b1 = eq('mixed empty+absent: status', b.status, 'needs-revision')
  const b2 = includes('mixed empty+absent: trace', b.trace || [], 'artifact-proof-rejected:artifact-absent')
  const b3 = b.reason === 'artifact-proof-rejected' ? { ok: false, msg: 'mixed empty+absent: must not escalate artifact-proof-rejected' } : null
  // b. a REQUIRED_CHANGES verdict with no items and an empty artifact: not an LGTM, so it goes to Nick
  const c = await semi({ verdict: 'REQUIRED_CHANGES', artifactProofs: [emptyProof] })
  const c1 = eq('required-changes: status', c.status, 'needs-revision')
  const c2 = includes('required-changes: trace', c.trace || [], 'artifact-proof-rejected:artifact-empty')
  const c3 = c.reason === 'artifact-proof-rejected' ? { ok: false, msg: 'required-changes: must not escalate artifact-proof-rejected' } : null
  // c. an LGTM that carries an item is not item-less: it goes to Nick
  const d = await semi({ verdict: 'LGTM', items: ['note'], artifactProofs: [emptyProof] })
  const d1 = eq('lgtm with an item: status', d.status, 'needs-revision')
  const d2 = includes('lgtm with an item: items', d.items || [], 'note')
  const d3 = d.reason === 'artifact-proof-rejected' ? { ok: false, msg: 'lgtm with an item: must not escalate artifact-proof-rejected' } : null
  // d. no path -> own defect
  const error = await auto({ verdict: 'LGTM', artifactProofs: [{ ...emptyProof, path: '', bytes: 4096 }] })
  const error1 = eq('no-path: status', error.status, 'escalate')
  const error2 = eq('no-path: reason', error.reason, 'artifact-proof-rejected')
  const error3 = eq('no-path: blockers', reasons(error), ['no-path'])
  // e. unparseable mtime -> own defect
  const f = await auto({ verdict: 'LGTM', artifactProofs: [{ ...emptyProof, mtime: 'yesterday', bytes: 4096 }] })
  const f1 = eq('no-valid-mtime: status', f.status, 'escalate')
  const f2 = eq('no-valid-mtime: reason', f.reason, 'artifact-proof-rejected')
  const f3 = eq('no-valid-mtime: blockers', reasons(f), ['no-valid-mtime'])
  // f. the board status is set to Blocked on the escalation (initial review and re-review), with the blockers listed
  const g1 = eq('no-path: last trace entry', error.trace[error.trace.length - 1], 'Blocked')
  const g2 = eq('no-valid-mtime: last trace entry', f.trace[f.trace.length - 1], 'Blocked')
  const h = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a'] }, { verdict: 'LGTM', artifactProofs: [emptyProof] }],
      artifactFloor: ARTIFACT_FLOOR,
    },
  })
  const h1 = eq('loop: status', h.status, 'escalate')
  const h2 = eq('loop: blockers', reasons(h), ['artifact-empty'])
  const h3 = eq('loop: last trace entry', h.trace[h.trace.length - 1], 'Blocked')
  // g. a review-entry run (existing PR) escalates the same way
  const index = await run({
    mode: 'auto',
    entryStage: 'review',
    prNumber: 227,
    simulate: { morgan: [{ verdict: 'LGTM', artifactProofs: [emptyProof] }], artifactFloor: ARTIFACT_FLOOR },
  })
  const index1 = eq('review entry: status', index.status, 'escalate')
  const index2 = eq('review entry: reason', index.reason, 'artifact-proof-rejected')
  const index3 = eq('review entry: pr', index.pr, 227)
  const index4 = eq('review entry: blockers', reasons(index), ['artifact-empty'])
  const index5 = eq('review entry: last trace entry', index.trace[index.trace.length - 1], 'Blocked')
  return a1 || a2 || a3 || a4 || b1 || b2 || b3 || c1 || c2 || c3 || d1 || d2 || d3 || error1 || error2 || error3
    || f1 || f2 || f3 || g1 || g2 || h1 || h2 || h3 || nickTrace(error) || nickTrace(f) || nickTrace(index)
    || index1 || index2 || index3 || index4 || index5 || { ok: true }
})

// T9005 (#5) — a proof file that is content of the PR head (`committedInPr: true`) has an mtime that predates
// the PR's last commit by construction: the mtime checks are skipped for it, and ONLY for it. Path, existence
// and size still apply; an untracked artifact (no flag, or a non-boolean flag) keeps the exact T45/T46/T47 rules.
await testCase('T9005 a proof committed in the PR skips the mtime checks; untracked artifacts keep the exact rules (#5)', async () => {
  const old = { item: ARTIFACT_PROOF_ITEM, path: ARTIFACT_PROOF_PATH, exists: true, mtime: '2026-08-03T12:50:44Z', bytes: 4096 } // predates ARTIFACT_FLOOR
  const semi = (artifactProofs) => run({ mode: 'semi', proceedThrough: 'dev', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM', artifactProofs }], artifactFloor: ARTIFACT_FLOOR } })
  const auto = (artifactProofs) => run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM', artifactProofs }], artifactFloor: ARTIFACT_FLOOR } })
  const rejected = (r) => (r.trace || []).some((t) => typeof t === 'string' && t.startsWith('artifact-proof-rejected'))
  // 1. committed in the PR + old mtime -> the LGTM stands
  const a = await auto([{ ...old, committedInPr: true }])
  const a1 = eq('committed+old mtime: status', a.status, 'ready')
  const a2 = eq('committed+old mtime: trace', a.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  const a3 = rejected(a) ? { ok: false, msg: 'committed+old mtime: no artifact-proof-rejected entry expected' } : null
  // 2. committed + unparseable mtime -> no-valid-mtime is skipped too
  const b = await auto([{ ...old, committedInPr: true, mtime: 'yesterday' }])
  const b1 = eq('committed+bad mtime: status', b.status, 'ready')
  // 3. the same proof without the flag is still overturned
  const c = await semi([{ ...old }])
  const c1 = eq('no flag: status', c.status, 'needs-revision')
  const c2 = includes('no flag: trace', c.trace || [], 'artifact-proof-rejected:artifact-stale')
  // 4. only a boolean true counts
  const d = await semi([{ ...old, committedInPr: 'true' }])
  const d1 = eq('string flag: status', d.status, 'needs-revision')
  const d2 = includes('string flag: trace', d.trace || [], 'artifact-proof-rejected:artifact-stale')
  // 5. committed but absent on disk -> still rejected
  const error = await semi([{ ...old, committedInPr: true, exists: false }])
  const error1 = eq('committed+absent: status', error.status, 'needs-revision')
  const error2 = includes('committed+absent: trace', error.trace || [], 'artifact-proof-rejected:artifact-absent')
  // 6. committed but empty -> still rejected (own defect: escalates, no Nick round)
  const f = await auto([{ ...old, committedInPr: true, bytes: 0 }])
  const f1 = eq('committed+empty: status', f.status, 'escalate')
  const f2 = eq('committed+empty: reason', f.reason, 'artifact-proof-rejected')
  const f3 = includes('committed+empty: trace', f.trace || [], 'artifact-proof-rejected:artifact-empty')
  // 7. committed but no path -> still rejected
  const g = await auto([{ ...old, committedInPr: true, path: '' }])
  const g1 = eq('committed+no path: status', g.status, 'escalate')
  const g2 = eq('committed+no path: reason', g.reason, 'artifact-proof-rejected')
  const g3 = includes('committed+no path: trace', g.trace || [], 'artifact-proof-rejected:no-path')
  // 8. the flag applies per proof, never to the whole list
  const second = { ...old, item: ARTIFACT_PROOF_ITEM + ' (second)', path: ARTIFACT_PROOF_PATH + '.2' }
  const h = await semi([{ ...old, committedInPr: true }, second])
  const h1 = eq('mixed: status', h.status, 'needs-revision')
  const h2 = includes('mixed: items', h.items || [], second.item)
  const h3 = (h.items || []).includes(ARTIFACT_PROOF_ITEM) ? { ok: false, msg: 'mixed: the committed proof must not be listed in items' } : null
  return a1 || a2 || a3 || b1 || c1 || c2 || d1 || d2 || error1 || error2 || f1 || f2 || f3 || nickTrace(f)
    || g1 || g2 || g3 || nickTrace(g) || h1 || h2 || h3 || { ok: true }
})

// T9005b (#5) — source-level: the MORGAN schema declares `committedInPr` as a boolean and the shared
// artifactProofStep asks for it (single constant, interpolated in both Morgan prompts).
await testCase('T9005b the MORGAN schema declares committedInPr and artifactProofStep asks for it (#5)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T9005b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const slice = (from, to) => {
    const index = source.indexOf(from)
    const index_ = index < 0 ? -1 : source.indexOf(to, index)
    return index < 0 || index_ < 0 ? '' : source.slice(index, index_)
  }
  const schema = slice('artifactProofs: {', 'itemOwners: {')
  const step = slice('const artifactProofStep =', '// Worktree freshness probe')
  const error1 = includes('schema field', schema, "committedInPr: { type: 'boolean' }")
  const error2 = includes('prompt clause names the field', step, 'committedInPr')
  const error3 = includes('prompt clause names the command', step, 'diff --name-only origin/')
  const error4 = eq('interpolations in the Morgan prompts', source.split('${artifactProofStep}').length - 1, 2)
  return (error1 || error2 || error3 || error4) ? (error1 || error2 || error3 || error4) : { ok: true }
})

// T9005c (#5) — a flagged proof must carry a positive numeric size: `bytes: 0` is rejected `artifact-empty`
// (a missing or non-numeric size is T9005f; the unflagged rule is untouched: T45/T46/T47 and T9005 cases c/d).
await testCase('T9005c a committedInPr proof needs a positive numeric size (#5)', async () => {
  const old = { item: ARTIFACT_PROOF_ITEM, path: ARTIFACT_PROOF_PATH, exists: true, mtime: '2026-08-03T12:50:44Z', bytes: 4096 }
  const auto = (p) => run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM', artifactProofs: [p] }], artifactFloor: ARTIFACT_FLOOR } })
  const cases = [
    ['bytes 0', { ...old, committedInPr: true, bytes: 0 }],
  ]
  for (const [name, p] of cases) {
    const r = await auto(p)
    const error = eq(`flagged ${name}: status`, r.status, 'escalate')
      || eq(`flagged ${name}: reason`, r.reason, 'artifact-proof-rejected')
      || includes(`flagged ${name}: trace`, r.trace || [], 'artifact-proof-rejected:artifact-empty')
    if (error) return error
  }
  const ok = await auto({ ...old, committedInPr: true, bytes: 1 })
  return eq('flagged bytes 1: status', ok.status, 'ready') || { ok: true }
})

// T9005f (#396) — a committed proof with no finite size gets its own reason (`artifact-size-missing`), still an own-proof
// defect: escalate, no Nick round. `bytes: 0` stays `artifact-empty`.
await testCase('T9005f a committedInPr proof without a finite size is rejected artifact-size-missing, not artifact-empty (#396)', async () => {
  const old = { item: ARTIFACT_PROOF_ITEM, path: ARTIFACT_PROOF_PATH, exists: true, mtime: '2026-08-03T12:50:44Z', bytes: 4096 }
  const auto = (p) => run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM', artifactProofs: [p] }], artifactFloor: ARTIFACT_FLOOR } })
  const noBytes = { ...old, committedInPr: true }
  delete noBytes.bytes
  const cases = [
    ['bytes missing', noBytes],
    ['bytes NaN', { ...old, committedInPr: true, bytes: NaN }],
    ["bytes '0'", { ...old, committedInPr: true, bytes: '0' }],
    ["bytes '4096'", { ...old, committedInPr: true, bytes: '4096' }],
  ]
  for (const [name, p] of cases) {
    const r = await auto(p)
    const error = eq(`flagged ${name}: status`, r.status, 'escalate')
      || eq(`flagged ${name}: reason`, r.reason, 'artifact-proof-rejected')
      || includes(`flagged ${name}: trace`, r.trace || [], 'artifact-proof-rejected:artifact-size-missing')
      || ((r.trace || []).includes('artifact-proof-rejected:artifact-empty') ? { ok: false, msg: `flagged ${name}: must not be reported artifact-empty` } : null)
      || nickTrace(r)
    if (error) return error
  }
  const zero = await auto({ ...old, committedInPr: true, bytes: 0 })
  return eq('flagged bytes 0: reason', zero.reason, 'artifact-proof-rejected')
    || includes('flagged bytes 0: trace', zero.trace || [], 'artifact-proof-rejected:artifact-empty')
    || { ok: true }
})

// T9005g (#454) — a probe-eval summary whose content digest Morgan checked (`contentFresh: true`) skips the mtime
// rules (a merge of the base branch makes a newer head without touching the evaluated content). Only a boolean true
// counts; path, existence and size still apply.
await testCase('T9005g a contentFresh proof skips the mtime checks; unflagged, non-boolean, absent and sizeless ones do not (#454)', async () => {
  const old = { item: ARTIFACT_PROOF_ITEM, path: ARTIFACT_PROOF_PATH, exists: true, mtime: '2026-08-03T12:50:44Z', bytes: 4096 }
  const semi = (artifactProofs) => run({ mode: 'semi', proceedThrough: 'dev', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM', artifactProofs }], artifactFloor: ARTIFACT_FLOOR } })
  const auto = (artifactProofs) => run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM', artifactProofs }], artifactFloor: ARTIFACT_FLOOR } })
  const rejected = (r) => (r.trace || []).some((t) => typeof t === 'string' && t.startsWith('artifact-proof-rejected'))
  const a = await auto([{ ...old, contentFresh: true }])
  const a1 = eq('contentFresh+old mtime: status', a.status, 'ready')
  const a2 = rejected(a) ? { ok: false, msg: 'contentFresh+old mtime: no artifact-proof-rejected entry expected' } : null
  const b = await auto([{ ...old, contentFresh: true, mtime: 'yesterday' }])
  const b1 = eq('contentFresh+bad mtime: status', b.status, 'ready')
  const c = await semi([{ ...old }])
  const c1 = eq('no flag: status', c.status, 'needs-revision')
  const c2 = includes('no flag: trace', c.trace || [], 'artifact-proof-rejected:artifact-stale')
  const d = await semi([{ ...old, contentFresh: 'true' }])
  const d1 = eq('string flag: status', d.status, 'needs-revision')
  const d2 = includes('string flag: trace', d.trace || [], 'artifact-proof-rejected:artifact-stale')
  const missing = await semi([{ ...old, contentFresh: true, exists: false }])
  const error1 = eq('contentFresh+absent: status', missing.status, 'needs-revision')
  const error2 = includes('contentFresh+absent: trace', missing.trace || [], 'artifact-proof-rejected:artifact-absent')
  const noBytes = { ...old, contentFresh: true }
  delete noBytes.bytes
  const f = await auto([noBytes])
  const f1 = includes('contentFresh+no bytes: trace', f.trace || [], 'artifact-proof-rejected:artifact-size-missing')
  let g1 = null, g2 = null
  const source = SUITE_ARGS.fpSource
  if (source) {
    const index = source.indexOf('artifactProofs: {')
    const schema = index < 0 ? '' : source.slice(index, source.indexOf('itemOwners: {', index))
    const step = source.slice(source.indexOf('const artifactProofStep ='), source.indexOf('// Worktree freshness probe'))
    g1 = includes('schema field', schema, "contentFresh: { type: 'boolean' }")
    g2 = includes('prompt clause names the command', step, 'eval-digest.cjs')
  }
  return a1 || a2 || b1 || c1 || c2 || d1 || d2 || error1 || error2 || f1 || g1 || g2 || { ok: true }
})

// T9005e (#229) — committedInPr is cross-checked against the PR's changed files (pr-state `files`): a flagged path
// outside the list is treated as untracked (mtime rules apply again); no list (older script, truncated) keeps today's behaviour.
await testCase("T9005e a committedInPr proof must appear in the PR's changed files (#229)", async () => {
  const old = { item: ARTIFACT_PROOF_ITEM, path: ARTIFACT_PROOF_PATH, exists: true, mtime: '2026-08-03T12:50:44Z', bytes: 4096, committedInPr: true }
  const withFiles = (artifactFloor, proof = old) => run({ mode: 'semi', proceedThrough: 'dev', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM', artifactProofs: [proof] }], artifactFloor } })
  const a = await withFiles({ floor: ARTIFACT_FLOOR, files: ['other.md'] })
  const a1 = eq('path absent from files: status', a.status, 'needs-revision')
  const a2 = includes('path absent from files: trace', a.trace || [], 'artifact-proof-rejected:artifact-stale')
  const b = await withFiles({ floor: ARTIFACT_FLOOR, files: [ARTIFACT_PROOF_PATH] })
  const b1 = eq('path in files: status', b.status, 'ready')
  const c = await withFiles({ floor: ARTIFACT_FLOOR, files: [ARTIFACT_PROOF_PATH] }, { ...old, path: './' + ARTIFACT_PROOF_PATH })
  const c1 = eq('./ spelling: status', c.status, 'ready')
  const d = await withFiles({ floor: ARTIFACT_FLOOR, files: [ARTIFACT_PROOF_PATH] }, { ...old, path: BASE.worktreePath + '/' + ARTIFACT_PROOF_PATH })
  const d1 = eq('worktree-absolute spelling: status', d.status, 'ready')
  const noList = await withFiles(ARTIFACT_FLOOR)
  const noList1 = eq('no list (string seam): status', noList.status, 'ready')
  const nullList = await withFiles({ floor: ARTIFACT_FLOOR, files: null })
  const nullList1 = eq('files null: status', nullList.status, 'ready')
  return a1 || a2 || b1 || c1 || d1 || noList1 || nullList1 || { ok: true }
})

// T9005d (#5) — source-level: both unconditional sentences of artifactProofStep carry the committed-in-PR
// qualifier, and the clause's command uses the same `git -C "<worktree>"` form as the regression-guard step.
await testCase('T9005d artifactProofStep qualifies both freshness sentences and uses git -C for the diff (#5)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T9005d: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const index = source.indexOf('const artifactProofStep =')
  const index_ = index < 0 ? -1 : source.indexOf('// Worktree freshness probe', index)
  const step = index < 0 || index_ < 0 ? '' : source.slice(index, index_)
  const error1 = eq('qualifier count', step.split('(except a file committed in the PR, below)').length - 1, 2)
  const error2 = includes('git -C form', step, 'git -C "${worktreePath}" diff --name-only origin/${baseBranch}...HEAD')
  return error1 || error2 || { ok: true }
})

// T48 (#526, back-compat) — an LGTM with NO artifactProofs declared (the pre-#526 shape every
// existing flow case uses) must be completely unaffected: zero extra agent calls, exact trace.
await testCase('T48 artifact-proof gate back-compat (no artifactProofs → unaffected)', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T49 — behindCount set → freshness note injected, trace + return field carry it.
await testCase('T49 worktree behind → freshness note surfaced (trace + worktreeBehind)', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }], behindCount: 21 },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('trace', r.trace, 'worktree-behind:21')
  const error3 = eq('worktreeBehind', r.worktreeBehind, 21)
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// T50 (negative control) — no behindCount declared → default 0, no note, unaffected trace.
await testCase('T50 worktree fresh (no behindCount) → no freshness note, worktreeBehind:0', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('worktreeBehind', r.worktreeBehind, 0)
  const error3 = r.trace.some(t => String(t).startsWith('worktree-behind:'))
    ? { ok: false, msg: `trace: expected no worktree-behind entry, got ${JSON.stringify(r.trace)}` }
    : null
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// T51 (#645, back-compat) — flag absent → the OFF path is byte-identical to pre-#645: no
// plan-audit* trace entry, exact legacy trace, status 'ready'.
await testCase('T51 planAudit absent → OFF, exact legacy trace, no plan-audit entries', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready'])
  const error3 = r.trace.some(t => String(t).startsWith('plan-audit'))
    ? { ok: false, msg: `trace: expected no plan-audit entry, got ${JSON.stringify(r.trace)}` }
    : null
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// T52 (#645) — planAudit:true + SOUND round 1 → ready, trace has plan-audit:SOUND, no amend.
await testCase('T52 planAudit:true SOUND round 1 → ready, plan-audit:SOUND, no amend', async () => {
  const r = await run({
    mode: 'auto',
    planAudit: true,
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      audit: { 1: { verdict: 'SOUND', findings: [] } },
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('trace', r.trace, 'plan-audit:SOUND')
  const error3 = r.trace.some(t => String(t).startsWith('plan-audit-amend:'))
    ? { ok: false, msg: `trace: expected no amend entry, got ${JSON.stringify(r.trace)}` }
    : null
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// T53 (#645) — S4 XSS replay shape: round 1 BLOCKING (SOUND-WITH-NOTES) sends ONE amendment,
// round 2 SOUND proceeds. Modeled on a real incident.
await testCase('T53 S4-shaped replay: blocking round 1 → one amend → SOUND round 2 → ready', async () => {
  const r = await run({
    mode: 'auto',
    planAudit: true,
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      planCheck: [{ verdict: 'CONFORMING' }, { verdict: 'CONFORMING' }],
      audit: {
        1: {
          verdict: 'SOUND-WITH-NOTES',
          findings: [{ severity: 'blocking', area: 'security', title: 'XSS', finding: 'f', fix: 'x', sources: ['https://docs.djangoproject.com/en/5.1/ref/utils/#django.utils.html.format_html'] }],
        },
        2: { verdict: 'SOUND', findings: [] },
      },
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const trace = r.trace
  const index1 = trace.indexOf('plan-audit:SOUND-WITH-NOTES')
  const index2 = trace.indexOf('plan-audit-amend:1')
  const index3 = trace.lastIndexOf('plan-audit:SOUND')
  const error2 = (index1 === -1 || index2 === -1 || index3 === -1 || !(index1 < index2 && index2 < index3))
    ? { ok: false, msg: `trace order wrong: ${JSON.stringify(trace)}` }
    : null
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T54 (#645) — NOT_SOUND twice (maxAuditRounds default 2) → escalate / plan-not-sound.
await testCase('T54 NOT_SOUND x2 (maxAuditRounds) → escalate plan-not-sound', async () => {
  const r = await run({
    mode: 'auto',
    planAudit: true,
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      planCheck: [{ verdict: 'CONFORMING' }, { verdict: 'CONFORMING' }],
      audit: {
        1: { verdict: 'NOT_SOUND', findings: [{ severity: 'blocking', title: 'bad', finding: 'f', fix: 'x' }] },
        2: { verdict: 'NOT_SOUND', findings: [{ severity: 'blocking', title: 'still bad', finding: 'f2', fix: 'x2' }] },
      },
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'plan-not-sound')
  const error3 = (Array.isArray(r.auditFindings) && r.auditFindings.length > 0)
    ? null : { ok: false, msg: `expected non-empty auditFindings, got ${JSON.stringify(r.auditFindings)}` }
  const error4 = eq('trace end', r.trace[r.trace.length - 1], 'Blocked')
  const error = error1 || error2 || error3 || error4
  return error ? error : { ok: true }
})

// T55 (#645) — a blocking round 1 forces one amendment; the terminal round 2 (maxAuditRounds
// default 2) carries only a NOTE → proceed, no ping-pong / no escalation.
await testCase('T55 terminal round notes-only → ready, no ping-pong', async () => {
  const r = await run({
    mode: 'auto',
    planAudit: true,
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      planCheck: [{ verdict: 'CONFORMING' }, { verdict: 'CONFORMING' }],
      audit: {
        1: { verdict: 'SOUND-WITH-NOTES', findings: [{ severity: 'blocking', title: 'real', finding: 'f', fix: 'x' }] },
        2: { verdict: 'SOUND-WITH-NOTES', findings: [{ severity: 'note', title: 'minor', finding: 'f2', fix: 'x2' }] },
      },
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = (r.trace.filter(t => t === 'plan-audit-amend:2').length === 0)
    ? null : { ok: false, msg: `expected no second amendment, got ${JSON.stringify(r.trace)}` }
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T56 (#645) — an unrecognized/absent verdict is malformed output and must never pass the gate.
await testCase('T56 malformed audit verdict → escalate plan-audit-malformed', async () => {
  const r = await run({
    mode: 'auto',
    planAudit: true,
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      audit: { 1: { findings: [] } },
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'plan-audit-malformed')
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T57 (#645) — config.planAudit:true + arg planAudit:false → OFF (explicit false beats config).
await testCase('T57 config.planAudit:true + arg planAudit:false → OFF', async () => {
  const r = await run({
    mode: 'auto',
    planAudit: false,
    config: { ...CONFIG, planAudit: true },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = r.trace.some(t => String(t).startsWith('plan-audit'))
    ? { ok: false, msg: `trace: expected no plan-audit entry, got ${JSON.stringify(r.trace)}` }
    : null
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T58 (#29) — branch-conformance guard: Nick reports a PR opened from the raw dispatch
// branch (a foreign-prefixed branch) instead of ${branchPrefix}issue-N => fail loud BEFORE Review.
// Repo-local mechanism, not shared with other deployments of this pipeline — numbered
// after the last ported/excluded reference case (T57) to avoid colliding with the T35
// slot reserved above for the excluded upstream review-comment-hygiene case.
// morgan absent on purpose: if the guard did not fire, the default LGTM fixture would
// mask the bug behind a plausible-looking 'ready'.
await testCase('T58 nick.branch = dispatch branch → escalate/branch-mismatch, no Review', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', nick: { prNumber: 777, branch: 'feat-issue-1' } },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'branch-mismatch')
  const error3 = eq('actualBranch', r.actualBranch, 'feat-issue-1')
  const error4 = eq('expectedBranch', r.expectedBranch, 'features/issue-1')
  const error5 = r.trace.includes('Review')
    ? { ok: false, msg: `trace must not include Review, got ${JSON.stringify(r.trace)}` }
    : null
  return (error1 || error2 || error3 || error4 || error5) ? (error1 || error2 || error3 || error4 || error5) : { ok: true }
})

// T59 (#71) — branch-check agent answers with prose naming the EXPECTED ref (the real incident
// shape: "PR #776 is on branch `features/issue-1`."). The guard must extract the bare ref out of
// the sentence and NOT escalate — this is the defect this issue fixes.
await testCase('T59 branch-check prose names the expected ref → no escalation', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      nick: { prNumber: 776, branch: 'features/issue-1' },
      branchCheckRaw: 'PR #776 is on branch `features/issue-1`.',
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = r.trace.includes('branch-check-normalized')
    ? null
    : { ok: false, msg: `trace must include branch-check-normalized, got ${JSON.stringify(r.trace)}` }
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T60 (#71) — branch-check agent answers with prose naming a DIFFERENT ref than expected. The
// guard must still escalate, and actualBranch must be the extracted BARE ref, never the sentence.
// morgan absent on purpose: if the guard did not fire, the default LGTM fixture would mask the bug.
await testCase('T60 branch-check prose names a different ref → escalate with bare actualBranch', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      nick: { prNumber: 776, branch: 'features/issue-1' },
      branchCheckRaw: 'PR #776 is on branch `feat-issue-1`.',
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'branch-mismatch')
  const error3 = eq('actualBranch', r.actualBranch, 'feat-issue-1')
  const error4 = eq('expectedBranch', r.expectedBranch, 'features/issue-1')
  const error5 = r.trace.includes('Review')
    ? { ok: false, msg: `trace must not include Review, got ${JSON.stringify(r.trace)}` }
    : null
  return (error1 || error2 || error3 || error4 || error5) ? (error1 || error2 || error3 || error4 || error5) : { ok: true }
})

// T61 (#71) — branch-check agent answers with an ambiguous sentence naming BOTH the wrong and the
// right ref. The guard must NOT guess (never read this as conforming) — it falls back to the
// schema-typed nick.branch, i.e. the guard's pre-agent-check behaviour.
await testCase('T61 branch-check answer ambiguous → falls back to nick.branch', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      nick: { prNumber: 776, branch: 'feat-issue-1' },
      branchCheckRaw: 'PR #776 head is `feat-issue-1`, expected `features/issue-1`.',
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('actualBranch', r.actualBranch, 'feat-issue-1')
  const error3 = r.trace.includes('branch-check-unparsed')
    ? null
    : { ok: false, msg: `trace must include branch-check-unparsed, got ${JSON.stringify(r.trace)}` }
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

// T61a (#131) — reproduces a real incident (re-routed to lgtmgate#126):
// real target-repo headRef ('feat/issue-1') differs from the expectedBranch built from the
// caller's stale config.branchPrefix ('features/issue-1', CONFIG.branchPrefix), BUT the
// worktree's own pipeline.config.json confirms 'feat/' as the real prefix → reconciled, no escalation.
await testCase('T61a config.branchPrefix stale on a cross-repo re-route (feat/ real, features/ configured) → reconciled, no escalation (#131)', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      nick: { prNumber: 127, branch: 'feat/issue-1' },
      configBranchPrefixRaw: 'feat/',
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = r.trace.includes('branch-check-reconciled')
    ? null
    : { ok: false, msg: `trace must include branch-check-reconciled, got ${JSON.stringify(r.trace)}` }
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T61b (#131, negative control) — the pipeline.config.json re-check does NOT confirm a different
// prefix (same value as the caller's config) and headRef is still a genuinely foreign branch: the
// guard must still escalate — proves reconciliation cannot mask a real mismatch (lgtmgate#29's
// original case).
await testCase('T61b pipeline.config.json re-check does not match either → still escalates (#131 negative control)', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { nick: { prNumber: 777, branch: 'feat-issue-1' }, configBranchPrefixRaw: 'features/' },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'branch-mismatch')
  const error3 = r.trace.includes('branch-check-reconciled')
    ? { ok: false, msg: `trace must NOT include branch-check-reconciled, got ${JSON.stringify(r.trace)}` }
    : null
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

// T61c (#131) — re-check fails (ERROR sentinel): treated as unavailable, guard falls back to its
// pre-#131 behaviour (escalate).
await testCase('T61c pipeline.config.json re-check returns ERROR sentinel → treated as unavailable, still escalates (#131)', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { nick: { prNumber: 777, branch: 'feat-issue-1' }, configBranchPrefixRaw: 'ERROR' },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('actualBranch', r.actualBranch, 'feat-issue-1')
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T105a (#139) — extends the reconcileStaleBranchPrefix principle above to baseBranch:
// on an entryStage:'dev' RESUME, the worktree's own pipeline.config.json reports a different
// baseBranch than the caller-supplied config → reconciled.
await testCase('T105a entryStage:dev resume / config baseBranch stale → reconciled (#139)', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'dev',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      configProjectRecheckRaw: JSON.stringify({ baseBranch: 'main' }),
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = r.trace.includes('config-baseBranch-reconciled')
    ? null
    : { ok: false, msg: `trace must include config-baseBranch-reconciled, got ${JSON.stringify(r.trace)}` }
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T105b (#139, cost-avoidance gate) — same configProjectRecheckRaw fixture but on a FRESH
// dispatch (entryStage:'plan', the default): the recheck must never fire — no reconciled
// marker in trace (mirrors the inverse fresh-vs-resume gate at the base-staleness preflight, T99/T100).
await testCase('T105b fresh dispatch (entryStage:plan) / configProjectRecheckRaw set → gate never fires, not reconciled (#139)', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      configProjectRecheckRaw: JSON.stringify({ baseBranch: 'main' }),
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = r.trace.includes('config-baseBranch-reconciled')
    ? { ok: false, msg: `trace must NOT include config-baseBranch-reconciled on a fresh dispatch, got ${JSON.stringify(r.trace)}` }
    : null
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T105c (#139) — entryStage:'dev' resume, re-check returns the ERROR sentinel: treated as
// unavailable, no throw, guard falls back to the caller-supplied baseBranch
// (pre-#139 behaviour) — mirrors T61c's ERROR-sentinel negative control.
await testCase('T105c entryStage:dev resume / configProjectRecheckRaw ERROR sentinel → no throw, not reconciled (#139)', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'dev',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      configProjectRecheckRaw: 'ERROR',
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = r.trace.includes('config-baseBranch-reconciled')
    ? { ok: false, msg: `trace must NOT include config-baseBranch-reconciled, got ${JSON.stringify(r.trace)}` }
    : null
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T105d (#270) — review-stage resume (entryStage:'review'), the worktree's own baseBranch differs
// from the launch config's: reconciled there too, and the run proceeds to ready.
await testCase('T105d entryStage:review resume / project baseBranch differs → reconciled (#270)', async () => {
  const r = await run({
    entryStage: 'review',
    prNumber: 267,
    simulate: {
      morgan: [{ verdict: 'LGTM' }],
      configProjectRecheckRaw: JSON.stringify({ baseBranch: 'main' }),
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = r.trace.includes('config-baseBranch-reconciled')
    ? null
    : { ok: false, msg: `trace must include config-baseBranch-reconciled, got ${JSON.stringify(r.trace)}` }
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// Repo-local mechanism, LOCAL —
// see the "local-mechanism notes" block above — numbered
// T44a rather than T44 because T44 is now a ported upstream decision-log case (see above),
// and numbered after the last ported reference case (T58) to avoid colliding with any
// reference slot.
// Offline-reachable: config is a workflow arg, so the traversal validator (§3.1-C
// safeLinkPath) throws BEFORE any agent() call — no simulate fixture needed for the
// throw path itself.
await testCase('T44a provision.extraLinks traversal segment rejected before any agent call', async () => {
  try {
    await run({ mode: 'auto', config: { ...CONFIG, provision: { extraLinks: [{ src: '../../x', dst: 'y' }] } } })
    return { ok: false, msg: 'expected run() to throw on a traversal extraLinks entry, it did not' }
  } catch (error) {
    if (!/Invalid provision\.extraLinks entry/.test(error.message)) {
      return { ok: false, msg: `expected "Invalid provision.extraLinks entry" in the thrown error, got: ${error.message}` }
    }
    return { ok: true }
  }
})

// F2 (claude-agent-pipeline#60 R7) — provision missing-script gate. A consumer worktree of
// config.repo (#363) can carry no scripts/provision-worktree.sh of its own: the JS branches
// STATICALLY on provisionLinks.length, never left to the agent to decide. No hard link
// configured -> loud skip, run continues; >=1 hard link configured -> loud hard fail, escalate.
// Simulate mode never executes the shell branch itself — it exercises the JS control flow
// around the { ok, skipped, exitCode } shape the agent would have reported for each branch.
await testCase('F2 provision missing-script gate: no links → skip and continue; hard link → escalate', async () => {
  const noLinksRun = await run({
    mode: 'auto',
    config: { ...CONFIG, provision: { extraLinks: [] } },
    simulate: {
      provision: { ok: true, exitCode: 0, skipped: true, linked: [], missing: [] },
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status (no links, script absent)', noLinksRun.status, 'ready')

  const hardLinkRun = await run({
    mode: 'auto',
    config: { ...CONFIG, provision: { extraLinks: [{ src: 'MAIN/.env', dst: '.env' }] } },
    simulate: {
      provision: { ok: false, exitCode: 2, skipped: false, linked: [], missing: [] },
    },
  })
  const error2 = eq('status (hard link, script absent)', hardLinkRun.status, 'escalate')
  const error3 = eq('reason (hard link, script absent)', hardLinkRun.reason, 'provision-failed')

  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// F3 pins that an optional-only config without a provisioning script skips loudly (hard links = 0),
// and that the optional pair travels after `--soft` (#313).
// Asserts on r.provisionCmdPreview (the statically composed command string), never on
// simulate.provision — that object bypasses parseProvisionOutput entirely and would prove nothing
// about the argv/condition this case exists to pin.
await testCase('F3 provision no-script branch on optional-only links: loud skip, soft pair passed after --soft', async () => {
  const r = await run({
    mode: 'auto',
    config: { ...CONFIG, provision: { extraLinks: [{ src: 'MAIN/.env', dst: '.env', optional: true }] } },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const p = r.provisionCmdPreview
  const error1 = includes('provisionCmdPreview', p, 'PROVISION-SKIPPED-NO-SCRIPT')
  const error2 = includes('provisionCmdPreview', p,
    'bash "$SCRIPT" "/tmp/lgtmgate-test" --soft "MAIN/.env" ".env"; else')
  const error3 = p.includes('PROVISION-NO-SCRIPT')
    ? { ok: false, msg: 'provisionCmdPreview: expected NOT to include "PROVISION-NO-SCRIPT"' }
    : null
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// Repo-local mechanism — see the
// "local-mechanism notes" block above, numbered T54a-T54d
// after the last local case (T44a) to avoid colliding with any reference slot. Replays
// P1's captured registry-gap harness signature (a thrown "agent type '<name>' not found"
// error) via simulate.agentTypeUnresolved and proves callAgentSafe's #54 fallback control
// flow: budget-gated (never buys a 3rd spawn), never fires on the last attempt, and never
// masks a generic death (case d) as a registry gap.
function theoTrace(trace) {
  return trace.filter(t => t === 'agent-type-unresolved:theo' || /^agent-died:theo:\d+$/.test(t))
}

await testCase('T54a agentType registry gap on attempt 1 -> persona-fallback succeeds, control status reached', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { agentTypeUnresolved: { theo: [1] }, sam: 'NO-GO' },
  })
  const error1 = eq('status', r.status, 'no-go')
  const error2 = eq('theo trace', theoTrace(r.trace), ['agent-died:theo:1', 'agent-type-unresolved:theo'])
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

await testCase('T54b agentType registry gap on attempt 1, persona-fallback attempt also dies -> diagnose-died', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { agentTypeUnresolved: { theo: [1] }, theo: 'DIE' },
  })
  const error1 = eq('status', r.status, 'diagnose-died')
  const error2 = eq('theo trace', theoTrace(r.trace), ['agent-died:theo:1', 'agent-type-unresolved:theo', 'agent-died:theo:2'])
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

await testCase('T54c build stamp travels on every terminal return, dryRun AND normal', async () => {
  const dry = await run({ dryRun: true, mode: 'manual' })
  const normal = await run({ mode: 'auto', simulate: { sam: 'NO-GO' } })
  const stampRe = /^\[pipeline\] lgtmgate@/
  const error1 = stampRe.test(dry.buildStamp)
    ? null : { ok: false, msg: `dryRun buildStamp does not match ${stampRe}: ${JSON.stringify(dry.buildStamp)}` }
  const error2 = stampRe.test(normal.buildStamp)
    ? null : { ok: false, msg: `normal-run buildStamp does not match ${stampRe}: ${JSON.stringify(normal.buildStamp)}` }
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

await testCase('T54d agentType registry gap on the LAST attempt -> budget wins, no fallback, no 3rd spawn', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { agentTypeUnresolved: { theo: [2] }, theo: 'DIE' },
  })
  const error1 = eq('status', r.status, 'diagnose-died')
  const error2 = eq('theo trace', theoTrace(r.trace), ['agent-died:theo:1', 'agent-died:theo:2'])
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T214 (#214) — native coverage for agentDeathRouting(), callAgentSafe( wiring and
// STRUCTURED_OUTPUT_MANDATE injection. Death routing + wiring run
// end-to-end via simulate.<role>:'DIE'; the pure function and the mandate are asserted from the
// pipeline source text (SUITE_ARGS.fpSource, passed by scripts/run-flow-suite.cjs).
await testCase('T214a sam dies twice (retry-safe) -> plan-died, resumable, agent-died sam:1 + sam:2', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'DIE' } })
  const samDied = (r.trace || []).filter(t => typeof t === 'string' && t.startsWith('agent-died:sam:'))
  const error1 = eq('status', r.status, 'plan-died')
  const error2 = eq('resumable', r.resumable, true)
  const error3 = eq('sam death trace', samDied, ['agent-died:sam:1', 'agent-died:sam:2'])
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

await testCase('T214b nick dies (side-effectful) -> dev-died, resumable, exactly one agent-died:nick:1', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', nick: 'DIE' } })
  const nickDied = (r.trace || []).filter(t => typeof t === 'string' && t.startsWith('agent-died:nick:'))
  const error1 = eq('status', r.status, 'dev-died')
  const error2 = eq('resumable', r.resumable, true)
  const error3 = eq('nick death trace', nickDied, ['agent-died:nick:1'])
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

await testCase('T214c agentDeathRouting() table extracted from source markers', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T214c: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const block = extractBetween(source, '// --- agentDeathRouting:start ---', '// --- agentDeathRouting:end ---')
  if (!block) return { ok: false, msg: 'agentDeathRouting:start/:end markers not found in pipeline source' }
  const route = new Function(block + '\nreturn agentDeathRouting')()
  const checks = [
    eq('sam attempt 1 retries', route('sam', 1), { action: 'retry' }),
    eq('probe attempt 1 retries (RETRY_SAFE, #82)', route('probe', 1), { action: 'retry' }),
    eq('probe attempt 2 fails (agent-died)', route('probe', 2), { action: 'fail', status: 'agent-died', resumable: true }),
    eq('sam attempt 2 fails', route('sam', 2), { action: 'fail', status: 'plan-died', resumable: true }),
    eq('nick never retried', route('nick', 1), { action: 'fail', status: 'dev-died', resumable: true }),
    eq('morgan never retried', route('morgan', 1), { action: 'fail', status: 'review-died', resumable: true }),
    eq('theo maxAttempts 1 fails', route('theo', 1, 1), { action: 'fail', status: 'diagnose-died', resumable: true }),
    eq('unknown role -> agent-died', route('nobody', 1), { action: 'fail', status: 'agent-died', resumable: true }),
    eq('non-integer attempt treated as 1', route('sam', 'x'), { action: 'retry' }),
    eq('maxAttempts 0 falls back to 2', route('sam', 1, 0), { action: 'retry' }),
    eq('maxAttempts 0 fallback still caps at 2', route('sam', 2, 0), { action: 'fail', status: 'plan-died', resumable: true }),
  ]
  return checks.find(c => c) || { ok: true }
})

// T272 (#82) — probeCommands() extracted from its source markers: both commands start with the
// cd prefix the attest hook accepts, the script is single-quoted, --verify adds --attest and no --cmd.
await testCase('T272 probeCommands() extracted from source markers (#82)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T272: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const block = extractBetween(source, '// --- probeCommands:start ---', '// --- probeCommands:end ---')
  if (!block) return { ok: false, msg: 'probeCommands:start/:end markers not found in pipeline source' }
  const pc = new Function(block + '\nreturn probeCommands')()
  const base = { worktreePath: '/wt/issue-7', issue: 7, name: 'provision', cmd: "echo 'hi'", label: 'provision', round: 0 }
  const withRoot = pc({ ...base, pluginRoot: '/plug' })
  const configWins = pc({ ...base, pluginRoot: '/plug', probeRunPath: '/cfg/probe-run.cjs' })
  const fallback = pc({ ...base })
  const att = "--attest '/wt/issue-7/.pipeline/probe-attest.jsonl'"
  const checks = [
    eq('run starts with cd prefix + quoted plugin script', withRoot.run.startsWith("cd '/wt/issue-7' && node '/plug/scripts/runtime/probe-run.cjs' "), true),
    eq('verify starts with the same prefix', withRoot.verify.startsWith("cd '/wt/issue-7' && node '/plug/scripts/runtime/probe-run.cjs' --verify "), true),
    eq('run carries --cmd with the quoted command', withRoot.run.includes("--cmd 'echo '\\''hi'\\'''"), true),
    eq('run has no --verify', withRoot.run.includes('--verify'), false),
    eq('verify has --attest <wt>/.pipeline/probe-attest.jsonl', withRoot.verify.includes(att), true),
    eq('verify has no --cmd', withRoot.verify.includes('--cmd'), false),
    eq('config.probeRunPath wins over pluginRoot', configWins.run.includes("node '/cfg/probe-run.cjs' "), true),
    eq('fallback is the worktree copy', fallback.run.includes("node '/wt/issue-7/scripts/runtime/probe-run.cjs' "), true),
    eq('same out dir in both', withRoot.run.includes("--out '/wt/issue-7/.pipeline/probes/issue-7'") && withRoot.verify.includes("--out '/wt/issue-7/.pipeline/probes/issue-7'"), true),
    eq('default run has no --no-reuse (provision record rule unchanged)', withRoot.run.includes('--no-reuse'), false),
    eq('noReuse run carries --no-reuse before --cmd (#83)', /--no-reuse --cmd /.test(pc({ ...base, pluginRoot: '/plug', noReuse: true }).run), true),
    // #338: cmdB64 replaces --cmd with one bare token (no quoting to re-type); the default output is unchanged
    ...(() => {
      const d = 'a'.repeat(64)
      const b = pc({ ...base, pluginRoot: '/plug', expectCmd: d, cmdB64: 'ZWNobyAnaGknCg==' }).run
      return [
        eq('cmdB64 run ends with --model haiku, not with the token (#485)', b.endsWith(' --model haiku') && !b.endsWith('ZWNobyAnaGknCg=='), true),
        eq('cmdB64 run carries --cmd-b64 <token> --expect-cmd <digest> (#338)', b.includes(` --cmd-b64 ZWNobyAnaGknCg== --expect-cmd ${d} `), true),
        eq('cmdB64 run has no --cmd flag and no quote after the token (#338, #485)', b.includes(' --cmd ') || b.slice(b.indexOf('--cmd-b64')).includes("'"), false),      ]
    })(),
    eq('noReuse never reaches the verify command', pc({ ...base, pluginRoot: '/plug', noReuse: true }).verify.includes('--no-reuse'), false),
    eq('preflightProbe passes noReuse: true to probe() (live state, #83)', /async function preflightProbe[\s\S]*?probe\('preflight', command, \{[\s\S]*?noReuse: true/.test(source), true),
    // #212: the digest the engine composed travels to the script, which refuses a copy that does not hash to it
    ...(() => {
      const digest = 'a'.repeat(63) + 'b'
      const gated = pc({ ...base, pluginRoot: '/plug', noReuse: true, expectCmd: digest })
      return [
        eq('expectCmd run carries --expect-cmd <digest> BEFORE --cmd (cmdOfPrompt still finds the command)', gated.run.includes(` --expect-cmd ${digest} --cmd `), true),
        eq('expectCmd never reaches the verify command', gated.verify.includes('--expect-cmd'), false),
        eq('the default run has no --expect-cmd', withRoot.run.includes('--expect-cmd'), false),
        eq('prWrite gates the command (gateCmd: true)', /async function prWrite[\s\S]*?probe\('pr-write', command, \{[\s\S]*?gateCmd: true/.test(source), true),
        eq('the plugin-version probe does not gate its command (a stale root must still answer)', source.split('\n').filter((l) => l.includes("probe('lines', pluginVersionCommand(pluginRoot)")).every((l) => !l.includes('gateCmd')), true),
        eq('preflightProbe does not gate its command', source.slice(source.indexOf('async function preflightProbe'), source.indexOf('async function prWrite')).includes('gateCmd'), false),
      ]
    })(),
  ]
  return checks.find(c => c) || { ok: true }
})

// T142 (#142) — the two remaining state-dependent probe calls read live state: neither may be answered
// from a stored record of an earlier launch.
await testCase('T142 live-state probes pass noReuse: true (provision-freshness, worktree-behind) (#142)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T142: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const checks = [
    eq('provision-freshness probe passes noReuse: true (live state, #142)', /probe\('provision-freshness',[\s\S]*?\{ label: 'provision-freshness', noReuse: true,/.test(source), true),
    eq('worktree-behind probe passes noReuse: true (live state, #142)', /probe\('git-rev-list-count',[\s\S]*?\{ label: `worktree-behind-\$\{pr\}`, noReuse: true,/.test(source), true),
  ]
  return checks.find(c => c) || { ok: true }
})

// T273 (#82) — the probe role has the same persona-in-prompt fallback as Theo, and the two fail-closed
// prerequisites carry a distinct reason: static checks on the source (no simulate seam exists for probe()).
await testCase('T273 probe(): persona fallback wired, no-attestation and probe-run-not-found reasons (#82)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T273: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const checks = [
    eq('probe call carries personaFallback: PROBE_PERSONA', /agentType: 'lgtmgate:probe'[^\n]*personaFallback: PROBE_PERSONA/.test(source), true),
    eq('PROBE_PERSONA is the probe-run copier persona', /const PROBE_PERSONA =[\s\S]*?probe-run\.cjs/.test(source), true),
    eq("no-attestation maps to its own probeReason", source.includes("verified.reason === 'no-attestation' ? 'no-attestation'"), true),
    eq('probe-run-not-found fails early', source.includes("if (!config.probeRunPath && !pluginRoot) return fail('probe-run-not-found')"), true),
    eq('escalation carries probeHint', source.includes('probeHint: PROBE_REASON_HINTS[provision.probeFailed]'), true),
  ]
  return checks.find(c => c) || { ok: true }
})

// T420a (#420) — every fail-closed probe reason the engine can raise has a one-line Lead remedy in PROBE_REASON_HINTS
// (agent-death is not one of them: it ends provision-died and carries no probeReason). Static: no seam exists for probe().
await testCase('T420a PROBE_REASON_HINTS holds a one-line remedy for every probe reason that reaches probeReason (#420)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T420a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const start = source.indexOf('const PROBE_RELAUNCH =')
  const end = source.indexOf('\nconst PROBE_SCHEMA')
  if (start < 0 || end < 0) return { ok: false, msg: 'PROBE_RELAUNCH / PROBE_REASON_HINTS block not found in pipeline source' }
  const hints = new Function(source.slice(start, end) + '\nreturn PROBE_REASON_HINTS')()
  const reasons = ['no-attestation', 'cmd-mismatch', 'probe-run-not-found', 'command-not-run', 'unparseable-line', 'name-mismatch',
    'unparseable-verify', 'verify-no-record', 'verify-sha-mismatch', 'verify-stale-attestation', 'sha-mismatch', 'line-mismatch']
  const checks = [
    eq('the table keys are exactly the reasons that reach probeReason', Object.keys(hints).sort().join(','), reasons.slice().sort().join(',')),
    ...reasons.map(r => eq(r + ': a non-empty one-line hint', typeof hints[r] === 'string' && hints[r].length > 0 && !hints[r].includes('\n'), true)),
    eq('agent-death has no hint (it ends provision-died, no probeReason)', 'agent-death' in hints, false),
  ]
  return checks.find(c => c) || { ok: true }
})

// T478 (#478) — a probe line with exit -1 and the empty-output digest (probe-run's refusal record) ends command-not-run on a
// read probe or a gated write alike (#848: the engine retries it once); a real different command stays cmd-mismatch.
const t478Fns = (source) => {
  const pStart = source.indexOf('const PROBE_LINE =')
  const pEnd = source.indexOf('function parseVerifyLine')
  const blk = extractBetween(source, '// --- probeNotRun:start ---', '// --- probeNotRun:end ---')
  if (pStart < 0 || pEnd < 0 || !blk) return null
  return new Function(source.slice(pStart, pEnd) + '\n' + blk + '\nreturn { parseProbeLine, probeNotRun, EMPTY_OUTPUT_SHA256 }')()
}
await testCase('T478a probeNotRun(): truth table over full PROBE lines (#478)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T478a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const f = t478Fns(source)
  if (!f) return { ok: false, msg: 'probeNotRun block or PROBE_LINE parser not found in pipeline source' }
  const empty = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
  const want = 'a'.repeat(64)
  const other = 'b'.repeat(64)
  const line = (exit, sha, command) => `PROBE name=lines exit=${exit} sha=${sha} cmd=${command} json={"lines":[]}`
  const verdict = (l) => f.probeNotRun(f.parseProbeLine(l), want)
  const checks = [
    eq('exit -1 + empty digest + other cmd', verdict(line(-1, empty, other)), true),
    eq('a refused gated write is command-not-run too (#848)', verdict(line(-1, empty, other)), true),
    eq('exit 0 + other cmd (the 151 shape) stays cmd-mismatch', verdict(line(0, 'c'.repeat(64), other)), false),
    eq('exit -1 + non-empty digest', verdict(line(-1, 'c'.repeat(64), other)), false),
    eq('exit 1 + empty digest', verdict(line(1, empty, other)), false),
    eq('exit -1 + empty digest + cmd equal to want', verdict(line(-1, empty, want)), false),
  ]
  return checks.find(c => c) || { ok: true }
})
await testCase('T478b probe(): command-not-run checked before cmd-mismatch, reads only, new hint, digest constant (#478)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T478b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const sha = extractBetween(source, '// --- sha256Hex:start ---', '// --- sha256Hex:end ---')
  const f = t478Fns(source)
  if (!sha || !f) return { ok: false, msg: 'sha256Hex or probeNotRun block not found in pipeline source' }
  const call = source.indexOf("if (probeNotRun(parsed, want)) return { reason: 'command-not-run', stderr: 'expect-cmd-mismatch' }")
  const mismatch = source.indexOf("if (parsed.cmd !== want) return { reason: 'cmd-mismatch' }")
  const hints = (() => {
    const from = source.indexOf('const PROBE_RELAUNCH =')
    const upTo = source.indexOf('\nconst PROBE_SCHEMA')
    return from < 0 || upTo < 0 ? null : new Function(source.slice(from, upTo) + '\nreturn PROBE_REASON_HINTS')()
  })()
  const hint = hints && hints['command-not-run']
  const checks = [
    eq('the remap call exists (read or gated write)', call >= 0, true),
    eq('it runs before the cmd-mismatch check', call >= 0 && call < mismatch, true),
    eq('the constant is sha256 of the empty string', f.EMPTY_OUTPUT_SHA256, new Function(sha + "\nreturn sha256Hex('')")()),
    eq('the command-not-run hint says the engine already ran the probe twice', typeof hint === 'string' && hint.includes('the engine ran the probe once more with a fresh agent'), true),
    eq('the hint is one line', typeof hint === 'string' && !hint.includes('\n'), true),
    eq('the hint says what to do when it repeats (#485)', typeof hint === 'string' && hint.includes('report the typed command'), true),
  ]
  return checks.find(c => c) || { ok: true }
})

// T486 (#486, #678) — a read probe that ends command-not-run, sha-mismatch, line-mismatch, unparseable-verify or
// unparseable-line runs once more with a fresh agent, through the same call site; no loop. A gated write (#848) is retried
// only for command-not-run, sha-mismatch, line-mismatch and unparseable-verify; never cmd-mismatch, name-mismatch or agent-death.
await testCase('T486 probe(): a read command-not-run is retried once through the single probe call site (#486)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T486: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const from = source.indexOf('async function probe(')
  const upTo = source.indexOf('// preflightProbe', from)
  const body = from < 0 || upTo < 0 ? '' : source.slice(from, upTo)
  const first = body.indexOf('let outcome = await attempt()')
  const condition = body.slice(first, body.indexOf('{', first + 30))
  const count = (needle) => body.split(needle).length - 1
  const hints = (() => {
    const a = source.indexOf('const PROBE_RELAUNCH =')
    const b = source.indexOf('\nconst PROBE_SCHEMA')
    return a < 0 || b < 0 ? null : new Function(source.slice(a, b) + '\nreturn PROBE_REASON_HINTS')()
  })()
  const checks = [
    eq('the probe body was found', first > 0, true),
    eq('the retry decision goes through the pure probeRetryable block with the gated flag', condition.includes('probeRetryable(outcome.reason, gateCommand)'), true),
    eq('exactly one retry call follows the first', count('await attempt()'), 2),
    eq('no loop around the retry', /\b(while|for)\s*\(/.test(body), false),
    eq('one probe call site', count("callAgentSafe('probe'"), 1),
    eq('the hint no longer carries the old single-relaunch advice', !String(hints && hints['command-not-run']).includes('relaunch' + ' once'), true),
  ]
  return checks.find(c => c) || { ok: true }
})

// T678 (#678, #848) — a read probe whose copy check failed runs once more; a gated write only when nothing ran or only the copy failed.
const t678Harness = (source, scripted, { isDeath = false } = {}) => {
  const pStart = source.indexOf('const PROBE_LINE =')
  const pEnd = source.indexOf('// guards:parser-end', pStart)
  const pFrom = source.indexOf('async function probe(')
  const pUpTo = source.indexOf('// #533: the reference', pFrom)
  if (pStart < 0 || pEnd < 0 || pFrom < 0 || pUpTo < 0) return null
  const names = ['sha256Hex', 'probeNotRun', 'base64Utf8', 'probeCommands']
  const blocks = names.map((n) => extractBetween(source, `// --- ${n}:start ---`, `// --- ${n}:end ---`))
  if (blocks.some((b) => !b)) return null
  const retry = (extractBetween(source, '// --- probeRetryable:start ---', '// --- probeRetryable:end ---') || '') + '\n' +
    (extractBetween(source, '// --- probeGateRefusal:start ---', '// --- probeGateRefusal:end ---') || '')
  const state = { calls: 0, logs: [], prompts: [] }
  const callAgentSafe = async (_name, prompt) => { state.prompts.push(prompt); const a = scripted[Math.min(state.calls, scripted.length - 1)]; state.calls += 1; return a }
  const body = source.slice(pStart, pEnd) + '\n' + blocks.join('\n') + '\n' + retry + '\n' + source.slice(pFrom, pUpTo) + '\nreturn probe'
  const build = new Function('config', 'pluginRoot', 'worktreePath', 'issue', 'trace', 'log', 'isAgentDeath', 'PROBE_SCHEMA', 'PROBE_PERSONA', 'callAgentSafe',
    body)
  const trace = []
  const probe = build({}, '/plugin', '/wt', 678, trace, (m) => state.logs.push(m), () => isDeath, {}, 'persona', callAgentSafe)
  return { probe, state, trace, sha256Hex: new Function(blocks[0] + '\nreturn sha256Hex')() }
}
const t678Line = (sha256Hex, command, json, { cmd } = {}) =>
  `PROBE name=pr-state exit=0 sha=${'d'.repeat(64)} cmd=${cmd || sha256Hex(command)} json=${json}`
await testCase('T678a probeRetryable(): truth table (#678)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T678a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const blk = extractBetween(source, '// --- probeRetryable:start ---', '// --- probeRetryable:end ---')
  if (!blk) return { ok: false, msg: 'probeRetryable block not found in pipeline source' }
  const retryable = new Function(blk + '\nreturn probeRetryable')()
  const five = ['command-not-run', 'sha-mismatch', 'line-mismatch', 'unparseable-verify', 'unparseable-line']
  const other = ['cmd-mismatch', 'name-mismatch', 'agent-death', 'no-attestation', 'verify-sha-mismatch']
  const gatedRetried = ['command-not-run', 'sha-mismatch', 'line-mismatch', 'unparseable-verify']
  const checks = [
    ...five.map((r) => eq(`${r} on a read is retried`, retryable(r, false), true)),
    ...gatedRetried.map((r) => eq(`${r} on a gated write is retried (#848)`, retryable(r, true), true)),
    ...[...other, 'unparseable-line'].map((r) => eq(`${r} on a gated write is not retried`, retryable(r, true), false)),
    ...other.map((r) => eq(`${r} is not retried`, retryable(r, false), false)),
  ]
  return checks.find(c => c) || { ok: true }
})
await testCase('T932a probeGateRefusal(): a gated write needs noReuse (#932)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T932a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const blk = extractBetween(source, '// --- probeGateRefusal:start ---', '// --- probeGateRefusal:end ---')
  if (!blk) return { ok: false, msg: 'probeGateRefusal block not found in pipeline source' }
  const refusal = new Function(blk + '\nreturn probeGateRefusal')()
  const checks = [
    eq('gated + noReuse false is refused by name', refusal(true, false), 'gated-write-needs-no-reuse'),
    eq('gated + noReuse true runs', refusal(true, true), null),
    eq('ungated + noReuse false runs', refusal(false, false), null),
    eq('ungated + noReuse true runs', refusal(false, true), null),
    eq('probe() calls the guard with its own options', source.includes('probeGateRefusal(gateCommand, noReuse)'), true),
  ]
  return checks.find(c => c) || { ok: true }
})
await testCase('T678b probe(): the captured window-start pair of the canary run ends with the nonce in hand after one retry (#678)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T678b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const command = "bash '/plugin/scripts/runtime/pr-state.sh' '--pr' '64' '--worktree' '/wt' '--mint-nonce' '1'"
  // The window-start PROBE line of canary scenario B (issue 62, pull request 64): the nonce 1284fbb9d3de3559 and a files list
  // starting with src; the VERIFY the probe agent copied carried six extra characters (":"src) after "files":["src.
  const json = '{"nonce":"1284fbb9d3de3559","pr":64,"files":["src/a.js","src/b.js"],"comments":[]}'
  const h0 = t678Harness(source, [{}])
  if (!h0) return { ok: false, msg: 'probe harness blocks not found in pipeline source' }
  const line = t678Line(h0.sha256Hex, command, json)
  const altered = 'VERIFY ok line=' + line.replace('"files":["src', '"files":["src":"src')
  const good = 'VERIFY ok line=' + line
  const h = t678Harness(source, [{ line, verify: altered }, { line, verify: good }])
  const parse = new Function(source.slice(source.indexOf('const PROBE_LINE ='), source.indexOf('// guards:parser-end', source.indexOf('const PROBE_LINE '))) + '\nreturn { parseProbeLine, parseVerifyLine }')()
  const result = await h.probe('pr-state', command, { label: 'window-start', round: 0, noReuse: true, onFail: () => null })
  const checks = [
    eq('the PROBE line parses', parse.parseProbeLine(line) !== null, true),
    eq('the inner altered line does not parse', parse.parseProbeLine(parse.parseVerifyLine(altered).line), null),
    eq('the probe agent is called twice', h.state.calls, 2),
    eq('the nonce is in hand after the retry', result && result.json && result.json.nonce, '1284fbb9d3de3559'),
  ]
  return checks.find(c => c) || { ok: true }
})
await testCase('T678c probe(): two copy-mismatches end fail-open naming the reason; a gated write is retried once too (#678, #848)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T678c: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const command = 'bash /plugin/xyz.sh' // 19 bytes: its base64 already ends with `==`, a gated send adds nothing (#846)
  const json = '{"files":["src/a.js"]}'
  const h0 = t678Harness(source, [{}])
  if (!h0) return { ok: false, msg: 'probe harness blocks not found in pipeline source' }
  const line = t678Line(h0.sha256Hex, command, json)
  const altered = { line, verify: 'VERIFY ok line=' + line.replace('"files":["src', '"files":["src":"src') }
  const probeRun = async (scripted, options = {}, harnessOptions) => {
    const h = t678Harness(source, scripted, harnessOptions)
    const reasons = []
    await h.probe('pr-state', command, { label: 'window-start', onFail: (r) => { reasons.push(r); return null }, ...options })
    return { calls: h.state.calls, reasons }
  }
  const two = await probeRun([altered, altered])
  const gated = await probeRun([altered, altered], { gateCmd: true, noReuse: true })
  const lineMismatch = await probeRun([{ line, verify: 'VERIFY ok line=' + line.replace('"src/a.js"', '"src/b.js"') }])
  const unparseableVerify = await probeRun([{ line, verify: '' }])
  const unparseableLine = await probeRun([{ line: '', verify: '' }])
  const otherCommand = await probeRun([{ line: t678Line(h0.sha256Hex, command, json, { cmd: 'e'.repeat(64) }), verify: 'VERIFY ok line=x' }])
  const death = await probeRun([altered], {}, { isDeath: true })
  const from = source.indexOf("const r = await probe('pr-state'")
  const onFailBody = from < 0 ? '' : source.slice(from, source.indexOf('})', from))
  const checks = [
    eq('two sha-mismatches: two calls', two.calls, 2),
    eq('two sha-mismatches: onFail once with the reason', two.reasons, ['sha-mismatch']),
    eq('a gated write is called twice (#848)', gated.calls, 2),
    eq('a gated write still fails with the reason after the second call', gated.reasons, ['sha-mismatch']),
    eq('line-mismatch is retried once', lineMismatch.calls, 2),
    eq('unparseable-verify is retried once', unparseableVerify.calls, 2),
    eq('unparseable-line is retried once', unparseableLine.calls, 2),
    eq('cmd-mismatch is not retried', otherCommand.calls, 1),
    eq('agent-death is not retried', death.calls, 1),
    eq('the prState onFail pushes the reason to the trace', onFailBody.includes('probe-failed:pr-state:') && onFailBody.includes('trace.push'), true),
  ]
  return checks.find(c => c) || { ok: true }
})

// T848 (#848) — a gated write that ran nothing, or whose result copy failed, is tried once more; the retry omits --no-reuse.
const t848Setup = (source) => {
  const command = 'bash /plugin/xyz.sh' // 19 bytes: its base64 already ends with `==`, padForBase64 adds nothing
  const h0 = t678Harness(source, [{}])
  if (!h0) return null
  const sha = h0.sha256Hex
  const line = t678Line(sha, command, '{"ok":true}')
  const exact = { line, verify: 'VERIFY ok linesha=' + sha(line) }
  const miscopy = { line: line.replace('"ok":true', '"ok":false'), verify: exact.verify }
  const empty = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
  const refused = { line: `PROBE name=pr-state exit=-1 sha=${empty} cmd=${'e'.repeat(64)} json=null`, verify: '' }
  const runProbe = async (scripted, options = {}) => {
    const h = t678Harness(source, scripted)
    const reasons = []
    const result = await h.probe('pr-state', command, { label: 'pr-write', noReuse: true, gateCmd: true, onFail: (r) => { reasons.push(r); return null }, ...options })
    return { calls: h.state.calls, reasons, result, prompts: h.state.prompts }
  }
  return { exact, miscopy, refused, run: runProbe }
}
await testCase('T848a probe(): a gated write whose VERIFY copy was wrong is run once more and the digest-proved copy is returned (#848)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T848a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const t = t848Setup(source)
  if (!t) return { ok: false, msg: 'probe harness blocks not found in pipeline source' }
  const retried = await t.run([t.miscopy, t.exact])
  const twice = await t.run([t.miscopy, t.miscopy])
  const checks = [
    eq('a mis-copied line: two calls, no failure', [retried.calls, retried.reasons], [2, []]),
    eq('the parsed result of the exact copy is returned', retried.result && retried.result.json, { ok: true }),
    eq('two mis-copies still fail with line-mismatch, two calls', [twice.calls, twice.reasons], [2, ['line-mismatch']]),
  ]
  return checks.find(c => c) || { ok: true }
})
await testCase('T848b probe(): a refused gated write is attempted once more; a second refusal still fails (#848)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T848b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const t = t848Setup(source)
  if (!t) return { ok: false, msg: 'probe harness blocks not found in pipeline source' }
  const retried = await t.run([t.refused, t.exact])
  const twice = await t.run([t.refused, t.refused])
  const checks = [
    eq('refused then exact: two calls, no failure', [retried.calls, retried.reasons], [2, []]),
    eq('the parsed result is returned', retried.result && retried.result.json, { ok: true }),
    eq('refused twice: onFail once with command-not-run, two calls', [twice.calls, twice.reasons], [2, ['command-not-run']]),
  ]
  return checks.find(c => c) || { ok: true }
})
await testCase('T848c probe(): the retry of a gated write omits --no-reuse; a read retry keeps its prompt (#848)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T848c: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const t = t848Setup(source)
  if (!t) return { ok: false, msg: 'probe harness blocks not found in pipeline source' }
  const gated = await t.run([t.miscopy, t.exact])
  const read = await t.run([t.miscopy, t.exact], { gateCmd: false })
  const notRun = await t.run([t.refused, t.exact])
  const checks = [
    eq('after command-not-run the retry keeps --no-reuse (no record of this call to reuse)', notRun.prompts[1].includes('--no-reuse'), true),
    eq('the first prompt of a gated write holds --no-reuse', gated.prompts[0].includes('--no-reuse'), true),
    eq('its retry does not', gated.prompts[1].includes('--no-reuse'), false),
    eq('the retry keeps the expect-cmd guard', gated.prompts[1].includes('--expect-cmd'), true),
    eq('a read probe retry keeps its first prompt', read.prompts[1], read.prompts[0]),
  ]
  return checks.find(c => c) || { ok: true }
})

await testCase('T848d probe(): a gated write carries one call id on its run and verify commands, the retry carries the same, a read carries none (#848)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T848d: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const t = t848Setup(source)
  if (!t) return { ok: false, msg: 'probe harness blocks not found in pipeline source' }
  const gated = await t.run([t.miscopy, t.exact])
  const read = await t.run([t.miscopy, t.exact], { gateCmd: false })
  const other = await t.run([t.exact], { label: 'pr-write-other' })
  const calls = (prompt) => [...prompt.matchAll(/ --call ([0-9a-f]{12})(?= )/g)].map((m) => m[1])
  const first = calls(gated.prompts[0])
  const checks = [
    eq('the first prompt carries one call id on its run and its verify command', first.length, 2),
    eq('both commands carry the same id', first[0], first[1]),
    eq('the retry carries the same id twice', calls(gated.prompts[1]), [first[0], first[0]]),
    eq('a read carries no call id', [calls(read.prompts[0]), calls(read.prompts[1])], [[], []]),
    eq('another label gives another id', calls(other.prompts[0])[0] !== first[0], true),
    eq('the id follows --parser on the run command', gated.prompts[0].includes(` --parser pr-state --call ${first[0]} `), true),
  ]
  return checks.find(c => c) || { ok: true }
})

// T699 (#699) — the VERIFY line carries the sha256 of the PROBE line instead of repeating it, so only one long copy is left to a
// model; the former `VERIFY ok line=` form still parses. The two window-start PROBE lines are those of the #624 incident (the
// nonces 23390997b672f26e and 50ac10fe42b82c55 on the same read).
const T699_JSON = (nonce, now) => '{"now":"' + now + '","headRefName":"feat/issue-624","bodyDigest":"ed6039ae3ac1","acceptanceChecked":[],' +
  '"files":["README.md","templates/test-deliver-pipeline.js","workflows/deliver-pipeline.js"],"acceptanceOpen":5,"nonce":"' + nonce + '","forgeable":false}'
await testCase('T699a probe(): a digest VERIFY keeps the nonce, a PROBE line altered by one character is refused, the former form still passes (#699)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T699a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const command = "bash '/plugin/scripts/runtime/pr-state.sh' '--pr' '693' '--worktree' '/wt' '--mint-nonce' '1'"
  const h0 = t678Harness(source, [{}])
  if (!h0) return { ok: false, msg: 'probe harness blocks not found in pipeline source' }
  const first = t678Line(h0.sha256Hex, command, T699_JSON('23390997b672f26e', '2026-11-20T16:59:21Z'))
  const second = t678Line(h0.sha256Hex, command, T699_JSON('50ac10fe42b82c55', '2026-11-20T16:59:37Z'))
  const digest = (line) => 'VERIFY ok linesha=' + h0.sha256Hex(line)
  const alter = (line) => line.replace('16:59:37Z', '16:59:38Z')
  const replay = async (scripted) => {
    const h = t678Harness(source, scripted)
    const reasons = []
    const result = await h.probe('pr-state', command, { label: 'window-start', round: 0, noReuse: true, onFail: (r) => { reasons.push(r); return null } })
    return { calls: h.state.calls, reasons, nonce: result && result.json && result.json.nonce }
  }
  const exact = await replay([{ line: first, verify: digest(first) }])
  const oneChar = await replay([{ line: alter(second), verify: digest(second) }])
  const retried = await replay([{ line: alter(second), verify: digest(second) }, { line: second, verify: digest(second) }])
  const former = await replay([{ line: second, verify: 'VERIFY ok line=' + second }])
  const parse = new Function(source.slice(source.indexOf('const PROBE_LINE ='), source.indexOf('// guards:parser-end', source.indexOf('const PROBE_LINE '))) + '\nreturn { parseVerifyLine }')()
  const sha = h0.sha256Hex(second)
  const checks = [
    eq('the exact first line with its digest: one call, the nonce 23390997b672f26e', [exact.calls, exact.reasons, exact.nonce], [1, [], '23390997b672f26e']),
    eq('a line altered by one character twice: line-mismatch, two calls, no nonce', [oneChar.calls, oneChar.reasons, oneChar.nonce], [2, ['line-mismatch'], undefined]),
    eq('altered then exact: one retry, the nonce 50ac10fe42b82c55', [retried.calls, retried.reasons, retried.nonce], [2, [], '50ac10fe42b82c55']),
    eq('the former VERIFY ok line= form is accepted', [former.calls, former.reasons, former.nonce], [1, [], '50ac10fe42b82c55']),
    eq('parseVerifyLine reads the digest form', parse.parseVerifyLine('VERIFY ok linesha=' + sha), { ok: true, lineSha: sha }),
    eq('a short, upper-case or padded digest does not parse', ['VERIFY ok linesha=' + sha.slice(1), 'VERIFY ok linesha=' + sha.toUpperCase(), 'VERIFY ok linesha= ' + sha].map((t) => parse.parseVerifyLine(t)), [null, null, null]),
    eq('the former form still parses', parse.parseVerifyLine('VERIFY ok line=' + second), { ok: true, line: second }),
  ]
  return checks.find(c => c) || { ok: true }
})
// T485a (#485) — the composed plugin-version probe command does not end with the long base64 token: a stray closing
// quote a small model appends then lands on a short flag value, never on the token.
await testCase('T485a composed plugin-version probe command does not end with the --cmd-b64 token (#485)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T485a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const probeBlock = extractBetween(source, '// --- probeCommands:start ---', '// --- probeCommands:end ---')
  const base64Block = extractBetween(source, '// --- base64Utf8:start ---', '// --- base64Utf8:end ---')
  const versionBlock = extractBetween(source, '// --- pluginVersion:start ---', '// --- pluginVersion:end ---')
  const digestBlock = extractBetween(source, '// --- sha256Hex:start ---', '// --- sha256Hex:end ---')
  if (!probeBlock || !base64Block || !versionBlock || !digestBlock) return { ok: false, msg: 'probeCommands, base64Utf8, pluginVersion or sha256Hex block not found in pipeline source' }
  const engine485 = new Function([probeBlock, base64Block, versionBlock, digestBlock].join('\n') + '\nreturn { probeCommands, base64Utf8, pluginVersionCommand, sha256Hex }')()
  const command485 = engine485.pluginVersionCommand('/plug')
  const token485 = engine485.base64Utf8(command485)
  const line485 = engine485.probeCommands({ worktreePath: '/wt/issue-7', issue: 7, pluginRoot: '/plug', name: 'plugin-version', cmd: command485, label: 'plugin-version', round: 0, expectCmd: engine485.sha256Hex(command485), cmdB64: token485 }).run
  const checks = [
    eq('the token is in the line', line485.includes(` --cmd-b64 ${token485} `), true),
    eq('the line does not end with the token', line485.endsWith(token485), false),
    eq('the line ends with a short flag value', line485.endsWith(' --model haiku'), true),
    eq('a stray quote would follow no long token', line485.endsWith(`${token485}'`), false),
  ]
  return checks.find(c => c) || { ok: true }
})

// T846 (#846) — a command sent as base64 is completed with spaces until its token ends with canonical `==`.
await testCase('T846 a base64 probe command is padded to a canonical == token (#846)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T846: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const block = extractBetween(source, '// --- base64Utf8:start ---', '// --- base64Utf8:end ---')
  if (!block) return { ok: false, msg: 'base64Utf8 block not found in pipeline source' }
  const f = new Function(block + '\nreturn { base64Utf8, padForBase64 }')()
  const commands = ['echo a', 'echo ab', 'echo abc', "echo 'é'"]
  const checks = [
    eq('every token ends with ==', commands.every(c => f.base64Utf8(f.padForBase64(c)).endsWith('==')), true),
    eq('only spaces are added, two at most', commands.every(c => f.padForBase64(c).trimEnd() === c && f.padForBase64(c).length - c.length <= 2), true),
    eq('probe() sends and hashes the padded command', source.includes('const sent = b64 || gateCommand ? padForBase64(command) : command'), true),
  ]
  return checks.find(c => c) || { ok: true }
})

// T485b (#485) — the probe prompt tells the copier nothing follows the last character of a command.
await testCase('T485b probe prompt says nothing follows the last character of a command (#485)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T485b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const checks = [
    eq('the sentence is in the engine source exactly once', source.split('nothing follows its last character').length - 1, 1),
  ]
  return checks.find(c => c) || { ok: true }
})

// T490a (#490) — the base64 token the probe agent copies stays short: the two long inline commands became scripts run
// by path, so no composed probe b64 value passes 200 characters (realistic roots), and the line still ends on --model haiku.
await testCase('T490a every composed probe b64 value is at most 200 characters (#490)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T490a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const blocks = ['probeCommands', 'base64Utf8', 'pluginVersion', 'sessionRoot', 'planDigest', 'sha256Hex'].map((n) => extractBetween(source, `// --- ${n}:start ---`, `// --- ${n}:end ---`))
  if (blocks.some((b) => !b)) return { ok: false, msg: 'probeCommands, base64Utf8, pluginVersion, sessionRoot, planDigest or sha256Hex block not found in pipeline source' }
  const engine = new Function(blocks.join('\n') + '\nreturn { probeCommands, base64Utf8, pluginVersionCommand, sessionRootCommand, planDigestCommand, sha256Hex }')()
  const plugin = '/opt/tools/plugins/cache/market/lgtmgate/1.3.0-beta.54'   // 55 characters
  const session = '/work/apps/some-long-repository-name/main-checkout'         // 43+ characters
  const commands = [engine.pluginVersionCommand(plugin), engine.sessionRootCommand(session), engine.planDigestCommand(490)]
  const checks = []
  for (const command of commands) {
    const token = engine.base64Utf8(command)
    const line = engine.probeCommands({ worktreePath: '/work/worktrees/some-repository/issue-490', issue: 490, pluginRoot: plugin, name: 'lines', cmd: command, label: 'x', round: 0, noReuse: true, expectCmd: engine.sha256Hex(command), cmdB64: token }).run
    checks.push(eq(`b64 of ${command.slice(0, 40)}... is at most 200 characters (got ${token.length})`, token.length <= 200, true))
    checks.push(eq('the run line ends with --model haiku', line.endsWith(' --model haiku'), true))
  }
  checks.push(eq('no command is an inline program', commands.some((c) => c.includes(' -e ')), false))
  checks.push(eq('the plan-digest b64 is at most 64 characters (#700)', engine.base64Utf8(engine.planDigestCommand(490)).length <= 64, true))
  return checks.find(c => c) || { ok: true }
})

// T546a (#546) — the session-root command no longer carries the plugin path (the gate exports it), so the token the
// probe agent copies is no longer than the working plugin-version one, with realistic consumer paths.
await testCase('T546a consumer-path session-root b64 is at most the plugin-version b64 and carries no plugin path (#546)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T546a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const blocks = ['base64Utf8', 'pluginVersion', 'sessionRoot'].map((n) => extractBetween(source, `// --- ${n}:start ---`, `// --- ${n}:end ---`))
  if (blocks.some((b) => !b)) return { ok: false, msg: 'base64Utf8, pluginVersion or sessionRoot block not found in pipeline source' }
  const engine = new Function(blocks.join('\n') + '\nreturn { base64Utf8, pluginVersionCommand, sessionRootCommand }')()
  const plugin = '/opt/tools/plugins/cache/some-market/lgtmgate/lgtmgate/1.3.0-beta.54-x'   // about 63 characters
  const session = '/work/apps/some-consumer-repository/main'                              // about 40 characters
  const command = engine.sessionRootCommand(session)
  const token = engine.base64Utf8(command)
  const reference = engine.base64Utf8(engine.pluginVersionCommand(plugin))
  return [
    eq(`b64 of the session-root command (${token.length}) is at most the plugin-version one (${reference.length})`, token.length <= reference.length, true),
    eq('the command carries no plugin path', command.includes(plugin), false),
    eq('the command reads the templates directory from the gate', command.includes('$LGTMGATE_TEMPLATES/session-root.cjs'), true),
  ].find(c => c) || { ok: true }
})

// T490c (#490) — the probe stderr (expect-cmd-mismatch when the digest guard refused the typed command) reaches the
// escalation result of the three probe call sites, and the hint names it.
await testCase('T490c probeStderr reaches the escalation results and the command-not-run hint (#490)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T490c: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const hints = (() => {
    const from = source.indexOf('const PROBE_RELAUNCH =')
    const upTo = source.indexOf('\nconst PROBE_SCHEMA')
    return from < 0 || upTo < 0 ? null : new Function(source.slice(from, upTo) + '\nreturn PROBE_REASON_HINTS')()
  })()
  const hint = hints && hints['command-not-run']
  const count = (needle) => source.split(needle).length - 1
  const checks = [
    eq('the three onFail closures carry the stderr', count('onFail: (reason, stderr) => ({ probeFailed: reason, probeStderr: stderr || null })'), 3),
    eq('the three escalations carry probeStderr', ['pv', 'sr', 'provision'].every((v) => source.includes(`probeStderr: ${v}.probeStderr || null`)), true),
    eq('the refused-command branch passes the guard signature', source.includes("return { reason: 'command-not-run', stderr: 'expect-cmd-mismatch' }"), true),
    eq('fail forwards the stderr to onFail', source.includes('if (onFail) return onFail(reason, stderr)'), true),
    eq('the hint names expect-cmd-mismatch', typeof hint === 'string' && hint.includes('probeStderr: expect-cmd-mismatch'), true),
    eq('the hint stays one line', typeof hint === 'string' && !hint.includes('\n'), true),
    eq('the retry reuses the one probe call site', count("callAgentSafe('probe'"), 1),
  ]
  return checks.find(c => c) || { ok: true }
})

// T420b (#420) — Morgan's CI step names the configured checks, or, for an empty or absent ciChecks, the checks the PR head
// reports (the ready gate's own scope) — never a fixed check name the repository may not have.
await testCase('T420b Morgan CI step: empty or absent ciChecks names the reported checks, not build-and-test (#420)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T420b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const start = source.indexOf('const ciChecksNamed =')
  const end = source.indexOf('\nconst regressionGuard =')
  if (start < 0 || end < 0) return { ok: false, msg: 'ciChecksNamed definition not found in pipeline source' }
  const named = (config) => new Function('config', source.slice(start, end) + '\nreturn ciChecksNamed')(config)
  const checks = [
    eq('configured names are listed', named({ ciChecks: ['a', 'lint (x)'] }), 'the GitHub checks a + lint (x)'),
    eq('empty list names the reported checks', named({ ciChecks: [] }), 'every GitHub check the PR head reports'),
    eq('absent list names the reported checks', named({}), 'every GitHub check the PR head reports'),
    eq('Morgan prompt interpolates it once', source.split('Confirm CI is green via ${ciChecksNamed} (gh pr checks').length - 1, 1),
    eq('no fixed check name is left in the engine', source.includes("'build-and-test'"), false),
  ]
  return checks.find(c => c) || { ok: true }
})

// T195 (#195) — a pluginRoot of another plugin version than the engine's build fails fast. The decision is
// pluginVersionVerdict(), a pure function extracted from its source markers (no simulate seam: the probe that
// reads the manifest has none, T273); the real command, the real probe-run.cjs and real manifests run in
// tests/templates/test-probe-run.sh, the replayed incident in fixtures/incidents/195-stale-plugin-root.json.
const pluginVersionPieces = () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return null
  const block = extractBetween(source, '// --- pluginVersion:start ---', '// --- pluginVersion:end ---')
  const m = /const BUILD = \{[^}]*\bversion: '([^']+)'/.exec(source)
  if (!block || !m) return { missing: true, src: source }
  // minPluginVersionVerdict (#233) is undefined until the engine has it: the T195 cases never depend on it
  const fns = new Function(block + '\nreturn { pluginVersionCommand, pluginVersionVerdict, pluginVersionOrder, minPluginVersionVerdict: typeof minPluginVersionVerdict === "function" ? minPluginVersionVerdict : undefined }')()
  return { ...fns, src: source, V: m[1] }
}
await testCase('T195a pluginRoot of the engine\'s own version passes unchanged (#195)', async () => {
  const pv = pluginVersionPieces()
  if (!pv) {
    log('SKIP — T195a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  if (pv.missing) return { ok: false, msg: 'pluginVersion:start/:end markers or the BUILD version not found in pipeline source' }
  const { V, pluginVersionVerdict } = pv
  const same = pluginVersionVerdict({ engineVersion: V, pluginRoot: '/plug', exit: 0, lines: ['PLUGIN-VERSION:' + V] })
  const sim = await run({ mode: 'auto', pluginRoot: '/plug', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const checks = [
    eq('same version -> no verdict', same, null),
    eq('a simulate run with a pluginRoot reaches ready as before', sim.status, 'ready'),
    eq('and its trace is unchanged', sim.trace, ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready']),
  ]
  return checks.find(c => c) || { ok: true }
})
await testCase('T195b a different plugin version escalates, the reason names both versions and the remedy (#195)', async () => {
  const pv = pluginVersionPieces()
  if (!pv) {
    log('SKIP — T195b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  if (pv.missing) return { ok: false, msg: 'pluginVersion markers or the BUILD version not found in pipeline source' }
  const { V, pluginVersionVerdict } = pv
  const older = pluginVersionVerdict({ engineVersion: V, pluginRoot: '/old/root', exit: 0, lines: ['PLUGIN-VERSION:0.0.1-old'] })
  const newer = pluginVersionVerdict({ engineVersion: V, pluginRoot: '/new/root', exit: 0, lines: ['PLUGIN-VERSION:99.0.0'] })
  const checks = [
    eq('code', older && older.code, 'plugin-version-skew'),
    includes('names the root version', older.reason, '0.0.1-old'),
    includes('names the engine version', older.reason, V),
    eq('the reason carries no local path (a path in a GitHub paste is refused by the scrub hook)', older.reason.includes('/old/root'), false),
    includes('names the remedy', older.reason, 'pass the current plugin root and relaunch'),
    eq('a newer root is a skew too', newer && newer.code, 'plugin-version-skew'),
    includes('a newer root does not get the stale-root remedy', newer.reason, 'relaunch the workflow at the current version'),
    eq('a newer root is not told to pass the current root', newer.reason.includes('pass the current plugin root'), false),
    eq('the reason is never provision-failed', older.reason.startsWith('provision-failed'), false),
    includes('names the root build and its inferred channel', older.reason, '0.0.1-old (beta channel)'),
    includes('names the engine build and its inferred channel', older.reason, `engine is ${V} (${V.includes('-') ? 'beta' : 'stable'} channel)`),
    includes('a plain x.y.z root is the stable channel', newer.reason, '99.0.0 (stable channel)'),
    eq('the reason ends with the pointer to its entry', older.reason.endsWith('see docs/consumer-reference.md, Run reasons, plugin-version-skew'), true),
    includes('a root version that is not a version has an unknown channel', pluginVersionVerdict({ engineVersion: V, exit: 0, lines: ['PLUGIN-VERSION:not-a-version'] }).reason, '(unknown channel)'),
  ]
  return checks.find(c => c) || { ok: true }
})
await testCase('T195f the remedy follows the direction of the skew, a doubtful order gets the neutral one (#195)', async () => {
  const pv = pluginVersionPieces()
  if (!pv) {
    log('SKIP — T195f: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  if (pv.missing) return { ok: false, msg: 'pluginVersion markers or the BUILD version not found in pipeline source' }
  const { pluginVersionVerdict } = pv
  const OLDER = 'pass the current plugin root and relaunch'
  const NEWER = 'the engine is older than the plugin root: relaunch the workflow at the current version'
  const NEUTRAL = 'align the plugin root and the engine version, then relaunch'
  // [engine, root, remedy]: the order is numeric per field (beta.9 < beta.10), a release is above its pre-releases
  const cases = [
    ['1.0.0-beta.10', '1.0.0-beta.9', OLDER],
    ['1.0.0-beta.9', '1.0.0-beta.10', NEWER],
    ['1.0.0-beta.9', '0.9.9', OLDER],
    ['1.0.0-beta.9', '1.0.0', NEWER],
    ['1.0.0', '1.0.0-rc.1', OLDER],
    ['1.0.0-beta.9', '1.0.1-beta.1', NEWER],
    ['1.0.0-beta.9', '1.0.0-alpha.12', OLDER],
    ['1.0.0-beta.9', '1.0.0-beta.9+build.5', NEUTRAL],
    ['1.0.0-beta.9', 'not-a-version', NEUTRAL],
    ['1.0.0-beta.9', '1.0', NEUTRAL],
  ]
  for (const [engine, root, remedy] of cases) {
    const got = pluginVersionVerdict({ engineVersion: engine, exit: 0, lines: ['PLUGIN-VERSION:' + root] })
    const others = [OLDER, NEWER, NEUTRAL].filter((r) => r !== remedy)
    const bad = eq(`${root} vs engine ${engine}: a skew`, got && got.code, 'plugin-version-skew')
      || includes(`${root} vs engine ${engine}: remedy`, got.reason, remedy)
      || (others.some((o) => got.reason.includes(o)) ? { ok: false, msg: `${root} vs engine ${engine}: a remedy of another direction in "${got.reason}"` } : null)
    if (bad) return bad
  }
  return { ok: true }
})
await testCase('T195g the version is compared whole, never by prefix (#195)', async () => {
  const pv = pluginVersionPieces()
  if (!pv) {
    log('SKIP — T195g: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  if (pv.missing) return { ok: false, msg: 'pluginVersion markers or the BUILD version not found in pipeline source' }
  const { pluginVersionVerdict } = pv
  const v = (root) => pluginVersionVerdict({ engineVersion: '1.0.0-beta.9', exit: 0, lines: ['PLUGIN-VERSION:' + root] })
  const checks = [
    eq('the same version passes', v('1.0.0-beta.9'), null),
    eq('beta.90 is not beta.9', v('1.0.0-beta.90') && v('1.0.0-beta.90').code, 'plugin-version-skew'),
    eq('beta.9+x is not beta.9', v('1.0.0-beta.9+x') && v('1.0.0-beta.9+x').code, 'plugin-version-skew'),
    eq('beta.9 with a trailing space is not beta.9', v('1.0.0-beta.9 ') && v('1.0.0-beta.9 ').code, 'plugin-version-skew'),
    eq('a different case is not the same', v('1.0.0-BETA.9') && v('1.0.0-BETA.9').code, 'plugin-version-skew'),
  ]
  return checks.find(c => c) || { ok: true }
})
await testCase('T195c a missing or unreadable manifest, or no usable probe answer, fails closed with a readable reason (#195)', async () => {
  const pv = pluginVersionPieces()
  if (!pv) {
    log('SKIP — T195c: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  if (pv.missing) return { ok: false, msg: 'pluginVersion markers or the BUILD version not found in pipeline source' }
  const { V, pluginVersionVerdict } = pv
  const v = (o) => pluginVersionVerdict({ engineVersion: V, pluginRoot: '/r', exit: 0, lines: [], ...o })
  const cases = [
    ['manifest missing', v({ lines: ['PLUGIN-VERSION-ERROR:missing'] }), '(missing)'],
    ['manifest unreadable', v({ lines: ['PLUGIN-VERSION-ERROR:unreadable'] }), '(unreadable)'],
    ['manifest without a version', v({ lines: ['PLUGIN-VERSION-ERROR:no-version'] }), '(no-version)'],
    ['empty version', v({ lines: ['PLUGIN-VERSION:'] }), '(no usable answer)'],
    ['no line', v({ lines: [] }), '(no usable answer)'],
    ['two lines', v({ lines: ['PLUGIN-VERSION:' + V, 'extra'] }), '(no usable answer)'],
    ['command exit != 0', v({ exit: 127, lines: ['PLUGIN-VERSION:' + V] }), '(no usable answer)'],
  ]
  for (const [name, got, cause] of cases) {
    const bad = eq(name + ': code', got && got.code, 'plugin-version-unreadable')
      || includes(name + ': cause', got.reason, cause)
      || includes(name + ': names the manifest file', got.reason, '.claude-plugin/plugin.json')
      || eq(name + ': the reason carries no local path', got.reason.includes('/r/'), false)
      || includes(name + ': names the engine version', got.reason, V)
      || includes(name + ': names the remedy', got.reason, 'pass the current plugin root and relaunch')
    if (bad) return bad
  }
  return { ok: true }
})
await testCase('T195e a failure of the probe itself is the documented provision-failed, never plugin-version-unreadable (#195)', async () => {
  const pv = pluginVersionPieces()
  if (!pv) {
    log('SKIP — T195e: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  if (pv.missing) return { ok: false, msg: 'pluginVersion markers or the BUILD version not found in pipeline source' }
  const { V, pluginVersionVerdict } = pv
  // the hooks off (no-attestation), an unresolved agent type, a copy that altered the command: the probe never ran
  // to the point of reading the manifest, so the manifest is not what failed
  for (const reason of ['no-attestation', 'unparseable-line', 'cmd-mismatch', 'unparseable-verify', 'verify-hash-mismatch', 'sha-mismatch', 'probe-run-not-found', 'command-not-run']) {
    const got = pluginVersionVerdict({ engineVersion: V, pluginRoot: '/r', probeFailed: reason, lines: undefined })
    const bad = eq(reason + ': code', got && got.code, 'provision-failed')
      || eq(reason + ': reason is the documented one', got.reason, 'provision-failed')
    if (bad) return bad
  }
  // a probe that ran but printed a non-conforming answer stays plugin-version-unreadable (the manifest is what failed)
  const ran = pluginVersionVerdict({ engineVersion: V, pluginRoot: '/r', exit: 0, lines: ['PLUGIN-VERSION-ERROR:unreadable'] })
  return eq('a non-conforming answer is unreadable', ran && ran.code, 'plugin-version-unreadable') || { ok: true }
})
await testCase('T195d the check runs first, only when the templates come from pluginRoot, and writes no label (#195)', async () => {
  const pv = pluginVersionPieces()
  if (!pv) {
    log('SKIP — T195d: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const source = pv.src
  const gate = "if (!simulate && pluginRoot && !config.probeRunPath) {"
  const indexGate = source.indexOf(gate)
  const indexProvision = source.indexOf("await probe('provision',")
  if (indexGate < 0) return { ok: false, msg: 'plugin-version gate not found in pipeline source' }
  const body = source.slice(indexGate, source.indexOf('\n}\n', indexGate))
  const checks = [
    eq('gate precedes the provision probe', indexGate < indexProvision, true),
    eq('gate reads the manifest through probe(lines) with noReuse', body.includes("probe('lines', pluginVersionCommand(pluginRoot), { label: 'plugin-version', noReuse: true, b64: true"), true),
    eq('the session-root probe is delivered as --cmd-b64 too (#338)', source.includes("probe('lines', sessionRootCommand(sessionRoot), { label: 'session-root', noReuse: true, b64: true"), true),
    eq('the provision probe is delivered as --cmd-b64 too, never as nested quotes (#1008)', source.includes("{ label: 'provision', b64: true, onFail"), true),
    eq('gate escalates on the existing status', body.includes("finish(STATUS['escalate'], { reason: skew.reason"), true),
    eq('the root path travels in its own result field, not in the reason', body.includes("{ reason: skew.reason, issue, pluginRoot, trace }"), true),
    eq('a failure of the probe itself keeps the provision-failed signature', body.includes("reason: 'provision-failed', issue, missing: [], exitCode: null, probeReason: pv.probeFailed, probeStderr: pv.probeStderr || null, probeHint: PROBE_REASON_HINTS[pv.probeFailed]"), true),
    eq('gate writes no label (no updateStatus, no prWrite)', body.includes('updateStatus') || body.includes('prWrite'), false),
    eq('lines is registered in PROBES', source.includes("  'lines': 'lines',"), true),
  ]
  return checks.find(c => c) || { ok: true }
})

// T177 (#177) — a run whose Lead session root is not the target repository is refused before provisioning. The decision is
// sessionRootVerdict(), a pure function extracted from its source markers; the real command runs against temp git repos.
const sessionRootPieces = () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return null
  const block = extractBetween(source, '// --- sessionRoot:start ---', '// --- sessionRoot:end ---')
  if (!block) return { missing: true, src: source }
  const fns = new Function(block + '\nreturn { sessionRootCommand, sessionRootVerdict }')()
  return { ...fns, src: source }
}
await testCase('T177a the verdict on the real command: same repository passes, another one is session-root-mismatch, fail closed otherwise (#177)', async () => {
  const sp = sessionRootPieces()
  if (!sp) {
    log('SKIP — T177a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  if (sp.missing) return { ok: false, msg: 'sessionRoot:start/:end markers not found in pipeline source' }
  const { sessionRootCommand, sessionRootVerdict } = sp
  const cp = process.getBuiltinModule('child_process')
  const fsm = process.getBuiltinModule('fs')
  const osm = process.getBuiltinModule('os')
  const pathm = process.getBuiltinModule('path')
  const temporary = fsm.mkdtempSync(pathm.join(osm.tmpdir(), 't177-'))
  try {
    const git = (cwd, ...a) => cp.execFileSync('git', ['-c', 'user.email=t@t', '-c', 'user.name=t', ...a], { cwd, stdio: 'ignore' })
    const repositoryA = pathm.join(temporary, 'a')
    const repositoryB = pathm.join(temporary, 'b')
    const worktreeA = pathm.join(temporary, 'wt a')
    for (const r of [repositoryA, repositoryB]) { fsm.mkdirSync(r); git(r, 'init', '-q'); git(r, 'commit', '--allow-empty', '-q', '-m', 'init') }
    git(repositoryA, 'worktree', 'add', '-q', '-b', 'feat/x', worktreeA)
    const templatesDirectory = pathm.join(pathm.dirname(pathm.dirname(SUITE_ARGS.fpScriptPath)), 'templates')
    const real = (sessionRoot, worktreePath) => {
      let out = ''
      let exit = 0
      try { out = cp.execFileSync('sh', ['-c', sessionRootCommand(sessionRoot)], { encoding: 'utf8', cwd: worktreePath, env: { ...process.env, LGTMGATE_TEMPLATES: templatesDirectory } }) } catch (error) { exit = error.status || 1 }
      return { exit, lines: out.split('\n').filter((l) => l !== '') }
    }
    const same = real(repositoryA, worktreeA)
    const differs = real(repositoryB, worktreeA)
    const notRepository = real(pathm.join(temporary, 'missing'), worktreeA)
    const v = (o) => sessionRootVerdict({ exit: 0, lines: [], ...o })
    const mismatch = sessionRootVerdict(differs)
    const checks = [
      eq('the real command: the repo and its linked worktree are the same', same.lines, ['SESSION-ROOT:same']),
      eq('the real command: another repository differs', differs.lines, ['SESSION-ROOT:differs']),
      eq('the real command: a non-repository is unreadable', notRepository.lines, ['SESSION-ROOT-ERROR:unreadable']),
      eq('same -> no verdict', sessionRootVerdict(same), null),
      eq('differs -> session-root-mismatch', mismatch && mismatch.code, 'session-root-mismatch'),
      includes('the mismatch says nothing ran', mismatch.reason, 'nothing ran'),
      includes('the mismatch names the remedy', mismatch.reason, 'session opened in it'),
      eq('the reason carries no local path', mismatch.reason.includes(temporary) || mismatch.reason.includes('/Users/') || mismatch.reason.includes('/Volumes/'), false),
      eq('error line -> session-root-unreadable', v({ lines: ['SESSION-ROOT-ERROR:unreadable'] }).code, 'session-root-unreadable'),
      eq('empty -> session-root-unreadable', v({ lines: [] }).code, 'session-root-unreadable'),
      eq('two lines -> session-root-unreadable', v({ lines: ['SESSION-ROOT:same', 'x'] }).code, 'session-root-unreadable'),
      eq('exit != 0 -> session-root-unreadable', v({ exit: 1, lines: ['SESSION-ROOT:same'] }).code, 'session-root-unreadable'),
      eq('a probe failure keeps the documented provision-failed', sessionRootVerdict({ probeFailed: 'no-attestation' }).code, 'provision-failed'),
    ]
    return checks.find(c => c) || { ok: true }
  } finally {
    fsm.rmSync(temporary, { recursive: true, force: true })
  }
})
await testCase('T177b the gate runs before provisioning and any agent call, only outside simulate, and writes no label (#177)', async () => {
  const sp = sessionRootPieces()
  if (!sp) {
    log('SKIP — T177b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const source = sp.src
  const gate = 'if (!simulate && sessionRoot) {'
  const indexGate = source.indexOf(gate)
  if (indexGate < 0) return { ok: false, msg: 'session-root gate not found in pipeline source' }
  const indexPlugin = source.indexOf('if (!simulate && pluginRoot && !config.probeRunPath) {')
  const indexProvision = source.indexOf("await probe('provision',")
  const indexRecheck = source.indexOf("if (entryStage !== 'plan') {", indexGate)
  const body = source.slice(indexGate, source.indexOf('\n}\n', indexGate))
  const checks = [
    eq('gate follows the plugin-version gate', indexPlugin >= 0 && indexPlugin < indexGate, true),
    eq('gate precedes the provision probe', indexGate < indexProvision, true),
    eq('gate precedes the entryStage re-check', indexRecheck > indexGate, true),
    eq('gate reads through probe(lines) with noReuse', body.includes("probe('lines', sessionRootCommand(sessionRoot") && body.includes("{ label: 'session-root', noReuse: true"), true),
    eq('gate escalates on the existing status with the verdict reason', body.includes("finish(STATUS['escalate'], { reason: srv.reason"), true),
    eq('gate writes no label and makes no agent call', body.includes('updateStatus') || body.includes('prWrite') || body.includes('agent('), false),
    eq('the reason is named in the source', source.includes("code: 'session-root-mismatch'"), true),
    eq('no new status: the registry has no session-root key', /STATUS = \{[^}]*session-root/.test(source), false),
  ]
  return checks.find(c => c) || { ok: true }
})
await testCase('T177c skills/deliver/SKILL.md states the rule once and documents the escalate reason (#177)', async () => {
  const fsm = process.getBuiltinModule('fs')
  const pathm = process.getBuiltinModule('path')
  if (!SUITE_ARGS.fpScriptPath) {
    log('SKIP — T177c: SUITE_ARGS.fpScriptPath absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const document = fsm.readFileSync(pathm.resolve(pathm.dirname(SUITE_ARGS.fpScriptPath), '..', 'skills', 'deliver', 'SKILL.md'), 'utf8')
  const rule = 'session opened in the target repository'
  const row = document.split('\n').find((l) => l.startsWith('| `escalate` |')) || ''
  const checks = [
    eq('the rule line appears in the restart paragraph, once', document.split(rule).length - 1 >= 1 && document.split('\n').filter((l) => l.startsWith('A run is driven from a ' + rule)).length, 1),
    eq('the escalate row names session-root-mismatch', row.includes('session-root-mismatch'), true),
    eq('the sessionRoot arg is documented', document.includes('sessionRoot: <'), true),
  ]
  return checks.find(c => c) || { ok: true }
})

// T9233 (#233) — config.minPluginVersion: a repo can make the engine refuse to run when the engine is older than the
// version it asks for (a Lead who merges engine fixes keeps running the old engine until the plugin is updated and
// the session restarted). Pure decision (minPluginVersionVerdict, extracted from the pluginVersion markers), raised
// before Setup and before any probe as a reason on the existing `escalate`: no status, agent, seam or label write.
await testCase('T9233a an engine below config.minPluginVersion escalates plugin-version-too-old before anything runs (#233)', async () => {
  const pv = pluginVersionPieces()
  if (!pv) {
    log('SKIP — T9233a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  if (pv.missing) return { ok: false, msg: 'pluginVersion markers or the BUILD version not found in pipeline source' }
  const r = await run({ mode: 'auto', config: { ...CONFIG, minPluginVersion: '99.0.0' }, simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const reason = String(r.reason || '')
  const titles = Array.isArray(SUITE_ARGS.phaseTitles) ? SUITE_ARGS.phaseTitles.slice() : null
  const checks = [
    eq('status', r.status, 'escalate'),
    eq('reason starts with the code', reason.startsWith('plugin-version-too-old'), true),
    includes('names the minimum the repo asks for', reason, '99.0.0'),
    includes('names the engine version', reason, pv.V),
    includes('names the remedy', reason, 'claude plugin update lgtmgate@<marketplace> --scope <scope>'),
    includes('names the restart', reason, 'restart the session'),
    eq('the reason carries no local path', reason.includes('/tmp/') || reason.includes('/Users/') || reason.includes('/Volumes/'), false),
    eq('the issue is echoed', r.issue, 1),
    eq('nothing ran: no trace entry', r.trace, undefined),
    titles ? eq('nothing ran: no phase() call, so no Setup, Plan or Dev', titles, []) : null,
  ]
  return checks.find(c => c) || { ok: true }
})
await testCase('T9233b at or above config.minPluginVersion, or with the key absent, the run proceeds unchanged, plugin-version-too-old never raised (#233)', async () => {
  const pv = pluginVersionPieces()
  if (!pv) {
    log('SKIP — T9233b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  if (pv.missing) return { ok: false, msg: 'pluginVersion markers or the BUILD version not found in pipeline source' }
  const sim = { sam: 'GO', morgan: [{ verdict: 'LGTM' }] }
  const TRACE = ['Plan', 'Dev', 'Review', 'hollow-check:skipped:simulate', 'PR Ready']
  const below = await run({ mode: 'auto', config: { ...CONFIG, minPluginVersion: '0.0.1' }, simulate: sim })
  const equal = await run({ mode: 'auto', config: { ...CONFIG, minPluginVersion: pv.V }, simulate: sim })
  const absent = await run({ mode: 'auto', simulate: sim })
  const checks = [
    eq('minimum below the engine: status', below.status, 'ready'),
    eq('minimum below the engine: trace', below.trace, TRACE),
    eq('minimum equal to the engine version: status', equal.status, 'ready'),
    eq('minimum equal to the engine version: trace', equal.trace, TRACE),
    eq('key absent: status', absent.status, 'ready'),
    eq('key absent: trace', absent.trace, TRACE),
  ]
  return checks.find(c => c) || { ok: true }
})
await testCase('T9233c the minPluginVersion verdict orders versions numerically and refuses an unusable value, plugin-version-too-old only when the engine is older (#233)', async () => {
  const pv = pluginVersionPieces()
  if (!pv) {
    log('SKIP — T9233c: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  if (pv.missing) return { ok: false, msg: 'pluginVersion markers or the BUILD version not found in pipeline source' }
  const { minPluginVersionVerdict } = pv
  if (typeof minPluginVersionVerdict !== 'function') return { ok: false, msg: 'minPluginVersionVerdict not found inside the pluginVersion markers' }
  const v = (engine, min) => minPluginVersionVerdict({ engineVersion: engine, minVersion: min, plugin: 'lgtmgate' })
  // [engine, minimum, too old?]: numeric per field (beta.9 < beta.10), a prerelease sits below its release, build metadata is ignored
  const cases = [
    ['1.0.0-beta.9', '1.0.0-beta.10', true],
    ['1.0.0-beta.10', '1.0.0-beta.9', false],
    ['1.0.0-beta.27', '1.0.0', true],
    ['1.0.0', '1.0.0-rc.1', false],
    ['1.0.0-beta.27', '1.0.0-beta.27', false],
    ['1.0.0', '1.0.0', false],
    ['1.0.0+build.5', '1.0.0', false],
    ['1.0.0', '1.0.0+build.9', false],
    ['0.9.9', '1.0.0-beta.1', true],
    ['1.2.3', '1.10.0', true],
    ['1.10.0', '1.2.3', false],
  ]
  for (const [engine, min, tooOld] of cases) {
    const got = v(engine, min)
    const bad = tooOld
      ? (eq(`engine ${engine} vs minimum ${min}: too old`, got && got.code, 'plugin-version-too-old')
        || includes(`engine ${engine} vs minimum ${min}: names the minimum`, got.reason, min)
        || includes(`engine ${engine} vs minimum ${min}: names the engine`, got.reason, engine))
      : eq(`engine ${engine} vs minimum ${min}: accepted`, got, null)
    if (bad) return bad
  }
  const noMin = eq('undefined: no minimum', v('1.0.0', undefined), null) || eq('null: no minimum', v('1.0.0', null), null)
  if (noMin) return noMin
  // an unusable value never reads as "no minimum" (a typo must not turn the check off)
  for (const bad of ['', 'banana', '1.0', ' 1.0.0', '1.0.0 ', 'v1.0.0', 1, true, {}, []]) {
    let error = null
    try { v('1.0.0', bad) } catch (error_) { error = error_ }
    if (!(error instanceof Error)) return { ok: false, msg: `${JSON.stringify(bad)}: expected an Error, none thrown` }
    const error2 = includes(`${JSON.stringify(bad)}: message`, error.message, 'Invalid minPluginVersion')
    if (error2) return error2
  }
  // end to end: the same refusal as a throw of the run (zero agent spawns), like Invalid planFreshness
  let thrown = null
  try { await run({ mode: 'auto', config: { ...CONFIG, minPluginVersion: 'banana' }, simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } }) } catch (error) { thrown = error }
  if (!thrown) return { ok: false, msg: 'run() with minPluginVersion "banana" did not reject' }
  return includes('run() rejection message', String(thrown.message), 'Invalid minPluginVersion') || { ok: true }
})
await testCase('T9233d the minPluginVersion check runs before Setup and before every probe, escalates on the existing status and writes nothing (#233)', async () => {
  const pv = pluginVersionPieces()
  if (!pv) {
    log('SKIP — T9233d: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const source = pv.src
  const call = 'const tooOld = minPluginVersionVerdict({'
  const indexCall = source.indexOf(call)
  if (indexCall < 0) return { ok: false, msg: 'minPluginVersion call site not found in pipeline source' }
  const indexIf = source.indexOf('if (tooOld)', indexCall)
  const body = indexIf < 0 ? '' : source.slice(indexCall, source.indexOf('\n', indexIf))
  const indexSetup = source.indexOf("phase(PHASE_TITLES.setup)")
  const indexVersionProbe = source.indexOf("await probe('lines', pluginVersionCommand(")
  const indexProvision = source.indexOf("await probe('provision',")
  const indexProceed = source.indexOf('invalid-proceedThrough: ${JSON.stringify(proceedThrough)}')
  const checks = [
    eq('the call follows the invalid-proceedThrough return', indexProceed > -1 && indexCall > indexProceed, true),
    eq('the call precedes phase(Setup)', indexSetup > -1 && indexCall < indexSetup, true),
    eq('the call precedes the plugin-version probe', indexVersionProbe > -1 && indexCall < indexVersionProbe, true),
    eq('the call precedes the provision probe', indexProvision > -1 && indexCall < indexProvision, true),
    eq('it reads the engine build and the repo config', body.includes('engineVersion: BUILD.version') && body.includes('minVersion: config.minPluginVersion'), true),
    eq('it escalates on the existing status with its reason', body.includes("return finish(STATUS['escalate'], { reason: tooOld.reason"), true),
    eq('the call site holds no label write, probe or agent call', ['updateStatus', 'prWrite', 'probe(', 'callAgent', 'agent('].some((t) => body.includes(t)), false),
    eq('the verdict sits inside the pluginVersion markers (pure, extractable)', typeof pv.minPluginVersionVerdict, 'function'),
  ]
  return checks.find(c => c) || { ok: true }
})

await testCase('T214d callAgent( only invoked by callAgentSafe + morgan; callAgentSafe( widely wired', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T214d: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const rawCalls = source.split('await callAgent(').length - 1
  const safeCalls = source.split('callAgentSafe(').length - 1
  const error1 = eq("count of 'await callAgent('", rawCalls, 2)
  // 12 since #613: the two preflight agent call sites left with the preflight agent (the review preflight is a script probe)
  const error2 = safeCalls >= 12
    ? null : { ok: false, msg: `expected >= 12 'callAgentSafe(' occurrences (definition + call sites), got ${safeCalls}` }
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

await testCase('T214e STRUCTURED_OUTPUT_MANDATE text + schema-gated finalPrompt injection present', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T214e: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const error1 = includes('mandate sentinel', source, 'FINAL-OUTPUT MANDATE (hard):')
  const error2 = includes('schema-gated mandate in the composed prompt', source,
    "mandate: options && options.schema ? STRUCTURED_OUTPUT_MANDATE : ''")
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// No-PR terminal delivery — Nick can legitimately deliver without a PR (e.g. the
// deliverables were pre-existing PRs). Verified evidence (testsPass:true + summary) short-circuits
// Review straight to delivered-no-pr instead of throwing.
await testCase('nick delivers with prNumber:0 + testsPass:true → delivered-no-pr, no throw', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', nick: { prNumber: 0, testsPass: true } },
  })
  const error1 = eq('status', r.status, 'delivered-no-pr')
  const error2 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'delivered-no-pr'])
  const error3 = r.summary ? null : { ok: false, msg: `expected non-empty summary, got ${JSON.stringify(r.summary)}` }
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

await testCase('nick delivers with prNumber:0 + testsPass:false → escalate dev-stage-no-pr (no throw)', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', nick: { prNumber: 0, testsPass: false } },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'dev-stage-no-pr')
  const error3 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'dev-stage-no-pr', 'Blocked'])
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

await testCase('placeholder dev result (prNumber:0, testsPass:false) → escalate dev-placeholder-result', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', nick: { prNumber: 0, testsPass: false, summary: 'placeholder' } },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'dev-placeholder-result')
  const error3 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'dev-placeholder-result', 'Blocked'])
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

await testCase('placeholder dev result (prNumber:0, testsPass:true) → escalate dev-placeholder-result, never delivered-no-pr', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', nick: { prNumber: 0, testsPass: true, summary: ' Placeholder ' } },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'dev-placeholder-result')
  const error3 = eq('trace', r.trace, ['Plan', 'Dev', 'Review', 'dev-placeholder-result', 'Blocked'])
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

// preflight.envSymlink (#70) — gates HARD preflight check 1. Repo-local knob, numbered
// T70a-T70d after the last local case (nick no-PR delivery).
// #613: the review preflight is a script (preflight.sh review): check 1 is asserted on the argv the engine builds for it
// (reviewPreflightArgv, extracted by its markers) and on the probe the run sends, never on a prompt.
const reviewArgvBlock = () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return null
  const block = extractBetween(source, '// --- reviewPreflight:start ---', '// --- reviewPreflight:end ---')
  if (!block) throw new Error('reviewPreflight:start/:end markers not found in the pipeline source')
  return new Function(block + '\nreturn reviewPreflightArgv')()
}
const reviewArguments = (overrides) => ({ worktreePath: '/tmp/lgtmgate-test', pr: 957, issue: 613, baseBranch: 'main', repository: 'o/r', environmentSymlink: 'required', canonicalStringBan: [], deadline: 540, stamp: 1, ...overrides })
const argumentAfter = (argv, flag) => argv[argv.indexOf(flag) + 1]
await testCase('T70a preflight.envSymlink default (unset) -> required, passed as --env-symlink to the review script', async () => {
  const build = reviewArgvBlock()
  if (!build) return t182Skip('T70a')
  const source = SUITE_ARGS.fpSource
  const error1 = eq('--env-symlink', argumentAfter(build(reviewArguments({})), '--env-symlink'), 'required')
  const error2 = source.includes("config.preflight?.envSymlink ?? 'required'") ? null : { ok: false, msg: "the default of preflight.envSymlink is no longer 'required'" }
  const r = await run({ mode: 'auto', config: { ...CONFIG }, simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const error3 = eq('status', r.status, 'ready')
  return error1 || error2 || error3 || { ok: true }
})

await testCase('T70b preflight.envSymlink forbidden -> --env-symlink forbidden', async () => {
  const build = reviewArgvBlock()
  if (!build) return t182Skip('T70b')
  const r = await run({ mode: 'auto', config: { ...CONFIG, preflight: { envSymlink: 'forbidden' } }, simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  return eq('--env-symlink', argumentAfter(build(reviewArguments({ environmentSymlink: 'forbidden' })), '--env-symlink'), 'forbidden') || eq('status', r.status, 'ready') || { ok: true }
})

await testCase('T70c preflight.envSymlink ignore -> --env-symlink ignore', async () => {
  const build = reviewArgvBlock()
  if (!build) return t182Skip('T70c')
  const r = await run({ mode: 'auto', config: { ...CONFIG, preflight: { envSymlink: 'ignore' } }, simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  return eq('--env-symlink', argumentAfter(build(reviewArguments({ environmentSymlink: 'ignore' })), '--env-symlink'), 'ignore') || eq('status', r.status, 'ready') || { ok: true }
})

// #879/#613: the review script runs the suite of the pull request's base ref (--pr); the engine hands it the PR, the base and the
// issue, the banned literals one --ban each (never joined into a pattern), and the shared deadline. The environment note is never an argument.
await testCase('review argv carries --pr, --base, the deadline and one --ban per literal, and never the environment note', async () => {
  const build = reviewArgvBlock()
  if (!build) return t182Skip('review argv')
  const argv = build(reviewArguments({ canonicalStringBan: ['a.b', '', 'c|d'] }))
  const bans = argv.filter((value, index) => argv[index - 1] === '--ban')
  const error1 = eq('--pr', argumentAfter(argv, '--pr'), '957') || eq('--base', argumentAfter(argv, '--base'), 'main') || eq('--deadline', argumentAfter(argv, '--deadline'), '540')
  const error2 = eq('bans', bans, ['a.b', 'c|d'])
  const error3 = argv.join(' ').includes('envNote') ? { ok: false, msg: 'the argv names envNote' } : null
  return error1 || error2 || error3 || { ok: true }
})

await testCase('review probe: the run command asks for the 600000 Bash timeout and names the review mode', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return t182Skip('review probe')
  const error1 = source.includes('const REVIEW_PROBE_BASH_TIMEOUT_MS = 600000') ? null : { ok: false, msg: 'REVIEW_PROBE_BASH_TIMEOUT_MS is not 600000' }
  const error2 = source.includes('Run command 1 with the Bash timeout set to ${Number(bashTimeoutMs)}') ? null : { ok: false, msg: 'the probe prompt does not carry the Bash timeout sentence' }
  const error3 = source.includes("preflightProbe('review', `review-${pullNumber}`") ? null : { ok: false, msg: 'the review probe call is missing' }
  return error1 || error2 || error3 || { ok: true }
})

await testCase('T70d preflight.envSymlink invalid value → throws under dryRun (zero agent spawns)', async () => {
  try {
    await run({
      mode: 'manual',
      dryRun: true,
      config: { ...CONFIG, preflight: { envSymlink: 'yes' } },
    })
    return { ok: false, msg: 'expected run() to throw, it did not' }
  } catch (error) {
    if (!error.message.includes('Invalid preflight.envSymlink')) {
      return { ok: false, msg: `wrong error message: ${error.message}` }
    }
    return { ok: true }
  }
})

// T268-T269 (#13 / #12) — `config` is required and must be an object: a run without it (or with the
// JSON text instead of the parsed object) is refused by a throw BEFORE any stage runs, never
// executed on defaults. Non-dryRun with a full simulate: if the guard were missing the run would
// proceed to a real status instead of throwing.
for (const [id, tag, config] of [['a', 'absent', undefined], ['b', 'null', null], ['c', 'string', JSON.stringify(CONFIG)], ['d', 'array', []]]) {
  await testCase(`T268${id} config ${tag} -> refused before any stage (#13/#12)`, async () => {
    try {
      const r = await run({ mode: 'auto', config: config, simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
      return { ok: false, msg: `expected a throw, got status ${r.status}` }
    } catch (error) {
      return error.message.includes('Missing or invalid arg: config')
        ? { ok: true } : { ok: false, msg: `wrong error message: ${error.message}` }
    }
  })
}
await testCase('T269 explicit empty config object {} is still accepted (dry-run)', async () => {
  const r = await run({ mode: 'manual', dryRun: true, config: {} })
  return eq('status', r.status, 'dry-run-ok') || { ok: true }
})

// resolveWorktreeRoot (#61) — layered, machine-free worktree-root resolution, asserted via the
// simulate-only nickPromptPreview seam (mirrors preflightPromptPreview above). Numbered T71a-T71d.
await testCase('T71a resolveWorktreeRoot: relative logical default -> absolute in the Nick brief', async () => {
  const r = await run({
    mode: 'auto',
    worktreePath: '/tmp/lgtmgate-worktrees/issue-1',
    config: { ...CONFIG, worktreeRoot: 'worktrees/lgtmgate' },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = includes('nickPromptPreview', r.nickPromptPreview, 'worktree root: /tmp/lgtmgate-worktrees')
  const error2 = r.nickPromptPreview.includes('worktrees/lgtmgate')
    ? { ok: false, msg: `expected nickPromptPreview NOT to include the raw relative default, got ${JSON.stringify(r.nickPromptPreview)}` }
    : null
  const error = error1 || error2
  return error ? error : { ok: true }
})

await testCase('T71b resolveWorktreeRoot: $LGTMGATE_WORKTREE_ROOT beats local and versioned', async () => {
  const r = await run({
    mode: 'auto',
    config: { ...CONFIG, worktreeRoot: '/tmp/lgtmgate-worktrees' },
    configLocal: { worktreeRoot: '/local/root' },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }], env: { LGTMGATE_WORKTREE_ROOT: '/env/root' } },
  })
  const p = r.nickPromptPreview
  const error1 = includes('nickPromptPreview', p, 'worktree root: /env/root')
  const error2 = p.includes('/local/root') ? { ok: false, msg: `expected NOT to include "/local/root", got ${JSON.stringify(p)}` } : null
  const error3 = p.includes('/tmp/lgtmgate-worktrees') ? { ok: false, msg: `expected NOT to include "/tmp/lgtmgate-worktrees", got ${JSON.stringify(p)}` } : null
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

await testCase('T71c resolveWorktreeRoot: configLocal beats the versioned default', async () => {
  const r = await run({
    mode: 'auto',
    config: { ...CONFIG, worktreeRoot: '/tmp/lgtmgate-worktrees' },
    configLocal: { worktreeRoot: '/local/root' },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const p = r.nickPromptPreview
  const error1 = includes('nickPromptPreview', p, 'worktree root: /local/root')
  const error2 = p.includes('/tmp/lgtmgate-worktrees') ? { ok: false, msg: `expected NOT to include "/tmp/lgtmgate-worktrees", got ${JSON.stringify(p)}` } : null
  const error = error1 || error2
  return error ? error : { ok: true }
})

await testCase('T71d resolveWorktreeRoot: absolute versioned default passes through unchanged (non-regression)', async () => {
  const r = await run({
    mode: 'auto',
    config: { ...CONFIG },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = includes('nickPromptPreview', r.nickPromptPreview, 'worktree root: /tmp/lgtmgate-worktrees')
  return error ? error : { ok: true }
})

// #111: Nick's prompt only ever interpolated the plan (planBlock), never the raw issue brief —
// unlike Sam/Morgan, which both get brief AND plan. Asserts nickPromptPreview now carries the brief.
await testCase('T121 nickPrompt includes the raw issue brief alongside the plan (#111)', async () => {
  const marker = 'UNIQUE-BRIEF-MARKER-T104-xyz987'
  const r = await run({
    mode: 'auto',
    brief: marker,
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = includes('nickPromptPreview', r.nickPromptPreview, marker)
  return error ? error : { ok: true }
})

// #76: R2 fixture item is generated by the workflow JS from the `issueType` launch arg + Sam's targets.
const R2_ITEM = 'fixtures/incidents/'
// #163: the R2 item is engine-repo only (config.engineRepo === true); T76a-c run on an engine config so they keep
// testing the trigger, T163b pins that a consumer config never carries it.
// #200: the R2 scope is data (config.r2Scope, one definition shared with scripts/lib/merge-gates.sh); the engine config carries it.
const R2_SCOPE = { issueType: 'bug', paths: ['workflows/'], fixtureDir: 'fixtures/incidents' }
const R2_ENGINE_CONFIG = { ...CONFIG, engineRepo: true, r2Scope: R2_SCOPE }
const r2Run = (issueType, targets, config = R2_ENGINE_CONFIG) => run({
  mode: 'auto',
  brief: 'r2-rule-probe',
  config,
  ...(issueType ? { issueType } : {}),
  simulate: { sam: 'GO', samTargetFiles: targets, morgan: [{ verdict: 'LGTM' }] },
})
const r2Absent = (p) => ['exception: <what, naming ', R2_ITEM, 'R2 fixture rule']
  .map(v => p.includes(v) ? { ok: false, msg: `nickPromptPreview: unexpected ${JSON.stringify(v)}` } : null).find(Boolean) || null

await testCase('T76a issueType bug + workflows/ target -> nickPrompt carries the R2 item and the fixture exception line (#76)', async () => {
  const r = await r2Run('bug', ['workflows/deliver-pipeline.js'])
  const p = r.nickPromptPreview
  const error = includes('nickPromptPreview', p, 'fixture `fixtures/incidents/')
    || includes('nickPromptPreview', p, 'replayed red on base and green on the branch by `scripts/run-offline.cjs`')
    || includes('nickPromptPreview', p, 'exception: <what, naming ')
  return error ? error : { ok: true }
})

await testCase('T76b issueType feature + workflows/ target -> nickPrompt carries no R2 text (#76)', async () => {
  const r = await r2Run('feature', ['workflows/deliver-pipeline.js'])
  const error = r2Absent(r.nickPromptPreview)
  return error ? error : { ok: true }
})

await testCase('T76c issueType bug + no workflows/ target -> nickPrompt carries no R2 text (#76)', async () => {
  const r = await r2Run('bug', ['agents/nick.md'])
  const error = r2Absent(r.nickPromptPreview)
  return error ? error : { ok: true }
})

// ---------------------------------------------------------------------------
// #87 fixtures — recordDecision's deterministic single-shell-chain body sync
// ---------------------------------------------------------------------------

// Pads PR385_BODY_REAL (the synthetic PR-body fixture defined above) up to ~20 KB by
// inserting filler paragraphs right after the "## Summary" heading — the acceptance
// block, decision-log markers and every other section stay untouched byte-for-byte. Mirrors
// the real-world size class that triggered the #87 truncation regression.
function buildPaddedBody20k(base) {
  const marker = '## Summary\n'
  const index = base.indexOf(marker)
  if (index === -1) throw new Error('T87a fixture: "## Summary" marker not found in base body')
  const insertAt = index + marker.length
  const target = 20000
  const needed = Math.max(0, target - base.length)
  let filler = ''
  let index_ = 0
  while (filler.length < needed) {
    filler += `Filler paragraph ${index_} — realistic padding text describing additional context, ` +
      `rationale and detail for this section, used only to grow the fixture body toward a ` +
      `20 KB real-world size for the byte-identity regression test (issue #87).\n\n`
    index_++
  }
  filler = filler.slice(0, needed)
  return base.slice(0, insertAt) + filler + base.slice(insertAt)
}

const PR385_BODY_20K = buildPaddedBody20k(PR385_BODY_REAL)

function extractBetween(string_, startMarker, endMarker) {
  const s = String(string_).indexOf(startMarker)
  const endIndex = String(string_).indexOf(endMarker)
  if (s === -1 || endIndex === -1) return null
  return String(string_).slice(s, endIndex + endMarker.length)
}

// T87a (#87, real-scale fixture) — the SAME decision-log composer T39 exercises (extracted in
// #87 step 1 into composeDecisionLogBlock + spliceDecisionLogBlock), fed a 20 KB body through a
// 2-round REQUIRED_CHANGES→LGTM flow. Guards the byte-identity property the #87 bug broke: the
// acceptance-checklist block must survive UNCHANGED outside the decision-log region.
await testCase('T87a decision-log composer on a 20 KB body — acceptance block byte-identical, both rounds land, single block', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a'] }, { verdict: 'LGTM' }],
      prBody: PR385_BODY_20K,
    },
  })
  const body = r.prBodyPreview || ''
  const errs = []
  const beforeAccumulator = extractBetween(PR385_BODY_20K, '<!-- acceptance:start -->', '<!-- acceptance:end -->')
  const afterAccumulator = extractBetween(body, '<!-- acceptance:start -->', '<!-- acceptance:end -->')
  if (beforeAccumulator === null || afterAccumulator === null) errs.push('acceptance block not found')
  else if (beforeAccumulator !== afterAccumulator) errs.push('acceptance block content drifted')
  if (countOccurrences(body, '<!-- decision-log:start -->') !== 1) errs.push('decision-log:start not exactly 1')
  if (!body.includes('- round 0 — REQUIRED_CHANGES (1 blocker)')) errs.push('missing round 0 entry')
  if (!body.includes('- round 1 — LGTM')) errs.push('missing round 1 entry')
  if (countUncheckedBoxes(body) !== countUncheckedBoxes(PR385_BODY_20K)) errs.push('unchecked-box count drifted')
  return errs.length ? { ok: false, msg: errs.join('; ') } : { ok: true }
})

// T87b (#87, guard probe) — direct probe of the REAL production bodyWriteGuardOk (never a
// hand-duplicated copy) via the additive simulate.recordDecisionGuardProbe lever, which is a
// no-op on every pre-existing case that doesn't set it (mirrors simulate.artifactFloor /
// simulate.behindCount). False on a body truncated well below the 90% floor; true on a
// full-length body still carrying both acceptance markers.
await testCase('T87b bodyWriteGuardOk guard probe — false on truncated body, true on full body', async () => {
  const rTruncated = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      recordDecisionGuardProbe: { preLen: 20000, newBody: 'x'.repeat(500) },
    },
  })
  const rFull = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      recordDecisionGuardProbe: {
        preLen: 20000,
        newBody: 'y'.repeat(20000) + '<!-- acceptance:start -->\n<!-- acceptance:end -->',
      },
    },
  })
  const error1 = eq('guardProbeResult (truncated)', rTruncated.guardProbeResult, false)
  const error2 = eq('guardProbeResult (full)', rFull.guardProbeResult, true)
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T87c (#87, negative control) — `command grep -cF "pr-body-read" workflows/deliver-pipeline.js`
// must print 0 (the old lossy-relay labels are gone). This is a Morgan-run shell acceptance
// item, NOT a JS test case — a hand-written JS equivalent could silently drift from the real
// grep, so it stays out of this suite by design (see the PR acceptance checklist).

// ---------------------------------------------------------------------------
// T88-T97 — audit-budget ceiling, auditTrace/roundOneAboveTarget convergence
// note, and the design-step-trigger gate (Theo's independent risk classification, never a
// self-declared tag). Incident: the Lead bumped maxAuditRounds 3->7 across 5 relaunches, burning
// a large token budget on a non-convergent blocker series (5,6,3,3,6) — this file's own doctrine already
// said "audit budget is 2 rounds, never extended", nothing enforced it.
// ---------------------------------------------------------------------------

await testCase('T88 maxAuditRounds:3 without a reason → throws under dryRun (zero agent spawns)', async () => {
  try {
    await run({ mode: 'manual', dryRun: true, maxAuditRounds: 3 })
    return { ok: false, msg: 'expected run() to throw, it did not' }
  } catch (error) {
    if (!error.message.includes('exceeds the doctrine ceiling') || !error.message.includes('maxAuditRoundsOverrideReason')) {
      return { ok: false, msg: `wrong error message: ${error.message}` }
    }
    return { ok: true }
  }
})

await testCase('T89 maxAuditRounds:3 + whitespace-only reason → still throws (blank is not a justification)', async () => {
  try {
    await run({ mode: 'manual', dryRun: true, maxAuditRounds: 3, maxAuditRoundsOverrideReason: '   ' })
    return { ok: false, msg: 'expected run() to throw, it did not' }
  } catch (error) {
    if (!error.message.includes('exceeds the doctrine ceiling')) {
      return { ok: false, msg: `wrong error message: ${error.message}` }
    }
    return { ok: true }
  }
})

await testCase('T90 maxAuditRounds:2 (the ceiling itself) never requires a reason — boundary regression', async () => {
  const r = await run({ mode: 'manual', dryRun: true, maxAuditRounds: 2 })
  const error1 = eq('status', r.status, 'dry-run-ok')
  const error2 = eq('maxAuditRoundsOverrideReason', r.maxAuditRoundsOverrideReason, null)
  const error = error1 || error2
  return error ? error : { ok: true }
})

await testCase('T91 maxAuditRounds:3 + a real reason → dry-run-ok, both fields echoed', async () => {
  const r = await run({
    mode: 'manual', dryRun: true, maxAuditRounds: 3,
    maxAuditRoundsOverrideReason: 'CS-6-shaped risk class justifies one extra round',
  })
  const error1 = eq('status', r.status, 'dry-run-ok')
  const error2 = eq('maxAuditRounds', r.maxAuditRounds, 3)
  const error3 = eq('maxAuditRoundsOverrideReason', r.maxAuditRoundsOverrideReason, 'CS-6-shaped risk class justifies one extra round')
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

await testCase('T92 auditTrace shape on a clean round-1 SOUND pass (semi mode, stops at plan-ready)', async () => {
  const r = await run({
    mode: 'semi',
    planAudit: true,
    simulate: { sam: 'GO', audit: { 1: { verdict: 'SOUND', findings: [] } } },
  })
  const error1 = eq('status', r.status, 'plan-ready')
  const error2 = eq('auditTrace', r.auditTrace, [{ round: 1, verdict: 'SOUND', blockingCount: 0, structuralMistakeCount: 0 }])
  const error3 = eq('roundOneAboveTarget', r.roundOneAboveTarget, false)
  const error4 = eq('blockingSeries', r.blockingSeries, [0])
  const error = error1 || error2 || error3 || error4
  return error ? error : { ok: true }
})

await testCase('T93 auditTrace on a 2-round NOT_SOUND escalation (count exactly 1 each round) → roundOneAboveTarget false', async () => {
  const r = await run({
    mode: 'auto',
    planAudit: true,
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      planCheck: [{ verdict: 'CONFORMING' }, { verdict: 'CONFORMING' }],
      audit: {
        1: { verdict: 'NOT_SOUND', findings: [{ severity: 'blocking', title: 'bad', finding: 'f', fix: 'x' }] },
        2: { verdict: 'NOT_SOUND', findings: [{ severity: 'blocking', title: 'still bad', finding: 'f2', fix: 'x2' }] },
      },
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('auditTrace', r.auditTrace, [
    { round: 1, verdict: 'NOT_SOUND', blockingCount: 1, structuralMistakeCount: 0 },
    { round: 2, verdict: 'NOT_SOUND', blockingCount: 1, structuralMistakeCount: 0 },
  ])
  const error3 = eq('roundOneAboveTarget', r.roundOneAboveTarget, false)
  const error4 = eq('blockingSeries', r.blockingSeries, [1, 1])
  const error = error1 || error2 || error3 || error4
  return error ? error : { ok: true }
})

await testCase('T94 round-1-with-2-blockers → roundOneAboveTarget true (proves the flag actually fires)', async () => {
  const r = await run({
    mode: 'auto',
    planAudit: true,
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      planCheck: [{ verdict: 'CONFORMING' }, { verdict: 'CONFORMING' }],
      audit: {
        1: { verdict: 'NOT_SOUND', findings: [
          { severity: 'blocking', title: 'a', finding: 'f', fix: 'x' },
          { severity: 'blocking', title: 'b', finding: 'f2', fix: 'x2' },
        ] },
        2: { verdict: 'NOT_SOUND', findings: [{ severity: 'blocking', title: 'still bad', finding: 'f3', fix: 'x3' }] },
      },
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('roundOneBlockingCount', r.roundOneBlockingCount, 2)
  const error3 = eq('roundOneAboveTarget', r.roundOneAboveTarget, true)
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

await testCase('T95 mixed debtClass round → blockingCount/structuralMistakeCount independent, routing unaffected by debtClass', async () => {
  const r = await run({
    mode: 'semi',
    planAudit: true,
    simulate: {
      sam: 'GO',
      audit: {
        1: {
          verdict: 'SOUND-WITH-NOTES',
          findings: [
            { severity: 'blocking', debtClass: 'structural-mistake', title: 'a', finding: 'f', fix: 'x' },
            { severity: 'blocking', debtClass: 'fenced-debt', title: 'b', finding: 'f2', fix: 'x2' },
          ],
        },
      },
    },
  })
  // A SOUND-WITH-NOTES verdict with 2 blocking findings must still amend (routing keys on
  // severity, never on verdict alone or on debtClass) — this run stops at plan-ready because
  // maxAuditRounds defaults to 2 and round 1 already forces an amendment; assert round 1's
  // recorded counts before the (simulated, SOUND) round 2 completes it.
  const error1 = eq('auditTrace[0]', r.auditTrace[0], { round: 1, verdict: 'SOUND-WITH-NOTES', blockingCount: 2, structuralMistakeCount: 1 })
  const error2 = includes('trace', r.trace, 'plan-audit-amend:1')
  const error = error1 || error2
  return error ? error : { ok: true }
})

await testCase('T96 CS-6-shaped replay at the DEFAULT ceiling (2 rounds) — demonstrates non-convergence itself', async () => {
  const r = await run({
    mode: 'auto',
    planAudit: true,
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      planCheck: [{ verdict: 'CONFORMING' }, { verdict: 'CONFORMING' }],
      audit: {
        1: { verdict: 'SOUND-WITH-NOTES', findings: Array.from({ length: 5 }, (_, index) => ({ severity: 'blocking', title: `f${index}`, finding: 'x', fix: 'y' })) },
        2: { verdict: 'SOUND-WITH-NOTES', findings: Array.from({ length: 6 }, (_, index) => ({ severity: 'blocking', title: `g${index}`, finding: 'x', fix: 'y' })) },
      },
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'plan-not-sound')
  const error3 = eq('blockingSeries', r.blockingSeries, [5, 6])
  const error4 = eq('roundOneAboveTarget', r.roundOneAboveTarget, true)
  const error5 = eq('maxAuditRoundsOverrideReason', r.maxAuditRoundsOverrideReason, null)
  const error = error1 || error2 || error3 || error4 || error5
  return error ? error : { ok: true }
})

// T97 (B1-B3) — design-step trigger: Theo's independent classification (>=2 of persistent-state /
// auth-security / deploy-config) blocks the run BEFORE Sam plans, unless architectureDecisionApproved
// or proceedThrough:'plan' (the scoped architecture-only pass) is asserted.
await testCase('T97a design-step trigger fires (2/3 signals) → design-step-required, Sam never invoked', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      theo: {
        confirmed: true, evidence: 'e', actualCause: '',
        persistentStateSignal: true, authSecurityBoundarySignal: true, deployConfigSignal: false,
        immatureVendorApiSignal: false, designStepSignalEvidence: 'Domain model persists state; ALLOWED_HOSTS is an auth boundary',
      },
      sam: 'GO',
    },
  })
  const error1 = eq('status', r.status, 'design-step-required')
  const error2 = eq('designStepSignalCount', r.designStepSignalCount, 2)
  const error3 = r.trace.some(t => String(t).startsWith('scout-issue'))
    ? { ok: false, msg: `expected Sam never invoked, trace: ${JSON.stringify(r.trace)}` } : null
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

await testCase('T97b design-step trigger fires on the immature-vendor-API signal ALONE (not folded into the 2-of-3 count)', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      theo: {
        confirmed: true, evidence: 'e', actualCause: '',
        persistentStateSignal: false, authSecurityBoundarySignal: false, deployConfigSignal: false,
        immatureVendorApiSignal: true, designStepSignalEvidence: 'Cloud Run domain mappings: preview, not production-ready',
      },
      sam: 'GO',
    },
  })
  const error = eq('status', r.status, 'design-step-required')
  return error ? error : { ok: true }
})

await testCase('T97c design-step trigger + architectureDecisionApproved:true → gate does not fire, Sam proceeds', async () => {
  const r = await run({
    mode: 'semi',
    architectureDecisionApproved: true,
    simulate: {
      theo: {
        confirmed: true, evidence: 'e', actualCause: '',
        persistentStateSignal: true, authSecurityBoundarySignal: true, deployConfigSignal: true,
        immatureVendorApiSignal: false, designStepSignalEvidence: 'e',
      },
      sam: 'GO',
    },
  })
  const error = eq('status', r.status, 'plan-ready')
  return error ? error : { ok: true }
})

await testCase("T97d design-step trigger + proceedThrough:'plan' → gate does not fire, scoped architecture-only pass proceeds", async () => {
  const r = await run({
    mode: 'semi',
    proceedThrough: 'plan',
    simulate: {
      theo: {
        confirmed: true, evidence: 'e', actualCause: '',
        persistentStateSignal: true, authSecurityBoundarySignal: true, deployConfigSignal: true,
        immatureVendorApiSignal: false, designStepSignalEvidence: 'e',
      },
      sam: 'GO',
    },
  })
  const error = eq('status', r.status, 'plan-ready')
  return error ? error : { ok: true }
})

await testCase('T97e no design-step signals (0/3, no immature API) → gate never fires, ordinary run proceeds', async () => {
  const r = await run({
    mode: 'semi',
    simulate: {
      theo: { confirmed: true, evidence: 'e', actualCause: '', persistentStateSignal: false, authSecurityBoundarySignal: false, deployConfigSignal: false, immatureVendorApiSignal: false },
      sam: 'GO',
    },
  })
  const error = eq('status', r.status, 'plan-ready')
  return error ? error : { ok: true }
})

// T77 (#77, R3) — 5th design-step signal computed by the script from Sam's plan announcement and
// targetFiles, against what the repo declares: `config.oneWayDoorKinds` (status|agent|hook|seam) and
// `config.oneWayDoorPaths`, both default none. A declared kind announced, or a declared path targeted,
// ends the run in design-step-required; a repo that declares nothing is never stopped nor asked.
const T77_THEO = { confirmed: true, evidence: 'e', actualCause: '', persistentStateSignal: false, authSecurityBoundarySignal: false, deployConfigSignal: false, immatureVendorApiSignal: false }
// #153: a plan returned by Sam must carry the checklist lines she also returns; a custom samPlan therefore
// ends with the default simulated checklist, as the default simulated plan does.
const T77_CK = '\ntargetFiles: none\n' + SIM_PLAN_ITEMS
// The four kinds the mechanism knows; T77a/T77d/T77k pin it with them explicitly, T77m pins that this
// repo's own config still declares them.
const T77_KINDS = ['status', 'agent', 'hook', 'seam']
const T77_KCONFIG = { ...CONFIG, oneWayDoorKinds: T77_KINDS }
// samOneWayDoorText / oneWayDoorKindsOf, extracted from the engine's pure `oneWayDoor` block (null when
// the suite does not get the pipeline source).
const t77Block = () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return null
  const block = extractBetween(source, '// --- oneWayDoor:start ---', '// --- oneWayDoor:end ---')
  return block ? new Function(block + '\nreturn { samOneWayDoorText, oneWayDoorKindsOf }')() : null
}
await testCase('T77a R3: a plan announcing a new status, kinds declared → design-step-required with a <=10-line summary', async () => {
  const r = await run({
    mode: 'semi',
    config: T77_KCONFIG,
    simulate: { theo: T77_THEO, sam: 'GO', samPlan: '## Plan\n1. add it\none-way-door: status — new `foo-blocked` terminal status\n' + T77_CK },
  })
  const error1 = eq('status', r.status, 'design-step-required')
  const error2 = eq('oneWayDoorHits', JSON.stringify(r.oneWayDoorHits), JSON.stringify(['status']))
  const error3 = String(r.reason || '').split('\n').length <= 10 && String(r.reason).includes('foo-blocked')
    ? null : { ok: false, msg: `bad summary: ${JSON.stringify(r.reason)}` }
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// T77b / T77f / T77m use this repo's own declared paths and kinds (SUITE_ARGS.repoConfig, passed by
// scripts/run-flow-suite.cjs): the engine knows no path and no kind by itself.
const OWD_REPO_PATHS = Array.isArray(SUITE_ARGS.repoConfig?.oneWayDoorPaths) ? SUITE_ARGS.repoConfig.oneWayDoorPaths : null
await testCase('T77b R3: targetFiles touching hooks/plugin-hooks.json with this repo\'s oneWayDoorPaths → design-step-required (path)', async () => {
  if (!OWD_REPO_PATHS) {
    log('SKIP — T77b: SUITE_ARGS.repoConfig.oneWayDoorPaths absent (suite not run via scripts/run-flow-suite.cjs from the repo root)')
    return { ok: true }
  }
  for (const file of ['hooks/plugin-hooks.json', 'hooks/SessionStart/inject_stub.py', 'hooks/lib-worktree-root.sh']) {
    const r = await run({
      mode: 'semi',
      config: { ...CONFIG, oneWayDoorPaths: OWD_REPO_PATHS },
      simulate: { theo: T77_THEO, sam: 'GO', samPlan: 'plan\none-way-door: none' + T77_CK, samTargetFiles: [file] },
    })
    const error = eq(`status for ${file}`, r.status, 'design-step-required') || eq(`hits for ${file}`, JSON.stringify(r.oneWayDoorHits), JSON.stringify(['path']))
    if (error) return error
  }
  return { ok: true }
})

await testCase('T77c R3 negative: no announcement (`one-way-door: none`, ordinary targets, test scripts under hooks/) → plan-ready, R3 does not trigger', async () => {
  const r = await run({
    mode: 'semi',
    config: { ...T77_KCONFIG, oneWayDoorPaths: OWD_REPO_PATHS || [] },
    simulate: { theo: T77_THEO, sam: 'GO', samPlan: 'plan\none-way-door: none' + T77_CK, samTargetFiles: ['workflows/deliver-pipeline.js', 'hooks/test-block-merge-unchecked.sh'] },
  })
  const error = eq('status', r.status, 'plan-ready')
  return error ? error : { ok: true }
})

await testCase('T77d R3 + architectureDecisionApproved:true → an announced declared kind no longer stops the run', async () => {
  const r = await run({
    mode: 'semi',
    config: T77_KCONFIG,
    architectureDecisionApproved: true,
    simulate: { theo: T77_THEO, sam: 'GO', samPlan: 'one-way-door: agent — new reviewer agent' + T77_CK },
  })
  const error = eq('status', r.status, 'plan-ready')
  return error ? error : { ok: true }
})

// T208 (#208) — the relaunch contract of the design-step stop. proceedThrough is validated up front (a typo
// is refused with a readable reason on the existing escalate status) and echoed by dryRun; proceedThrough:'plan'
// resolves the one-way-door stop exactly as it resolves Theo's trigger (stopping at plan-ready); a launch entering
// at dev|review cannot bypass an unapproved one-way-door plan.
const T208_PLAN = 'one-way-door: status — x\n' + T77_CK
const t208NoDevelopment = (r) => (r.trace || []).includes('Dev') ? { ok: false, msg: `trace must not include Dev, got ${JSON.stringify(r.trace)}` } : null
await testCase('T208a proceedThrough validation: a typo ("Plan") is refused up front on escalate with a reason naming the value', async () => {
  const r = await run({ mode: 'auto', proceedThrough: 'Plan', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const error1 = eq('status', r.status, 'escalate')
  const reason = String(r.reason || '')
  const error2 = reason.includes('proceedThrough') && reason.includes('"Plan"') ? null : { ok: false, msg: `reason must name proceedThrough and "Plan", got ${JSON.stringify(r.reason)}` }
  const error3 = r.plan === undefined ? null : { ok: false, msg: 'nothing must run: no plan field expected' }
  return error1 || error2 || error3 || { ok: true }
})

await testCase('T208b proceedThrough validation: dryRun echoes the resolved value, and refuses a bad one too', async () => {
  const set = await run({ dryRun: true, proceedThrough: 'plan' })
  const none = await run({ dryRun: true })
  const bad = await run({ dryRun: true, proceedThrough: 'ship' })
  return eq('dry-run status', set.status, 'dry-run-ok')
    || eq('echo of plan', set.proceedThrough, 'plan')
    || eq('echo when absent', none.proceedThrough, null)
    || eq('bad value status', bad.status, 'escalate')
    || { ok: true }
})

await testCase('T208c design-step one-way-door relaunch: proceedThrough:plan → plan-ready carrying oneWayDoorHits, never Dev (semi and auto)', async () => {
  for (const mode of ['semi', 'auto']) {
    const r = await run({ mode, proceedThrough: 'plan', config: T77_KCONFIG, simulate: { theo: T77_THEO, sam: 'GO', samPlan: T208_PLAN } })
    const error = eq(`status (${mode})`, r.status, 'plan-ready')
      || eq(`oneWayDoorHits (${mode})`, JSON.stringify(r.oneWayDoorHits), JSON.stringify(['status']))
      || t208NoDevelopment(r)
    if (error) return error
  }
  return { ok: true }
})

await testCase('T208d design-step one-way-door relaunch: proceedThrough:dev at entryStage plan does not lift the stop', async () => {
  const r = await run({ mode: 'semi', proceedThrough: 'dev', config: T77_KCONFIG, simulate: { theo: T77_THEO, sam: 'GO', samPlan: T208_PLAN } })
  return eq('status', r.status, 'design-step-required') || t208NoDevelopment(r) || { ok: true }
})

await testCase('T208e design-step relaunch: entry at dev without approval, planText announcing a declared kind → design-step-required with a readable reason', async () => {
  const r = await run({ entryStage: 'dev', mode: 'semi', config: T77_KCONFIG, planText: T208_PLAN, simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const reason = String(r.reason || '')
  return eq('status', r.status, 'design-step-required')
    || eq('oneWayDoorHits', JSON.stringify(r.oneWayDoorHits), JSON.stringify(['status']))
    || (reason.includes('architectureDecisionApproved:true') ? null : { ok: false, msg: `reason must name architectureDecisionApproved:true, got ${JSON.stringify(r.reason)}` })
    || t208NoDevelopment(r)
    || { ok: true }
})

await testCase('T208f design-step relaunch: entry at dev with architectureDecisionApproved:true proceeds; a plan announcing none, or a kind the repo did not declare, also proceeds', async () => {
  const sim = { sam: 'GO', morgan: [{ verdict: 'LGTM' }] }
  const approved = await run({ entryStage: 'dev', mode: 'semi', config: T77_KCONFIG, architectureDecisionApproved: true, planText: T208_PLAN, simulate: sim })
  const none = await run({ entryStage: 'dev', mode: 'semi', config: T77_KCONFIG, planText: 'one-way-door: none\n' + T77_CK, simulate: sim })
  const undeclared = await run({ entryStage: 'dev', mode: 'semi', config: CONFIG, planText: T208_PLAN, simulate: sim })
  return eq('approved', approved.status, 'ready')
    || eq('announces none', none.status, 'ready')
    || eq('kind not declared', undeclared.status, 'ready')
    || { ok: true }
})

await testCase('T208g design-step relaunch: entry at review without approval is refused too', async () => {
  const r = await run({ entryStage: 'review', prNumber: 190, mode: 'semi', config: T77_KCONFIG, planText: T208_PLAN, simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  return eq('status', r.status, 'design-step-required') || eq('oneWayDoorHits', JSON.stringify(r.oneWayDoorHits), JSON.stringify(['status'])) || { ok: true }
})

await testCase('T208h design-step relaunch: entry at dev|review without planText (absent, empty, blank) on a repo declaring kinds or paths → design-step-required naming planText; approval or no declaration proceeds as before', async () => {
  const sim = { sam: 'GO', morgan: [{ verdict: 'LGTM' }] }
  const configs = { kinds: T77_KCONFIG, paths: { ...CONFIG, oneWayDoorPaths: ['workflows/'] } }
  for (const [label, config] of Object.entries(configs)) {
    for (const [blank, extra] of [['absent', {}], ['empty', { planText: '' }], ['blank', { planText: '  \n ' }]]) {
      for (const entry of [{ entryStage: 'dev' }, { entryStage: 'review', prNumber: 190 }]) {
        const r = await run({ ...entry, mode: 'auto', config, ...extra, simulate: sim })
        const reason = String(r.reason || '')
        const error = eq(`status (${label}, ${blank}, ${entry.entryStage})`, r.status, 'design-step-required')
          || (reason.includes('planText') && reason.includes('architectureDecisionApproved:true') ? null : { ok: false, msg: `reason must name planText and architectureDecisionApproved:true, got ${JSON.stringify(r.reason)}` })
          || ((r.trace || []).includes('one-way-door-entry:no-plan-text') ? null : { ok: false, msg: `trace must carry one-way-door-entry:no-plan-text, got ${JSON.stringify(r.trace)}` })
          || t208NoDevelopment(r)
        if (error) return error
      }
    }
  }
  const approved = await run({ entryStage: 'dev', mode: 'auto', config: T77_KCONFIG, architectureDecisionApproved: true, simulate: sim })
  const undeclared = await run({ entryStage: 'dev', mode: 'auto', config: CONFIG, simulate: sim })
  const emptyDeclared = await run({ entryStage: 'dev', mode: 'auto', config: { ...CONFIG, oneWayDoorKinds: [], oneWayDoorPaths: [] }, simulate: sim })
  return eq('approved without planText', approved.status, 'ready')
    || eq('nothing declared', undeclared.status, 'ready')
    || eq('empty declarations', emptyDeclared.status, 'ready')
    || { ok: true }
})

// T876 (#876): simulate skips the frozen-list publish and read (`!simulate`), so this case proves the status
// sequence and the message text only; the list part is proved by fixtures/relaunch/876-design-step-relaunch.json.
await testCase('T876 design-step relaunch: the documented sequence reaches dev', async () => {
  const sim = { sam: 'GO', morgan: [{ verdict: 'LGTM' }] }
  const stop = await run({ mode: 'auto', proceedThrough: 'dev', config: T77_KCONFIG, simulate: { theo: T77_THEO, sam: 'GO', samPlan: T208_PLAN } })
  const stopReason = String(stop.reason || '')
  const planRelaunch = await run({ mode: 'auto', proceedThrough: 'plan', architectureDecisionApproved: true, config: T77_KCONFIG, simulate: { theo: T77_THEO, sam: 'GO', samPlan: T208_PLAN } })
  const entryRelaunch = await run({ entryStage: 'dev', mode: 'auto', config: T77_KCONFIG, architectureDecisionApproved: true, planText: T208_PLAN, simulate: sim })
  const entry = await run({ entryStage: 'dev', mode: 'auto', config: T77_KCONFIG, planText: T208_PLAN, simulate: sim })
  const entryReason = String(entry.reason || '')
  return eq('stop status', stop.status, 'design-step-required')
    || (stopReason.includes('the plan publishes the acceptance list') && stopReason.includes('entryStage') ? null : { ok: false, msg: `stop reason must name the plan relaunch, got ${JSON.stringify(stop.reason)}` })
    || eq('plan relaunch status', planRelaunch.status, 'plan-ready')
    || eq('dev relaunch status', entryRelaunch.status, 'ready')
    || eq('entry stop status', entry.status, 'design-step-required')
    || (entryReason.includes('architectureDecisionApproved:true') && !entryReason.includes('the plan publishes the acceptance list') ? null : { ok: false, msg: `entry stop keeps its old reason, got ${JSON.stringify(entry.reason)}` })
    || { ok: true }
})

await testCase('T208i design-step relaunch: the already-done guard wins over the entry check (no Blocked write, status already-done)', async () => {
  const r = await run({
    entryStage: 'dev', mode: 'semi', config: T77_KCONFIG, planText: T208_PLAN,
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }], alreadyDoneCheck: { isAlreadyDone: true, isIssueClosed: true, issueState: 'CLOSED', isMerged: false } },
  })
  const blocked = (r.trace || []).filter((t) => /one-way-door|Blocked/.test(String(t)))
  return eq('status', r.status, 'already-done')
    || (blocked.length === 0 ? null : { ok: false, msg: `no design-step trace nor Blocked write expected, got ${JSON.stringify(blocked)}` })
    || { ok: true }
})

await testCase('T208j proceedThrough validation: every non-stage value (0, false, true, 1, [], {}, "") is refused with invalid-proceedThrough', async () => {
  for (const v of [0, false, true, 1, [], {}, '']) {
    const r = await run({ mode: 'auto', proceedThrough: v, simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
    const error = eq(`status for ${JSON.stringify(v)}`, r.status, 'escalate')
      || (String(r.reason || '').startsWith('invalid-proceedThrough') ? null : { ok: false, msg: `reason must start with invalid-proceedThrough for ${JSON.stringify(v)}, got ${JSON.stringify(r.reason)}` })
    if (error) return error
  }
  return { ok: true }
})

await testCase('T208k design-step one-way-door relaunch: proceedThrough:review at entryStage plan does not lift the stop either (only "plan" does)', async () => {
  const r = await run({ mode: 'semi', proceedThrough: 'review', config: T77_KCONFIG, simulate: { theo: T77_THEO, sam: 'GO', samPlan: T208_PLAN } })
  return eq('status', r.status, 'design-step-required') || t208NoDevelopment(r) || { ok: true }
})

// T221 (#221) — the dev|review entry reads two facts back from the plan text: Sam's sanitized targetFiles and Theo's
// unapproved design-step trigger, written by the script as the last lines of the plan-ready plan (like `lanes:`).
const T221_CONFIG = { ...CONFIG, oneWayDoorPaths: ['hooks/**', '!hooks/test-*'] }
const T221_THEO2 = { ...T77_THEO, persistentStateSignal: true, authSecurityBoundarySignal: true }
const T221_SIM = { sam: 'GO', morgan: [{ verdict: 'LGTM' }] }
const t221Plan = (extra = {}) => run({ mode: 'semi', proceedThrough: 'plan', config: T221_CONFIG, simulate: { theo: T77_THEO, sam: 'GO', samPlan: 'plan' + T77_CK, ...extra } })
await testCase('T221a plan run with a path hit: plan-ready carries oneWayDoorHits and a script-written targetFiles line last', async () => {
  const r = await t221Plan({ samTargetFiles: ['hooks/x.sh'] })
  return eq('status', r.status, 'plan-ready')
    || eq('oneWayDoorHits', JSON.stringify(r.oneWayDoorHits), JSON.stringify(['path']))
    || (String(r.plan).split('\n').pop() === 'targetFiles: hooks/x.sh' ? null : { ok: false, msg: `plan must end with the targetFiles line, got ${JSON.stringify(String(r.plan).slice(-80))}` })
    || { ok: true }
})

await testCase('T221b path relaunch: planText = the plan-ready plan stops at dev and review without approval, proceeds with it', async () => {
  const r = await t221Plan({ samTargetFiles: ['hooks/x.sh'] })
  for (const entry of [{ entryStage: 'dev' }, { entryStage: 'review', prNumber: 190 }]) {
    const stopped = await run({ ...entry, mode: 'semi', config: T221_CONFIG, planText: r.plan, simulate: T221_SIM })
    const error = eq(`status (${entry.entryStage})`, stopped.status, 'design-step-required')
      || eq('oneWayDoorHits', JSON.stringify(stopped.oneWayDoorHits), JSON.stringify(['path']))
      || (String(stopped.reason).includes('hooks/x.sh') ? null : { ok: false, msg: `reason must name hooks/x.sh, got ${JSON.stringify(stopped.reason)}` })
      || t208NoDevelopment(stopped)
    if (error) return error
    const approved = await run({ ...entry, mode: 'semi', config: T221_CONFIG, planText: r.plan, architectureDecisionApproved: true, simulate: T221_SIM })
    const error2 = eq(`approved status (${entry.entryStage})`, approved.status, 'ready')
    if (error2) return error2
  }
  return { ok: true }
})

await testCase('T221c Theo trigger: plan-ready plan carries design-step: required, the entry stops on it, approval lifts it; an approved plan run writes no line', async () => {
  const r = await t221Plan({ theo: T221_THEO2 })
  const error = eq('plan status', r.status, 'plan-ready')
    || (String(r.plan).split('\n').includes('design-step: required') ? null : { ok: false, msg: 'plan must carry the design-step line' })
  if (error) return error
  const stopped = await run({ entryStage: 'dev', mode: 'semi', config: T221_CONFIG, planText: r.plan, simulate: T221_SIM })
  const approved = await run({ entryStage: 'dev', mode: 'semi', config: T221_CONFIG, planText: r.plan, architectureDecisionApproved: true, simulate: T221_SIM })
  const already = await run({ mode: 'semi', proceedThrough: 'plan', config: T221_CONFIG, architectureDecisionApproved: true, simulate: { theo: T221_THEO2, sam: 'GO', samPlan: 'plan' + T77_CK } })
  return eq('entry status', stopped.status, 'design-step-required')
    || ((stopped.trace || []).includes('one-way-door-entry:design-step') ? null : { ok: false, msg: `trace must carry one-way-door-entry:design-step, got ${JSON.stringify(stopped.trace)}` })
    || t208NoDevelopment(stopped)
    || eq('approved status', approved.status, 'ready')
    || eq('already-approved plan status', already.status, 'plan-ready')
    || (String(already.plan).includes('design-step:') ? { ok: false, msg: 'an approved plan run must write no design-step line' } : null)
    || { ok: true }
})

await testCase('T221d no fact, no appended line: no hit and no trigger writes no line, and `targetFiles: none`, no line, or an excluded path all proceed', async () => {
  const plain = await t221Plan({})
  const excluded = await t221Plan({ samTargetFiles: ['hooks/test-a.sh'] })
  const error = eq('plain status', plain.status, 'plan-ready')
    || eq('excluded status', excluded.status, 'plan-ready')
  if (error) return error
  for (const r of [plain, excluded]) {
    if (String(r.plan).split('\n').some((line) => line.startsWith('design-step:'))) return { ok: false, msg: 'no design-step line expected' }
  }
  for (const planText of ['plan\ntargetFiles: none\n' + T77_CK, 'plan\n' + SIM_PLAN_ITEMS, 'plan\ntargetFiles: hooks/test-a.sh\n' + T77_CK]) {
    const r = await run({ entryStage: 'dev', mode: 'semi', config: T221_CONFIG, planText, simulate: T221_SIM })
    const failure = eq('entry status', r.status, 'ready')
    if (failure) return failure
  }
  return { ok: true }
})

await testCase('T221e hostile targetFiles line: only safe entries survive the read-back', async () => {
  const hostile = (files) => `plan${T77_CK}\ntargetFiles: ${files}\n`
  const unsafeOnly = await run({ entryStage: 'dev', mode: 'semi', config: { ...CONFIG, oneWayDoorPaths: ['etc/', '/abs'] }, planText: hostile('../etc/passwd, /abs, etc/x; rm'), simulate: T221_SIM })
  const withSafe = await run({ entryStage: 'dev', mode: 'semi', config: T221_CONFIG, planText: hostile('../etc/passwd, /abs, hooks/a.sh; rm, hooks/b.sh'), simulate: T221_SIM })
  return eq('unsafe-only status', unsafeOnly.status, 'ready')
    || eq('with safe status', withSafe.status, 'design-step-required')
    || (String(withSafe.reason).includes('hooks/b.sh') && !String(withSafe.reason).includes('passwd') ? null : { ok: false, msg: `only hooks/b.sh may hit, got ${JSON.stringify(withSafe.reason)}` })
    || { ok: true }
})

await testCase('T221f no new result field: plan-ready keys are the same with and without facts', async () => {
  const withFacts = await t221Plan({ samTargetFiles: ['hooks/x.sh'], theo: T221_THEO2 })
  const without = await t221Plan({})
  const keys = (r) => Object.keys(r).filter((k) => k !== 'oneWayDoorHits').sort().join(',')
  return eq('keys', keys(withFacts), keys(without)) || { ok: true }
})

// T77e (#77) — the product-direction line goes to Sam and Morgan only: Nick's prompt carries none, and no
// prompt of the engine names docs/codemap.md. The engine imports no doc: agents receive each repo's own
// instructions natively. The rules themselves live in the repo's docs, never in the prompt (no DEBT marker).
await testCase('T77e Nick prompt carries no product-direction line and names no doc; Sam and Morgan get the tool-neutral line', async () => {
  const r = await run({
    entryStage: 'dev',
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const p = String(r.nickPromptPreview || '')
  if (!p) return { ok: false, msg: 'nickPromptPreview empty' }
  if (p.includes('PRODUCT DIRECTION')) return { ok: false, msg: 'nickPromptPreview carries the product-direction line; it is for Sam and Morgan only' }
  if (p.includes('docs/codemap.md')) return { ok: false, msg: 'nickPromptPreview names docs/codemap.md; no agent prompt gets it' }
  if (p.includes('DEBT(#')) return { ok: false, msg: 'nickPromptPreview carries DEBT marker syntax; the rule belongs to the repo docs' }
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T77e source checks: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  if (source.includes('docs/codemap.md')) return { ok: false, msg: 'workflow source names docs/codemap.md; no agent prompt gets it' }
  if (source.includes('ARCH_IMPORT_')) return { ok: false, msg: 'an ARCH_IMPORT_* read instruction is still present; the engine imports no doc' }
  for (const use of ['${SAM_ONE_WAY_DOOR}${SAM_PRODUCT_DIRECTION}', '`${MORGAN_PRODUCT_DIRECTION}`']) {
    if (!source.includes(use)) return { ok: false, msg: `workflow source lacks ${use}` }
  }
  return { ok: true }
})

// T77f (#77) — docs/critical-paths.md is a one-way door of this repo (its oneWayDoorPaths): a plan targeting
// it stops at the design step, detected from targetFiles alone (no announcement needed).
await testCase('T77f R3: targetFiles touching docs/critical-paths.md with this repo\'s oneWayDoorPaths → design-step-required (path)', async () => {
  if (!OWD_REPO_PATHS) {
    log('SKIP — T77f: SUITE_ARGS.repoConfig.oneWayDoorPaths absent (suite not run via scripts/run-flow-suite.cjs from the repo root)')
    return { ok: true }
  }
  const r = await run({
    mode: 'semi',
    config: { ...CONFIG, oneWayDoorPaths: OWD_REPO_PATHS },
    simulate: { theo: T77_THEO, sam: 'GO', samPlan: 'plan\none-way-door: none' + T77_CK, samTargetFiles: ['docs/critical-paths.md'] },
  })
  const error = eq('status', r.status, 'design-step-required') || eq('hits', JSON.stringify(r.oneWayDoorHits), JSON.stringify(['path']))
  return error ? error : { ok: true }
})

// T77h (#77, consumer neutrality) — the one-way-door PATHS are per-project config (`oneWayDoorPaths`), never
// engine knowledge: a consumer config without the key (or with `[]`) is not stopped by a plan that touches
// hooks/ scripts or docs/critical-paths.md, whatever Sam targets.
await testCase('T77h R3 consumer: no oneWayDoorPaths in config, plan touches hooks/foo.sh + docs/critical-paths.md → no design-step stop', async () => {
  for (const config of [CONFIG, { ...CONFIG, oneWayDoorPaths: [] }]) {
    const r = await run({
      mode: 'semi',
      config,
      simulate: { theo: T77_THEO, sam: 'GO', samPlan: 'plan\none-way-door: none' + T77_CK, samTargetFiles: ['hooks/foo.sh', 'hooks/plugin-hooks.json', 'docs/critical-paths.md'] },
    })
    const error = eq('status', r.status, 'plan-ready') || eq('oneWayDoorHits', r.oneWayDoorHits, undefined)
    if (error) return error
  }
  return { ok: true }
})

await testCase('T77i R3: oneWayDoorPaths set to hooks/*.sh + docs/critical-paths.md, same plan → design-step-required (path), summary names the file', async () => {
  const r = await run({
    mode: 'semi',
    config: { ...CONFIG, oneWayDoorPaths: ['hooks/*.sh', 'docs/critical-paths.md'] },
    simulate: { theo: T77_THEO, sam: 'GO', samPlan: 'plan\none-way-door: none' + T77_CK, samTargetFiles: ['hooks/foo.sh', 'docs/critical-paths.md'] },
  })
  const error1 = eq('status', r.status, 'design-step-required') || eq('hits', JSON.stringify(r.oneWayDoorHits), JSON.stringify(['path']))
  if (error1) return error1
  const lines = String(r.reason || '').split('\n')
  return lines.length <= 10 && String(r.reason).includes('hooks/foo.sh') && String(r.reason).includes('oneWayDoorPaths: hooks/*.sh')
    ? { ok: true } : { ok: false, msg: `bad summary: ${JSON.stringify(r.reason)}` }
})

// T77j — matching style of an entry: `<dir>/` prefix, `*` within a segment, `**` across segments, `?` one
// character, `!<entry>` exclusion that wins over any other entry, anything else an exact path.
await testCase('T77j R3 path entries: prefix, *, **, ?, ! exclusion and exact path match as documented', async () => {
  const config = { ...CONFIG, oneWayDoorPaths: ['hooks/*.sh', '!hooks/test-*', 'docs/', 'src/**.gen.ts', 'lib/v?.js', 'Makefile'] }
  const stops = async (file) => {
    const r = await run({
      mode: 'semi',
      config,
      simulate: { theo: T77_THEO, sam: 'GO', samPlan: 'plan\none-way-door: none' + T77_CK, samTargetFiles: [file] },
    })
    return r.status === 'design-step-required'
  }
  const expectations = [
    ['hooks/a.sh', true], ['hooks/test-a.sh', false], ['hooks/sub/a.sh', false], ['hooks/a.py', false],
    ['docs/x/y.md', true], ['documents/x.md', false],
    ['src/a/b/c.gen.ts', true], ['src/c.gen.ts', true], ['src/c.ts', false],
    ['lib/v1.js', true], ['lib/v10.js', false], ['lib/v/.js', false],
    ['Makefile', true], ['sub/Makefile', false],
  ]
  for (const [file, want] of expectations) {
    const got = await stops(file)
    if (got !== want) return { ok: false, msg: `oneWayDoorPaths vs ${file}: stops=${got}, expected ${want}` }
  }
  return { ok: true }
})

// T77k — with the four kinds declared, each announced kind stops the run; `none`, a placeholder and any
// other word (`guard`, `rule`, `migration`) have no effect, alone or next to a real kind.
await testCase('T77k R3 announcement, four kinds declared: only status|agent|hook|seam stop the run; none, a placeholder and any other word do not', async () => {
  const runPlan = async (planText) => run({
    mode: 'semi',
    config: T77_KCONFIG,
    simulate: { theo: T77_THEO, sam: 'GO', samPlan: `plan\n${planText}` + T77_CK },
  })
  for (const kind of T77_KINDS) {
    const r = await runPlan(`one-way-door: ${kind} — new ${kind}`)
    const error = eq(`status for kind ${kind}`, r.status, 'design-step-required') || eq(`hits for ${kind}`, JSON.stringify(r.oneWayDoorHits), JSON.stringify([kind]))
    if (error) return error
  }
  for (const line of ['one-way-door: none', 'one-way-door: none — nothing here', 'announce with `one-way-door: <kind> — <what>`',
    'one-way-door: guard — new guard', 'one-way-door: rule — new rule', 'one-way-door: migration — add the users table']) {
    const r = await runPlan(line)
    const error = eq(`status for ${JSON.stringify(line)}`, r.status, 'plan-ready') || eq(`hits for ${JSON.stringify(line)}`, r.oneWayDoorHits, undefined)
    if (error) return error
  }
  const mixed = await runPlan('one-way-door: guard — new guard\none-way-door: hook — new hook')
  return eq('status for guard + hook', mixed.status, 'design-step-required') || eq('hits for guard + hook', JSON.stringify(mixed.oneWayDoorHits), JSON.stringify(['hook'])) || { ok: true }
})

// T77l (#77, consumer neutrality) — the one-way-door KINDS are per-project config too: a consumer config
// without `oneWayDoorKinds` (or with `[]`) gives Sam no kind question at all, and an announced
// `one-way-door: hook` (an application webhook, say) does not stop the run.
await testCase('T77l R3 consumer: no oneWayDoorKinds in config → no kind question for Sam, `one-way-door: hook` does not stop the run', async () => {
  for (const config of [CONFIG, { ...CONFIG, oneWayDoorKinds: [] }]) {
    const r = await run({
      mode: 'semi',
      config,
      simulate: { theo: T77_THEO, sam: 'GO', samPlan: 'plan\none-way-door: hook — new webhook handler\none-way-door: status — new order status' + T77_CK },
    })
    const error = eq('status', r.status, 'plan-ready') || eq('oneWayDoorHits', r.oneWayDoorHits, undefined)
    if (error) return error
    if ((r.trace || []).some(t => String(t).startsWith('one-way-door:'))) return { ok: false, msg: `one-way-door trace on a consumer run: ${JSON.stringify(r.trace)}` }
  }
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T77l prompt checks: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  if (!source.split('\n').includes('const SAM_ONE_WAY_DOOR = samOneWayDoorText(config.oneWayDoorKinds)')) {
    return { ok: false, msg: 'SAM_ONE_WAY_DOOR is not built from config.oneWayDoorKinds' }
  }
  const fns = t77Block()
  if (!fns) return { ok: false, msg: 'oneWayDoor:start/:end markers not found in pipeline source' }
  for (const raw of [undefined, null, [], ['bogus'], 'hook']) {
    const text = fns.samOneWayDoorText(raw)
    if (text !== '') return { ok: false, msg: `samOneWayDoorText(${JSON.stringify(raw)}) asks Sam about kinds: ${JSON.stringify(text)}` }
  }
  return { ok: true }
})

// T77m (#77) — this repo still declares the four kinds (its own `.claude/pipeline.config.json`): each one
// announced stops the run, and Sam is asked about all four.
await testCase('T77m R3 this repo: its oneWayDoorKinds declare status, agent, hook, seam and each stops the run', async () => {
  if (!SUITE_ARGS.repoConfig) {
    log('SKIP — T77m: SUITE_ARGS.repoConfig absent (suite not run via scripts/run-flow-suite.cjs from the repo root)')
    return { ok: true }
  }
  const kinds = SUITE_ARGS.repoConfig.oneWayDoorKinds
  const error0 = eq('repo oneWayDoorKinds', JSON.stringify(kinds), JSON.stringify(T77_KINDS))
  if (error0) return error0
  const config = { ...CONFIG, oneWayDoorKinds: kinds, oneWayDoorPaths: OWD_REPO_PATHS || [] }
  for (const kind of T77_KINDS) {
    const r = await run({
      mode: 'semi',
      config,
      simulate: { theo: T77_THEO, sam: 'GO', samPlan: `plan\none-way-door: ${kind} — new ${kind}` + T77_CK, samTargetFiles: ['workflows/deliver-pipeline.js'] },
    })
    const error = eq(`status for ${kind}`, r.status, 'design-step-required') || eq(`hits for ${kind}`, JSON.stringify(r.oneWayDoorHits), JSON.stringify([kind]))
    if (error) return error
  }
  const fns = t77Block()
  if (!fns) {
    log('SKIP — T77m prompt checks: oneWayDoor block not available (SUITE_ARGS.fpSource absent)')
    return { ok: true }
  }
  const text = fns.samOneWayDoorText(kinds)
  for (const kind of [...T77_KINDS, 'none']) {
    if (!text.includes(`\`one-way-door: ${kind}`)) return { ok: false, msg: `this repo's Sam is not asked to announce \`one-way-door: ${kind}\`: ${JSON.stringify(text)}` }
  }
  return { ok: true }
})

// T77o (#77) — a non-empty list declares exactly what is asked and what stops: a repo declaring only `hook`
// asks Sam about `hook` alone and is stopped by `one-way-door: hook`, never by `one-way-door: status`.
await testCase('T77o R3 subset: oneWayDoorKinds ["hook"] → only hook is asked and stops the run', async () => {
  const config = { ...CONFIG, oneWayDoorKinds: ['HOOK', 'bogus', 'hook', 7] }
  const runPlan = (line) => run({ mode: 'semi', config, simulate: { theo: T77_THEO, sam: 'GO', samPlan: `plan\n${line}` + T77_CK } })
  const rs = await runPlan('one-way-door: status — new status')
  const error1 = eq('status for an undeclared kind', rs.status, 'plan-ready') || eq('hits for an undeclared kind', rs.oneWayDoorHits, undefined)
  if (error1) return error1
  const rh = await runPlan('one-way-door: hook — new hook')
  const error2 = eq('status for the declared kind', rh.status, 'design-step-required') || eq('hits for the declared kind', JSON.stringify(rh.oneWayDoorHits), JSON.stringify(['hook']))
  if (error2) return error2
  const fns = t77Block()
  if (!fns) {
    log('SKIP — T77o prompt checks: oneWayDoor block not available (SUITE_ARGS.fpSource absent)')
    return { ok: true }
  }
  const error3 = eq('normalized kinds', JSON.stringify(fns.oneWayDoorKindsOf(config.oneWayDoorKinds)), JSON.stringify(['hook']))
  if (error3) return error3
  const text = fns.samOneWayDoorText(config.oneWayDoorKinds)
  if (!text.includes('`one-way-door: hook — <what>`') || !text.includes('`one-way-door: none`')) return { ok: false, msg: `hook question missing: ${JSON.stringify(text)}` }
  for (const other of ['status', 'agent', 'seam']) {
    if (text.includes(`one-way-door: ${other}`)) return { ok: false, msg: `undeclared kind ${other} asked: ${JSON.stringify(text)}` }
  }
  return { ok: true }
})

// T77n (#77) — the repo's stated product direction is advisory for Morgan: her line (both review prompts)
// signals a conflict, never blocks on it, and keeps blocking to the acceptance checklist and the CI; Sam's
// names the direction or principle a plan trades off, only if the project instructions state one.
// Source-anchored: the engine reads no file in simulate mode.
await testCase('T77n product direction is advisory for Morgan (signalled, never blocking); Sam names the principle traded off', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T77n: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const lines = source.split('\n')
  const morgan = lines.find(l => l.startsWith('const MORGAN_PRODUCT_DIRECTION = ')) || ''
  const sam = lines.find(l => l.startsWith('const SAM_PRODUCT_DIRECTION = ')) || ''
  if (!morgan || !sam) return { ok: false, msg: 'MORGAN_PRODUCT_DIRECTION or SAM_PRODUCT_DIRECTION missing' }
  for (const must of ["signal a conflict with the repo's stated product direction, never block on it",
    "block on the acceptance checklist, the CI, the repo's conventions rule and the regression guard", 'never in `items`']) {
    if (!morgan.includes(must)) return { ok: false, msg: `MORGAN_PRODUCT_DIRECTION lacks: ${must}` }
  }
  // No sentence ties the product direction to a blocking verdict.
  for (const sentence of morgan.split('. ')) {
    for (const blocking of ['FAIL', 'REQUIRED_CHANGES', 'REGRESSION_DETECTED']) {
      if (sentence.includes(blocking)) return { ok: false, msg: `MORGAN_PRODUCT_DIRECTION ties the direction to ${blocking}: ${sentence.slice(0, 160)}` }
    }
  }
  const morganUses = source.split('`${MORGAN_PRODUCT_DIRECTION}`').length - 1
  if (morganUses !== 2) return { ok: false, msg: `MORGAN_PRODUCT_DIRECTION used in ${morganUses} review prompt(s), expected 2 (first review + re-review)` }
  if (!sam.includes('if your project instructions state a product direction or principles, name the one your plan trades off')) {
    return { ok: false, msg: 'SAM_PRODUCT_DIRECTION does not ask Sam, conditionally, to name the principle a plan trades off' }
  }
  const samUses = source.split('${SAM_PRODUCT_DIRECTION}').length - 1
  if (samUses !== 1) return { ok: false, msg: `SAM_PRODUCT_DIRECTION used ${samUses} time(s), expected 1 (the scout prompt)` }
  return { ok: true }
})

// T77g (#77, consumer neutrality) — a product direction is the TARGET repo's own, stated in its own
// instructions, or absent. A run on a repo that states none behaves as it did before: the two
// product-direction lines are conditional or advisory, carry no rule text of this repo, and require no read.
// Source-anchored: the engine reads no file in simulate mode.
await testCase('T77g consumer neutrality: a repo stating no product direction → same run; the product-direction lines name no rule of this repo', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  if (error1) return error1
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T77g source checks: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const lines = source.split('\n')
  for (const name of ['SAM_PRODUCT_DIRECTION', 'MORGAN_PRODUCT_DIRECTION']) {
    const line = lines.find(l => l.startsWith(`const ${name} = `)) || ''
    if (!line) return { ok: false, msg: `workflow source lacks const ${name}` }
    for (const banned of ['callAgent', 'simulate', 'DEBT', 'R1', 'R2', 'R3', 'ratchet', 'lgtmgate', 'critical-paths', 'codemap', 'one-way',
      'Never list', 'exception:', '.md', 'Read ', 'repo root']) {
      if (line.includes(banned)) return { ok: false, msg: `${name} injects rule text of this repo or a required read (${banned}) into a consumer prompt` }
    }
  }
  // The one-way-door announcement Sam gets is built from the repo's declared kinds only: with the four kinds
  // it names exactly them and `none` (no arbitrary <kind>), and it carries no rule text of this repo.
  if (!lines.includes('const SAM_ONE_WAY_DOOR = samOneWayDoorText(config.oneWayDoorKinds)')) return { ok: false, msg: 'SAM_ONE_WAY_DOOR is not built from config.oneWayDoorKinds' }
  const fns = t77Block()
  if (!fns) return { ok: false, msg: 'oneWayDoor:start/:end markers not found in pipeline source' }
  const owd = fns.samOneWayDoorText(T77_KINDS)
  for (const kind of [...T77_KINDS, 'none']) {
    if (!owd.includes(`\`one-way-door: ${kind}`)) return { ok: false, msg: `samOneWayDoorText(four kinds) does not announce \`one-way-door: ${kind}\`` }
  }
  if (owd.includes('<kind>')) return { ok: false, msg: 'samOneWayDoorText names an arbitrary <kind>: only declared kinds and none are parsed' }
  for (const banned of ['callAgent', 'simulate', 'DEBT', 'R1', 'R2', 'R3', 'ratchet', 'lgtmgate', 'critical-paths', 'codemap', 'ARCHITECTURE.md', 'VISION.md']) {
    if (owd.includes(banned)) return { ok: false, msg: `samOneWayDoorText injects rule text of this repo (${banned}) into a prompt` }
  }
  return { ok: true }
})

// T77p (#77, consumer neutrality) — the engine imposes no file name on a consumer: agents receive each
// repo's own instructions natively, so no prompt of the engine names VISION.md, ARCHITECTURE.md or
// AGENTS.md. Every prompt is built from the engine source, so the source naming none of them (comments
// included) proves it; the prompt previews of a full run and of a plan-gate run are checked too.
await testCase('T77p consumer neutrality: no engine prompt names VISION.md, ARCHITECTURE.md or AGENTS.md', async () => {
  const names = ['VISION.md', 'ARCHITECTURE.md', 'AGENTS.md']
  const runs = [
    await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } }),
    await run({ mode: 'semi', config: T77_KCONFIG, simulate: { theo: T77_THEO, sam: 'GO', samPlan: 'plan\none-way-door: none' + T77_CK } }),
  ]
  const error1 = eq('full run status', runs[0].status, 'ready') || eq('plan-gate run status', runs[1].status, 'plan-ready')
  if (error1) return error1
  if (!String(runs[0].nickPromptPreview || '')) return { ok: false, msg: 'nickPromptPreview empty on the full run' }
  for (const r of runs) {
    const out = JSON.stringify(r)
    const hit = names.find(n => out.includes(n))
    if (hit) return { ok: false, msg: `run result (prompt previews included) names ${hit}` }
  }
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T77p source checks: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  for (const n of names) {
    const line = source.split('\n').find(l => l.includes(n))
    if (line !== undefined) return { ok: false, msg: `engine source names ${n}: ${line.trim().slice(0, 120)}` }
  }
  return { ok: true }
})

// T163 (#163, consumer neutrality) — the engine's own rules (Sam's layer rule naming the simulate seams and the
// status/agent/hook/seam question, Nick's R2 item naming fixtures/incidents) reach a run only when the target
// repo's own config says it IS this plugin: `engineRepo: true`. Any other value or absence is a consumer.
const T163_ENGINE_WORDS = ['simulate', 'seam', 'agent()', 'fixtures/incidents']
// isEngineRepository / samLayerRule, extracted from the engine's pure `engineRules` block (null when the suite does
// not get the pipeline source). Sam's prompt is not observable in simulate mode, so the Sam-side cases are
// source-anchored, as T77g, T77l, T77n and T77p are.
const t163Block = () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return null
  const block = extractBetween(source, '// --- engineRules:start ---', '// --- engineRules:end ---')
  return block ? new Function(block + '\nreturn { isEngineRepository, samLayerRule, r2ScopeOf }')() : null
}
await testCase('T163a consumer Sam prompt: no engineRepo flag -> neutral PLAN RULE, none of simulate, seam, agent(), fixtures/incidents', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T163a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const lines = source.split('\n')
  if (!lines.includes('const SAM_LAYER_RULE = samLayerRule(config)')) return { ok: false, msg: 'SAM_LAYER_RULE is not built from samLayerRule(config)' }
  const fns = t163Block()
  if (!fns) return { ok: false, msg: 'engineRules:start/:end markers not found in pipeline source' }
  // Fail closed: only the boolean true marks the engine; every other config shape gets the neutral rule.
  const banned = [...T163_ENGINE_WORDS, 'LAYER RULE']
  for (const config of [CONFIG, {}, { ...CONFIG, engineRepo: false }, { ...CONFIG, engineRepo: 'true' }, { ...CONFIG, engineRepo: 1 }, null, undefined]) {
    const text = fns.samLayerRule(config)
    if (!text.includes('PLAN RULE:') || !text.includes('patch-avoided:')) return { ok: false, msg: `neutral rule lacks PLAN RULE / patch-avoided: for ${JSON.stringify(config && config.engineRepo)}: ${JSON.stringify(text)}` }
    const hit = banned.find(w => text.includes(w))
    if (hit) return { ok: false, msg: `consumer Sam rule carries engine vocabulary (${hit}) for ${JSON.stringify(config && config.engineRepo)}: ${JSON.stringify(text)}` }
  }
  // The rest of the static Sam prompt: the scout prompt body (whole-line comments dropped) and the two
  // constants it interpolates besides the layer rule and the per-project one-way-door text.
  const promptBody = extractBetween(source, 'const samScoutPrompt = (', '// Plan stage')
  if (!promptBody) return { ok: false, msg: 'samScoutPrompt body not found in pipeline source' }
  const staticSam = [
    promptBody.split('\n').filter(l => !l.trim().startsWith('//')).join('\n'),
    lines.find(l => l.startsWith('const SAM_PRODUCT_DIRECTION = ')) || '',
    lines.find(l => l.startsWith('const ACCEPTANCE_PROOF_RULE = ')) || '',
  ]
  if (staticSam.some(s => s === '')) return { ok: false, msg: 'SAM_PRODUCT_DIRECTION or ACCEPTANCE_PROOF_RULE missing' }
  for (const part of staticSam) {
    const hit = T163_ENGINE_WORDS.find(w => part.includes(w))
    if (hit) return { ok: false, msg: `static Sam prompt carries engine vocabulary (${hit}): ${part.slice(0, 120)}` }
  }
  return { ok: true }
})

await testCase('T163b consumer Nick prompt: bug + workflows/ target on a consumer config -> no R2 item, no run-offline', async () => {
  const r = await r2Run('bug', ['workflows/checkout.ts'], CONFIG)
  const p = String(r.nickPromptPreview || '')
  if (p === '') return { ok: false, msg: 'nickPromptPreview empty on the consumer run' }
  const error = r2Absent(p)
  if (error) return error
  return p.includes('run-offline') ? { ok: false, msg: 'nickPromptPreview: unexpected "run-offline"' } : { ok: true }
})

await testCase('T163c this repo: engineRepo is true -> Sam keeps the engine layer rule and Nick keeps the R2 item', async () => {
  if (!SUITE_ARGS.repoConfig) {
    log('SKIP — T163c: SUITE_ARGS.repoConfig absent (suite not run via scripts/run-flow-suite.cjs from the repo root)')
    return { ok: true }
  }
  const flag = SUITE_ARGS.repoConfig.engineRepo
  const error0 = eq('repo engineRepo', flag, true)
  if (error0) return error0
  const r = await r2Run('bug', ['workflows/deliver-pipeline.js'], { ...CONFIG, engineRepo: flag, r2Scope: SUITE_ARGS.repoConfig.r2Scope })
  const p = String(r.nickPromptPreview || '')
  for (const must of ['fixture `fixtures/incidents/', 'exception: <what, naming ']) {
    if (!p.includes(must)) return { ok: false, msg: `this repo's Nick prompt lacks the R2 text ${JSON.stringify(must)}` }
  }
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T163c Sam checks: SUITE_ARGS.fpSource absent')
    return { ok: true }
  }
  const fns = t163Block()
  if (!fns) return { ok: false, msg: 'engineRules:start/:end markers not found in pipeline source' }
  const text = fns.samLayerRule(SUITE_ARGS.repoConfig)
  for (const must of ['LAYER RULE:', '`simulate.*` seam', 'an `agent()`', 'a hook or a seam', 'patch-avoided:']) {
    if (!text.includes(must)) return { ok: false, msg: `this repo's Sam layer rule lacks ${JSON.stringify(must)}: ${JSON.stringify(text)}` }
  }
  const uses = source.split('${SAM_LAYER_RULE}').length - 1
  return uses === 1 ? { ok: true } : { ok: false, msg: `SAM_LAYER_RULE interpolated ${uses} time(s) in the Sam prompt, expected 1` }
})

// #200: the R2 scope is one definition (config.r2Scope). Another scope moves r2Applies; an invalid or missing one switches R2 off.
// The invalid-shape table is shared BY VALUE with the lead-merge case "r2-replay: engineRepo with an invalid r2Scope" (tests/scripts/lib/lead-merge-r2-replay-cases.sh).
const R2_INVALID_SCOPES = [
  ['missing', undefined],
  ['empty paths', { issueType: 'bug', paths: [], fixtureDir: 'fixtures/incidents' }],
  ['non-string fixtureDir', { issueType: 'bug', paths: ['workflows/'], fixtureDir: 42 }],
  ['empty path entry', { issueType: 'bug', paths: [''], fixtureDir: 'fixtures/incidents' }],
  ['empty issueType', { issueType: '', paths: ['workflows/'], fixtureDir: 'fixtures/incidents' }],
]
await testCase('T200a r2Scope moves r2Applies (paths, issueType, fixtureDir); an invalid or missing scope switches R2 off (#200)', async () => {
  const moved = { ...CONFIG, engineRepo: true, r2Scope: { issueType: 'regression', paths: ['agents/'], fixtureDir: 'fixtures/other' } }
  const on = String((await r2Run('regression', ['agents/nick.md'], moved)).nickPromptPreview)
  if (!on.includes('fixture `fixtures/other/')) return { ok: false, msg: `scope moved to agents/ + regression: the item must name fixtures/other/, got ${JSON.stringify(on.slice(0, 80))}` }
  const wrongPath = r2Absent(String((await r2Run('regression', ['workflows/deliver-pipeline.js'], moved)).nickPromptPreview))
  if (wrongPath) return wrongPath
  const wrongType = r2Absent(String((await r2Run('bug', ['agents/nick.md'], moved)).nickPromptPreview))
  if (wrongType) return wrongType
  for (const [label, scope] of R2_INVALID_SCOPES) {
    const config = { ...CONFIG, engineRepo: true, ...(scope === undefined ? {} : { r2Scope: scope }) }
    const error = r2Absent(String((await r2Run('bug', ['workflows/deliver-pipeline.js'], config)).nickPromptPreview))
    if (error) return { ok: false, msg: `invalid r2Scope (${label}) must switch R2 off: ${error.msg}` }
  }
  const fns = t163Block()
  if (fns) {
    for (const [label, scope] of R2_INVALID_SCOPES) {
      if (fns.r2ScopeOf({ engineRepo: true, ...(scope === undefined ? {} : { r2Scope: scope }) }) !== null) return { ok: false, msg: `r2ScopeOf accepted an invalid scope (${label})` }
    }
    if (fns.r2ScopeOf({ r2Scope: R2_SCOPE }) !== null) return { ok: false, msg: 'r2ScopeOf must be null on a consumer (no engineRepo)' }
    if (JSON.stringify(fns.r2ScopeOf({ engineRepo: true, r2Scope: R2_SCOPE })) !== JSON.stringify(R2_SCOPE)) return { ok: false, msg: 'r2ScopeOf must return the valid scope' }
  }
  return { ok: true }
})

// T98a (#103, advisory default) — a plan target moved upstream → note+trace+return fields carry
// it, no routing change (status stays 'ready').
await testCase('T98a plan-stale advisory → trace + planStaleFiles + planTargetsChecked, status unaffected', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      samTargetFiles: ['workflows/deliver-pipeline.js', 'agents/nick.md'],
      planStaleFiles: ['workflows/deliver-pipeline.js'],
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('trace', r.trace, 'plan-stale:1')
  const error3 = eq('planStaleFiles', r.planStaleFiles, ['workflows/deliver-pipeline.js'])
  const error4 = eq('planTargetsChecked', r.planTargetsChecked, 2)
  const error = error1 || error2 || error3 || error4
  return error ? error : { ok: true }
})

// T98b (#103, negative control) — no targetFiles declared → probe never runs, off-path unchanged.
await testCase('T98b no targetFiles → probe skipped, no plan-stale trace, planTargetsChecked:0', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = r.trace.some(t => String(t).startsWith('plan-stale:'))
    ? { ok: false, msg: `trace: expected no plan-stale entry, got ${JSON.stringify(r.trace)}` }
    : null
  const error3 = eq('planTargetsChecked', r.planTargetsChecked, 0)
  const error4 = eq('planStaleFiles', r.planStaleFiles, null)
  const error = error1 || error2 || error3 || error4
  return error ? error : { ok: true }
})

// T98c (#103, gate + sanitization) — planFreshness:'gate' escalates BEFORE Nick is spawned, and
// the shell-metacharacter target is dropped by safePlanTargets (planTargetsChecked counts only
// the sanitized entry).
await testCase('T98c plan-stale gate → escalate/plan-stale before Nick, unsafe target sanitized', async () => {
  const r = await run({
    mode: 'auto',
    planFreshness: 'gate',
    simulate: {
      sam: 'GO',
      samTargetFiles: ['workflows/deliver-pipeline.js', '; rm -rf / #'],
      planStaleFiles: ['workflows/deliver-pipeline.js'],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'plan-stale')
  const error3 = eq('staleFiles', r.staleFiles, ['workflows/deliver-pipeline.js'])
  const error4 = eq('planTargetsChecked', r.planTargetsChecked, 1)
  const error5 = r.pr !== undefined
    ? { ok: false, msg: `pr: expected undefined (Nick never spawned), got ${JSON.stringify(r.pr)}` }
    : null
  const error = error1 || error2 || error3 || error4 || error5
  return error ? error : { ok: true }
})

// T99 (real incident) — a worktree whose frozen base was ALREADY
// behind origin/<baseBranch> at fresh dispatch escalates before Diagnose/Sam spend a single
// token: distinct from T98a-c (planFreshnessNote/plan-stale, which needs Sam's declared
// targetFiles and only checks AFTER a full plan round). Zero real agent calls beyond the cheap
// haiku freshness probe simulated here — Sam ('GO') and Morgan are never reached.
await testCase('T99 provision-stale (fresh dispatch, worktree behind at creation) → escalate before Diagnose', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { provisionBehindCount: 3, sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'provision-stale')
  const error3 = eq('behind', r.behind, 3)
  const error4 = eq('trace', r.trace, ['provision-stale:3', 'Blocked'])
  const error = error1 || error2 || error3 || error4
  return error ? error : { ok: true }
})

// T100 (negative control, T99's sibling) — a RESUME (entryStage:'review') is never subject to
// the fresh-dispatch preflight, even with the same simulated behind-count: the frozen base is
// deliberately not reconciled mid-session (worktreeFreshnessNote's job, not this gate's).
await testCase('T100 provision-stale probe skipped on resume (entryStage:review) → proceeds to ready', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'review',
    prNumber: 42,
    simulate: { provisionBehindCount: 3, morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = r.trace.includes('provision-stale:3')
    ? { ok: false, msg: `trace: expected no provision-stale entry on a resume, got ${JSON.stringify(r.trace)}` }
    : null
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T101 (lgtmgate#161) — no `models` arg, no `config.models` → dryRun exposes the new
// 'sonnet' default for all 3 overridable roles (scout/planAudit/morgan). Theo/Nick are not part
// of this resolution (out of scope, unconditional literals), so they are not asserted here.
await testCase('T101 models default (no models arg, no config.models) → dryRun exposes sonnet for all 3 roles', async () => {
  const r = await run({ dryRun: true, mode: 'manual' })
  const error = eq('models', r.models, { scout: 'sonnet', planAudit: 'sonnet', morgan: 'sonnet' })
  return error ? error : { ok: true }
})

// T102 — an explicit `models.scout:'opus'` arg overrides just that role; the other two roles
// stay on the 'sonnet' default (no config.models set).
await testCase("T102 models.scout:'opus' arg → dryRun exposes the override, other roles stay sonnet", async () => {
  const r = await run({ dryRun: true, mode: 'manual', models: { scout: 'opus' } })
  const error = eq('models', r.models, { scout: 'opus', planAudit: 'sonnet', morgan: 'sonnet' })
  return error ? error : { ok: true }
})

// T103 (same `??` idiom as T57's planAudit precedent) — arg wins over config.models per role;
// config.models alone still takes effect on a role the arg does not set; a role neither arg nor
// config sets falls through to the 'sonnet' default.
await testCase('T103 models arg wins over config.models (per-role, same ?? idiom as T57)', async () => {
  const r = await run({
    dryRun: true,
    mode: 'manual',
    models: { scout: 'opus' },
    config: { ...CONFIG, models: { scout: 'haiku', morgan: 'haiku' } },
  })
  const error = eq('models', r.models, { scout: 'opus', planAudit: 'sonnet', morgan: 'haiku' })
  return error ? error : { ok: true }
})

// T104 (#162, absorbs #91/#119, positive) — Morgan returns LGTM but the live mergeability recheck
// reports CONFLICTING (a sibling PR merged mid-flight, or a resumed round reasoning off stale
// state): escalate instead of a false-positive `ready`, using the file's existing
// status:'escalate'/reason:'<slug>' vocabulary.
await testCase('T104 mergeable CONFLICTING at LGTM handoff → escalate, not ready', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      mergeState: { mergeable: 'CONFLICTING', mergeStateStatus: 'DIRTY' },
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'mergeable-conflicting')
  const error3 = includes('trace', r.trace, 'mergeable-conflicting:DIRTY')
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// T105 (#162, negative control, mirrors T50) — no mergeState fixture declared → the recheck is a
// no-op (fail-open), LGTM still hands off as 'ready' unchanged, no mergeable-conflicting trace entry.
await testCase('T105 no mergeState fixture → ready unchanged, no mergeable-conflicting trace', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = r.trace.some(t => String(t).startsWith('mergeable-conflicting:'))
    ? { ok: false, msg: `trace: expected no mergeable-conflicting entry, got ${JSON.stringify(r.trace)}` }
    : null
  const error = error1 || error2
  return error ? error : { ok: true }
})

// provisionCmdPreview (claude-agent-pipeline#72) — same simulate-only seam as
// preflightPromptPreview (T70a-d above): asserts the composed provisioning command carries
// PROVISION_ENV_SYMLINK through to scripts/provision-worktree.sh per preflight.envSymlink
// value, and that the `bash "$SCRIPT"` invocation itself is preserved around it. Numbered
// T104a-d.
await testCase('T104a provisionCmdPreview: envSymlink default (unset) -> PROVISION_ENV_SYMLINK="required"', async () => {
  const r = await run({
    mode: 'auto',
    config: { ...CONFIG },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = includes('provisionCmdPreview', r.provisionCmdPreview, 'PROVISION_ENV_SYMLINK="required" bash "$SCRIPT"')
  return error ? error : { ok: true }
})

await testCase('T104b provisionCmdPreview: envSymlink forbidden -> PROVISION_ENV_SYMLINK="forbidden"', async () => {
  const r = await run({
    mode: 'auto',
    config: { ...CONFIG, preflight: { envSymlink: 'forbidden' } },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = includes('provisionCmdPreview', r.provisionCmdPreview, 'PROVISION_ENV_SYMLINK="forbidden" bash "$SCRIPT"')
  return error ? error : { ok: true }
})

await testCase('T104c provisionCmdPreview: envSymlink ignore -> PROVISION_ENV_SYMLINK="ignore"', async () => {
  const r = await run({
    mode: 'auto',
    config: { ...CONFIG, preflight: { envSymlink: 'ignore' } },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = includes('provisionCmdPreview', r.provisionCmdPreview, 'PROVISION_ENV_SYMLINK="ignore" bash "$SCRIPT"')
  return error ? error : { ok: true }
})

await testCase('T104d provisionCmdPreview: SCRIPT invocation + extraLinks args preserved around the env-symlink prefix', async () => {
  const r = await run({
    mode: 'auto',
    config: { ...CONFIG, provision: { extraLinks: [{ src: '.venv', dst: '.venv' }] } },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const p = r.provisionCmdPreview
  const error1 = includes('provisionCmdPreview', p, 'SCRIPT="/tmp/lgtmgate-test/scripts/provision-worktree.sh"; if [ -f "$SCRIPT" ]')
  const error2 = includes('provisionCmdPreview', p,
    'if [ -f "$SCRIPT" ]; then PROVISION_ENV_SYMLINK="required" bash "$SCRIPT" "/tmp/lgtmgate-test" ".venv" ".venv"; else')
  const error3 = includes('provisionCmdPreview', p, '; fi')
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

await testCase('T104f provisionCmdPreview: hard pairs first, then --soft and the optional pair (#313)', async () => {
  const r = await run({
    mode: 'auto',
    config: { ...CONFIG, provision: { extraLinks: [
      { src: 'node_modules', dst: 'node_modules', optional: true },
      { src: '.venv', dst: '.venv' },
    ] } },
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = includes('provisionCmdPreview', r.provisionCmdPreview,
    'bash "$SCRIPT" "/tmp/lgtmgate-test" ".venv" ".venv" --soft "node_modules" "node_modules"; else')
  return error ? error : { ok: true }
})

// T104e (#344) — the composed provisioning command is EXECUTED against a temporary worktree: a present
// scripts/provision-worktree.sh runs, a copy under the previous name (scripts/provision_worktree.sh) is ignored.
await testCase('T104e provisioning command executed: a present script runs, a legacy-named copy is ignored, none fails closed (#344)', async () => {
  if (!SUITE_ARGS.fpSource) {
    log('SKIP — T104e: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const childProcess = process.getBuiltinModule('child_process')
  const fileSystem = process.getBuiltinModule('fs')
  const operatingSystem = process.getBuiltinModule('os')
  const pathModule = process.getBuiltinModule('path')
  const temporaryDirectory = fileSystem.mkdtempSync(pathModule.join(operatingSystem.tmpdir(), 't344-'))
  try {
    let layoutIndex = 0
    const execute = async (extraLinks, scriptNames) => {
      layoutIndex += 1
      const worktree = pathModule.join(temporaryDirectory, `wt-${layoutIndex}`)
      fileSystem.mkdirSync(pathModule.join(worktree, 'scripts'), { recursive: true })
      for (const scriptName of scriptNames) {
        const marker = scriptName === 'provision-worktree.sh' ? 'STUB-NEW' : 'STUB-LEGACY'
        fileSystem.writeFileSync(pathModule.join(worktree, 'scripts', scriptName), `echo ${marker}\n`)
      }
      const r = await run({
        worktreePath: worktree,
        mode: 'auto',
        config: { ...CONFIG, provision: { extraLinks } },
        simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
      })
      const result = childProcess.spawnSync('sh', ['-c', r.provisionCmdPreview], { encoding: 'utf8' })
      return { status: result.status, output: `${result.stdout}${result.stderr}` }
    }
    const link = [{ src: '.venv', dst: '.venv' }]
    const present = await execute([], ['provision-worktree.sh'])
    const legacyOnly = await execute([], ['provision_worktree.sh'])
    const none = await execute([], [])
    const noneWithLink = await execute(link, [])
    const checks = [
      includes('present script: it runs', present.output, 'STUB-NEW'),
      eq('present script: exit 0', present.status, 0),
      includes('legacy-named copy only: nothing to run, skipped', legacyOnly.output, 'PROVISION-SKIPPED-NO-SCRIPT'),
      eq('legacy-named copy only: the legacy copy does not run', legacyOnly.output.includes('STUB-LEGACY'), false),
      eq('legacy-named copy only: exit 0', legacyOnly.status, 0),
      includes('no copy, no links: skipped', none.output, 'PROVISION-SKIPPED-NO-SCRIPT'),
      eq('no copy, no links: exit 0', none.status, 0),
      eq('no copy, a hard link: fails closed (exit 2)', noneWithLink.status, 2),
      includes('no copy, a hard link: the message names the new path', noneWithLink.output, 'scripts/provision-worktree.sh'),
    ]
    const failure = checks.find(Boolean)
    return failure ? failure : { ok: true }
  } finally {
    fileSystem.rmSync(temporaryDirectory, { recursive: true, force: true })
  }
})

// T429 (#429) — with args.pluginRoot the engine runs the plugin's own provisioning script; without one it
// reads the worktree copy. Each case executes the composed command in scratch roots (this repository holds
// the script as a symlink, so it cannot show the consumer case) and logs the complete outcome.
const t429Execute = async ({ withPluginRoot, pluginScript, copyScript, extraLinks }) => {
  const childProcess = process.getBuiltinModule('child_process')
  const fileSystem = process.getBuiltinModule('fs')
  const operatingSystem = process.getBuiltinModule('os')
  const pathModule = process.getBuiltinModule('path')
  const scratch = fileSystem.mkdtempSync(pathModule.join(operatingSystem.tmpdir(), 't429-'))
  try {
    const worktree = pathModule.join(scratch, 'wt-1')
    const pluginRoot = pathModule.join(scratch, 'plugin')
    fileSystem.mkdirSync(pathModule.join(worktree, 'scripts'), { recursive: true })
    fileSystem.mkdirSync(pathModule.join(pluginRoot, 'templates'), { recursive: true })
    if (pluginScript) fileSystem.writeFileSync(pathModule.join(pluginRoot, 'templates', 'provision-worktree.sh'), 'echo STUB-PLUGIN\n')
    if (copyScript) fileSystem.writeFileSync(pathModule.join(worktree, 'scripts', 'provision-worktree.sh'), 'echo STUB-COPY\n')
    const r = await run({
      worktreePath: worktree,
      ...(withPluginRoot ? { pluginRoot } : {}),
      mode: 'auto',
      config: { ...CONFIG, provision: { extraLinks } },
      simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
    })
    const result = childProcess.spawnSync('sh', ['-c', r.provisionCmdPreview], { encoding: 'utf8' })
    const output = `${result.stdout}${result.stderr}`
    return { status: result.status, output, command: r.provisionCmdPreview, pluginRoot, shown: output.split(scratch).join('<scratch>').trim().replace(/\n/g, ' | ') }
  } finally {
    fileSystem.rmSync(scratch, { recursive: true, force: true })
  }
}
const T429_LINK = [{ src: '.venv', dst: '.venv' }]

await testCase('T429a provision with a plugin root and no worktree copy: the plugin script runs, exit 0 (#429)', async () => {
  if (!SUITE_ARGS.fpSource) { log('SKIP — T429a: SUITE_ARGS.fpSource absent'); return { ok: true } }
  const x = await t429Execute({ withPluginRoot: true, pluginScript: true, copyScript: false, extraLinks: T429_LINK })
  log(`T429a exit=${x.status} output=${x.shown}`)
  const failure = [
    includes('the plugin script runs', x.output, 'STUB-PLUGIN'),
    eq('exit 0', x.status, 0),
  ].find(Boolean)
  return failure ? failure : { ok: true }
})

await testCase('T429b provision without a plugin root and no copy, a hard link: PROVISION-NO-SCRIPT, exit 2 (#429)', async () => {
  if (!SUITE_ARGS.fpSource) { log('SKIP — T429b: SUITE_ARGS.fpSource absent'); return { ok: true } }
  const x = await t429Execute({ withPluginRoot: false, pluginScript: true, copyScript: false, extraLinks: T429_LINK })
  log(`T429b exit=${x.status} output=${x.shown}`)
  const failure = [
    includes('fails closed with the marker', x.output, 'PROVISION-NO-SCRIPT'),
    eq('exit 2', x.status, 2),
    eq('the plugin script is not looked at', x.output.includes('STUB-PLUGIN'), false),
  ].find(Boolean)
  return failure ? failure : { ok: true }
})

await testCase('T429c provision without a plugin root and a worktree copy: the copy runs (#429)', async () => {
  if (!SUITE_ARGS.fpSource) { log('SKIP — T429c: SUITE_ARGS.fpSource absent'); return { ok: true } }
  const x = await t429Execute({ withPluginRoot: false, pluginScript: true, copyScript: true, extraLinks: T429_LINK })
  log(`T429c exit=${x.status} output=${x.shown}`)
  const failure = [
    includes('the copy runs', x.output, 'STUB-COPY'),
    eq('exit 0', x.status, 0),
    eq('the plugin script does not run', x.output.includes('STUB-PLUGIN'), false),
  ].find(Boolean)
  return failure ? failure : { ok: true }
})

await testCase('T429d provision with a plugin root and a worktree copy: the plugin script wins, the copy does not run (#429)', async () => {
  if (!SUITE_ARGS.fpSource) { log('SKIP — T429d: SUITE_ARGS.fpSource absent'); return { ok: true } }
  const x = await t429Execute({ withPluginRoot: true, pluginScript: true, copyScript: true, extraLinks: T429_LINK })
  log(`T429d exit=${x.status} output=${x.shown}`)
  const failure = [
    includes('the plugin script runs', x.output, 'STUB-PLUGIN'),
    eq('the copy does not run', x.output.includes('STUB-COPY'), false),
    eq('exit 0', x.status, 0),
  ].find(Boolean)
  return failure ? failure : { ok: true }
})

await testCase('T429e provision with a plugin root whose script is absent, a hard link: PROVISION-NO-SCRIPT naming the plugin path, exit 2 (#429)', async () => {
  if (!SUITE_ARGS.fpSource) { log('SKIP — T429e: SUITE_ARGS.fpSource absent'); return { ok: true } }
  const x = await t429Execute({ withPluginRoot: true, pluginScript: false, copyScript: true, extraLinks: T429_LINK })
  log(`T429e exit=${x.status} output=${x.shown}`)
  const failure = [
    includes('fails closed with the marker', x.output, 'PROVISION-NO-SCRIPT'),
    includes('the message names the plugin path', x.output, 'plugin/templates/provision-worktree.sh'),
    eq('exit 2, never 127', x.status, 2),
    eq('the worktree copy does not run', x.output.includes('STUB-COPY'), false),
  ].find(Boolean)
  return failure ? failure : { ok: true }
})

await testCase('T429f provision command with a plugin root names the plugin script, and the worktree copy without one (#429)', async () => {
  const withRoot = await run({ worktreePath: '/wt', pluginRoot: '/plug', mode: 'auto', config: { ...CONFIG, provision: { extraLinks: T429_LINK } }, simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const noRoot = await run({ worktreePath: '/wt', mode: 'auto', config: { ...CONFIG, provision: { extraLinks: T429_LINK } }, simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const failure = [
    includes('names the plugin script', withRoot.provisionCmdPreview, 'SCRIPT="/plug/templates/provision-worktree.sh"; if [ -f "$SCRIPT" ]'),
    includes('without a root the worktree copy is named', noRoot.provisionCmdPreview, 'SCRIPT="/wt/scripts/provision-worktree.sh"; if [ -f "$SCRIPT" ]'),
  ].find(Boolean)
  return failure ? failure : { ok: true }
})


// ---------------------------------------------------------------------------
// #97 — no-op gate widened to SHA+body; review-loop plan/code blocker routing
// (T23b lives next to T23 above; T109-T115 below)
// ---------------------------------------------------------------------------

// T270 (#107, #756) — every Morgan blocker is a checklist box (structured itemOwner 'checklist-wording-defect' with
// proof, matched by the box's id) and plan amendment is off (default): needs-revision, never a Nick round, never LGTM.
await testCase('T270 all blockers checklist-wording-defect (amend off) → needs-revision checklist-wording-only, zero Nick round', async () => {
  const items = [{ text: '`grep -c FOO file` prints exactly 1', humanGate: false }]
  const line = t182Lines(items)[0]
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam(items) },
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: [line], itemOwners: [{ item: line, itemOwner: 'checklist-wording-defect', proof: '$ grep -c FOO file\n2' }] }],
    },
  })
  const error1 = eq('status', r.status, 'needs-revision')
  const error2 = eq('reason', r.reason, 'checklist-wording-only')
  const error3 = eq('items', r.items, [line])
  return error1 || error2 || error3 || nickTrace(r) || { ok: true }
})

// T271 (#132) — a failed required check reaches Nick's preflight-fix prompt with the failing step name
// and the last 40 log lines (the 50-line tail is capped, the first lines are dropped).
await testCase('T271 failed required check → Nick preflight-fix prompt carries failing step name and log lines', async () => {
  const lines = []
  for (let index = 1; index <= 49; index++) lines.push(`log-line-${index}`)
  lines.push("KeyError: 'merge-state-42-0'")
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      preflight: [
        {
          pass: false,
          issues: ["PR #999 required check 'guards' is in FAILURE state on GitHub"],
          failedChecks: [{ name: 'guards', step: 'Run scripts/test-run-offline.sh', logTail: lines.join('\n') }],
        },
        { pass: true, issues: [] },
      ],
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const p = String(r.preflightFixPromptPreview || '')
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('step name', p, 'Run scripts/test-run-offline.sh')
  const error3 = includes('log line', p, "KeyError: 'merge-state-42-0'")
  const error4 = p.includes('log-line-1\n') ? { ok: false, msg: 'first line of the 50 must be dropped by the 40-line cap' } : null
  const error5 = includes('kept tail start', p, 'log-line-11\n')
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})

// T109 — Morgan classifies a REQUIRED_CHANGES item as a checklist-wording-defect with a concrete
// proof; maxPlanAmendRounds:1 routes it to Sam for ONE amendment round instead of Nick. Every
// item was plan-routed (codeItems empty) so Nick is skipped entirely that round. Round 1 Morgan
// re-review (against the amended plan/checklist) returns LGTM.
await testCase('T109 plan-amend round (checklist-wording-defect, all items routed) → Sam amends, Nick skipped, ready', async () => {
  const r = await run({
    mode: 'auto',
    maxPlanAmendRounds: 1,
    simulate: {
      sam: 'GO',
      morgan: [
        {
          verdict: 'REQUIRED_CHANGES',
          items: ['Acceptance box: grep prints exactly 1 hit for FOO'],
          itemOwners: [{
            item: 'Acceptance box: grep prints exactly 1 hit for FOO',
            itemOwner: 'checklist-wording-defect',
            proof: 'grep returns 2 hits, item asserts 1',
          }],
        },
        { verdict: 'LGTM' },
      ],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('trace', r.trace, 'plan-amend-round:1')
  const error3 = includes('trace', r.trace, 'nick-skipped-plan-only:1')
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

// T110 — neutral default: Morgan returns REQUIRED_CHANGES with no `itemOwners` at all. classifyBlockers
// degrades to the historical all-code-defect path byte-for-bit: no plan-route-shadow, no
// plan-amend-round trace, Nick fixes everything as before #97.
await testCase('T110 no itemOwners (neutral default) → ready, no plan-route/plan-amend trace', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['fix the null guard'] }, { verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const bad = (r.trace || []).find(t => /^plan-amend-round|^plan-route-shadow/.test(String(t)))
  const error2 = bad ? { ok: false, msg: `trace: unexpected routing entry ${JSON.stringify(bad)}` } : null
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T111 — budget exhausted: maxPlanAmendRounds:1, and the FRESH verdict after the one allowed
// amendment round still classifies the same item as a plan defect → plan-defect-persists,
// named as a plan defect rather than mislabelled no-progress.
await testCase('T111 plan-defect persists through the amendment round → escalate plan-defect-persists', async () => {
  const r = await run({
    mode: 'auto',
    maxPlanAmendRounds: 1,
    simulate: {
      sam: 'GO',
      morgan: [
        {
          verdict: 'REQUIRED_CHANGES',
          items: ['Acceptance box: names the output contract'],
          itemOwners: [{ item: 'Acceptance box: names the output contract', itemOwner: 'plan-defect', proof: 'the plan step never names an output contract' }],
        },
        {
          verdict: 'REQUIRED_CHANGES',
          items: ['Acceptance box: names the output contract'],
          itemOwners: [{ item: 'Acceptance box: names the output contract', itemOwner: 'plan-defect', proof: 'the amended plan step still never names one' }],
        },
      ],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'plan-defect-persists')
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T112 — shadow mode: maxPlanAmendRounds OMITTED (shipped default 0) with a fully-formed
// plan-defect classification. classifyBlockers still runs and traces plan-route-shadow, but
// routes NOTHING — Nick still receives every item, exactly like the pre-#97 flow.
await testCase('T112 shadow mode (maxPlanAmendRounds default 0) → classifies but routes nothing, ready', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [
        {
          verdict: 'REQUIRED_CHANGES',
          items: ['Acceptance box: names the output contract'],
          itemOwners: [{ item: 'Acceptance box: names the output contract', itemOwner: 'plan-defect', proof: 'the plan step never names an output contract' }],
        },
        { verdict: 'LGTM' },
      ],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('trace', r.trace, 'plan-route-shadow:1')
  const bad = (r.trace || []).find(t => /^plan-amend-round/.test(String(t)))
  const error3 = bad ? { ok: false, msg: `trace: unexpected plan-amend-round entry ${JSON.stringify(bad)}` } : null
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

// T113 — simulate.acceptanceSpliceProbe drives the REAL spliceAcceptanceBlock (no hand-duplicated
// copy in this test file): (a) markers absent from the body → null, never appends; (b) a fenced,
// non-indented EXAMPLE marker pair earlier in the body is left untouched — only the LAST
// (real) marker pair is replaced.
await testCase('T113 acceptanceSpliceProbe (real function) — markers absent → null; fenced example before real pair → only last pair replaced', async () => {
  const r1 = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      acceptanceSpliceProbe: { body: 'No acceptance markers anywhere in this body.', checklist: '- [ ] a' },
    },
  })
  const error1 = eq('acceptanceSpliceProbe (markers absent)', r1.acceptanceSpliceProbe, null)

  const fencedExampleBody =
    'Some doc text explaining the format.\n' +
    '```\n' +
    '<!-- acceptance:start -->\n' +
    '- [ ] EXAMPLE fenced item — never touch this one\n' +
    '<!-- acceptance:end -->\n' +
    '```\n' +
    'More prose.\n' +
    '<!-- acceptance:start -->\n' +
    '- [ ] real item one\n' +
    '<!-- acceptance:end -->\n' +
    'Trailer text.'
  const r2 = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'LGTM' }],
      acceptanceSpliceProbe: { body: fencedExampleBody, checklist: '- [ ] amended item' },
    },
  })
  const out = String(r2.acceptanceSpliceProbe ?? '')
  const keptFencedExample = out.includes('EXAMPLE fenced item — never touch this one')
  const replacedRealOnly = out.includes('amended item') && !out.includes('real item one')
  const error2 = (!keptFencedExample || !replacedRealOnly)
    ? { ok: false, msg: `acceptanceSpliceProbe (fenced example before real pair) mis-spliced: ${JSON.stringify(out)}` }
    : null
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T114 — a plan owner with an EMPTY proof is fail-safe: classifyBlockers falls back to
// code-defect, so no plan-amend/plan-route-shadow trace fires regardless of maxPlanAmendRounds.
await testCase('T114 plan owner with empty proof → falls back to code-defect (no plan-amend/shadow trace)', async () => {
  const r = await run({
    mode: 'auto',
    maxPlanAmendRounds: 1,
    simulate: {
      sam: 'GO',
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['fix the null guard'], itemOwners: [{ item: 'fix the null guard', itemOwner: 'plan-defect', proof: '' }] },
        { verdict: 'LGTM' },
      ],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const bad = (r.trace || []).find(t => /^plan-amend-round|^plan-route-shadow/.test(String(t)))
  const error2 = bad ? { ok: false, msg: `trace: unexpected routing entry ${JSON.stringify(bad)}` } : null
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T559a (#559) — the plan-amendment lever, replayed offline: a checklist-wording-defect verdict with a proof (review
// round 2: simulate.probes.sam is keyed by round, and key 1 is the plan attempt itself), at maxPlanAmendRounds 1, routes to Sam (plan-amend-round), skips Nick (nick-skipped-plan-only) and syncs the amended
// checklist into the PR body (observed through prBodyPreview: the simulated sync path pushes no trace entry).
await testCase('T559a plan-defect verdict at maxPlanAmendRounds 1 → Sam amends, Nick skipped, the published checklist stays in the PR body (#753)', async () => {
  const items = T182_ITEMS.map((item) => ({ ...item, humanGate: false }))
  const amendedText = '`node scripts/guards.cjs > /dev/null; echo "exit=$?"` prints `exit=0`'
  const amended = items.map((item, index) => (index === 0 ? { ...item, text: amendedText } : item))
  const wording = t182Lines(items)[0]
  const r = await run({
    mode: 'auto',
    maxPlanAmendRounds: 1,
    simulate: {
      sam: { 1: t182Sam(items), 2: t182Sam(amended) },
      prBody: 'Closes #559\n\n<!-- acceptance:start -->\n' + t182Lines(items).join('\n') + '\n<!-- acceptance:end -->\n',
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['fix the null guard'] },
        { verdict: 'REQUIRED_CHANGES', items: [wording], itemOwners: [{ item: wording, itemOwner: 'checklist-wording-defect', proof: 'the command prints 1, the item says 0' }] },
        { verdict: 'LGTM', boxes: [{ id: 1, proven: true, proof: 'p1' }, { id: 2, proven: true, proof: 'p2' }, { id: 3, proven: true, proof: 'p3' }] },
      ],
    },
  })
  const preview = String(r.prBodyPreview ?? '')
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('trace', r.trace || [], 'plan-amend-round:2')
  const error3 = includes('trace', r.trace || [], 'nick-skipped-plan-only:2')
  // #753: the list changes only through a new plan, so the amendment's item 1 is ignored and the published one stays in the body.
  const error4 = includes('trace', r.trace || [], 'plan-amend-list-kept:2')
  const error5 = preview.includes(items[0].text) && !preview.includes(amendedText) ? null : { ok: false, msg: `prBodyPreview must keep the published item 1 and not carry the amended one: ${JSON.stringify(preview)}` }
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})

// T559b (#559) — an unmet CODE criterion (itemOwner code-defect, proof present) gets no plan routing under an active
// lever: Nick fixes the code, the checklist in the PR body stays untouched.
await testCase('T559b code-defect verdict at maxPlanAmendRounds 1 → no plan routing, checklist untouched', async () => {
  const items = T182_ITEMS.map((item) => ({ ...item, humanGate: false }))
  const wording = t182Lines(items)[0]
  const r = await run({
    mode: 'auto',
    maxPlanAmendRounds: 1,
    simulate: {
      sam: { 1: t182Sam(items) },
      prBody: 'Closes #559\n\n<!-- acceptance:start -->\n' + t182Lines(items).join('\n') + '\n<!-- acceptance:end -->\n',
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: [wording], itemOwners: [{ item: wording, itemOwner: 'code-defect', proof: 'the command prints 1, the item says 0' }] },
        { verdict: 'LGTM', boxes: [{ id: 1, proven: true, proof: 'p1' }, { id: 2, proven: true, proof: 'p2' }, { id: 3, proven: true, proof: 'p3' }] },
      ],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const bad = (r.trace || []).find((t) => /^(plan-amend-round|plan-route-shadow|nick-skipped-plan-only)/.test(String(t)))
  const error2 = bad ? { ok: false, msg: `trace: unexpected routing entry ${JSON.stringify(bad)}` } : null
  const preview = String(r.prBodyPreview ?? '')
  const error3 = preview.includes(items[0].text) ? null : { ok: false, msg: `prBodyPreview lost the original item 1: ${JSON.stringify(preview)}` }
  return error1 || error2 || error3 || { ok: true }
})

// T115 — maxPlanAmendRounds validation mirrors T70d's pattern: an invalid value throws under
// dryRun (zero agent spawns), message names the arg.
await testCase('T115 maxPlanAmendRounds:-1 → throws under dryRun (zero agent spawns)', async () => {
  try {
    await run({
      mode: 'manual',
      dryRun: true,
      maxPlanAmendRounds: -1,
    })
    return { ok: false, msg: 'expected run() to throw, it did not' }
  } catch (error) {
    if (!error.message.includes('maxPlanAmendRounds')) {
      return { ok: false, msg: `wrong error message: ${error.message}` }
    }
    return { ok: true }
  }
})

// T116 (#193) — an open GitHub-native sub-issue NOT covered by this run's own samAbsorbedIssues
// bundle blocks the epic's own Closes# — the PR's first line must use a non-closing reference
// instead, and the gate note must be present.
await testCase('T116 uncovered open sub-issue → non-closing "(see #N)" reference, no Closes #N', async () => {
  const r = await run({
    issue: 162,
    mode: 'auto',
    simulate: { sam: 'GO', openSubIssues: ['91'], morgan: [{ verdict: 'LGTM' }] },
  })
  const p = r.nickPromptPreview
  const error1 = includes('nickPromptPreview', p, '`(see #162)`')
  const error2 = includes('nickPromptPreview', p, 'lgtmgate#193')
  // Negative assertion targets the backtick-quoted composed first-line literal specifically
  // (`` `Closes #162` ``) — the gate note itself legitimately double-quotes "Closes #162" as
  // prose explaining what it intentionally avoided, so a bare substring check would false-fail.
  const error3 = p.includes('`Closes #162`')
    ? { ok: false, msg: `expected nickPromptPreview NOT to include the composed literal "\`Closes #162\`" (uncovered sub-issue), got ${JSON.stringify(p)}` }
    : null
  const error4 = eq('subIssuesUncovered', r.subIssuesUncovered, ['91'])
  const error = error1 || error2 || error3 || error4
  return error ? error : { ok: true }
})

// T117 (#193, negative control) — zero open sub-issues (the common case): the Closes# line stays
// byte-identical to before this change.
await testCase('T117 zero open sub-issues → Closes #N unchanged (common-case byte-identical)', async () => {
  const r = await run({
    issue: 162,
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = includes('nickPromptPreview', r.nickPromptPreview, 'Closes #162')
  return error ? error : { ok: true }
})

// T118 (#193) — the one open sub-issue IS already in this run's own samAbsorbedIssues bundle, so
// it is NOT "uncovered" and the epic's own Closes# is not blocked.
await testCase('T118 open sub-issue already covered by samAbsorbedIssues → Closes #N not blocked', async () => {
  const r = await run({
    issue: 162,
    mode: 'auto',
    simulate: { sam: 'GO', samAbsorbedIssues: ['91'], openSubIssues: ['91'], morgan: [{ verdict: 'LGTM' }] },
  })
  const error = includes('nickPromptPreview', r.nickPromptPreview, 'Closes #162')
  return error ? error : { ok: true }
})

// T122 — Morgan review fix (PR #121): off-path regression where an empty/absent `items` (MORGAN.items
// is optional; REQUIRED_CHANGES has never required items) silently skipped Nick because
// `dispatchNick` was gated on `nickItems.length > 0` even when nothing was plan-routed
// (`planRouted === false`). Exact repro fixture from the review comment: no `itemOwners` at all
// (fully off-path), Morgan round 1 returns REQUIRED_CHANGES with no `items`, headSha frozen across
// rounds → Nick MUST still be dispatched, run the no-op gate, and escalate nick-no-op — never reach
// `ready` via a silent `nick-skipped-plan-only` skip.
await testCase('T122 off-path empty items (no itemOwners) → Nick still dispatched, no-op gate fires, escalate nick-no-op', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      headSha: { 1: 'sha-frozen', 2: 'sha-frozen' },
      morgan: [{ verdict: 'REQUIRED_CHANGES' }, { verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'nick-no-op')
  const bad = (r.trace || []).find(t => /^nick-skipped-plan-only/.test(String(t)))
  const error3 = bad ? { ok: false, msg: `trace: unexpected skip entry ${JSON.stringify(bad)} — Nick must be dispatched off-path` } : null
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

// ---------------------------------------------------------------------------
// #27 / #45 — preflight prompt hint interpolation + branch-conformance guard on resume
// ---------------------------------------------------------------------------

// T106 (#45) — the branch-conformance guard now also runs on an entryStage:'review' resume: a
// conforming branch must NOT escalate, matching the fresh-dispatch behaviour Dev already had.
await testCase('T106 branch-conformance guard also runs on entryStage:review resume, conforming branch → no escalate', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'review',
    prNumber: 777,
    simulate: { branchCheckRaw: 'features/issue-1', morgan: [{ verdict: 'LGTM' }] },
  })
  const error = eq('status', r.status, 'ready')
  return error ? error : { ok: true }
})

// T107 (#45) — the guard fires on an entryStage:'review' resume with a mismatched branch too —
// this is the defect this issue fixes (a resumed run previously skipped the guard entirely, since
// the Dev block that owned it never runs when entryStage:'review'). morgan fixture present but
// must be unreached — same negative-control idiom as T58.
await testCase('T107 branch-conformance guard fires on entryStage:review resume with a mismatched branch → escalate, Review never completes', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'review',
    prNumber: 777,
    simulate: { branchCheckRaw: 'feat-issue-1', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'branch-mismatch')
  const error3 = eq('actualBranch', r.actualBranch, 'feat-issue-1')
  const error4 = eq('expectedBranch', r.expectedBranch, 'features/issue-1')
  const error = error1 || error2 || error3 || error4
  return error ? error : { ok: true }
})

// T232a (#232) — branchOverride is used verbatim as the expected branch.
await testCase('T232a branchOverride set → expectedBranch equals the override (not <prefix>issue-N)', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'review',
    prNumber: 777,
    branchOverride: 'feat/issue-216-v2',
    simulate: { branchCheckRaw: 'feat-issue-1', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('expectedBranch', r.expectedBranch, 'feat/issue-216-v2')
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T232b (#232) — unset / whitespace-only override leaves the default untouched.
await testCase('T232b branchOverride unset or blank → expectedBranch unchanged (features/issue-1)', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'review',
    prNumber: 777,
    branchOverride: '   ',
    simulate: { branchCheckRaw: 'feat-issue-1', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('expectedBranch', r.expectedBranch, 'features/issue-1')
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T232c (#232) — review resume on an override branch is accepted; negative control: with the
// override set, a config-prefix branch is NOT rescued by the stale-prefix reconcile.
await testCase('T232c branchOverride + matching PR head on review resume → ready; config-prefix head still escalates', async () => {
  const ok = await run({
    mode: 'auto',
    entryStage: 'review',
    prNumber: 777,
    branchOverride: 'feat/issue-216-v2',
    simulate: { branchCheckRaw: 'feat/issue-216-v2', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('status', ok.status, 'ready')
  const neg = await run({
    mode: 'auto',
    entryStage: 'review',
    prNumber: 777,
    branchOverride: 'feat/issue-216-v2',
    simulate: { branchCheckRaw: 'features/issue-1', configBranchPrefixRaw: 'features/', morgan: [{ verdict: 'LGTM' }] },
  })
  const error2 = eq('neg.status', neg.status, 'escalate')
  const error3 = eq('neg.reason', neg.reason, 'branch-mismatch')
  const bad = (neg.trace || []).includes('branch-check-reconciled')
  const error4 = bad ? { ok: false, msg: 'reconcile must be skipped when branchOverride is set' } : null
  const error = error1 || error2 || error3 || error4
  return error ? error : { ok: true }
})

// T232d (#232) — a top-level branchPrefix arg that differs from config is ignored, loudly.
await testCase('T232d top-level branchPrefix arg differing from config → trace branch-prefix-arg-ignored, expectedBranch unchanged', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'review',
    prNumber: 777,
    branchPrefix: 'feat/',
    simulate: { branchCheckRaw: 'feat-issue-1', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('expectedBranch', r.expectedBranch, 'features/issue-1')
  const error2 = (r.trace || []).includes('branch-prefix-arg-ignored') ? null : { ok: false, msg: `trace missing branch-prefix-arg-ignored: ${JSON.stringify(r.trace)}` }
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T232e (#232) — an override with shell-unsafe characters throws (it is interpolated into Nick's prompt).
await testCase('T232e branchOverride with unsafe characters → throws', async () => {
  try {
    await run({ mode: 'auto', dryRun: false, branchOverride: 'feat/x; rm -rf /', simulate: { sam: 'GO' } })
    return { ok: false, msg: 'expected run() to throw, it did not' }
  } catch (error) {
    return error.message.includes('Invalid branchOverride') ? { ok: true } : { ok: false, msg: `wrong error message: ${error.message}` }
  }
})

// T267a (#267) — config.branchPrefix absent → falls back to 'features/' AND traces the new
// branch-prefix-fallback-default token (previously silent).
await testCase('T267a config.branchPrefix absent → expectedBranch defaults, trace branch-prefix-fallback-default', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'review',
    prNumber: 777,
    config: { ...CONFIG, branchPrefix: undefined },
    simulate: { branchCheckRaw: 'wrong-branch-1', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('expectedBranch', r.expectedBranch, 'features/issue-1')
  const error2 = (r.trace || []).includes('branch-prefix-fallback-default') ? null : { ok: false, msg: `trace missing branch-prefix-fallback-default: ${JSON.stringify(r.trace)}` }
  const error = error1 || error2
  return error ? error : { ok: true }
})

// T267b (#267) — the real-world misuse pattern: branchPrefix passed top-level (not nested in
// config) while config itself has none. Both trace tokens fire together; the silent-drift
// symptom is doubly flagged, not fixed by itself (expectedBranch still defaults).
await testCase('T267b config.branchPrefix absent + top-level branchPrefix arg → both trace tokens fire', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'review',
    prNumber: 777,
    branchPrefix: 'feat/',
    config: { ...CONFIG, branchPrefix: undefined },
    simulate: { branchCheckRaw: 'wrong-branch-1', morgan: [{ verdict: 'LGTM' }] },
  })
  const error1 = eq('expectedBranch', r.expectedBranch, 'features/issue-1')
  const error2 = (r.trace || []).includes('branch-prefix-fallback-default') ? null : { ok: false, msg: `trace missing branch-prefix-fallback-default: ${JSON.stringify(r.trace)}` }
  const error3 = (r.trace || []).includes('branch-prefix-arg-ignored') ? null : { ok: false, msg: `trace missing branch-prefix-arg-ignored: ${JSON.stringify(r.trace)}` }
  const error = error1 || error2 || error3
  return error ? error : { ok: true }
})

// T267c (#267, negative control) — config.branchPrefix genuinely set, even to a value matching
// the literal default string, must NOT trace branch-prefix-fallback-default.
await testCase('T267c config.branchPrefix genuinely set to "features/" → no fallback trace', async () => {
  const r = await run({
    mode: 'auto',
    entryStage: 'review',
    prNumber: 777,
    config: { ...CONFIG, branchPrefix: 'features/' },
    simulate: { branchCheckRaw: 'wrong-branch-1', morgan: [{ verdict: 'LGTM' }] },
  })
  const bad = (r.trace || []).includes('branch-prefix-fallback-default')
  return bad ? { ok: false, msg: `trace must not include branch-prefix-fallback-default when config.branchPrefix is set: ${JSON.stringify(r.trace)}` } : { ok: true }
})

// T108 (#27, re-homed by #613) — the Nick preflight-fix prompt inlines the SANDBOX_INSTALL_HINT text (a blocked install is reported, never worked around).
// SSLCertVerificationError is a substring unique to SANDBOX_INSTALL_HINT itself, so this fails if the interpolation is ever dropped.
await testCase('T108 Nick preflight-fix prompt inlines the SANDBOX_INSTALL_HINT text', async () => {
  const r = await run({
    mode: 'auto',
    config: { ...CONFIG },
    simulate: { sam: 'GO', preflight: [{ pass: false, issues: ['staged-files: a.txt'] }, { pass: true, issues: [] }], morgan: [{ verdict: 'LGTM' }] },
  })
  const p = String(r.preflightFixPromptPreview || '')
  return includes('preflightFixPromptPreview', p, 'SSLCertVerificationError') || includes('preflightFixPromptPreview', p, 'staged-files: a.txt') || { ok: true }
})

// #613 — preflight.envNote is a hint: it reaches the Nick fix prompt and the Morgan regression-guard step as an ENVIRONMENT HINT, never as an instruction.
const hintCase = async (note) => run({
  mode: 'auto',
  config: { ...CONFIG, ...(note === null ? {} : { preflight: { envNote: note } }) },
  simulate: { sam: 'GO', preflight: [{ pass: false, issues: ['x'] }, { pass: true, issues: [] }], morgan: [{ verdict: 'LGTM' }] },
})
await testCase('#613 envNote reaches the Nick fix prompt as an ENVIRONMENT HINT, never as authoritative', async () => {
  const r = await hintCase('the browser binary is not installed')
  const p = String(r.preflightFixPromptPreview || '')
  const error1 = includes('hint', p, 'ENVIRONMENT HINT (from the Lead, advisory only')
  const error2 = includes('note', p, 'the browser binary is not installed')
  const error3 = /authoritative/i.test(p) ? { ok: false, msg: 'the Nick fix prompt calls the note authoritative' } : null
  const quiet = String((await hintCase(null)).preflightFixPromptPreview || '')
  const error4 = quiet.includes('ENVIRONMENT HINT') ? { ok: false, msg: 'no envNote must leave the Nick fix prompt without a hint' } : null
  return error1 || error2 || error3 || error4 || { ok: true }
})
await testCase('#613 envNote reaches the regression-guard step of the Morgan prompt as a hint, and is absent without it', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return t182Skip('#613 guard hint')
  const error1 = source.includes("const regressionGuardStep = regressionGuardCore + (environmentHint ?") ? null : { ok: false, msg: 'regressionGuardStep no longer appends the hint' }
  const error2 = /ENVIRONMENT NOTE \(from the Lead, authoritative/.test(source) ? { ok: false, msg: 'the engine still calls the note authoritative' } : null
  const error3 = source.includes('ENVIRONMENT HINT (from the Lead, advisory only: it never makes a check pass or be skipped') ? null : { ok: false, msg: 'the hint wording is missing' }
  return error1 || error2 || error3 || { ok: true }
})

// #613 — the three no-fix reasons end preflight-stuck with no Nick call; a null or unreadable review probe ends preflight-died (fail-closed); a non-boolean pass never passes.
for (const [label, issue] of [
  ['check-3-not-run:', 'check-3-not-run: run-configured: refused: test is an instruction, not a runnable command'],
  ['check-3-timeout:', 'check-3-timeout: test exceeded 540s (the probe call limit is 600s); the suite was not judged'],
  ['sandbox-tls-deps-missing:', 'sandbox-tls-deps-missing: the dependency install was blocked by the sandbox'],
]) {
  await testCase(`#613 ${label} ends preflight-stuck without a Nick fix call`, async () => {
    const r = await run({ mode: 'auto', simulate: { sam: 'GO', preflight: [{ pass: false, issues: [issue] }] } })
    const error1 = eq('status', r.status, 'preflight-stuck')
    const error2 = r.trace.some((entry) => String(entry).includes('nick-preflight-fix')) ? { ok: false, msg: 'a Nick fix call was made' } : null
    const error3 = eq('issues', r.issues, [issue])
    return error1 || error2 || error3 || { ok: true }
  })
}
await testCase('#613 a review probe that could not be read ends preflight-died (fail-closed), never a pass', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', preflight: 'DIE' } })
  const r2 = await run({ mode: 'auto', simulate: { sam: 'GO', preflight: [{ pass: false, issues: ['x'] }, null] } })
  return eq('status', r.status, 'preflight-died') || eq('resumable', r.resumable, true) || eq('status after the fix', r2.status, 'preflight-died') || { ok: true }
})
await testCase('#613 a non-boolean pass never passes the review gate', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', preflight: [{ pass: 'true', issues: [] }, { pass: 1, issues: [] }] } })
  return eq('status', r.status, 'preflight-stuck') || { ok: true }
})

// T263a (#263, real incident #262 companion) — a sandbox write-allowlist gap on the target
// repo's REAL .git/worktrees/<branch> internals (distinct from the worktree checkout path
// itself) is caught BEFORE Nick spawns, not discovered mid-stage.
await testCase('T263a (#263) worktree git-dir not writable → escalate before Nick spawn', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      gitDirWritable: { writable: false, gitDir: '/path/to/repo/.git/worktrees/issue-1' },
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'worktree-git-dir-not-writable')
  const error3 = eq('gitDir', r.gitDir, '/path/to/repo/.git/worktrees/issue-1')
  const error4 = r.trace.includes('worktree-git-dir-not-writable:/path/to/repo/.git/worktrees/issue-1')
    ? null
    : { ok: false, msg: `trace: expected write-probe entry, got ${JSON.stringify(r.trace)}` }
  const error5 = r.pr !== undefined
    ? { ok: false, msg: `pr: expected undefined (Nick never spawned), got ${JSON.stringify(r.pr)}` }
    : null
  const error = error1 || error2 || error3 || error4 || error5
  return error ? error : { ok: true }
})

// T643a (#643) — the escalation names the session starting directory, the sandbox cause, the probe stderr and the docs pointer.
await testCase('T643a (#643) worktree git-dir not writable → detail names the starting directory, the cause and the docs entry', async () => {
  const writeError = 'touch: cannot touch: Operation not permitted'
  const r = await run({
    mode: 'auto',
    sessionRoot: '/path/to/repo',
    simulate: {
      sam: 'GO',
      gitDirWritable: { writable: false, gitDir: '/path/to/repo/.git/worktrees/issue-1', writeError },
    },
  })
  const detail = String(r.detail || '')
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'worktree-git-dir-not-writable')
  const missing = ['session starting directory', '/path/to/repo', '2.1.323', 'claude -w issue-<N>', writeError].find(part => !detail.includes(part))
  const error3 = missing ? { ok: false, msg: `detail: expected it to include ${JSON.stringify(missing)}, got ${JSON.stringify(detail)}` } : null
  const error4 = detail.endsWith('docs/consumer-reference.md, Run reasons, worktree-git-dir-not-writable')
    ? null
    : { ok: false, msg: `detail: expected the docs pointer at the end, got ${JSON.stringify(detail)}` }
  const error5 = eq('writeError', r.writeError, writeError)
  const error = error1 || error2 || error3 || error4 || error5
  return error ? error : { ok: true }
})

// T643b (#643) — the pure helper keeps naming the starting directory and the cause without sessionRoot or writeError.
await testCase('T643b (#643) gitDirectoryNotWritableDetail variants without sessionRoot or writeError', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T643b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const block = extractBetween(source, '// --- gitDirNotWritable:start ---', '// --- gitDirNotWritable:end ---')
  if (!block) return { ok: false, msg: 'gitDirNotWritable marker block missing from deliver-pipeline.js' }
  const { gitDirectoryNotWritableDetail } = new Function(block + '\nreturn { gitDirectoryNotWritableDetail }')()
  const bare = gitDirectoryNotWritableDetail({ gitDir: '/g' })
  const checks = [
    ['session starting directory', bare],
    ['not passed', bare],
    ['no message', bare],
    ['2.1.323', bare],
    ['/g', bare],
  ].find(([part, text]) => !text.includes(part))
  return checks ? { ok: false, msg: `bare variant lacks ${JSON.stringify(checks[0])}: ${bare}` } : { ok: true }
})

// T263b (#263, negative control) — a writable git-dir is a no-op: proceeds through Dev/Review
// to ready unchanged.
await testCase('T263b (#263) worktree git-dir writable → no escalate, proceeds to ready', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      gitDirWritable: { writable: true, gitDir: '/path/to/repo/.git/worktrees/issue-1' },
      morgan: [{ verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = r.trace.some(t => String(t).startsWith('worktree-git-dir-not-writable:'))
    ? { ok: false, msg: `trace: expected no write-probe escalate entry, got ${JSON.stringify(r.trace)}` }
    : null
  const error = error1 || error2
  return error ? error : { ok: true }
})

// ---------------------------------------------------------------------------
// worktreeFreshnessNote — extracted from the workflow markers (no suite-local copy, so it cannot drift)
// ---------------------------------------------------------------------------
const worktreeFreshnessNote = (() => {
  const source = SUITE_ARGS.fpSource
  if (!source) return null
  const block = extractBetween(source, '// --- worktreeFreshnessNote:start ---', '// --- worktreeFreshnessNote:end ---')
  return block ? new Function(block + '\nreturn worktreeFreshnessNote')() : null
})()

// T109 (lgtmgate#215) — worktreeFreshnessNote returns empty string when behind is 0 or negative
await testCase('T109a worktreeFreshnessNote: behind:0 → empty string', async () => {
  if (!worktreeFreshnessNote) return SUITE_ARGS.fpSource ? { ok: false, msg: 'worktreeFreshnessNote markers not found in pipeline source' } : t182Skip('T109a')
  const result = worktreeFreshnessNote(0, 'main')
  return eq('result', result, '') || { ok: true }
})

await testCase('T109b worktreeFreshnessNote: behind:-1 → empty string', async () => {
  if (!worktreeFreshnessNote) return SUITE_ARGS.fpSource ? { ok: false, msg: 'worktreeFreshnessNote markers not found in pipeline source' } : t182Skip('T109b')
  const result = worktreeFreshnessNote(-5, 'develop')
  return eq('result', result, '') || { ok: true }
})

// T109c — worktreeFreshnessNote returns empty string when behind is not a finite number
await testCase('T109c worktreeFreshnessNote: behind:NaN → empty string', async () => {
  if (!worktreeFreshnessNote) return SUITE_ARGS.fpSource ? { ok: false, msg: 'worktreeFreshnessNote markers not found in pipeline source' } : t182Skip('T109c')
  const result = worktreeFreshnessNote(NaN, 'main')
  return eq('result', result, '') || { ok: true }
})

await testCase('T109d worktreeFreshnessNote: behind:undefined → empty string', async () => {
  if (!worktreeFreshnessNote) return SUITE_ARGS.fpSource ? { ok: false, msg: 'worktreeFreshnessNote markers not found in pipeline source' } : t182Skip('T109d')
  const result = worktreeFreshnessNote(undefined, 'main')
  return eq('result', result, '') || { ok: true }
})

// T109e — worktreeFreshnessNote coerces string "3" to number 3 via Number() and returns warning
await testCase('T109e worktreeFreshnessNote: behind:"3" (string coerced to number) → warning', async () => {
  if (!worktreeFreshnessNote) return SUITE_ARGS.fpSource ? { ok: false, msg: 'worktreeFreshnessNote markers not found in pipeline source' } : t182Skip('T109e')
  const result = worktreeFreshnessNote('3', 'main')
  const hasWarning = result.includes('WORKTREE FRESHNESS WARNING')
  const hasPlural = result.includes('3 commits behind origin/main')
  if (!hasWarning || !hasPlural) {
    return { ok: false, msg: `expected warning with "3 commits" but got: ${result.substring(0, 150)}...` }
  }
  return { ok: true }
})

// T109f — worktreeFreshnessNote returns a warning message when behind is 1 (singular)
await testCase('T109f worktreeFreshnessNote: behind:1 → warning with singular "commit"', async () => {
  if (!worktreeFreshnessNote) return SUITE_ARGS.fpSource ? { ok: false, msg: 'worktreeFreshnessNote markers not found in pipeline source' } : t182Skip('T109f')
  const result = worktreeFreshnessNote(1, 'main')
  const hasWarning = result.includes('WORKTREE FRESHNESS WARNING')
  const hasSingular = result.includes('1 commit behind origin/main')
  const notPlural = !result.includes('1 commits')
  if (!hasWarning || !hasSingular || !notPlural) {
    return { ok: false, msg: `expected singular "commit" but got: ${result.substring(0, 150)}...` }
  }
  return { ok: true }
})

// T109g — worktreeFreshnessNote returns a warning message when behind is > 1 (plural)
await testCase('T109g worktreeFreshnessNote: behind:3 → warning with plural "commits"', async () => {
  if (!worktreeFreshnessNote) return SUITE_ARGS.fpSource ? { ok: false, msg: 'worktreeFreshnessNote markers not found in pipeline source' } : t182Skip('T109g')
  const result = worktreeFreshnessNote(3, 'develop')
  const hasWarning = result.includes('WORKTREE FRESHNESS WARNING')
  const hasPlural = result.includes('3 commits behind origin/develop')
  if (!hasWarning || !hasPlural) {
    return { ok: false, msg: `expected plural "commits" but got: ${result.substring(0, 150)}...` }
  }
  return { ok: true }
})

// T109h — worktreeFreshnessNote includes all four guidance points in the warning message
await testCase('T109h worktreeFreshnessNote: warning includes all four guidance points', async () => {
  if (!worktreeFreshnessNote) return SUITE_ARGS.fpSource ? { ok: false, msg: 'worktreeFreshnessNote markers not found in pipeline source' } : t182Skip('T109h')
  const result = worktreeFreshnessNote(2, 'main')
  const hasPt1 = result.includes('1) the local HEAD suite runs an older base')
  const hasPt2 = result.includes('2) the regression baseline is captured from a freshly fetched')
  const hasPt3 = result.includes('3) when local and CI disagree, the CI raw log is the source of truth')
  const hasPt4 = result.includes('4) do not rebase, reset or otherwise move the worktree')
  if (!hasPt1 || !hasPt2 || !hasPt3 || !hasPt4) {
    return { ok: false, msg: `warning missing guidance point(s): pt1=${hasPt1} pt2=${hasPt2} pt3=${hasPt3} pt4=${hasPt4}` }
  }
  return { ok: true }
})

// T109i — worktreeFreshnessNote includes the correct baseBranch in the output
await testCase('T109i worktreeFreshnessNote: baseBranch parameter is interpolated correctly', async () => {
  if (!worktreeFreshnessNote) return SUITE_ARGS.fpSource ? { ok: false, msg: 'worktreeFreshnessNote markers not found in pipeline source' } : t182Skip('T109i')
  const result1 = worktreeFreshnessNote(1, 'main')
  const result2 = worktreeFreshnessNote(1, 'develop')
  const result3 = worktreeFreshnessNote(1, 'feature/custom')
  const check1 = result1.includes('origin/main')
  const check2 = result2.includes('origin/develop')
  const check3 = result3.includes('origin/feature/custom')
  if (!check1 || !check2 || !check3) {
    return { ok: false, msg: `baseBranch not interpolated correctly: main=${check1} develop=${check2} feature=${check3}` }
  }
  return { ok: true }
})

// T109j — worktreeFreshnessNote handles large numbers (100+ commits behind)
await testCase('T109j worktreeFreshnessNote: behind:100 → plural "commits"', async () => {
  if (!worktreeFreshnessNote) return SUITE_ARGS.fpSource ? { ok: false, msg: 'worktreeFreshnessNote markers not found in pipeline source' } : t182Skip('T109j')
  const result = worktreeFreshnessNote(100, 'main')
  const hasWarning = result.includes('WORKTREE FRESHNESS WARNING')
  const hasPlural = result.includes('100 commits behind origin/main')
  if (!hasWarning || !hasPlural) {
    return { ok: false, msg: `expected "100 commits" but got: ${result.substring(0, 150)}...` }
  }
  return { ok: true }
})

// T623b — the note ends with a space: the next prompt chunk never glues to "deliberate."
await testCase('T623b worktreeFreshnessNote: ends with a space, never glues to the next chunk', async () => {
  if (!worktreeFreshnessNote) return SUITE_ARGS.fpSource ? { ok: false, msg: 'worktreeFreshnessNote markers not found in pipeline source' } : t182Skip('T623b')
  const note = worktreeFreshnessNote(1, 'main')
  if (!note.endsWith(' ')) return { ok: false, msg: `note must end with a space, got: ...${JSON.stringify(note.slice(-20))}` }
  if ((note + 'run the REGRESSION GUARD').includes('deliberate.run')) return { ok: false, msg: 'glue "deliberate.run" found' }
  if ((note + 'Then post the new verdict').includes('deliberate.Then')) return { ok: false, msg: 'glue "deliberate.Then" found' }
  return { ok: true }
})

// T9030 (#30) — Morgan's initial AND re-review prompts treat an absent or empty acceptance block as
// REQUIRED_CHANGES. Source-level: the shared ACCEPTANCE_PRESENCE_RULE literal is present and is
// interpolated into both Morgan prompts.
await testCase('T9030 Morgan prompts (initial + re-review) treat an absent or empty acceptance block as REQUIRED_CHANGES', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T9030: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const error1 = includes('literal items line', source, 'Acceptance block absent or empty')
  const error2 = eq('interpolations in the Morgan prompts', source.split('${ACCEPTANCE_PRESENCE_RULE}').length - 1, 2)
  return (error1 || error2) ? (error1 || error2) : { ok: true }
})

// T9036 (#36, #37) — acceptance items are executed commands describing repo states only. Source-level:
// the shared rule is defined once, interpolated once (Sam prompt), and the blocking check sits in the
// planCheck prompt and the plan-audit prompt.
await testCase('T9036 ACCEPTANCE_PROOF_RULE defined once, interpolated once; ACCEPTANCE PROOF CHECK in planCheck and audit prompts', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T9036: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const error1 = eq('ACCEPTANCE_PROOF_RULE occurrences (definition + interpolation)', source.split('ACCEPTANCE_PROOF_RULE').length - 1, 2)
  const error2 = eq('interpolations in the Sam prompt', source.split('${ACCEPTANCE_PROOF_RULE}').length - 1, 1)
  const error3 = eq('ACCEPTANCE PROOF CHECK (planCheck + audit)', source.split('ACCEPTANCE PROOF CHECK').length - 1, 2)
  return (error1 || error2 || error3) ? (error1 || error2 || error3) : { ok: true }
})

// T531 (#531) — Theo and Sam read the issue body first; Nick and the plan auditor keep the plan as their contract.
// Source-level: the sentence is defined once and interpolated in the Theo prompt and the Sam prompt only.
await testCase('T531 ISSUE_BODY_FIRST: defined once, in the Theo prompt and the Sam prompt only', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T531: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const slice = (label, start, end) => {
    const from = source.indexOf(start)
    const to = from < 0 ? -1 : source.indexOf(end, from)
    return from < 0 || to < 0 ? { error: { ok: false, msg: `T531: marker not found for ${label} (${start} .. ${end})` } } : { text: source.slice(from, to) }
  }
  const count = (text) => text.split('${ISSUE_BODY_FIRST}').length - 1
  const theo = slice('Theo prompt', 'Qualify issue #', 'personaFallback: THEO_PERSONA')
  const sam = slice('Sam prompt', 'const samScoutPrompt =', '// Plan stage')
  const audit = slice('audit prompt', 'const auditPrompt', 'AXIS 1')
  const nick = slice('Nick prompt', 'const nickPrompt', 'nickPromptPreview = nickPrompt')
  const missing = [theo, sam, audit, nick].find((entry) => entry.error)
  if (missing) return missing.error
  return eq('ISSUE_BODY_FIRST occurrences (definition + 2 interpolations)', source.split('ISSUE_BODY_FIRST').length - 1, 3) ||
    eq('interpolations', count(source), 2) ||
    eq('precedence sentence occurrences', source.split('takes precedence over the brief').length - 1, 1) ||
    eq('interpolations in the Theo prompt', count(theo.text), 1) ||
    eq('interpolations in samScoutPrompt', count(sam.text), 1) ||
    eq('interpolations in auditPrompt', count(audit.text), 0) ||
    eq('interpolations in nickPrompt', count(nick.text), 0) ||
    { ok: true }
})

// T9028 (#28) — when a Sam acceptance item may be tagged human-gate. Source-level: the shared rule constant
// is defined once and interpolated once, inside samScoutPrompt, and its text asks "act" versus "only confirm".
await testCase('T9028 HUMAN_GATE_TAG_RULE defined once, interpolated once in samScoutPrompt (#28)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T9028: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const error1 = eq('HUMAN_GATE_TAG_RULE occurrences (definition + interpolation)', source.split('HUMAN_GATE_TAG_RULE').length - 1, 2)
  const error2 = eq('interpolations', source.split('${HUMAN_GATE_TAG_RULE}').length - 1, 1)
  const from = source.indexOf('const samScoutPrompt =')
  const to = from < 0 ? -1 : source.indexOf('// Plan stage', from)
  const scout = from < 0 || to < 0 ? '' : source.slice(from, to)
  const error3 = includes('interpolated inside samScoutPrompt', scout, '${HUMAN_GATE_TAG_RULE}')
  const error4 = includes('rule text asks act versus confirm', source, 'only to confirm that an action already happened')
  return (error1 || error2 || error3 || error4) ? (error1 || error2 || error3 || error4) : { ok: true }
})

// T9028b (#28) — the human-gate tag rule must not contradict the texts Sam also reads. Source-level, on the
// engine: (i) the named exemption to the proof rule (a read-only confirmation of an already-executed action) is in
// ACCEPTANCE_PROOF_RULE, the plan-check item (5) and the plan-audit proof check, and the rules that forbid an
// external-world state still forbid it; (ii) the old definition of a human gate ("an external system out of
// reach") is gone and the schema description and ACCEPTANCE_ITEMS_RULE state the new test. The Sam persona and
// the two pr-acceptance copies are not readable here: the sam-parity guard (scripts/guards.cjs) checks them.
await testCase('T9028b human-gate definition and proof exemption agree across the engine texts (#28)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T9028b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const EXEMPTION = 'read-only confirmation of an action that was already authorized and executed'
  const GATE_TEST = 'a decision, an authorization or an action to perform, or a judgement no read-only command can confirm'
  const lines = source.split('\n')
  const line = (pred) => lines.find(pred) || ''
  const proofRule = line((l) => l.startsWith('const ACCEPTANCE_PROOF_RULE = '))
  const itemsRule = line((l) => l.startsWith('const ACCEPTANCE_ITEMS_RULE = '))
  const planCheck = line((l) => l.includes('(5) ACCEPTANCE PROOF CHECK'))
  const planAudit = line((l) => l.includes('ACCEPTANCE PROOF CHECK: an acceptance item lacking'))
  const schema = line((l) => l.includes('humanGate: { type: \'boolean\''))
  const checks = [
    includes('exemption in ACCEPTANCE_PROOF_RULE', proofRule, EXEMPTION),
    includes('exemption in the plan-check item (5)', planCheck, EXEMPTION),
    includes('exemption in the plan-audit proof check', planAudit, EXEMPTION),
    includes('proof rule still forbids "no known X"', proofRule, '"no known X"'),
    includes('plan-check still refuses a "no known X" claim', planCheck, '"no known X"'),
    includes('human-gate test in the schema description', schema, GATE_TEST),
    includes('human-gate test in ACCEPTANCE_ITEMS_RULE', itemsRule, GATE_TEST),
    eq('old definition "an external system out of reach" occurrences', source.split('an external system out of reach').length - 1, 0),
  ]
  const bad = checks.filter((c) => c)
  return bad.length ? { ok: false, msg: bad.map((b) => b.msg.slice(0, 90)).join(' | ') } : { ok: true }
})

// T479b (#479) — the consumer-rule item rule is defined once and interpolated twice (Sam's prompt and the plan-check
// item (5) line); the plan check is told to return the rewritten item; the summary/pointer refusal names the `plan`
// field and no longer sends the planner to the artifact. Source-level.
await testCase('T479b READ_ONLY_CONFIRMATION_RULE is shared by Sam and the plan check; the pointer refusal names the plan field (#479)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T479b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const from = source.indexOf('const samScoutPrompt =')
  const to = from < 0 ? -1 : source.indexOf('// Plan stage', from)
  const scout = from < 0 || to < 0 ? '' : source.slice(from, to)
  const planCheck = source.split('\n').find((l) => l.includes('(5) ACCEPTANCE PROOF CHECK')) || ''
  const checks = [
    eq('occurrences (definition + 2 interpolations)', source.split('READ_ONLY_CONFIRMATION_RULE').length - 1, 3),
    includes('interpolated inside samScoutPrompt', scout, '${READ_ONLY_CONFIRMATION_RULE}'),
    // #727: the plan-check prompt is a function now; the (5) line interpolates its parameter, the call site passes the constant.
    includes('interpolated on the (5) line', planCheck, '${readOnlyRule}'),
    includes('the call site passes the constant', source, 'planCheckPrompt(issue, samPlan, READ_ONLY_CONFIRMATION_RULE, HUMAN_GATE_CHECK_NOTE, itemEntries, accepted, (text) => defence(\'plan\', text), assumption.declared)'),
    includes('plan check returns the rewritten item', planCheck, 'put the REWRITTEN item'),
    eq('old remedy "Write this line in the artifact" occurrences', source.split('Write this line in the artifact').length - 1, 0),
    includes('pointer refusal names the plan field', source, 'is a summary/pointer, not the full plan'),
  ]
  const bad = checks.filter((c) => c)
  return bad.length ? { ok: false, msg: bad.map((b) => b.msg.slice(0, 90)).join(' | ') } : { ok: true }
})

// T624a (#624) — the plan check carries a MINIMALITY criterion: a mechanism with no traceable stated need makes the
// verdict NOT_CONFORMING. Source-level; the criterion appears exactly once.
await testCase('T624a plan check carries the MINIMALITY criterion with its NOT_CONFORMING consequence (#624)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T624a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const line = source.split('\n').find((l) => l.includes('(6) MINIMALITY')) || ''
  const checks = [
    includes('MINIMALITY text', line, 'MINIMALITY'),
    includes('NOT_CONFORMING consequence', line, 'NOT_CONFORMING'),
    includes('stated need', line, 'stated need'),
    eq('MINIMALITY occurrences', source.split('MINIMALITY').length - 1, 1),
  ]
  const bad = checks.filter((c) => c)
  return bad.length ? { ok: false, msg: bad.map((b) => b.msg.slice(0, 90)).join(' | ') } : { ok: true }
})

// T9029 (#29) — Sam reuses an existing follow-up issue of the parent instead of filing a duplicate on relaunch.
// Source-level: the shared rule constant is defined once, interpolated once inside samScoutPrompt, names the
// sub_issues listing and carries the hidden marker key exactly once in the engine (the persona side is pinned
// by the sam-parity guard in scripts/guards.cjs).
await testCase('T9029 FOLLOWUP_ISSUE_RULE defined once, interpolated once in samScoutPrompt, names sub_issues (#29)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T9029: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const MARKER_KEY = 'pipeline-followup:issue-'
  const deferredLine = source.split('\n').find((l) => l.startsWith('const FOLLOWUP_ISSUE_RULE = ')) || ''
  const error1 = eq('FOLLOWUP_ISSUE_RULE occurrences (definition + interpolation)', source.split('FOLLOWUP_ISSUE_RULE').length - 1, 2)
  const error2 = eq('interpolations', source.split('${FOLLOWUP_ISSUE_RULE}').length - 1, 1)
  const from = source.indexOf('const samScoutPrompt =')
  const to = from < 0 ? -1 : source.indexOf('// Plan stage', from)
  const scout = from < 0 || to < 0 ? '' : source.slice(from, to)
  const error3 = includes('interpolated inside samScoutPrompt', scout, '${FOLLOWUP_ISSUE_RULE}')
  const error4 = includes('rule text names the sub_issues listing', deferredLine, 'sub_issues')
  // The marker literal opens the filing marker and the prefix scan of the jq filter: two occurrences, both in the rule.
  const error5 = eq('marker key occurrences in the engine', source.split(MARKER_KEY).length - 1, 2)
  const error6 = includes('marker key sits in the rule definition', deferredLine, MARKER_KEY)
  // The scan matches the prefix up to its colon (never the model-invented slug), before every filing, through --jq filters.
  const error7 = includes('filing marker keeps the slug', deferredLine, '<!-- pipeline-followup:issue-<N>:<short-scope-slug> -->')
  const error8 = includes('scan matches the prefix with its trailing colon', deferredLine, 'contains("pipeline-followup:issue-<N>:")')
  const error9 = includes('trigger is every filing', deferredLine, 'Before every filing')
  const error10 = deferredLine.includes('On every relaunch, before filing') ? { ok: false, error: 'the relaunch trigger is back in the rule' } : null
  const error11 = includes('children listing is filtered by --jq', deferredLine, 'gh api --paginate "repos/{owner}/{repo}/issues/<N>/sub_issues?per_page=100" --jq')
  const error12 = includes('open listing is filtered by --jq', deferredLine, 'gh api --paginate "repos/{owner}/{repo}/issues?state=open&per_page=100" --jq')
  const error13 = includes('filter selects', deferredLine, 'select(')
  const error14 = includes('filter drops pull requests', deferredLine, 'pull_request')
  const error15 = includes('filter survives a null body', deferredLine, '(.body // "")')
  const error16 = includes('fails closed on a failed listing', deferredLine, 'file nothing and name the failure')
  const error17 = includes('only an open issue is reused', deferredLine, 'closed one is never reused')
  const error18 = includes('file write carries the Bash caution', deferredLine, 'absolute path, 1 command per call')
  const first = [error1, error2, error3, error4, error5, error6, error7, error8, error9, error10, error11, error12, error13, error14, error15, error16, error17, error18].find((error) => error)
  return first || { ok: true }
})

// T9010 (#10) — the request pin opens every real-agent prompt and names the run's issue; the simulate path is untouched.
await testCase('T9010 REQUEST_PIN defined once, prepended in the real-agent path of callAgent only, names the issue (#10)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T9010: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const NAME = 'REQUEST' + '_PIN'
  const definitionStart = source.indexOf('const ' + NAME + ' = ')
  const definitionEnd = definitionStart < 0 ? -1 : source.indexOf('\n\n', definitionStart)
  const definition = definitionStart < 0 || definitionEnd < 0 ? '' : source.slice(definitionStart, definitionEnd)
  const from = source.indexOf('async function callAgent(')
  const to = from < 0 ? -1 : source.indexOf('const AGENT_DEATH', from)
  const body = from < 0 || to < 0 ? '' : source.slice(from, to)
  const simReturn = body.indexOf('return simFixture(role, round, prNumber)')
  const use = body.indexOf(NAME + '(role)')
  const error1 = eq('pin occurrences (definition + callAgent use)', source.split(NAME).length - 1, 2)
  const error2 = includes('definition names the run issue', definition, '#\' + issue')
  const error3 = includes('definition carries the unrelated-context rule', definition, 'unrelated context')
  const error4 = simReturn < 0 || use < 0 || use < simReturn ? { ok: false, error: 'pin must be used after the simulate early return' } : null
  const error5 = body.slice(0, Math.max(simReturn, 0)).includes(NAME) ? { ok: false, error: 'pin leaks into the simulate path' } : null
  const error6 = includes('pin is the first text of the prompt', body, 'const finalPrompt = ' + NAME + '(role)')
  const first = [error1, error2, error3, error4, error5, error6].find((error) => error)
  return first || { ok: true }
})

// T130 (#130) — run identity: the first log() is `deliver #<issue> — <brief>`, `Setup` is the first
// declared phase and is entered before any agent call, and every agent label carries the issue number.
// Source-anchored: the suite-scope log() cannot intercept the pipeline's own log (run-flow-suite.cjs).
await testCase('T130 run identity: first log is deliver #<issue>, Setup phase first (#130)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T130: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const index = (needle) => source.indexOf(needle)
  const error1 = eq('PHASE_TITLES setup', /^const PHASE_TITLES = \{ setup: '([^']*)'/m.exec(source)?.[1], 'Setup')
  if (error1) return error1
  const indexLog = index('log(`deliver #${issue} — ')
  const indexSetup = index("phase(PHASE_TITLES.setup)")
  const indexRoot = index('log(`worktreeRoot: ')
  const indexRecheck = index("label: 'config-project-recheck'")
  const indexProv = index("label: 'provision'")
  const indexDiag = index("phase(PHASE_TITLES.diagnose)")
  const order = [['deliver log', indexLog], ['phase(Setup)', indexSetup], ['worktreeRoot log', indexRoot], ["label: 'config-project-recheck'", indexRecheck], ["label: 'provision'", indexProv], ["phase(PHASE_TITLES.diagnose)", indexDiag]]
  for (const [n, index_] of order) if (index_ < 0) return { ok: false, msg: `${n} not found in pipeline source` }
  for (let k = 1; k < order.length; k++) {
    if (!(order[k - 1][1] < order[k][1])) return { ok: false, msg: `expected ${order[k - 1][0]} before ${order[k][0]}` }
  }
  const error2 = eq('old status label gone', source.includes('label: `status:'), false)
  // The status write is a pr-write probe (#85): its agent label is probe-${issue}-pr-write-status-<name>-r0.
  const error3 = eq('status write goes through prWrite', source.includes("prWrite('status'"), true)
  // probe() call sites (#82) pass a bare `label` + `onFail`; probe() itself builds the agent label
  // `probe-${issue}-<name>-<label>-r<round>`, so the issue number is still in every agent label.
  const bad = source.split('\n').filter(l => l.includes('label:') && !l.includes('${issue}') && !l.includes('onFail'))
  const error4 = eq('agent labels without ${issue}', bad.length, 0)
  return error2 || error3 || error4 || { ok: true }
})

// T86 (#86) — the engine reads only `simulate.probes`; every probe('x') call-site name is registered
// in PROBES; no seam carries a `?? ` default (defaults live in SIM_DEFAULTS above). Source-anchored,
// each detector has a negative control.
const engineCode = (source) => source.split('\n').filter(l => !/^\s*\/\//.test(l))
const probeCallNames = (source) => [...engineCode(source).join('\n').matchAll(/\bprobe\('([^']+)'/g)].map(m => m[1])
const probesRegistered = (source) => {
  const m = /const PROBES = \{([\s\S]*?)\n\}/.exec(source)
  return m ? [...m[1].matchAll(/^\s*'([^']+)'\s*:/gm)].map(x => x[1]) : []
}
const probesMissing = (source) => { const reg = probesRegistered(source); return [...new Set(probeCallNames(source))].filter(n => !reg.includes(n)) }
const seamDefaultLines = (source) => engineCode(source).filter(l => l.includes('simulate.probes') && l.includes('?? '))
const simulateKeys = (source) => [...new Set([...engineCode(source).join('\n').matchAll(/simulate\??\.([A-Za-z_][A-Za-z0-9_]*)/g)].map(m => m[1]))]

await testCase('T86a every probe(x) name used by the engine is registered in PROBES (#86)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T86a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const control = eq('negative control', probesMissing("const PROBES = {\n  'a': 'a',\n}\nawait probe('a', 1)\nawait probe('b', 2)\n"), ['b'])
  if (control) return control
  const error0 = eq('PROBES is populated', probesRegistered(source).length > 0, true)
  if (error0) return error0
  return eq('probe names missing from PROBES', probesMissing(source), []) || { ok: true }
})

await testCase('T86b no `??` on a `simulate.probes` read line in the engine (#86)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T86b: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const control = eq('negative control', seamDefaultLines('const x = simulate.probes.a ?? 1\nconst y = simulate.probes.b\n').length, 1)
  if (control) return control
  return eq('simulate.probes read lines with a ?? default', seamDefaultLines(source), []) || { ok: true }
})

await testCase('T86c the engine reads only simulate.probes (#86)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T86c: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const control = eq('negative control', simulateKeys('simulate.probes.a\nsimulate?.other\n'), ['probes', 'other'])
  if (control) return control
  return eq('simulate keys read by the engine', simulateKeys(source), ['probes']) || { ok: true }
})

// ---------------------------------------------------------------------------
// #182 / #169 — the acceptance checklist as data
// ---------------------------------------------------------------------------

// T182a (#182) — parse(render(x)) deep-equals x. First on the three-item list holding a human-gate item, with the
// rendered lines compared to a hand-written oracle; then as a property over 300 seeded random lists whose texts stress
// the reader (backtick, colon, brackets, angle brackets, bang, dash, em dash, accents, pipe, id and tag fragments).
await testCase('T182a acceptance items round-trip: parse(render(x)) deep-equals x (3-item list with a human gate, then 300 seeded lists)', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T182a')
  const x = fns.numberItems(T182_ITEMS)
  const error1 = eq('numberItems', x, T182_CANON)
  const error2 = eq('parse(render(x))', fns.parseChecklist(fns.renderChecklist(x)), x)
  const error3 = eq('rendered lines against the hand-written oracle', fns.renderChecklist(x).split('\n'), t182BodyLines(T182_ITEMS))
  if (error1 || error2 || error3) return error1 || error2 || error3
  // Negative control: a reader that loses the human-gate flag must NOT reproduce x, so the equality above can fail.
  const flagLost = fns.parseChecklist(fns.renderChecklist(x)).map((it) => ({ ...it, humanGate: false }))
  const control = eq('negative control (a reader that drops the human-gate flag)', JSON.stringify(flagLost) === JSON.stringify(x), false)
  if (control) return control
  // The property. Fragments that the validator must refuse (id comment, tag, checkbox prefix) are in the alphabet:
  // those entries are skipped, so the generator is checked too (refused > 0, kept >= 200).
  let seed = 182
  const rnd = (n) => { seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0; return Math.floor((seed / 4294967296) * n) }
  const alphabet = ['a', 'b', 'Z', '0', '7', ' ', ' ', '`', ':', '[', ']', '<', '>', '!', '-', '-->', '—', 'é', 'à', 'ß', '|', '$', ';', '(', ')', '#',
    '`two words`', '`one`', '- [ ] ', '<!-- ac:9 -->', '[Human-Gate]', ' — proven: ok']
  let kept = 0
  let refused = 0
  let gates = 0
  let spans = 0
  for (let n = 0; n < 300; n++) {
    const entries = []
    for (let k = 1 + rnd(5); k > 0; k--) {
      let text = ''
      for (let c = 1 + rnd(20); c > 0; c--) text += alphabet[rnd(alphabet.length)]
      const entry = { text, humanGate: rnd(2) === 1 }
      if (fns.validateAcceptanceItems([entry]).length > 0) { refused++; continue }
      entries.push(entry)
    }
    if (entries.length === 0) continue
    kept += entries.length
    const items = fns.numberItems(entries)
    gates += items.filter((it) => it.humanGate).length
    spans += items.filter((it) => it.text.includes('`')).length
    const back = fns.parseChecklist(fns.renderChecklist(items))
    if (JSON.stringify(back) !== JSON.stringify(items)) {
      return { ok: false, msg: `list ${n}: parse(render(x)) differs: expected ${JSON.stringify(items)}, got ${JSON.stringify(back)}` }
    }
    const bare = fns.parseChecklist(items.map((it) => fns.renderLine(it, false)).join('\n'))
    if (JSON.stringify(bare) !== JSON.stringify(items)) {
      return { ok: false, msg: `list ${n}: parse of the id-less lines differs: expected ${JSON.stringify(items)}, got ${JSON.stringify(bare)}` }
    }
  }
  if (kept < 200 || refused === 0 || gates === 0 || spans === 0) {
    return { ok: false, msg: `the generator went vacuous: kept=${kept} refused=${refused} gates=${gates} backticked=${spans}` }
  }
  return { ok: true }
})

// T182b (#182) — a body is read back with or without ids (a body opened before #182 keeps parsing): only the checkbox
// lines of the LAST marker pair count (a fenced example pair earlier, a decision-log pair and a stray box are ignored),
// a ticked line keeps its suffix in `text`, a bare checklist without markers parses, a lone start marker reads nothing.
await testCase('T182b parseChecklist reads a body with or without ids to the same items; last marker pair only; ticked suffix kept', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T182b')
  const body = (lines) => [
    '## What this ships', '', 'The block looks like this:', '```',
    '<!-- acceptance:start -->', '- [ ] an example box that must be ignored', '<!-- acceptance:end -->',
    '```', '', '## Acceptance checklist',
    '<!-- acceptance:start -->', ...lines, '<!-- acceptance:end -->', '',
    '<!-- decision-log:start -->', '## Decision log', '- round 0 — REQUIRED_CHANGES (1 blocker)', '<!-- decision-log:end -->', '',
    '- [ ] a stray box outside the block',
  ].join('\n')
  const error1 = eq('with ids', fns.parseChecklist(body(t182Lines(T182_ITEMS))), T182_CANON)
  const error2 = eq('legacy body, no ids', fns.parseChecklist(body(t182Lines(T182_ITEMS, false))), T182_CANON)
  const error3 = eq('CRLF line endings', fns.parseChecklist(body(t182Lines(T182_ITEMS)).split('\n').join('\r\n')), T182_CANON)
  const error4 = eq('bare checklist, no markers', fns.parseChecklist(t182Lines(T182_ITEMS).join('\n')), T182_CANON)
  const error5 = eq('a lone start marker reads nothing', fns.parseChecklist('<!-- acceptance:start -->\n' + t182Lines(T182_ITEMS).join('\n')), [])
  const error6 = eq('empty / absent text', [fns.parseChecklist(''), fns.parseChecklist(undefined), fns.parseChecklist(null)], [[], [], []])
  const proven = ' — proven: `node scripts/guards.cjs` -> 0'
  const error7 = eq('ticked lines keep their suffix', fns.parseChecklist([
    '<!-- acceptance:start -->',
    '- [x] <!-- ac:1 --> ' + T182_ITEMS[0].text + proven,
    '- [X] [human-gate] ' + T182_ITEMS[1].text + proven,
    '<!-- acceptance:end -->',
  ].join('\n')), [
    { id: 1, text: T182_ITEMS[0].text + proven, humanGate: false },
    { id: 2, text: T182_ITEMS[1].text + proven, humanGate: true },
  ])
  const error8 = eq('an id comment keeps its number', fns.parseChecklist('- [ ] <!-- ac:4 --> four\n- [ ] <!-- ac:9 --> [human-gate] nine'), [
    { id: 4, text: 'four', humanGate: false },
    { id: 9, text: 'nine', humanGate: true },
  ])
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || { ok: true }
})

// T182c (#182, closes #169) — a human-gate item that carries a command is not a human gate, refused NOT_CONFORMING then
// passing once amended. The structured `command` field is refused by the script (the plan-check model is permissive
// here); a command written in the item's text passes the script and is refused by the plan-check model (simulated
// NOT_CONFORMING on the first pass, the sentence of HUMAN_GATE_CHECK_NOTE), through the same loop.
await testCase('T182c a human-gate item carrying a command is refused NOT_CONFORMING, then passes once amended (command field by the script, command in the text by the plan check)', async () => {
  const withCommand = T182_ITEMS.map((it) => (it.humanGate ? { ...it, command: 'node scripts/guards.cjs' } : it))
  const r1 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(withCommand), 2: t182Sam(T182_ITEMS) }, planCheck: T182_CONFORMING } })
  const error1 = eq('command field: status', r1.status, 'plan-ready')
  const error2 = eq('command field: refusals', t182Refusals(r1), ['acceptance-items-refused:1'])
  const withSpan = T182_ITEMS.map((it) => (it.humanGate ? { ...it, text: 'the maintainer confirms `node scripts/guards.cjs` is the right check' } : it))
  const judged = 'item 2: a human-gate item whose text holds a command that decides it'
  const refusedTwice = { 1: { verdict: 'NOT_CONFORMING', issues: [judged] }, 2: { verdict: 'NOT_CONFORMING', issues: [judged] } }
  const r2 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(withSpan), 2: t182Sam(withSpan) }, planCheck: refusedTwice } })
  const error3 = eq('command in the text, kept: status', r2.status, 'escalate')
  const error4 = eq('command in the text, kept: the issues are the plan check\'s', r2.planCheckIssues, [judged])
  const error5 = eq('command in the text, kept: no script refusal', t182Refusals(r2), [])
  const amended = { 1: { verdict: 'NOT_CONFORMING', issues: [judged] }, 2: { verdict: 'CONFORMING' } }
  const r3 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(withSpan), 2: t182Sam(T182_ITEMS) }, planCheck: amended } })
  const error6 = eq('command in the text, amended: status', r3.status, 'plan-ready')
  const error7 = eq('command in the text, amended: no script refusal', t182Refusals(r3), [])
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || { ok: true }
})

// T479a (#479) — a read-only confirmation item (one a consumer rule requires) written without its inline citation is
// refused once by the plan check, which hands back the rewritten item, and Sam repairs it in the first amendment round.
// The bound stays: two refusals still escalate plan-not-conforming. A summary/pointer plan is refused twice with a
// remedy that names the `plan` field, not the artifact.
await testCase('T479a a read-only confirmation item without the inline citation is refused once and repaired in the first amendment round', async () => {
  const command = 'gh api repos/o/r/issues/1/parent'
  const bare = { text: 'the parent epic relation of the issue is set', humanGate: false, command }
  const cited = { text: 'the parent epic relation of the issue is set (per the repository rule that orders it, issue comment 1)', humanGate: false, command }
  const rewritten = `item 4: rewrite as "${cited.text}" with command ${command}`
  const refused = { 1: { verdict: 'NOT_CONFORMING', issues: [rewritten] }, 2: { verdict: 'CONFORMING' } }
  const r1 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam([...T182_ITEMS, bare]), 2: t182Sam([...T182_ITEMS, cited]) }, planCheck: refused } })
  const error1 = eq('repaired: status', r1.status, 'plan-ready')
  const refusedTwice = { 1: { verdict: 'NOT_CONFORMING', issues: [rewritten] }, 2: { verdict: 'NOT_CONFORMING', issues: [rewritten] } }
  const r2 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam([...T182_ITEMS, bare]), 2: t182Sam([...T182_ITEMS, bare]) }, planCheck: refusedTwice } })
  const error2 = eq('bound kept: status', r2.status, 'escalate')
  const error3 = eq('bound kept: reason', r2.reason, 'plan-not-conforming')
  const error4 = eq('bound kept: the issues are the plan check\'s', r2.planCheckIssues, [rewritten])
  const summary = { plan: '## Plan\nsummary only, see the artifact\ntargetFiles: none\n' + t752ProofLines(t752Contract(T182_ITEMS)) + '\n', acceptanceItems: t752Contract(T182_ITEMS) }
  const r3 = await run({ mode: 'semi', simulate: { sam: { 1: summary, 2: summary }, planCheck: T182_CONFORMING } })
  const error5 = eq('summary plan: status', r3.status, 'escalate')
  const error6 = includes('summary plan: the remedy names the plan field', String((r3.planCheckIssues || [])[0]), '`plan` field')
  return error1 || error2 || error3 || error4 || error5 || error6 || { ok: true }
})

// T777a (#777) — the plan's line for a box differs from the rendered text of its item (an audit split left the plan on the
// short form, the items on the long one): the refusal names the plan's own line, the rendered one and the single remedy.
// The gate stays strict (the run still escalates plan-not-conforming); only its message changes.
await testCase('T777a a plan line that differs from the rendered text is refused naming both strings and the remedy', async () => {
  const shortForm = '`node scripts/run-flow-suite.cjs` ends with `failed=0`'
  const split = T182_ITEMS.map((it, index) => (index === 2 ? { ...it, text: shortForm + ' and the guards stay green' } : it))
  const sam = t182Sam(split)
  const own = t182Lines(split, true, false)[2].replace(' and the guards stay green', '')
  const planOnShort = { ...sam, plan: sam.plan.replace(t182Lines(split, true, false)[2], own) }
  const r = await run({ mode: 'semi', simulate: { sam: { 1: planOnShort, 2: planOnShort }, planCheck: T182_CONFORMING } })
  const issues = (r.planCheckIssues || []).map(String)
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'plan-not-conforming')
  const different = issues.find((issue) => issue.startsWith('The plan holds a different line for ac:3')) || ''
  const error3 = includes('names the plan line', different, own)
  const error4 = includes('names the rendered line', different, t182Lines(split, true, false)[2])
  const error5 = includes('names the remedy', different, 'make the plan line and acceptanceItems[2].text the same string')
  const fns = t182Block()
  const error6 = fns ? eq('planLineForId finds the line', fns.planLineForId(planOnShort.plan, 3), own) : null
  const error7 = fns ? eq('planLineForId finds nothing for an absent id', fns.planLineForId(planOnShort.plan, 9), null) : null
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || { ok: true }
})

// T777b (#777) — control: a split box whose plan line equals the rendered text (the short form in both) passes the plan check.
await testCase('T777b a plan line equal to the rendered text of a split box passes the plan check', async () => {
  const split = T182_ITEMS.map((it, index) => (index === 2 ? { ...it, text: '`node scripts/run-flow-suite.cjs` ends with `failed=0`' } : it))
  const r = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(split) }, planCheck: T182_CONFORMING } })
  return eq('status', r.status, 'plan-ready') || { ok: true }
})

// T182d (#182) — a genuine human gate (a judgement, no command) passes the plan gate untouched, and the block the
// script rendered reaches Nick verbatim, ids and tag included. An LGTM carries its `boxes` (#183: without them no box is
// proven, see T183n); the payload then carries them mapped by id.
await testCase('T182d a genuine human-gate item passes the plan gate; the rendered block reaches Nick verbatim', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam(T182_ITEMS) }, prBody: t182GateTickedBody(), morgan: [{ verdict: 'LGTM', boxes: [{ id: 1, proven: true, proof: 'p1' }, { id: 2, proven: true, proof: 'p2' }, { id: 3, proven: true, proof: 'p3' }] }] } })
  const p = String(r.nickPromptPreview || '')
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('refusals', t182Refusals(r), [])
  const error3 = includes('Nick prompt carries the rendered lines', p, t182Lines(T182_ITEMS).join('\n'))
  const error4 = includes('Nick prompt asks for them verbatim', p, 'paste exactly these lines between the markers')
  const error5 = eq('boxes ids', (r.boxes || []).map((b) => b.id), [1, 2, 3])
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})

// T182e (#182) — Morgan returns boxes [{ id, proven, proof }]; the script maps them by id to the rendered items and the
// payload carries them in item order. An id no item carries (9) is dropped and traced; the proof strings travel verbatim.
await testCase('T182e Morgan boxes are mapped by id to the rendered items, in item order; an unknown id is dropped and traced', async () => {
  const gateLine = t182Lines(T182_ITEMS)[1]
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam(T182_ITEMS) },
      morgan: [{
        verdict: 'REQUIRED_CHANGES',
        items: [gateLine],
        boxes: [
          { id: 3, proven: true, proof: 'failed=0' },
          { id: 1, proven: true, proof: '$ node scripts/guards.cjs\n0' },
          { id: 9, proven: true, proof: 'no such box' },
          { id: 2, proven: false, proof: '' },
        ],
      }],
    },
  })
  const error1 = eq('status', r.status, 'ready-pending-human')
  const error2 = eq('boxes', r.boxes, [
    { id: 1, text: T182_ITEMS[0].text, humanGate: false, proven: true, proof: '$ node scripts/guards.cjs\n0' },
    { id: 2, text: T182_ITEMS[1].text, humanGate: true, proven: false, proof: '' },
    { id: 3, text: T182_ITEMS[2].text, humanGate: false, proven: true, proof: 'failed=0' },
  ])
  const error3 = includes('trace', r.trace || [], 'boxes-unknown-id:9')
  const error4 = (r.trace || []).some((t) => String(t).startsWith('boxes-missing:')) ? { ok: false, msg: `unexpected boxes-missing in ${JSON.stringify(r.trace)}` } : null
  return error1 || error2 || error3 || error4 || { ok: true }
})

// T182f (#182, #169) — the refusal is not a one-off: a gate item that carries a `command` field is refused on every
// attempt, so the existing escalation applies (plan-not-conforming) and names the item and the command. Controls: the
// same command written only in the gate item's text passes the script (the plan-check model, permissive here, judges
// it), and a proven item may carry its command.
await testCase('T182f a human-gate item with a command field is refused on every attempt -> escalate plan-not-conforming; the command in the text alone and a proven item with a command pass the script', async () => {
  const commandField = [{ text: 'the maintainer reads the output and judges the wording', humanGate: true, command: 'node -e "1"' }]
  const r1 = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam(commandField), 2: t182Sam(commandField) }, planCheck: T182_CONFORMING } })
  const first = String((r1.planCheckIssues || [])[0] || '')
  const error1 = eq('status', r1.status, 'escalate')
  const error2 = eq('reason', r1.reason, 'plan-not-conforming')
  const error3 = includes('planCheckIssues[0] names the item', first, 'item 1')
  const error4 = includes('planCheckIssues[0] quotes the command', first, 'node -e "1"')
  const error5 = eq('refusals', t182Refusals(r1), ['acceptance-items-refused:1', 'acceptance-items-refused:2'])
  const inText = [{ text: 'the maintainer reads `node -e "1"` and judges the wording', humanGate: true }]
  const r2 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(inText) }, planCheck: T182_CONFORMING } })
  const error6 = eq('command in the text only: status', r2.status, 'plan-ready')
  const error7 = eq('command in the text only: refusals', t182Refusals(r2), [])
  const proven = [{ text: '`bash scripts/x.sh` exits 0', humanGate: false, command: 'bash scripts/x.sh' }]
  const r3 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(proven) }, planCheck: T182_CONFORMING } })
  const error8 = eq('proven item with a command: status', r3.status, 'plan-ready')
  const error9 = eq('proven item with a command: refusals', t182Refusals(r3), [])
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || error9 || { ok: true }
})

// T182g (#182, #169) — the validator as a table: every refused shape names its item number, every accepted shape returns [].
await testCase('T182g validateAcceptanceItems: each refused shape names its item, each accepted shape passes', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T182g')
  const refused = [
    ['not an array', 'a string', 'non-empty array'],
    ['an object, not an array', {}, 'non-empty array'],
    ['an empty array', [], 'non-empty array'],
    ['an entry without text', [{ humanGate: false }], 'item 1: must be an object with a string text'],
    ['a null entry', [{ text: 'ok' }, null], 'item 2: must be an object with a string text'],
    ['a non-string text', [{ text: 5 }], 'item 1: must be an object with a string text'],
    ['a blank text', [{ text: '   ' }], 'item 1: text must be one non-empty line'],
    ['a two-line text', [{ text: 'first\nsecond' }], 'item 1: text must be one non-empty line'],
    ['a checkbox prefix in the text', [{ text: 'ok' }, { text: '- [ ] already a box' }], 'item 2: text must not carry'],
    ['an id comment in the text', [{ text: '<!-- ac:1 --> already numbered' }], 'item 1: text must not carry'],
    ['a non-boolean humanGate', [{ text: 'ok', humanGate: 'yes' }], 'item 1: humanGate must be true or false'],
    ['a non-string command', [{ text: 'ok', command: 5 }], 'item 1: command must be a string'],
    ['a gate item with a command', [{ text: 'a person judges it', humanGate: true, command: 'node x.js' }], 'item 1: flagged humanGate but carries the command `node x.js`'],
    ['a gate item with a padded command', [{ text: 'ok' }, { text: 'a person judges it', humanGate: true, command: '  mvn test ' }], 'item 2: flagged humanGate but carries the command `mvn test`'],
  ]
  for (const [label, entries, want] of refused) {
    const issues = fns.validateAcceptanceItems(entries)
    if (issues.length === 0 || !issues[0].includes(want)) return { ok: false, msg: `${label}: expected an issue including ${JSON.stringify(want)}, got ${JSON.stringify(issues)}` }
  }
  const accepted = [
    ['plain items', [{ text: 'plain', humanGate: false }, { text: 'second' }]],
    ['a command on a non-gate item', [{ text: '`bash x.sh` exits 0', humanGate: false, command: 'bash x.sh' }]],
    ['a blank command on a gate item', [{ text: 'a person judges it', humanGate: true, command: '  ' }]],
    ['a single-token span on a gate item', [{ text: 'a person reads `README.md` first', humanGate: true }]],
    ['an unterminated backtick on a gate item', [{ text: 'a person reads `README.md and then judges', humanGate: true }]],
    ['a command in a gate item\'s text (the plan check judges it)', [{ text: 'a person runs `bash x.sh` first', humanGate: true }]],
    ['a command on an item whose humanGate is false', [{ text: 'a person judges it', humanGate: false, command: 'dotnet test' }]],
    ['an arrow inside the text', [{ text: 'the --> arrow is fine', humanGate: false }, { text: 'so is this --> one', humanGate: true }]],
    ['the tag at the end of the text, any case', [{ text: 'judge it [Human-Gate]' }]],
  ]
  for (const [label, entries] of accepted) {
    const issues = fns.validateAcceptanceItems(entries)
    if (issues.length !== 0) return { ok: false, msg: `${label}: expected no issue, got ${JSON.stringify(issues)}` }
  }
  const both = fns.validateAcceptanceItems([{ text: '' }, { text: 'fine' }, { text: 'x', humanGate: 'no' }])
  const error1 = eq('one issue per bad item, in item order', both.map((s) => s.split(':')[0]), ['item 1', 'item 3'])
  return error1 || { ok: true }
})

// T626a (#626) — a marker is refused only at the START of the text (where the rendering collides); a mention elsewhere is accepted and survives parse(render(x)).
await testCase('T626a acceptance text: a leading marker is refused with its name, a mention elsewhere is accepted and round-trips', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T626a')
  const mentions = [
    { text: 'mentions the [human-gate] tag mid-sentence' },
    { text: 'a trailing mention of the [Human-Gate]' },
    { text: 'an id mention <!-- ac:7 --> inside the sentence' },
  ]
  const mentionError = eq('mentions are accepted', fns.validateAcceptanceItems(mentions), [])
  if (mentionError) return mentionError
  const leading = [
    ['- [ ] x', 'the "- [ ]" prefix'],
    ['<!-- ac:3 --> x', 'an "<!-- ac:N -->" id'],
    ['[human-gate] x', 'the [human-gate] tag'],
    ['[Human-Gate] x', 'the [human-gate] tag'],
  ]
  const messages = []
  for (const [text, name] of leading) {
    const issues = fns.validateAcceptanceItems([{ text }])
    const message = issues[0] || ''
    if (issues.length !== 1 || !message.includes('item 1: text must not carry') || !message.includes(name) || !message.includes('at its start')) {
      return { ok: false, msg: `${text}: expected one issue naming ${name} at its start, got ${JSON.stringify(issues)}` }
    }
    messages.push(message)
  }
  const differError = eq('the three leading messages differ', new Set(messages.slice(0, 3)).size, 3)
  if (differError) return differError
  const plain = { id: 1, text: 'mentions the [human-gate] tag mid-sentence', humanGate: false }
  const plainError = eq('non-gate mention round-trips', fns.parseChecklist(fns.renderLine(plain)), [plain])
  if (plainError) return plainError
  const gate = { ...plain, humanGate: true }
  return eq('gate mention round-trips', fns.parseChecklist(fns.renderLine(gate)), [gate]) || { ok: true }
})

// T182h (#182) — source-anchored: the new text is interpolated where the contract needs it, once per site, and the two
// prompt notes vanish without a block so a legacy run's prompts stay byte-identical.
await testCase('T182h source: ACCEPTANCE_ITEMS_RULE once, the Nick note once, the Morgan note twice, the human-gate note twice; notes are empty without a block', async () => {
  const source = SUITE_ARGS.fpSource
  const fns = t182Block()
  if (!source || !fns) return t182Skip('T182h')
  const count = (needle) => source.split(needle).length - 1
  const error1 = eq('ACCEPTANCE_ITEMS_RULE interpolations (Sam prompt)', count('${ACCEPTANCE_ITEMS_RULE}'), 1)
  const error2 = eq('nickBlockNote interpolations (Nick prompt)', count('${nickBlockNote(acceptanceBlock)}'), 1)
  const error3 = eq('morganBoxesNote interpolations (initial + re-review)', count('${morganBoxesNote(acceptanceBlock)}'), 2)
  // #727: the plan-check prompt is a function (planCheckPrompt): its site interpolates the `humanGateNote` parameter, the call site passes the constant.
  const error4 = eq('HUMAN_GATE_CHECK_NOTE interpolations (plan-audit) + plan-check parameter and call site', [count('${HUMAN_GATE_CHECK_NOTE}'), count('${humanGateNote}'), count('planCheckPrompt(issue, samPlan, READ_ONLY_CONFIRMATION_RULE, HUMAN_GATE_CHECK_NOTE, itemEntries, accepted, (text) => defence(\'plan\', text), assumption.declared)')], [1, 1, 1])
  const rule = source.split('\n').find((l) => l.startsWith('const ACCEPTANCE_ITEMS_RULE = ')) || ''
  const missing = ['acceptanceItems', '<!-- ac:N -->', '[human-gate]', 'a command written in its text is judged by the plan check'].filter((w) => !rule.includes(w))
  const error5 = missing.length ? { ok: false, msg: `ACCEPTANCE_ITEMS_RULE lacks ${JSON.stringify(missing)}` } : null
  const error6 = eq('both notes are empty without a block', [fns.nickBlockNote(''), fns.nickBlockNote(undefined), fns.morganBoxesNote(''), fns.morganBoxesNote(undefined)], ['', '', '', ''])
  const block = t182Lines(T182_ITEMS).join('\n')
  const error7 = includes('Nick note carries the block', fns.nickBlockNote(block), block)
  const error8 = includes('Morgan note carries the block', fns.morganBoxesNote(block), block)
  const error9 = includes('Morgan note names the id comment', fns.morganBoxesNote(block), '<!-- ac:n --> comment included')
  const error10 = includes('Morgan note asks for the boxes', fns.morganBoxesNote(block), 'return boxes')
  const error11 = includes('Sam schema carries acceptanceItems', source, '    acceptanceItems: {\n      type: \'array\',')
  const error12 = includes('Morgan schema carries boxes', source, '    boxes: {\n      type: \'array\',')
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || error9 || error10 || error11 || error12 || { ok: true }
})

// T182i (#153, #182) — the plan gate judges the returned text: a summary plan that lacks the rendered item lines is
// refused without a plan-check call (one sentence plus one line per item to write), the id comment being optional.
await testCase('T182i a summary-only plan is refused with one line per missing item; a plan holding the lines without ids passes', async () => {
  const summary = { plan: '## Plan\nsummary only\ntargetFiles: none\n' + t752ProofLines(t752Contract(T182_ITEMS)), acceptanceItems: t752Contract(T182_ITEMS) }
  const r1 = await run({ mode: 'auto', simulate: { sam: { 1: summary, 2: summary }, planCheck: T182_CONFORMING } })
  const issues = r1.planCheckIssues || []
  const error1 = eq('status', r1.status, 'escalate')
  const error2 = eq('reason', r1.reason, 'plan-not-conforming')
  const error3 = eq('planCheckIssues.length', issues.length, 1 + T182_ITEMS.length)
  const error4 = includes('planCheckIssues[1] names the first line to write', String(issues[1] || ''), t182Lines(T182_ITEMS, true, false)[0])
  const r2 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(T182_ITEMS, false) }, planCheck: T182_CONFORMING } })
  const error5 = eq('lines without ids: status', r2.status, 'plan-ready')
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})

// T307a-c (#307) — the script refuses Sam's `targetFiles` before any model call: empty without the explicit
// `targetFiles: none` line, above the cap of 25 (named, never truncated); the controls pass.
const T307_ITEMS = [{ text: '`node scripts/guards.cjs; echo $?` prints `0` as its last line' }]
const t307Sam = (extraPlanLine, targetFiles) => ({
  ...t182Sam(T307_ITEMS),
  plan: '## Plan\n| file | change |\n| workflows/x.js | edit |\n' + (extraPlanLine ? extraPlanLine + '\n' : '') + '\n## Acceptance checklist\n' + t182Lines(T307_ITEMS).join('\n') + '\n',
  ...(targetFiles ? { targetFiles } : {}),
})
await testCase('T307a a plan naming files in its table with an empty targetFiles and no `targetFiles: none` line is refused NOT_CONFORMING', async () => {
  const sam = t307Sam('', null)
  const r = await run({ mode: 'auto', simulate: { sam: { 1: sam, 2: sam }, planCheck: T182_CONFORMING } })
  const verdict1 = eq('status', r.status, 'escalate')
  const verdict2 = eq('reason', r.reason, 'plan-not-conforming')
  const verdict3 = includes('planCheckIssues[0] names targetFiles', String((r.planCheckIssues || [])[0] || ''), 'targetFiles')
  const verdict4 = (r.trace || []).some((t) => String(t).startsWith('plan-targets-refused:')) ? null : { ok: false, msg: 'no plan-targets-refused trace' }
  return verdict1 || verdict2 || verdict3 || verdict4 || { ok: true }
})
await testCase('T307b more than 25 targets are refused by name, not truncated', async () => {
  const many = Array.from({ length: 26 }, (_, index) => `docs/file-${index}.md`)
  const sam = t307Sam('', many)
  const r = await run({ mode: 'auto', simulate: { sam: { 1: sam, 2: sam }, planCheck: T182_CONFORMING } })
  const issue0 = String((r.planCheckIssues || [])[0] || '')
  const verdict1 = eq('status', r.status, 'escalate')
  const verdict2 = eq('reason', r.reason, 'plan-not-conforming')
  const verdict3 = includes('issue names the count', issue0, '26')
  const verdict4 = includes('issue names the cap', issue0, 'cap of 25')
  return verdict1 || verdict2 || verdict3 || verdict4 || { ok: true }
})
await testCase('T307c controls: an explicit `targetFiles: none` line with an empty list, and exactly 25 targets, both pass the script', async () => {
  const none = t307Sam('targetFiles: none', null)
  const r1 = await run({ mode: 'semi', simulate: { sam: { 1: none }, planCheck: T182_CONFORMING } })
  const verdict1 = eq('none line: status', r1.status, 'plan-ready')
  const exactly = t307Sam('', Array.from({ length: 25 }, (_, index) => `docs/file-${index}.md`))
  const r2 = await run({ mode: 'semi', simulate: { sam: { 1: exactly }, planCheck: T182_CONFORMING } })
  const verdict2 = eq('25 targets: status', r2.status, 'plan-ready')
  return verdict1 || verdict2 || { ok: true }
})

// T815a-c (#815) — with `config.docsPaths` set, a plan without a usable `docs-touched:` line is refused before any model call;
// the two accepted forms pass; without `docsPaths` nothing is asked.
const t815Run = (documentLine, config, mode) => {
  const base = t182Sam(T307_ITEMS)
  const sam = { ...base, plan: base.plan + (documentLine ? documentLine + '\n' : '') }
  return run({ mode, ...(config ? { config } : {}), simulate: { sam: { 1: sam, 2: sam }, planCheck: T182_CONFORMING } })
}
await testCase('T815a docsPaths set and no docs-touched line: refused NOT_CONFORMING with the plan-docs-touched-refused trace', async () => {
  const r = await t815Run('', { docsPaths: ['docs/'] }, 'auto')
  const verdict1 = eq('status', r.status, 'escalate')
  const verdict2 = eq('reason', r.reason, 'plan-not-conforming')
  const verdict3 = includes('issue names the line', String((r.planCheckIssues || [])[0] || ''), 'docs-touched')
  const verdict4 = (r.trace || []).some((t) => String(t).startsWith('plan-docs-touched-refused:')) ? null : { ok: false, msg: 'no plan-docs-touched-refused trace' }
  return verdict1 || verdict2 || verdict3 || verdict4 || { ok: true }
})
await testCase('T815b docsPaths set: a named passage and `none — <reason>` both pass; a bare `none` is refused', async () => {
  const named = await t815Run('docs-touched: docs/a.md intro', { docsPaths: ['docs/'] }, 'semi')
  const verdict1 = eq('named: status', named.status, 'plan-ready')
  const none = await t815Run('docs-touched: none — internal refactor', { docsPaths: ['docs/'] }, 'semi')
  const verdict2 = eq('none with reason: status', none.status, 'plan-ready')
  const bare = await t815Run('docs-touched: none', { docsPaths: ['docs/'] }, 'auto')
  const verdict3 = eq('bare none: reason', bare.reason, 'plan-not-conforming')
  return verdict1 || verdict2 || verdict3 || { ok: true }
})
await testCase('T815c state preservation: without docsPaths a plan with no docs-touched line passes and no docs trace is written', async () => {
  const r = await t815Run('', null, 'semi')
  const verdict1 = eq('status', r.status, 'plan-ready')
  const verdict2 = (r.trace || []).some((t) => String(t).startsWith('plan-docs-touched-refused:')) ? { ok: false, msg: 'unexpected docs trace' } : null
  return verdict1 || verdict2 || { ok: true }
})

// T182j (#182, #763) — state preservation: a resume whose plan text has no ids (an older PR, the documented path) and a Morgan
// verdict that carries `boxes` anyway keep the pre-#182 path. No rendered block for Nick, no `boxes` on the payload, no new trace.
// (The Sam stage no longer has a legacy shape: it is refused, T763a.)
await testCase('T182j plan text without ids (older PR): no rendered block for Nick, no boxes on the payload, no boxes- or acceptance-items- trace', async () => {
  const r = await run({ mode: 'auto', entryStage: 'dev', planText: '## Plan\n1. change it\ntargetFiles: none\n\n## Acceptance checklist\n- [ ] an item with no id\n', simulate: { morgan: [{ verdict: 'LGTM', boxes: [{ id: 1, proven: true, proof: 'x' }] }] } })
  const error1 = eq('status', r.status, 'ready')
  const error2 = String(r.nickPromptPreview || '').includes('rendered the acceptance checklist') ? { ok: false, msg: 'Nick prompt carries a rendered block on the legacy path' } : null
  const error3 = eq('boxes', r.boxes, undefined)
  const bad = (r.trace || []).find((t) => String(t).startsWith('boxes-') || String(t).startsWith('acceptance-items-'))
  const error4 = bad ? { ok: false, msg: `unexpected trace entry ${JSON.stringify(bad)}` } : null
  return error1 || error2 || error3 || error4 || { ok: true }
})

// T182k (#97, #182) — the plan-amendment round takes the checklist as items too: the amended items are checked and
// rendered, and with the legacy string emptied they alone feed the acceptance-block sync (ready). A refused amendment
// (a gate item with a command) is not synced: the existing acceptance-sync-failed escalation, no new reason.
await testCase('T182k plan amendment with items: valid items feed the sync (ready); a refused amendment -> escalate acceptance-sync-failed', async () => {
  const wording = t182Lines(T182_ITEMS)[0]
  const r1 = await run({
    mode: 'auto',
    maxPlanAmendRounds: 1,
    simulate: {
      // No human gate here: the amendment re-renders the block with every box open, so a gate a person had ticked is open again.
      sam: { 1: t182Sam(T182_ITEMS.map((index) => ({ ...index, humanGate: false }))) },
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: [wording], itemOwners: [{ item: wording, itemOwner: 'checklist-wording-defect', proof: 'the command prints 1, the item says 0' }] },
        { verdict: 'LGTM', boxes: [{ id: 1, proven: true, proof: 'p1' }, { id: 2, proven: true, proof: 'p2' }, { id: 3, proven: true, proof: 'p3' }] },
      ],
    },
  })
  const error1 = eq('valid amendment: status', r1.status, 'ready')
  const error2 = includes('valid amendment: trace', r1.trace || [], 'plan-amend-round:1')
  const refused = [{ text: 'a person judges it', humanGate: true, command: 'node scripts/guards.cjs' }]
  const r2 = await run({
    mode: 'auto',
    maxPlanAmendRounds: 1,
    simulate: {
      sam: { 1: t182Sam(T182_ITEMS), 2: { acceptanceItems: refused }, '2.2': { acceptanceItems: refused } },
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['fix the null guard'] },
        { verdict: 'REQUIRED_CHANGES', items: [wording], itemOwners: [{ item: wording, itemOwner: 'plan-defect', proof: 'the plan step never names the command' }] },
      ],
    },
  })
  const error3 = eq('refused amendment: status', r2.status, 'escalate')
  const error4 = eq('refused amendment: reason', r2.reason, 'acceptance-sync-failed')
  return error1 || error2 || error3 || error4 || { ok: true }
})

// T752a-b (#752, P-01) — an amended checklist the plan contract refuses goes back to Sam (at most maxPlanAttempts attempts)
// instead of ending the run; a second answer that conforms is synced, one that is refused again escalates as before.
await testCase('T752a an amendment refused by the plan contract returns to Sam; the conforming second answer is synced (ready)', async () => {
  const items = T182_ITEMS.map((item) => ({ ...item, humanGate: false }))
  const amendedText = '`node scripts/guards.cjs > /dev/null; echo "exit=$?"` prints `exit=0`'
  const amended = items.map((item, index) => (index === 0 ? { ...item, text: amendedText } : item))
  const wording = t182Lines(items)[0]
  const noType = t182Sam(amended).acceptanceItems.map(({ type, ...rest }) => rest)
  const r = await run({
    mode: 'auto',
    maxPlanAmendRounds: 1,
    simulate: {
      sam: { 1: t182Sam(items), 2: { acceptanceItems: noType }, '2.2': t182Sam(amended) },
      prBody: 'Closes #752\n\n<!-- acceptance:start -->\n' + t182Lines(items).join('\n') + '\n<!-- acceptance:end -->\n',
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['fix the null guard'] },
        { verdict: 'REQUIRED_CHANGES', items: [wording], itemOwners: [{ item: wording, itemOwner: 'checklist-wording-defect', proof: 'the command prints 1, the item says 0' }] },
        { verdict: 'LGTM', boxes: [{ id: 1, proven: true, proof: 'p1' }, { id: 2, proven: true, proof: 'p2' }, { id: 3, proven: true, proof: 'p3' }] },
      ],
    },
  })
  const preview = String(r.prBodyPreview ?? '')
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('trace', r.trace || [], 'plan-amend-refused:2:1')
  // #753: the second, conforming answer is accepted, but its items are ignored: the published list stays in the body.
  const error3 = includes('trace', r.trace || [], 'plan-amend-list-kept:2')
  const error4 = preview.includes(items[0].text) && !preview.includes(amendedText) ? null : { ok: false, msg: `prBodyPreview must keep the published item 1: ${JSON.stringify(preview)}` }
  return error1 || error2 || error3 || error4 || { ok: true }
})
await testCase('T752b an amendment refused by the plan contract on every attempt escalates acceptance-sync-failed after maxPlanAttempts', async () => {
  const items = T182_ITEMS.map((item) => ({ ...item, humanGate: false }))
  const wording = t182Lines(items)[0]
  const noType = t182Sam(items).acceptanceItems.map(({ type, ...rest }) => rest)
  const r = await run({
    mode: 'auto',
    maxPlanAmendRounds: 1,
    maxPlanAttempts: 3,
    simulate: {
      sam: { 1: t182Sam(items), 2: { acceptanceItems: noType }, '2.2': { acceptanceItems: noType }, '2.3': { acceptanceItems: noType } },
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['fix the null guard'] },
        { verdict: 'REQUIRED_CHANGES', items: [wording], itemOwners: [{ item: wording, itemOwner: 'plan-defect', proof: 'the plan step never names the command' }] },
      ],
    },
  })
  const refusals = (r.trace || []).filter((t) => String(t).startsWith('plan-amend-refused:'))
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'acceptance-sync-failed')
  const error3 = eq('refused attempts before the last', refusals, ['plan-amend-refused:2:1', 'plan-amend-refused:2:2'])
  return error1 || error2 || error3 || { ok: true }
})

// T763a/b (#763) — a Sam return with no `acceptanceItems` is refused: in the plan loop (the NOT_CONFORMING loop, then the
// escalate plan-not-conforming) and in the plan amendment round (back to Sam, then acceptance-sync-failed). No legacy string is read.
await testCase('T763a a Sam return without acceptanceItems is refused in the plan loop on every attempt: escalate plan-not-conforming, no plan-check call', async () => {
  const r = await run({
    mode: 'auto',
    maxPlanAttempts: 2,
    simulate: {
      sam: { 1: { acceptanceItems: null }, 2: { acceptanceItems: null } },
      planCheck: T182_CONFORMING,
    },
  })
  const absent = (r.trace || []).filter((t) => String(t).startsWith('plan-items-absent:'))
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'plan-not-conforming')
  const error3 = eq('one refusal per attempt', absent, ['plan-items-absent:1', 'plan-items-absent:2'])
  const error4 = eq('the refusal names the missing field and its remedy', (r.planCheckIssues || []).length === 1 && r.planCheckIssues[0].includes('has no `acceptanceItems`') && r.planCheckIssues[0].includes('docs/consumer-reference.md (plan-not-conforming)'), true)
  return error1 || error2 || error3 || error4 || { ok: true }
})

await testCase('T763b a plan amendment returned without acceptanceItems is sent back to Sam, then escalates acceptance-sync-failed after maxPlanAttempts', async () => {
  const items = T182_ITEMS.map((item) => ({ ...item, humanGate: false }))
  const wording = t182Lines(items)[0]
  const r = await run({
    mode: 'auto',
    maxPlanAmendRounds: 1,
    maxPlanAttempts: 3,
    simulate: {
      sam: { 1: t182Sam(items), 2: { acceptanceItems: null }, '2.2': { acceptanceItems: null }, '2.3': { acceptanceItems: null } },
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['fix the null guard'] },
        { verdict: 'REQUIRED_CHANGES', items: [wording], itemOwners: [{ item: wording, itemOwner: 'plan-defect', proof: 'the plan step never names the command' }] },
      ],
    },
  })
  const absent = (r.trace || []).filter((t) => String(t).startsWith('plan-amend-items-absent:'))
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'acceptance-sync-failed')
  const error3 = eq('one refusal per attempt', absent, ['plan-amend-items-absent:2:1', 'plan-amend-items-absent:2:2', 'plan-amend-items-absent:2:3'])
  return error1 || error2 || error3 || { ok: true }
})

// T182l-n (#182, PR #190 review) — the `semi` flow stops at plan-ready and the Lead relaunches at entryStage dev
// (then review) with `planText`: no Plan phase runs in that process, so the items are rebuilt from the plan's
// `<!-- ac:N -->` lines. The plan also holds a task list without ids, which must not become an item.
const t182PlanText = (ids = true) => '## Plan\n- [ ] step one: a task, not an acceptance item\n\n' + t182Sam(T182_ITEMS, ids).plan
await testCase('T182l a semi relaunch at entryStage dev with an id-bearing planText: the rebuilt block reaches Nick', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T182l')
  const r = await run({ mode: 'semi', entryStage: 'dev', planText: t182PlanText(), simulate: { prBody: t182GateTickedBody(), morgan: [{ verdict: 'LGTM', boxes: [{ id: 1, proven: true, proof: 'p1' }, { id: 2, proven: true, proof: 'p2' }, { id: 3, proven: true, proof: 'p3' }] }] } })
  const p = String(r.nickPromptPreview || '')
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('Nick prompt carries exactly the rendered block', p, fns.nickBlockNote(t182Lines(T182_ITEMS).join('\n')))
  const error3 = p.includes('step one') ? { ok: false, msg: 'a task-list line without an id reached the Nick prompt' } : null
  // The reader itself: a checklist written twice (artifact + index copy) keeps one item per id, and a plan without any
  // id yields null (the legacy path). A malformed id comment inside the checklist yields null too (all or nothing, T182r).
  const twice = t182PlanText() + '\n## Index copy\n' + t182Lines(T182_ITEMS).join('\n') + '\n'
  const error4 = eq('itemsFromPlan: one item per id', fns.itemsFromPlan(twice), T182_CANON)
  const error5 = eq('itemsFromPlan: no id -> null', [fns.itemsFromPlan(t182PlanText(false)), fns.itemsFromPlan(''), fns.itemsFromPlan(undefined)], [null, null, null])
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})
await testCase('T182m a semi relaunch at entryStage review with an id-bearing planText: Morgan boxes are mapped by id', async () => {
  const r = await run({
    mode: 'semi',
    entryStage: 'review',
    prNumber: 190,
    planText: t182PlanText(),
    simulate: {
      morgan: [{
        verdict: 'REQUIRED_CHANGES',
        items: [t182Lines(T182_ITEMS)[1]],
        boxes: [{ id: 2, proven: false, proof: '' }, { id: 1, proven: true, proof: '0' }, { id: 3, proven: true, proof: 'failed=0' }],
      }],
    },
  })
  const error1 = eq('status', r.status, 'ready-pending-human')
  const error2 = eq('boxes', r.boxes, [
    { id: 1, text: T182_ITEMS[0].text, humanGate: false, proven: true, proof: '0' },
    { id: 2, text: T182_ITEMS[1].text, humanGate: true, proven: false, proof: '' },
    { id: 3, text: T182_ITEMS[2].text, humanGate: false, proven: true, proof: 'failed=0' },
  ])
  const bad = (r.trace || []).find((t) => String(t).startsWith('boxes-'))
  const error3 = bad ? { ok: false, msg: `unexpected trace entry ${JSON.stringify(bad)}` } : null
  return error1 || error2 || error3 || { ok: true }
})
await testCase('T182n a relaunch with a legacy planText (no ids): no rendered block for Nick, no boxes from Morgan', async () => {
  const r1 = await run({ mode: 'semi', entryStage: 'dev', planText: t182PlanText(false), simulate: { morgan: [{ verdict: 'LGTM' }] } })
  const error1 = eq('dev: status', r1.status, 'ready')
  const error2 = String(r1.nickPromptPreview || '').includes('rendered the acceptance checklist') ? { ok: false, msg: 'Nick prompt carries a rendered block for a legacy plan' } : null
  const r2 = await run({
    mode: 'semi',
    entryStage: 'review',
    prNumber: 190,
    planText: t182PlanText(false),
    simulate: { morgan: [{ verdict: 'LGTM', boxes: [{ id: 1, proven: true, proof: 'x' }] }] },
  })
  const error3 = eq('review: status', r2.status, 'ready')
  const error4 = eq('review: boxes', r2.boxes, undefined)
  const bad = [...(r1.trace || []), ...(r2.trace || [])].find((t) => String(t).startsWith('boxes-'))
  const error5 = bad ? { ok: false, msg: `unexpected trace entry ${JSON.stringify(bad)}` } : null
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})

// T182o-p (#169, PR #190 review) — the human-gate validator checks structure: the #169 incident, double-backtick
// commands, a path, a flag or a pipe written in a gate item's text all pass the script (the plan-check model judges a
// command in the text, HUMAN_GATE_CHECK_NOTE); the same item carrying that command in its `command` field is refused,
// quoting it. UI copy, a Markdown heading and a judgement pass either way.
const T182_INCIDENT = 'Visual check: the PR body pastes verbatim the output of node -e \'…render(…, { locale: "fr-FR" })\' … and the human confirms both'
const T182_UI_COPY = 'The empty-state copy `No items yet` reads naturally on a small screen'
const T182_HEADING = 'The `## What this ships` section reads well to a third party'
await testCase('T182o validator: a command in a gate item\'s text passes the script, the same command in its command field is refused; UI copy, a heading and a judgement pass', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T182o')
  const gate = (text, command) => fns.validateAcceptanceItems([command === undefined ? { text, humanGate: true } : { text, humanGate: true, command }])
  const commands = [
    ['the #169 incident (bare invocation)', T182_INCIDENT, 'node -e \'…render(…, { locale: "fr-FR" })\''],
    ['a double-backtick command', 'the maintainer judges the output of ``npm test`` by eye', 'npm test'],
    ['a double-backtick span holding a backtick', 'a person reads ``git log --format=`%h` `` and judges', 'git log --format=`%h`'],
    ['a span whose first word is a path', 'a person runs `./build.sh release` and looks', './build.sh release'],
    ['a span with a flag', 'a person runs `mytool --dry-run` and looks', 'mytool --dry-run'],
    ['a span with a pipe', 'a person reads `cat x | head` and judges', 'cat x | head'],
    ['a bare executable then a path', 'a person runs bash scripts/x.sh and judges the colours', 'bash scripts/x.sh'],
  ]
  for (const [label, text, command] of commands) {
    const inText = gate(text)
    if (inText.length !== 0) return { ok: false, msg: `${label}, in the text only: expected no refusal from the script, got ${JSON.stringify(inText)}` }
    const inField = gate(text, command)
    if (inField.length !== 1 || !inField[0].startsWith('item 1: flagged humanGate but carries the command') || !inField[0].includes(command)) {
      return { ok: false, msg: `${label}, in the command field: expected one refusal quoting ${JSON.stringify(command)}, got ${JSON.stringify(inField)}` }
    }
  }
  const accepted = [
    ['UI copy in backticks', T182_UI_COPY],
    ['a Markdown heading in backticks', T182_HEADING],
    ['a genuine judgement', 'the maintainer confirms the plan wording reads well'],
    ['a judgement naming a file', 'the maintainer reads `scripts/lead-merge.sh` and judges the wording'],
    ['a judgement with an executable name as prose', 'the release notes say node 22 is the floor, the maintainer agrees'],
    ['a breadcrumb in backticks', 'on the device, `Settings > Privacy > Camera` lists the app'],
  ]
  for (const [label, text] of accepted) {
    const issues = gate(text)
    if (issues.length !== 0) return { ok: false, msg: `${label}: expected no issue, got ${JSON.stringify(issues)}` }
  }
  return { ok: true }
})
await testCase('T182p plan gate: the #169 incident carried as a command field is refused NOT_CONFORMING then passes once amended; written in the text only, it reaches the plan check; UI-copy and heading gates pass first time', async () => {
  const incident = T182_ITEMS.map((it) => (it.humanGate ? { ...it, command: 'node -e \'…render(…, { locale: "fr-FR" })\'' } : it))
  const r1 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(incident), 2: t182Sam(T182_ITEMS) }, planCheck: T182_CONFORMING } })
  const error1 = eq('incident as a command field: status', r1.status, 'plan-ready')
  const error2 = eq('incident as a command field: refusals', t182Refusals(r1), ['acceptance-items-refused:1'])
  const inText = T182_ITEMS.map((it) => (it.humanGate ? { ...it, text: T182_INCIDENT } : it))
  const judged = 'item 2: the human gate holds the node -e command that decides it'
  const r2 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(inText), 2: t182Sam(inText) }, planCheck: { 1: { verdict: 'NOT_CONFORMING', issues: [judged] }, 2: { verdict: 'NOT_CONFORMING', issues: [judged] } } } })
  const error3 = eq('incident in the text: status', r2.status, 'escalate')
  const error4 = eq('incident in the text: the issues are the plan check\'s', r2.planCheckIssues, [judged])
  const error5 = eq('incident in the text: no script refusal', t182Refusals(r2), [])
  const judgedOk = [{ text: T182_UI_COPY, humanGate: true }, { text: T182_HEADING, humanGate: true }]
  const r3 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(judgedOk) }, planCheck: T182_CONFORMING } })
  const error6 = eq('UI copy and heading: status', r3.status, 'plan-ready')
  const error7 = eq('UI copy and heading: refusals', t182Refusals(r3), [])
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || { ok: true }
})

// T182q (#169, PR #190 review round 2) — the validator checks STRUCTURE only: a human-gate item is refused for a
// non-empty `command` field, never for its prose. Ordinary text with backticks or program-like words passes the script,
// at the validator and through the plan gate (a command written in the text is the plan-check model's to judge, see
// HUMAN_GATE_CHECK_NOTE); the same item carrying a `command` is refused, then the plan passes once amended.
const T182_PROSE = [
  'The empty-state copy `No items yet` reads naturally on a small screen',
  'The `## What this ships` section reads well to a third party',
  'the user can find "Export" in the share sheet',
  'make "Continue" the obvious next step',
  'go "back" returns to the list without losing the draft',
  'the team agrees the README keeps bundle exec rspec as its entry point',
]
await testCase('T182q validator checks structure only: prose with backticks or program-like words passes; a human-gate item with a command field is refused', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T182q')
  for (const text of T182_PROSE) {
    const issues = fns.validateAcceptanceItems([{ text, humanGate: true }])
    if (issues.length !== 0) return { ok: false, msg: `${JSON.stringify(text)}: expected no refusal, got ${JSON.stringify(issues)}` }
    const withCommand = fns.validateAcceptanceItems([{ text, humanGate: true, command: 'bundle exec rspec' }])
    if (withCommand.length !== 1 || !withCommand[0].startsWith('item 1: flagged humanGate but carries the command `bundle exec rspec`')) {
      return { ok: false, msg: `${JSON.stringify(text)} with a command field: expected one refusal quoting it, got ${JSON.stringify(withCommand)}` }
    }
  }
  const prose = T182_PROSE.map((text) => ({ text, humanGate: true }))
  const r1 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(prose) }, planCheck: T182_CONFORMING } })
  const error1 = eq('prose gates: status', r1.status, 'plan-ready')
  const error2 = eq('prose gates: refusals', t182Refusals(r1), [])
  const withCommand = prose.map((it, index) => (index === 2 ? { ...it, command: 'bundle exec rspec' } : it))
  const r2 = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(withCommand), 2: t182Sam(prose) }, planCheck: T182_CONFORMING } })
  const error3 = eq('a gate with a command field: status', r2.status, 'plan-ready')
  const error4 = eq('a gate with a command field: refusals', t182Refusals(r2), ['acceptance-items-refused:1'])
  return error1 || error2 || error3 || error4 || { ok: true }
})

// T182r (#182, PR #190 review round 2) — itemsFromPlan is all-or-nothing: a checklist where some lines carry an id and
// others do not yields null (the legacy path: no block for Nick, no boxes), never a partial list that would drop the
// id-less item from the block Nick pastes. Same when the lines are spaced by blank lines, or an id comment is malformed.
const t182Mixed = (separator, middle = t182Lines(T182_ITEMS, false)[1]) =>
  '## Plan\n- [ ] step one: a task, not an acceptance item\n\n## Acceptance checklist\n' + [t182Lines(T182_ITEMS)[0], middle, t182Lines(T182_ITEMS)[2]].join(separator) + '\n'
await testCase('T182r a mixed plan (ids on lines 1 and 3, none on line 2) yields no items: a semi relaunch at entryStage dev gets no block note and no boxes', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T182r')
  const error1 = eq('itemsFromPlan: mixed, adjacent / blank-separated / malformed id', [
    fns.itemsFromPlan(t182Mixed('\n')),
    fns.itemsFromPlan(t182Mixed('\n\n')),
    fns.itemsFromPlan(t182Mixed('\n', '- [ ] <!-- ac:x --> [human-gate] ' + T182_ITEMS[1].text)),
  ], [null, null, null])
  // Control: the same plan with the id on line 2 rebuilds all three items, so the null above is the mix, not the shape.
  const error2 = eq('itemsFromPlan: control, every line with its id', fns.itemsFromPlan(t182Mixed('\n', t182Lines(T182_ITEMS)[1])), T182_CANON)
  const r = await run({
    mode: 'semi',
    entryStage: 'dev',
    planText: t182Mixed('\n'),
    simulate: { morgan: [{ verdict: 'LGTM', boxes: [{ id: 1, proven: true, proof: '0' }, { id: 3, proven: true, proof: 'failed=0' }] }] },
  })
  const error3 = eq('status', r.status, 'ready')
  const error4 = String(r.nickPromptPreview || '').includes('rendered the acceptance checklist') ? { ok: false, msg: 'Nick prompt carries a partial rendered block for a mixed plan' } : null
  const error5 = eq('boxes', r.boxes, undefined)
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})

// T182s (#169, PR #190 review round 2) — source-anchored: the judgement of a command written in a human-gate item's text
// is the plan-check model's, through HUMAN_GATE_CHECK_NOTE, which says so plainly; the engine keeps no program-name list,
// path-prefix list, shell-operator list or prose/backtick parser for it (neutrality: no stack is known to the engine).
await testCase('T182s source: the human-gate note sends a command in the text to the plan check; no program-name list or prose parser in the engine', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return t182Skip('T182s')
  const note = source.split('\n').find((l) => l.startsWith('const HUMAN_GATE_CHECK_NOTE = ')) || ''
  const missing = ['NOT conforming when its text contains a command that could decide it', 'a judgement about wording, layout or taste is conforming'].filter((w) => !note.includes(w))
  const error1 = missing.length ? { ok: false, msg: `HUMAN_GATE_CHECK_NOTE lacks ${JSON.stringify(missing)}` } : null
  const banned = ['COMMAND_NAMES', 'PATH_PREFIXES', 'SHELL_OPERATORS', 'holdsBareCommand', 'holdsCommandSpan', 'isCommandSpan', 'codeSpans'].filter((w) => source.includes(w))
  const error2 = eq('prose heuristics left in the engine', banned, [])
  return error1 || error2 || { ok: true }
})

// T182t (#182, PR #190 review round 3) — itemsFromPlan rebuilds a list only when the plan holds ONE checklist: every run of
// id-bearing checkbox lines is normalised to its { id, text, humanGate } sequence, and two runs that differ in any way
// (an example copy before the real list, a stale copy with an extra line) give null, never a guess of which one is real.
// The same list written twice (artifact + index copy) stays accepted. A line inside a code fence is a quote, never a box (#795).
const t182Fenced = (lines) => '```\n' + lines.join('\n') + '\n```\n'
const T182_EXAMPLE = [
  '- [ ] <!-- ac:1 --> `node a.js` prints 3',
  '- [ ] <!-- ac:2 --> [human-gate] wording reads well',
  '- [ ] <!-- ac:3 --> `node b.js` exits 0',
  '- [ ] <!-- ac:4 --> an example fourth item',
]
const t182ExampleThenReal = '## Plan\nThe PR body has this shape:\n\n' + t182Fenced(T182_EXAMPLE) + '\n## Acceptance checklist\n' + t182Lines(T182_ITEMS).join('\n') + '\n'
const t182BareExampleThenReal = '## Plan\nThe PR body has this shape:\n\n' + T182_EXAMPLE.join('\n') + '\n\n## Acceptance checklist\n' + t182Lines(T182_ITEMS).join('\n') + '\n'
// a longer fence holding a shorter one, a tilde fence, and an inline ``` line that opens nothing
const t182NestedFences = '~~~\n' + T182_EXAMPLE.join('\n') + '\n~~~\n````md\n```\n' + T182_EXAMPLE[0] + '\n```\n````\n``` inline `code` ```\n## Acceptance checklist\n' + t182Lines(T182_ITEMS).join('\n') + '\n'
const t182RealThenStale = '## Acceptance checklist\n' + t182Lines(T182_ITEMS).join('\n') + '\n\n## Index copy (stale)\n' +
  [...t182Lines(T182_ITEMS), '- [ ] <!-- ac:4 --> a stale fourth item'].join('\n') + '\n'
const t182Twice = '## Acceptance checklist\n' + t182Lines(T182_ITEMS).join('\n') + '\n\n## Index copy\n' + t182Lines(T182_ITEMS).join('\n') + '\n'
const t182Once = '## Plan\n- [ ] step one: a task, not an acceptance item\n\n## Acceptance checklist\n' + t182Lines(T182_ITEMS).join('\n') + '\n'
await testCase('T182t itemsFromPlan: two different unfenced id\'d checklists give null, a fenced quote is ignored (#795); the same list twice and a single list give the 3 items; a semi relaunch with two differing copies gets no block note and no boxes', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T182t')
  const error1 = eq('bare example before the real checklist -> null', fns.itemsFromPlan(t182BareExampleThenReal), null)
    || eq('fenced example before the real checklist -> the 3 items', fns.itemsFromPlan(t182ExampleThenReal), T182_CANON)
    || eq('tilde, nested and inline fences -> the 3 items', fns.itemsFromPlan(t182NestedFences), T182_CANON)
  const error2 = eq('real checklist then a stale copy with an extra ac:4 line -> null', fns.itemsFromPlan(t182RealThenStale), null)
  const error3 = eq('same checklist written twice -> the 3 items', fns.itemsFromPlan(t182Twice), T182_CANON)
  const error4 = eq('a single checklist -> the 3 items', fns.itemsFromPlan(t182Once), T182_CANON)
  // Any difference between two runs refuses: a flag, a text, an id order alone.
  const flagged = '## A\n' + t182Lines(T182_ITEMS).join('\n') + '\n\n## B\n' + t182Lines([T182_ITEMS[0], { ...T182_ITEMS[1], humanGate: false }, T182_ITEMS[2]]).join('\n') + '\n'
  const reworded = '## A\n' + t182Lines(T182_ITEMS).join('\n') + '\n\n## B\n' + t182Lines([{ ...T182_ITEMS[0], text: T182_ITEMS[0].text + ' today' }, T182_ITEMS[1], T182_ITEMS[2]]).join('\n') + '\n'
  const error5 = eq('copies differing by a flag / by a word -> null', [fns.itemsFromPlan(flagged), fns.itemsFromPlan(reworded)], [null, null])
  // The flow: a semi relaunch at entryStage dev with the example-then-real plan keeps no items.
  const r = await run({
    mode: 'semi',
    entryStage: 'dev',
    planText: t182BareExampleThenReal,
    simulate: { morgan: [{ verdict: 'LGTM', boxes: [{ id: 1, proven: true, proof: '0' }, { id: 2, proven: true, proof: 'x' }, { id: 3, proven: true, proof: 'failed=0' }] }] },
  })
  const error6 = eq('status', r.status, 'ready')
  const error7 = String(r.nickPromptPreview || '').includes('rendered the acceptance checklist') ? { ok: false, msg: 'Nick prompt carries a rendered block for a plan holding two different checklists' } : null
  const error8 = eq('boxes', r.boxes, undefined)
  const bad = (r.trace || []).find((t) => String(t).startsWith('boxes-'))
  const error9 = bad ? { ok: false, msg: `unexpected trace entry ${JSON.stringify(bad)}` } : null
  // Control: the same flow with the identical list written twice rebuilds the 3 items.
  const c = await run({ mode: 'semi', entryStage: 'dev', planText: t182Twice, simulate: { morgan: [{ verdict: 'LGTM' }] } })
  const error10 = includes('control: Nick prompt carries the block for the list written twice', String(c.nickPromptPreview || ''), fns.nickBlockNote(t182Lines(T182_ITEMS).join('\n')))
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || error9 || error10 || { ok: true }
})

// ---------------------------------------------------------------------------
// #183 — the acceptance checklist as data (2/2): boxes are read by id, the textual gates are gone
// ---------------------------------------------------------------------------
// (T183a-c above belong to an unrelated resume note.) Every case is an id run: Sam returns the items, Morgan returns
// `boxes` and quotes box lines with their `<!-- ac:N -->` comment. T183d-j are written against the engine behaviour,
// T183k is the source check of what must no longer exist.
const T183_PLAIN = [
  { text: '`node scripts/guards.cjs; echo $?` prints `0` as its last line', humanGate: false },
  { text: '`bash templates/test-probe-run.sh | tail -n 1` ends with `failed=0`', humanGate: false },
  { text: '`node scripts/run-flow-suite.cjs | tail -n 1` ends with `failed=0`', humanGate: false },
]
const t183Boxes = (...proven) => proven.map((p, index) => ({ id: index + 1, proven: p, proof: p ? `proof ${index + 1}` : '' }))
const t183Body = (lines) => 'Closes #183\n\n<!-- acceptance:start -->\n' + lines.join('\n') + '\n<!-- acceptance:end -->\n'

await testCase('T183d Morgan proving 2 of 3 boxes with the human gate open: ready-pending-human, the engine ticks nothing', async () => {
  const lines = t182Lines(T182_ITEMS)
  const r = await run({
    mode: 'semi',
    entryStage: 'review',
    prNumber: 190,
    planText: t182PlanText(),
    simulate: {
      prBody: t183Body(lines),
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: [lines[1]], boxes: t183Boxes(true, false, true) }],
    },
  })
  const error1 = eq('status', r.status, 'ready-pending-human')
  const error2 = eq('humanGateItems', r.humanGateItems, [lines[1]])
  const error3 = eq('no box ticked in the body', String(r.prBodyPreview || '').includes('- [x]'), false)
  const error4 = eq('no tick in the trace', (r.trace || []).filter((t) => String(t).startsWith('acceptance-tick')), [])
  return error1 || error2 || error3 || error4 || { ok: true }
})

await testCase('T183f a human gate is told by its id, not by a [human-gate] tag in Morgan\'s line', async () => {
  const untagged = '- [ ] <!-- ac:2 --> ' + T182_ITEMS[1].text
  const r = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam(T182_ITEMS) }, morgan: [{ verdict: 'REQUIRED_CHANGES', items: [untagged] }] } })
  const error1 = eq('status', r.status, 'ready-pending-human')
  const error2 = eq('humanGateItems.length', r.humanGateItems?.length, 1)
  // Control: the tag alone, on a line with no id comment, is no gate. It is a code blocker (Nick round, then LGTM).
  const tagOnly = '- [ ] [human-gate] ' + T182_ITEMS[1].text
  const c = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam(T182_ITEMS) }, prBody: t182GateTickedBody(), morgan: [{ verdict: 'REQUIRED_CHANGES', items: [tagOnly] }, { verdict: 'LGTM', boxes: t183Boxes(true, true, true) }] } })
  const error3 = eq('control: status', c.status, 'ready')
  const error4 = c.humanGateItems === undefined ? null : { ok: false, msg: 'control: a tag without an id was taken for a human gate' }
  return error1 || error2 || error3 || error4 || { ok: true }
})

await testCase('T249 a human gate ticked in the body is settled even when Morgan still lists it (REQUIRED_CHANGES -> ready)', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam(T182_ITEMS) }, prBody: t182GateTickedBody(), morgan: [{ verdict: 'REQUIRED_CHANGES', items: [t182Lines(T182_ITEMS)[1]], boxes: t183Boxes(true, false, true) }] } })
  const error1 = eq('status', r.status, 'ready')
  const error2 = r.humanGateItems === undefined ? null : { ok: false, msg: 'humanGateItems carried for a settled gate' }
  const error3 = includes('trace', r.trace || [], 'human-gate-settled:2')
  return error1 || error2 || error3 || { ok: true }
})

await testCase('T249b the same review with the gate unticked in the body stays ready-pending-human', async () => {
  const lines = t182Lines(T182_ITEMS)
  const body = 'Closes #182\n\n<!-- acceptance:start -->\n' + lines.join('\n') + '\n<!-- acceptance:end -->\n'
  const r = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam(T182_ITEMS) }, prBody: body, morgan: [{ verdict: 'REQUIRED_CHANGES', items: [lines[1]], boxes: t183Boxes(true, false, true) }] } })
  const error1 = eq('status', r.status, 'ready-pending-human')
  const error2 = eq('humanGateItems', r.humanGateItems, [lines[1]])
  return error1 || error2 || { ok: true }
})

await testCase('T183h an LGTM with a non-gate box not proven is forced to REQUIRED_CHANGES, then ready once every box is proven', async () => {
  const lines = t182Lines(T183_PLAIN)
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam(T183_PLAIN) },
      morgan: [
        { verdict: 'LGTM', boxes: t183Boxes(true, false, true) },
        { verdict: 'LGTM', boxes: t183Boxes(true, true, true) },
      ],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('rounds', r.rounds, 1)
  const error3 = includes('trace', r.trace || [], 'acceptance-open-lgtm:0')
  // The unproven box is what the first round blocks on: with a single verdict it is the REQUIRED_CHANGES items (gate(review) pauses a semi run).
  const s = await run({
    mode: 'semi',
    entryStage: 'review',
    prNumber: 190,
    planText: t182Sam(T183_PLAIN).plan,
    simulate: { morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, false, true) }] },
  })
  const error4 = eq('semi: status', s.status, 'needs-revision')
  const error5 = eq('semi: items', s.items, [lines[1]])
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})

await testCase('T183i the same id reworded in two rounds is the same blocker → escalate no-progress; two different ids loop', async () => {
  const mk = (n, text) => `- [ ] <!-- ac:${n} --> ${text}`
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam(T183_PLAIN) },
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: [mk(1, 'Fix URL validation regex')] },
        { verdict: 'REQUIRED_CHANGES', items: [mk(1, 'the url validation still rejects a valid host')] },
      ],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'no-progress')
  const c = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam(T183_PLAIN) },
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: [mk(1, 'fix A')] },
        { verdict: 'REQUIRED_CHANGES', items: [mk(2, 'fix B')] },
        { verdict: 'LGTM', boxes: t183Boxes(true, true, true) },
      ],
    },
  })
  const error3 = eq('control: status', c.status, 'ready')
  const error4 = eq('control: rounds', c.rounds, 2)
  return error1 || error2 || error3 || error4 || { ok: true }
})

await testCase('T183j a checklist-wording blocker on an id ends needs-revision (CP-9), no Nick round; an empty proof is a code blocker', async () => {
  const items = T183_PLAIN.slice(0, 2)
  const lines = t182Lines(items)
  const owner = (proof) => ({ item: lines[0], itemOwner: 'checklist-wording-defect', proof })
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam(items) },
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: [lines[0]], boxes: t183Boxes(false, true), itemOwners: [owner('$ grep -c FOO file\n2')] }],
    },
  })
  const error1 = eq('status', r.status, 'needs-revision')
  const error2 = eq('reason', r.reason, 'checklist-wording-only')
  const error3 = eq('items', r.items, [lines[0]])
  const c = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam(items) },
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: [lines[0]], boxes: t183Boxes(false, true), itemOwners: [owner('')] }, { verdict: 'LGTM' }],
      headSha: { 1: 'sha-abc123' },
    },
  })
  const error4 = eq('control: status', c.status, 'escalate')
  const error5 = eq('control: reason', c.reason, 'nick-no-op')
  return error1 || error2 || error3 || nickTrace(r) || error4 || error5 || { ok: true }
})

await testCase('T183k source: the normalisation and the textual gates are gone; Morgan is told the merge script ticks', async () => {
  const source = SUITE_ARGS.fpSource
  const fns = t182Block()
  if (!source || !fns) return t182Skip('T183k')
  const banned = ['normItem', 'HUMAN_GATE_RE', 'isHumanGate', 'allHumanGate', 'classifyUntickable', 'UNTICKABLE_LINE_RULE', 'proven-untickable']
  const present = banned.filter((w) => source.includes(w))
  const error1 = present.length ? { ok: false, msg: `the engine still holds ${JSON.stringify(present)}` } : null
  const note = fns.morganBoxesNote(t182Lines(T182_ITEMS).join('\n'))
  const error2 = includes('Morgan note: the merge script ticks', note, 'the merge script replays each command box and ticks it itself at merge')
  const error3 = includes('Morgan note: Morgan does not edit the body', note, 'You do not edit the PR body')
  const error4 = includes('Morgan note: a gate is proven only when a person checked it', note, 'only when the PR body already shows it checked by a person')
  return error1 || error2 || error3 || error4 || { ok: true }
})

// ---------------------------------------------------------------------------
// #183 — review round: the tick keeps what it does not own, reads Morgan's boxes strictly, and says why it was refused
// ---------------------------------------------------------------------------
// Each case below was written red against the first #183 implementation (PR #198, review), then made green. Defects
// are the reviewer's: F1 lines Nick added to the block, F2 fenced marker examples, F3 LGTM without `boxes`, F4 ids
// renumbered by an amendment, F6 a proof-less "proven", F7 unproven boxes hidden by a refused tick, F8 a box a person
// already ticked, F9 the reason of a refused write, F10 a rejected artifact proof naming no box, F12 CRLF bodies, F13
// contradicting duplicate ids.
const t183Splice = () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return null
  const block = extractBetween(source, '// --- prBodySplice:start ---', '// --- prBodySplice:end ---')
  if (!block) throw new Error('prBodySplice:start/:end markers not found in the pipeline source')
  return new Function(block + '\nreturn { spliceAcceptanceBlock, tickAcceptanceBlock, checkedAcceptanceIds, spliceDecisionLogBlock, decisionLogEntries, composeDecisionLogBlock }')()
}

// ---------------------------------------------------------------------------
// #164 — the decision log: ONE block per body whose rounds accumulate across review runs, and a round with only
// human-gate boxes open reads `pending human gate`, not REQUIRED_CHANGES
// ---------------------------------------------------------------------------
const DL_START = '<!-- decision-log:start -->'
const DL_END = '<!-- decision-log:end -->'

await testCase('T164a two review runs leave ONE decision-log pair holding both runs\' rounds', async () => {
  const body0 = PR385_BODY_REAL + DL_START + '\n' + DL_END + '\n'
  const r1 = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a'] }, { verdict: 'LGTM' }], prBody: body0 } })
  const r2 = await run({ mode: 'auto', entryStage: 'review', prNumber: 190, simulate: { branchCheckRaw: 'features/issue-1', morgan: [{ verdict: 'LGTM' }], prBody: r1.prBodyPreview } })
  const body = String(r2.prBodyPreview || '')
  const lines = ['- round 0 — REQUIRED_CHANGES (1 blocker)', '- round 1 — LGTM', '- round 2 — LGTM']
  const error1 = eq('run 1 log', r1.decisionLog, lines.slice(0, 2))
  const error2 = eq('run 1 carries nothing', (r1.trace || []).filter((t) => String(t).startsWith('decision-log-carried')), [])
  const error3 = eq('run 2 status', r2.status, 'ready')
  const error4 = eq('start markers', countOccurrences(body, DL_START), 1)
  const error5 = eq('end markers', countOccurrences(body, DL_END), 1)
  const error6 = eq('both runs\' rounds inside the one block, in order', body.slice(body.indexOf(DL_START), body.indexOf(DL_END)).split('\n').filter((l) => l.startsWith('- round ')), lines)
  const error7 = eq('run 2 log', r2.decisionLog, lines)
  const error8 = includes('run 2 trace', r2.trace, 'decision-log-carried:2')
  const error9 = eq('acceptance block untouched', countUncheckedBoxes(body), countUncheckedBoxes(PR385_BODY_REAL))
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || error9 || { ok: true }
})

await testCase('T164b a round whose only open boxes are human gates logs pending human gate', async () => {
  const gate = { text: 'the maintainer reads the rendered page and posts approval', humanGate: true }
  const gate2 = { text: 'the maintainer confirms the second render', humanGate: true }
  const real = { text: '`grep -c FOO file` prints `1`', humanGate: false }
  const accumulatorBody = (items) => 'Closes #164\n\n<!-- acceptance:start -->\n' + t182Lines(items).join('\n') + '\n<!-- acceptance:end -->\n' + DL_START + '\n' + DL_END + '\n'
  // (i) the T18 shape: one gate -> pending human gate, never REQUIRED_CHANGES, in the log and in the body
  const a = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam([gate]) }, morgan: [{ verdict: 'REQUIRED_CHANGES', items: t182Lines([gate]) }], prBody: accumulatorBody([gate]) } })
  const error1 = eq('(i) status', a.status, 'ready-pending-human')
  const error2 = eq('(i) log', a.decisionLog, ['- round 0 — pending human gate (1 box)'])
  const error3 = includes('(i) body', String(a.prBodyPreview || ''), '- round 0 — pending human gate (1 box)')
  const error4 = eq('(i) no REQUIRED_CHANGES in the body block', String(a.prBodyPreview || '').split(DL_START)[1].includes('REQUIRED_CHANGES'), false)
  // (ii) the T19 shape: a gate and a real blocker, then the gate alone
  const l2 = t182Lines([gate, real])
  const b = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam([gate, real]) }, morgan: [{ verdict: 'REQUIRED_CHANGES', items: [l2[0], l2[1]] }, { verdict: 'REQUIRED_CHANGES', items: [l2[0]] }] } })
  const error5 = eq('(ii) status', b.status, 'ready-pending-human')
  const error6 = eq('(ii) log', b.decisionLog, ['- round 0 — REQUIRED_CHANGES (2 blockers)', '- round 1 — pending human gate (1 box)'])
  // (iii) two gates in one round
  const c = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam([gate, gate2]) }, morgan: [{ verdict: 'REQUIRED_CHANGES', items: t182Lines([gate, gate2]) }] } })
  const error7 = eq('(iii) log', c.decisionLog, ['- round 0 — pending human gate (2 boxes)'])
  // (iv) control: a non-gate item still reads REQUIRED_CHANGES
  const d = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a'] }, { verdict: 'LGTM' }] } })
  const error8 = eq('(iv) log', d.decisionLog, ['- round 0 — REQUIRED_CHANGES (1 blocker)', '- round 1 — LGTM'])
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || { ok: true }
})

await testCase('T164c block level: an indented end marker keeps one block, the entries reader', async () => {
  const fns = t183Splice()
  if (!fns) return t182Skip('T164c')
  // The shape of PR #146's body: the start marker at column 0, the heading, the rounds and the end marker indented.
  const pr146 = 'Closes #146\n\n## What this ships\n- x\n\n' + DL_START + '\n  ## Decision log\n  - round 0 — REQUIRED_CHANGES (1 blocker)\n  - round 1 — LGTM\n  ' + DL_END + '\n'
  const out = fns.spliceDecisionLogBlock(pr146, fns.composeDecisionLogBlock(['- round 0 — a', '- round 1 — b', '- round 2 — c']))
  const error1 = eq('one start marker', countOccurrences(out, DL_START), 1)
  const error2 = eq('one end marker', countOccurrences(out, DL_END), 1)
  const error3 = includes('new lines', out, '- round 2 — c\n' + DL_END)
  const error4 = eq('old lines gone', out.includes('REQUIRED_CHANGES'), false)
  const error5 = eq('entries of the indented shape, trimmed', fns.decisionLogEntries(pr146), ['- round 0 — REQUIRED_CHANGES (1 blocker)', '- round 1 — LGTM'])
  const error6 = eq('entries of a fenced example only', fns.decisionLogEntries(FENCED_EXAMPLE_BODY), [])
  const error7 = eq('entries of an empty body', fns.decisionLogEntries(''), [])
  // A fenced example AFTER the real column-0 block is never taken for the end of a block that has its own.
  const after = 'x\n\n' + DL_START + '\n- round 0 — LGTM\n' + DL_END + '\n\n```\n  ' + DL_START + '\n  - round 9 — example\n  ' + DL_END + '\n```\n'
  const error8 = eq('real block entries with a fenced example after it', fns.decisionLogEntries(after), ['- round 0 — LGTM'])
  const error9 = eq('the example after is untouched by a splice', fns.spliceDecisionLogBlock(after, fns.composeDecisionLogBlock(['- round 0 — LGTM', '- round 1 — LGTM'])).includes('  - round 9 — example'), true)
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || error9 || { ok: true }
})

// The shape of PR #146's body: three decision-log blocks (start at column 0, end marker indented), text between them and an
// acceptance block, the rounds of the three runs 0, 1 and 2 in body order.
const DL_ACC = '<!-- acceptance:start -->\n- [ ] <!-- ac:1 --> a box\n<!-- acceptance:end -->'
const dlIndented = (line) => DL_START + '\n  ## Decision log\n  ' + line + '\n  ' + DL_END
const PR146_BODY = 'Closes #146\n\n## What this ships\n- x\n\n' + dlIndented('- round 0 — REQUIRED_CHANGES (1 blocker)') +
  '\n\nmiddle text\n\n' + dlIndented('- round 1 — REQUIRED_CHANGES (2 blockers)') + '\n\n## Acceptance checklist\n' + DL_ACC + '\n\n' +
  dlIndented('- round 2 — LGTM') + '\n'
const PR146_ROUNDS = ['- round 0 — REQUIRED_CHANGES (1 blocker)', '- round 1 — REQUIRED_CHANGES (2 blockers)', '- round 2 — LGTM']
// The body PR146_BODY once the three blocks are one, the new block `block` at the place of the last: every line outside the
// blocks, byte for byte, in its order.
const pr146Outside = (block) => 'Closes #146\n\n## What this ships\n- x\n\n' + '\nmiddle text\n\n' + '\n## Acceptance checklist\n' + DL_ACC + '\n\n' + block + '\n'

await testCase('T164d block level: a body with 2 or 3 decision-log blocks collapses to ONE pair, the rounds of all blocks in body order', async () => {
  const fns = t183Splice()
  if (!fns) return t182Skip('T164d')
  const block = fns.composeDecisionLogBlock([...PR146_ROUNDS, '- round 3 — LGTM'])
  const out = fns.spliceDecisionLogBlock(PR146_BODY, block)
  const error1 = eq('entries of the 3 blocks, in body order', fns.decisionLogEntries(PR146_BODY), PR146_ROUNDS)
  const error2 = eq('one start marker', countOccurrences(out, DL_START), 1)
  const error3 = eq('one end marker', countOccurrences(out, DL_END), 1)
  const error4 = eq('the outside text is byte-identical, the new block at the place of the last', out, pr146Outside(block))
  const error5 = eq('the acceptance block untouched', out.includes(DL_ACC), true)
  const error6 = eq('idempotent: the same splice again', fns.spliceDecisionLogBlock(out, block), out)
  // Two blocks, column-0 end markers.
  const two = 'a\n\n' + fns.composeDecisionLogBlock(['- round 0 — x']) + '\n\nb\n\n' + fns.composeDecisionLogBlock(['- round 1 — y']) + '\n'
  const block2 = fns.composeDecisionLogBlock(['- round 0 — x', '- round 1 — y', '- round 2 — z'])
  const error7 = eq('2 blocks: entries', fns.decisionLogEntries(two), ['- round 0 — x', '- round 1 — y'])
  const error8 = eq('2 blocks: one pair, outside text kept', fns.spliceDecisionLogBlock(two, block2), 'a\n\n\nb\n\n' + block2 + '\n')
  // A fenced example before the real blocks is not one of them.
  const fenced = fns.decisionLogEntries('```\n  ' + DL_START + '\n  - round 9 — example\n  ' + DL_END + '\n```\n' + PR146_BODY)
  const error9 = eq('a fenced example before the blocks is not carried', fenced, PR146_ROUNDS)
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || error9 || { ok: true }
})

await testCase('T164e a relaunch at entryStage review on the 3-block body ends with exactly one marker pair holding every round', async () => {
  const body = PR385_BODY_REAL + PR146_BODY
  const r = await run({ mode: 'auto', entryStage: 'review', prNumber: 146, simulate: { branchCheckRaw: 'features/issue-1', morgan: [{ verdict: 'LGTM' }], prBody: body } })
  const out = String(r.prBodyPreview || '')
  const lines = [...PR146_ROUNDS, '- round 3 — LGTM']
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('start markers', countOccurrences(out, DL_START), 1)
  const error3 = eq('end markers', countOccurrences(out, DL_END), 1)
  const error4 = eq('every round inside the one block, in order', out.slice(out.indexOf(DL_START), out.indexOf(DL_END)).split('\n').filter((l) => l.startsWith('- round ')), lines)
  const error5 = eq('log', r.decisionLog, lines)
  const error6 = includes('trace', r.trace, 'decision-log-carried:3')
  return error1 || error2 || error3 || error4 || error5 || error6 || { ok: true }
})

// An unreadable prior block must never replace an existing one with a shorter one: with no prior read the run writes no
// decision-log block, leaves a trace token and keeps going. The flow suite cannot make the body unreadable while it exists, so the
// unreadable read is simulate.probes.prBody null (the body the read could not get); the run's own log is still returned.
await testCase('T164f no prior read of the decision log (unreadable body): no block written, a trace token, the run goes on', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a'] }, { verdict: 'LGTM' }], prBody: null } })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('no body written for the decision log', r.prBodyPreview, null)
  const error3 = eq('trace token, once', (r.trace || []).filter((t) => String(t).startsWith('decision-log-skipped')), ['decision-log-skipped:no-prior-read'])
  const error4 = eq('the run\'s own log is still returned', r.decisionLog, ['- round 0 — REQUIRED_CHANGES (1 blocker)', '- round 1 — LGTM'])
  // Control: a readable body is written (no token).
  const c = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }], prBody: PR385_BODY_REAL } })
  const error5 = eq('control: no token', (c.trace || []).filter((t) => String(t).startsWith('decision-log-skipped')), [])
  const error6 = includes('control: block written', String(c.prBodyPreview || ''), '- round 0 — LGTM')
  return error1 || error2 || error3 || error4 || error5 || error6 || { ok: true }
})

// M12: the wording `pending human gate` follows the same condition as the status ready-pending-human: a REQUIRED_CHANGES verdict
// whose open lines are all human gates. A regression verdict with only gate lines open is a regression, not a pending gate.
await testCase('T164g a regression verdict with only human-gate lines open does not read pending human gate', async () => {
  const gate = { text: 'the maintainer reads the rendered page and posts approval', humanGate: true }
  const lines = t182Lines([gate])
  const r = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam([gate]) }, morgan: [{ verdict: 'REGRESSION_DETECTED', items: lines }, { verdict: 'REQUIRED_CHANGES', items: lines }] } })
  const error1 = eq('log', r.decisionLog, ['- round 0 — REGRESSION_DETECTED (1 blocker)', '- round 1 — pending human gate (1 box)'])
  return error1 || { ok: true }
})

const T183_L3 = t182Lines(T183_PLAIN)
const T183_R2_LINE = '- [ ] fixture `fixtures/incidents/1-*.json` present, replayed red on the base and green on the branch by `scripts/run-offline.cjs`'
// A semi review of PR #190 on the 3 plain boxes, the body and Morgan's verdicts given.
const t183Review = (simulate, extra = {}) => run({ mode: 'semi', entryStage: 'review', prNumber: 190, planText: t182Sam(T183_PLAIN).plan, simulate, ...extra })
const t183Ticked = (p) => p.split('\n').filter((l) => l.startsWith('- [x] '))

await testCase('T183l a line added to the acceptance block (no id) survives the splice tick, untouched and never ticked', async () => {
  const fns = t183Splice()
  if (!fns) return t182Skip('T183l')
  const out = fns.tickAcceptanceBlock(t183Body([...T183_L3, T183_R2_LINE]), T183_L3.join('\n'), [1, 2, 3], [])
  const error1 = includes('block level', out, '- [x] <!-- ac:3 --> **ac:3** ' + T183_PLAIN[2].text + '\n' + T183_R2_LINE + '\n<!-- acceptance:end -->')
  return error1 || { ok: true }
})

// #405: an LGTM review with no acceptance ids and open boxes in the body reports them; the status stays ready.
const t405Open = (lines, extra = '') => 'Closes #405\n\n' + extra + '<!-- acceptance:start -->\n' + lines.join('\n') + '\n<!-- acceptance:end -->\n'
await testCase('T405a a review with no ids and open boxes: ready carries boxesOpen { count, reason no-ids, hint }', async () => {
  const r = await run({ mode: 'semi', entryStage: 'review', prNumber: 190, simulate: { prBody: t405Open(['- [ ] first', '- [ ] second']), morgan: [{ verdict: 'LGTM' }] } })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('count', r.boxesOpen?.count, 2)
  const error3 = eq('reason', r.boxesOpen?.reason, 'no-ids')
  const error4 = eq('hint is a sentence', typeof r.boxesOpen?.hint === 'string' && r.boxesOpen.hint.length > 0, true)
  const error5 = includes('trace', r.trace.join(','), 'boxes-open:no-ids:2')
  // Control: a fenced example holding an open box is not counted, a ticked box neither.
  const fenced = '```\n- [ ] an example box\n```\n'
  const c = await run({ mode: 'semi', entryStage: 'review', prNumber: 190, simulate: { prBody: t405Open(['- [ ] real', '- [x] done', '- [ ]'], ''), morgan: [{ verdict: 'LGTM' }] } })
  const error6 = eq('control: open boxes only, an empty box counts', c.boxesOpen?.count, 2)
  const f2 = await run({ mode: 'semi', entryStage: 'review', prNumber: 190, simulate: { prBody: t405Open([fenced + '- [ ] real']), morgan: [{ verdict: 'LGTM' }] } })
  const error7 = eq('control: a fenced example is not counted', f2.boxesOpen?.count, 1)
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || { ok: true }
})

await testCase('T405b a review with ids: ready carries no boxesOpen even with an id-less open line', async () => {
  const r = await t183Review({ prBody: t183Body([...T183_L3, '- [ ] a line without an id']), morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, true, true) }] })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('field absent', 'boxesOpen' in r, false)
  return error1 || error2 || { ok: true }
})

await testCase('T405c a review with no ids and no open box: ready, boxesOpen absent, trace unchanged', async () => {
  const r = await run({ mode: 'semi', entryStage: 'review', prNumber: 190, simulate: { prBody: t405Open(['- [x] first', '- [x] second']), morgan: [{ verdict: 'LGTM' }] } })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('field absent', 'boxesOpen' in r, false)
  const error3 = eq('no boxes-open trace entry', r.trace.some((entry) => entry.startsWith('boxes-open')), false)
  return error1 || error2 || error3 || { ok: true }
})

await testCase('T183m marker pairs inside a fenced code block are ignored, before or after the real block: the real block is the one read', async () => {
  const fence = '```\n<!-- acceptance:start -->\n- [ ] an example box\n<!-- acceptance:end -->\n```\n'
  const real = '<!-- acceptance:start -->\n' + T183_L3.join('\n') + '\n<!-- acceptance:end -->\n'
  const shapes = {
    before: 'Closes #183\n\n' + fence + '\n' + real,
    after: 'Closes #183\n\n' + real + '\n' + fence,
    both: 'Closes #183\n\n' + fence + '\n' + real + '\n' + fence,
  }
  for (const [name, body] of Object.entries(shapes)) {
    const r = await t183Review({ prBody: body, morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, true, true) }] })
    const error1 = eq(name + ': status', r.status, 'ready')
    if (error1) return error1
  }
  const fns = t183Splice()
  if (!fns) return t182Skip('T183m')
  const error4 = eq('splice acceptance: the real block replaced, the example intact', fns.spliceAcceptanceBlock(shapes.both, '- [ ] <!-- ac:1 --> new'),
    'Closes #183\n\n' + fence + '\n<!-- acceptance:start -->\n- [ ] <!-- ac:1 --> new\n<!-- acceptance:end -->\n\n' + fence)
  const error5 = eq('a body whose only pair is fenced has no block', fns.tickAcceptanceBlock('x\n' + fence, T183_L3.join('\n'), [1], []), null)
  return error4 || error5 || { ok: true }
})

await testCase('T183n an LGTM without `boxes` is an LGTM with no box proven: needs-revision, every box blocks', async () => {
  const absent = await t183Review({ prBody: t183Body(T183_L3), morgan: [{ verdict: 'LGTM' }] })
  const empty = await t183Review({ prBody: t183Body(T183_L3), morgan: [{ verdict: 'LGTM', boxes: [] }] })
  const error1 = eq('absent: status', absent.status, 'needs-revision')
  const error2 = eq('absent: items', absent.items, T183_L3)
  const error3 = eq('absent: trace', (absent.trace || []).filter((t) => /^(boxes-|acceptance-)/.test(String(t))), ['boxes-missing:1', 'boxes-missing:2', 'boxes-missing:3', 'acceptance-open-lgtm:0'])
  const error4 = eq('same trace as boxes: []', (empty.trace || []).filter((t) => /^(boxes-|acceptance-)/.test(String(t))), (absent.trace || []).filter((t) => /^(boxes-|acceptance-)/.test(String(t))))
  const error5 = eq('same items as boxes: []', empty.items, absent.items)
  const error6 = eq('no box ticked', t183Ticked(String(absent.prBodyPreview || '')), [])
  return error1 || error2 || error3 || error4 || error5 || error6 || { ok: true }
})

await testCase('T183o a plan amendment resets the blocker history: a different box now carrying the old id is not the same blocker', async () => {
  const A = [{ text: '`a` exits 0', humanGate: false }, { text: '`b` exits 0 (wording wrong)', humanGate: false }, { text: '`c` exits 0', humanGate: false }]
  const B = [{ text: '`b` exits 0', humanGate: false }, { text: '`c` exits 0', humanGate: false }, { text: '`d` exits 0', humanGate: false }]
  const la = t182Lines(A)
  const lb = t182Lines(B)
  const r = await run({
    mode: 'auto',
    maxPlanAmendRounds: 1,
    simulate: {
      sam: { 1: t182Sam(A), 2: { ...t182Sam(B), decision: 'GO' } },
      planCheck: T182_CONFORMING,
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: [la[1]], boxes: t183Boxes(true, false, true), itemOwners: [{ item: la[1], itemOwner: 'checklist-wording-defect', proof: 'the box says (wording wrong) and the command passes' }] },
        { verdict: 'REQUIRED_CHANGES', items: [lb[1]], boxes: t183Boxes(true, false, true) },
        { verdict: 'LGTM', boxes: t183Boxes(true, true, true) },
      ],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('the amendment happened', r.trace || [], 'plan-amend-round:1')
  // Control: with no amendment between them, the same id in two rounds is still the same blocker.
  const c = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam(A) }, morgan: [{ verdict: 'REQUIRED_CHANGES', items: [la[1]] }, { verdict: 'REQUIRED_CHANGES', items: [la[1]] }] } })
  const error3 = eq('control: status', c.status, 'escalate')
  const error4 = eq('control: reason', c.reason, 'no-progress')
  return error1 || error2 || error3 || error4 || { ok: true }
})

await testCase('T183p a box is proven only with a proof: proven:true with an empty, blank or absent proof is not proven, whatever the verdict', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T183p')
  const items = fns.numberItems(T183_PLAIN)
  const m = fns.mapBoxes(items, [{ id: 1, proven: true, proof: '' }, { id: 2, proven: true }, { id: 3, proven: true, proof: '   \n' }])
  const error1 = eq('mapBoxes: none proven', m.boxes.map((b) => b.proven), [false, false, false])
  const ok = fns.mapBoxes(items, [{ id: 1, proven: true, proof: 'exit 0' }])
  const error2 = eq('mapBoxes control: a real proof is proven', ok.boxes.map((b) => [b.id, b.proven, b.proof]), [[1, true, 'exit 0']])
  const r = await t183Review({ prBody: t183Body(T183_L3), morgan: [{ verdict: 'LGTM', boxes: [{ id: 1, proven: true, proof: '' }, { id: 2, proven: true }, { id: 3, proven: true, proof: '   ' }] }] })
  const error3 = eq('flow: status', r.status, 'needs-revision')
  const error4 = eq('flow: items', r.items, T183_L3)
  return error1 || error2 || error3 || error4 || { ok: true }
})

await testCase('T183q unproven boxes block an LGTM: needs-revision, a Nick round in auto, ready-pending-human for a gate', async () => {
  const y = await t183Review({ prBody: t183Body(T183_L3), morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, false, true) }] })
  const error1 = eq('semi: status', y.status, 'needs-revision')
  const error2 = eq('semi: items start with the unproven box', (y.items || [])[0], T183_L3[1])
  const error3 = includes('semi: trace', y.trace || [], 'acceptance-open-lgtm:0')
  const a = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam(T183_PLAIN) }, morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, false, true) }, { verdict: 'LGTM', boxes: t183Boxes(true, true, true) }] } })
  const error4 = eq('auto: status', a.status, 'ready')
  const error5 = includes('auto: the first LGTM was refused', a.trace || [], 'acceptance-open-lgtm:0')
  const g = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam(T182_ITEMS) }, morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, false, true) }] } })
  const error6 = eq('gate: status', g.status, 'ready-pending-human')
  const error7 = eq('gate: humanGateItems', g.humanGateItems, [t182Lines(T182_ITEMS)[1]])
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || { ok: true }
})

await testCase('T183r a box ticked in the body but absent from Morgan\'s boxes is missing, not settled: an LGTM blocks on it', async () => {
  // Whoever ticked it (the Lead by hand, Morgan out of habit, the engine at an earlier round), only a proof returned in THIS round settles a box.
  const body = t183Body(['- [x] ' + T183_L3[0].slice(6), T183_L3[1], T183_L3[2]])
  const r = await t183Review({ prBody: body, morgan: [{ verdict: 'LGTM', boxes: [{ id: 2, proven: true, proof: 'p2' }, { id: 3, proven: true, proof: 'p3' }] }] })
    const error1 = eq('status', r.status, 'needs-revision')
  const error2 = eq('items: the box returned by no one', r.items, [T183_L3[0]])
  const error3 = includes('boxes-missing:1', r.trace || [], 'boxes-missing:1')
  // REQUIRED_CHANGES form: the same, for every box she returned nothing for.
  const w = await t183Review({ prBody: body, morgan: [{ verdict: 'REQUIRED_CHANGES', items: [T183_L3[1]], boxes: [{ id: 3, proven: true, proof: 'p3' }] }] })
  const error7 = eq('REQUIRED_CHANGES: boxes-missing 1 and 2', (w.trace || []).filter((t) => String(t).startsWith('boxes-missing')), ['boxes-missing:1', 'boxes-missing:2'])
  // Control: the box open in the body and returned by no one is missing too.
  const c = await t183Review({ prBody: t183Body(T183_L3), morgan: [{ verdict: 'LGTM', boxes: [{ id: 2, proven: true, proof: 'p2' }, { id: 3, proven: true, proof: 'p3' }] }] })
  const error8 = eq('control: status', c.status, 'needs-revision')
  const error9 = includes('control: boxes-missing:1', c.trace || [], 'boxes-missing:1')
  // Every box returned and proven settles it, whatever the body showed.
  const k = await t183Review({ prBody: body, morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, true, true) }] })
  const error11 = eq('all returned and proven: ready', k.status, 'ready')
  // The block-level helper: ids of a body that are ticked.
  const fns = t183Splice()
  if (!fns) return t182Skip('T183r')
  const error12 = eq('checkedAcceptanceIds', fns.checkedAcceptanceIds(body), [1])
  return error1 || error2 || error3 || error7 || error8 || error9 || error11 || error12 || { ok: true }
})

// #661: when r2Applies, the R2 fixture item is one of the engine's items (id, Nick's block, Morgan's boxes, tick by id).
const T661_R2_LINE = '- [ ] <!-- ac:4 --> **ac:4** fixture `fixtures/incidents/1-*.json` present, replayed red on base and green on the branch by `scripts/run-offline.cjs`'
await testCase('T661a r2Applies: the R2 fixture item is an engine item (ac:4) in Nick\'s block and proven by id', async () => {
  const r = await run({ mode: 'auto', config: R2_ENGINE_CONFIG, issueType: 'bug', simulate: { sam: { 1: t182Sam(T183_PLAIN) }, samTargetFiles: ['workflows/deliver-pipeline.js'], morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, true, true, true) }] } })
  const p = r.nickPromptPreview || ''
  const error1 = eq('status', r.status, 'ready')
  const error3 = includes('nickPromptPreview carries the engine R2 line', p, T661_R2_LINE)
  const error4 = p.includes('add this acceptance item to the checklist verbatim') ? { ok: false, msg: 'nickPromptPreview: tells Nick to add the R2 item itself' } : null
  return error1 || error3 || error4 || { ok: true }
})

await testCase('T661b r2Applies false: no R2 engine item, ready on 3 boxes', async () => {
  const r = await run({ mode: 'auto', config: R2_ENGINE_CONFIG, issueType: 'bug', simulate: { sam: { 1: t182Sam(T183_PLAIN) }, samTargetFiles: ['agents/nick.md'], morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, true, true) }] } })
  const p = r.nickPromptPreview || ''
  const error1 = eq('status', r.status, 'ready')
  const error3 = p.includes('fixtures/incidents/') || p.includes('ac:4') ? { ok: false, msg: 'nickPromptPreview: unexpected R2 item or ac:4' } : null
  return error1 || error3 || { ok: true }
})

// #727: a resume (entryStage review) never ran the Dev stage, yet its items must be the original run's: the R2 item the PR
// body carries stays an engine item (read back from the plan's `targetFiles:` line), also through a plan amendment.
const T727_PLAN = t182Sam(T183_PLAIN).plan.replace('targetFiles: none', 'targetFiles: workflows/deliver-pipeline.js')
const T727_BODY = t183Body([...T183_L3, T661_R2_LINE])
await testCase('T727a a review resume of an engine bug run keeps the R2 item: 4 boxes proven, ready (#727)', async () => {
  const r = await t183Review({ prBody: T727_BODY, morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, true, true, true) }] }, { mode: 'auto', config: R2_ENGINE_CONFIG, issueType: 'bug', planText: T727_PLAN })
  const error1 = eq('status', r.status, 'ready')
  return error1 || { ok: true }
})

await testCase('T727b a plan amendment on a review resume keeps the R2 item: the amended checklist has 4 items and the next round proves 4 (#727)', async () => {
  const amendedText = '`node scripts/guards.cjs > /dev/null; echo "exit=$?"` prints `exit=0`'
  const amended = T183_PLAIN.map((item, index) => (index === 0 ? { ...item, text: amendedText } : item))
  const wording = T183_L3[0]
  const r = await t183Review({
    sam: { 2: t182Sam(amended) },
    prBody: T727_BODY,
    morgan: [
      { verdict: 'REQUIRED_CHANGES', items: ['fix the null guard'] },
      { verdict: 'REQUIRED_CHANGES', items: [wording], itemOwners: [{ item: wording, itemOwner: 'checklist-wording-defect', proof: 'the command prints 1, the item says 0' }] },
      { verdict: 'LGTM', boxes: t183Boxes(true, true, true, true) },
    ],
  }, { mode: 'auto', maxPlanAmendRounds: 1, config: R2_ENGINE_CONFIG, issueType: 'bug', planText: T727_PLAN })
  const preview = String(r.prBodyPreview ?? '')
  const error1 = eq('status', r.status, 'ready')
  const error2 = includes('amendment ran', r.trace || [], 'plan-amend-round:2')
  // #753: the amendment's item 1 is ignored; the kept list still holds the R2 item as its 4th box.
  const error4 = preview.includes(T183_PLAIN[0].text) && !preview.includes(amendedText) ? null : { ok: false, msg: `prBodyPreview must keep the published item 1: ${JSON.stringify(preview)}` }
  return error1 || error2 || error4 || { ok: true }
})

// T727c — the MINIMALITY input: a plan that adds a mechanism with no stated need reaches the judge with the criterion after
// it. Only the judge's input is pinned here; the verdict is the judge's (a haiku model), its live evaluation is #738. The gate's
// reaction to a verdict is T624b.
const T727_UNJUSTIFIED_PLAN = [
  '## Plan',
  '| Zone | Detail |',
  '|------|--------|',
  '| Tests needed | one case for the changed reader |',
  '1. change the reader in `scripts/lead-merge.sh`',
  '2. add a lexicon guard that scans every prompt for forbidden words',
  'targetFiles: scripts/lead-merge.sh',
].join('\n')
await testCase('T727c plan-check prompt for a plan with an unjustified mechanism: plan text, then the MINIMALITY criterion naming the stated need (#727)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return t182Skip('T727c')
  const block = extractBetween(source, '// --- planCheckPrompt:start ---', '// --- planCheckPrompt:end ---')
  if (!block) throw new Error('planCheckPrompt:start/:end markers not found in the pipeline source')
  const sha = extractBetween(source, '// --- sha256Hex:start ---', '// --- sha256Hex:end ---')
  const fenceBlock = extractBetween(source, '// --- fenceText:start ---', '// --- fenceText:end ---')
  if (!sha || !fenceBlock) throw new Error('sha256Hex or fenceText markers not found in the pipeline source')
  const { planCheckPrompt, fenceText } = new Function(sha + '\n' + fenceBlock + '\n' + block + '\nreturn { planCheckPrompt, fenceText }')()
  const prompt = planCheckPrompt(727, T727_UNJUSTIFIED_PLAN, 'READ-ONLY-RULE', 'GATE-NOTE', undefined, null, (text) => fenceText('s', 'plan', text))
  const at = prompt.indexOf(T727_UNJUSTIFIED_PLAN)
  const criterion = prompt.indexOf('(6) MINIMALITY')
  const error1 = at >= 0 ? null : { ok: false, msg: 'the plan text does not reach the prompt' }
  const error2 = criterion > at ? null : { ok: false, msg: `MINIMALITY criterion at ${criterion}, plan at ${at}: not after the plan` }
  const error3 = includes('names the consequence', prompt.slice(criterion), 'NOT_CONFORMING')
  const error4 = includes('names the stated need', prompt.slice(criterion), 'stated need')
  const error5 = includes('rule and note interpolated', prompt, 'READ-ONLY-RULE GATE-NOTE')
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})

// #239: a PR read that failed for a NAMED cause (the preflight branch probe's `readFailed`) stops the run at the start of the
// review stage with the cause in the reason, before a reviewer is spent. Simulated by simulate.probes.branchCheckRaw = { readFailed }
// (the raw answer of the branch probe). A missing / garbled answer stays fail-open (T164f and the branch-check cases).
await testCase('T239a an unreadable PR at the start of the review stage escalates pr-read-failed:<class>, no reviewer runs', async () => {
  const classes = ['tls', 'auth', 'rate-limit', 'not-found', 'other']
  for (const c of classes) {
    const r = await t183Review({ branchCheckRaw: { readFailed: c }, prBody: t183Body(T183_L3), morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, true, true) }] }, { mode: 'auto' })
    const error1 = eq(c + ': status', r.status, 'escalate')
    const error2 = eq(c + ': reason', r.reason, 'pr-read-failed:' + c)
    const error3 = includes(c + ': trace', r.trace || [], 'pr-read-failed:' + c)
    const error4 = eq(c + ': no review ran (no decision log)', r.decisionLog, undefined)
    const error5 = eq(c + ': nothing ticked', (r.trace || []).filter((t) => String(t).startsWith('acceptance-ticked')), [])
    const error6 = eq(c + ': the PR named', r.pr, 190)
    const bad = error1 || error2 || error3 || error4 || error5 || error6
    if (bad) return bad
  }
  // Control: a string answer (the real head ref) is unchanged: the run reaches the reviewer and is ready.
  const ok = await t183Review({ branchCheckRaw: 'features/issue-1', prBody: t183Body(T183_L3), morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, true, true) }] }, { mode: 'auto' })
  const error7 = eq('control: a readable PR reaches the reviewer', ok.status, 'ready')
  // Control: an object answer with no named cause (or an out-of-set one) is not a read failure: fail-open as before.
  const un = await t183Review({ branchCheckRaw: { readFailed: 'x509: unknown authority' }, prBody: t183Body(T183_L3), morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, true, true) }] }, { mode: 'auto' })
  const error8 = eq('control: an out-of-set cause is no named failure', (un.trace || []).filter((t) => String(t).startsWith('pr-read-failed')), [])
  return error7 || error8 || { ok: true }
})

await testCase('T239b the Dev-end branch guard of a fresh run escalates pr-read-failed:<class> before the review stage', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', branchCheckRaw: { readFailed: 'tls' }, morgan: [{ verdict: 'LGTM' }] } })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'pr-read-failed:tls')
  const error3 = includes('trace', r.trace || [], 'pr-read-failed:tls')
  const error4 = eq('no Review phase', (r.trace || []).filter((t) => String(t) === 'Review'), [])
  const error5 = eq('no review ran', r.decisionLog, undefined)
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})

await testCase('T183t a rejected artifact proof that names no box blocks this round; one that names a box blocks on that box', async () => {
  const proof = (item) => [{ item, path: 'report.md', exists: false, mtime: '2026-01-02T00:00:00Z', bytes: 1 }]
  const none = await t183Review({ prBody: t183Body(T183_L3), artifactFloor: '2026-01-01T00:00:00Z', morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, true, true), artifactProofs: proof('report.md was produced') }] })
  const error1 = eq('no box named: status', none.status, 'needs-revision')
  const error2 = eq('no box named: items', none.items, ['report.md was produced'])
  const named = await t183Review({ prBody: t183Body(T183_L3), artifactFloor: '2026-01-01T00:00:00Z', morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, true, true), artifactProofs: proof(T183_L3[1]) }] })
  const error5 = eq('box 2 named: status', named.status, 'needs-revision')
  const error6 = eq('box 2 named: items', named.items, [T183_L3[1]])
  return error1 || error2 || error5 || error6 || { ok: true }
})

await testCase('T183u a CRLF body keeps its line breaks through the tick and the splice, and a tick that changes nothing writes the same bytes', async () => {
  const fns = t183Splice()
  if (!fns) return t182Skip('T183u')
  const crlf = (s) => s.split('\n').join('\r\n')
  const rendered = T183_L3.join('\n')
  const body = crlf('x\n<!-- acceptance:start -->\n- [x] <!-- ac:1 --> **ac:1** ' + T183_PLAIN[0].text + '\n' + T183_L3[1] + '\n' + T183_L3[2] + '\n<!-- acceptance:end -->\ny\n')
  const error1 = eq('tick that changes nothing is byte-identical', fns.tickAcceptanceBlock(body, rendered, [1], []), body)
  const ticked = fns.tickAcceptanceBlock(body, rendered, [1, 2], [])
  const error2 = eq('a real tick: every line break of the output is CRLF', ticked.split('\r\n').join('').includes('\n'), false)
  const error3 = includes('a real tick ticked box 2', ticked, '- [x] <!-- ac:2 --> ')
  const spliced = fns.spliceAcceptanceBlock(body, '- [ ] <!-- ac:1 --> new\n- [ ] <!-- ac:2 --> new2')
  const error4 = eq('splice: every line break of the output is CRLF', spliced.split('\r\n').join('').includes('\n'), false)
  // An LF body stays LF.
  const lf = 'x\n<!-- acceptance:start -->\n' + rendered + '\n<!-- acceptance:end -->\n'
  const error5 = eq('LF body stays LF', fns.tickAcceptanceBlock(lf, rendered, [], []).includes('\r'), false)
  // An id-less line of a CRLF block survives with the body's line break.
  const withExtra = crlf('x\n<!-- acceptance:start -->\n' + rendered + '\n' + T183_R2_LINE + '\n<!-- acceptance:end -->\n')
  const error6 = eq('CRLF body with an extra line is stable', fns.tickAcceptanceBlock(withExtra, rendered, [], []), withExtra)
  return error1 || error2 || error3 || error4 || error5 || error6 || { ok: true }
})

await testCase('T236a the visible id: every rendered line carries bold ac:N after the comment; the readers take visible and comment-only forms alike; Morgan note carries the pointer and the human-gate message', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T236a')
  const x = fns.numberItems(T182_ITEMS)
  const rendered = fns.renderChecklist(x).split('\n')
  const error1 = eq('visible id on every line, human gate included', rendered.map((line, index) => line.startsWith('- [ ] <!-- ac:' + (index + 1) + ' --> **ac:' + (index + 1) + '** ')), rendered.map(() => true))
  const error2 = eq('parse(render) equals items', fns.parseChecklist(fns.renderChecklist(x)), x)
  const error3 = eq('comment-only form parses to the same items', fns.parseChecklist(t182Lines(T182_ITEMS, true, false).join('\n')), fns.parseChecklist(rendered.join('\n')))
  const error4 = eq('id readers still see the visible form', rendered.map((line) => fns.boxLineId(line)), [1, 2, 3])
  const commentOnlyPlan = '## Acceptance checklist\n' + t182Lines(T182_ITEMS, true, false).join('\n') + '\n'
  const error5 = eq('planLacksItems accepts the comment-only form', fns.planLacksItems(commentOnlyPlan, x), [])
  const error6 = eq('planLacksItems reports a missing item in the comment-only form', fns.planLacksItems('nothing here', x), t182Lines(T182_ITEMS, true, false))
  const note = fns.morganBoxesNote(rendered.join('\n'))
  const error7 = includes('Morgan note carries the pointer line', note, 'tick in the PR description, not here')
  const error8 = includes('Morgan note names where a human gate acts', note, 'section Acceptance checklist, item ac:n')
  const error9 = includes('Morgan note forbids checkbox lines in the comment', note, 'never write a checkbox line')
  const error10 = eq('legacy note stays empty', fns.morganBoxesNote(''), '')
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || error9 || error10 || { ok: true }
})

await testCase('T183v two entries for one id that contradict each other: the box is not proven', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T183v')
  const items = fns.numberItems(T183_PLAIN)
  const a = fns.mapBoxes(items, [{ id: 1, proven: true, proof: 'ok' }, { id: 1, proven: false, proof: '' }])
  const b = fns.mapBoxes(items, [{ id: 1, proven: false, proof: '' }, { id: 1, proven: true, proof: 'ok' }])
  const error1 = eq('proven then unproven', a.boxes.map((x) => [x.id, x.proven]), [[1, false]])
  const error2 = eq('unproven then proven', b.boxes.map((x) => [x.id, x.proven]), [[1, false]])
  const c = fns.mapBoxes(items, [{ id: 1, proven: true, proof: 'ok' }, { id: 1, proven: true, proof: 'again' }])
  const error3 = eq('control: two agreeing entries', c.boxes.map((x) => [x.id, x.proven]), [[1, true]])
  const r = await t183Review({ prBody: t183Body(T183_L3), morgan: [{ verdict: 'LGTM', boxes: [{ id: 1, proven: true, proof: 'ok' }, { id: 1, proven: false }, { id: 2, proven: true, proof: 'p' }, { id: 3, proven: true, proof: 'p' }] }] })
  const error4 = eq('flow: status', r.status, 'needs-revision')
  return error1 || error2 || error3 || error4 || { ok: true }
})

await testCase('T183w in an id run Morgan is told she ticks nothing and LGTM needs every box proven; the run without ids keeps its text', async () => {
  const source = SUITE_ARGS.fpSource
  const fns = t182Block()
  if (!source || !fns) return t182Skip('T183w')
  const idRule = fns.morganItemsRule(t182Lines(T182_ITEMS).join('\n'))
  const error1 = includes('id run: Morgan ticks nothing', idRule, 'you tick no box')
  const error2 = includes('id run: an entry for EACH box, an already ticked one included', idRule, 'one entry for EACH box, including a box that already reads [x] in the PR body')
  const error2b = idRule.includes('every box reads [ ]') ? { ok: false, msg: 'the id-run rule still says every box reads [ ] when Morgan reads the body (false from round 1)' } : null
  const note = fns.morganBoxesNote(t182Lines(T182_ITEMS).join('\n'))
  const error2c = includes('boxes note: an entry for EVERY box, an already ticked one included', note, 'Return an entry for EVERY box above, including a box that already reads [x] in the PR body')
  const error3 = includes('id run: LGTM needs every box proven', idRule, 'LGTM only when EVERY box is proven')
  const legacy = fns.morganItemsRule('')
  const error4 = includes('no ids: the historical sentence', legacy, 'Emit `REQUIRED_CHANGES` whenever any box is unticked (human-gate or not). ')
  const error5 = eq('no ids: starts like it always did', legacy.startsWith('For each remaining unticked acceptance box, put in `items` the **verbatim checklist line** it blocks on'), true)
  const error6 = eq('both Morgan prompts interpolate the rule', source.split('${morganItemsRule(acceptanceBlock)}').length - 1, 2)
  const error7 = eq('the historical sentence is written once (in the rule)', source.split('Emit `REQUIRED_CHANGES` whenever any box is unticked').length - 1, 1)
  return error1 || error2 || error2b || error2c || error3 || error4 || error5 || error6 || error7 || { ok: true }
})

// The lines a block can hold besides the rendered id boxes (second review round, G1): the tick replaces ONLY the lines of an
// id box; each of these must come out as it went in, once, after the rendered lines, in the order it had.
const T183_FOREIGN = [
  'exception: skip lint -- migration pending -- #9',
  '- exception: skip lint -- migration pending -- #9',
  'Note: the migration plan is in the issue',
  '* [ ] x',
  '1. [ ] x',
  '-[ ] x',
  '- [ ] a box without an id',
  '- [X] a box without an id, ticked',
  '',
]

await testCase('T183x every line of the acceptance block that is not an id box survives the tick, in order, after the rendered lines', async () => {
  const fns = t183Splice()
  const crlf = (s) => s.split('\n').join('\r\n')
  if (!fns) return t182Skip('T183x')
  for (const foreign of T183_FOREIGN) {
    const name = JSON.stringify(foreign)
    // Between the id boxes, so that "after the rendered lines" and "in the order it had" are both observable.
    const tail = '\n' + foreign + '\nlast: ' + foreign + '\n<!-- acceptance:end -->'
    // Block level: stable on a second pass, and the same over CRLF.
    const body = t183Body([T183_L3[0], foreign, T183_L3[1], 'last: ' + foreign, T183_L3[2]])
    const once = fns.tickAcceptanceBlock(body, T183_L3.join('\n'), [1, 2, 3], [])
    const error5 = eq(name + ': block level, the foreign lines kept after the rendered ones', once, 'Closes #183\n\n<!-- acceptance:start -->\n' + T183_L3.join('\n').split('- [ ] ').join('- [x] ') + tail + '\n')
    const error6 = eq(name + ': a second tick changes nothing', fns.tickAcceptanceBlock(once, T183_L3.join('\n'), [1, 2, 3], []), once)
    const c = crlf(body)
    const cOnce = fns.tickAcceptanceBlock(c, T183_L3.join('\n'), [1, 2, 3], [])
    const error7 = eq(name + ': CRLF: the output is the LF output with CRLF line breaks', cOnce, crlf(once))
    const error8 = eq(name + ': CRLF: a second tick changes nothing', fns.tickAcceptanceBlock(cOnce, T183_L3.join('\n'), [1, 2, 3], []), cOnce)
    if (error5 || error6 || error7 || error8) return error5 || error6 || error7 || error8
  }
  // Blank lines at the end of the block are lines too: kept, and a second pass changes nothing.
  {
    const padded = t183Body([...T183_L3, '', ''])
    const once = fns.tickAcceptanceBlock(padded, T183_L3.join('\n'), [1, 2, 3], [])
    const error0 = eq('trailing blank lines kept', once, 'Closes #183\n\n<!-- acceptance:start -->\n' + T183_L3.join('\n').split('- [ ] ').join('- [x] ') + '\n\n\n<!-- acceptance:end -->\n')
    const error0b = eq('trailing blank lines: a second tick changes nothing', fns.tickAcceptanceBlock(once, T183_L3.join('\n'), [1, 2, 3], []), once)
    if (error0 || error0b) return error0 || error0b
  }
  // The same lines read by checkedAcceptanceIds: only an id box counts.
  if (!fns) return t182Skip('T183x')
  const ids = fns.checkedAcceptanceIds(t183Body(['- [x] <!-- ac:1 --> a', '- [x] a box without an id', 'exception: x', '- [x] <!-- ac:3 --> c']))
  return eq('checkedAcceptanceIds: only id boxes', ids, [1, 3]) || { ok: true }
})

await testCase('T183y a box settled at an earlier round is not settled again without a proof of this round (a tick of the merge script or of a person)', async () => {
  // R1: round 0 proves boxes 1 and 2, Nick pushes, round 1 returns only box 3: boxes 1 and 2 are missing.
  const r = await t183Review({
    prBody: t183Body(T183_L3),
    morgan: [
      { verdict: 'REQUIRED_CHANGES', items: [T183_L3[2]], boxes: t183Boxes(true, true, false) },
      { verdict: 'LGTM', boxes: [{ id: 3, proven: true, proof: 'p3' }] },
      { verdict: 'LGTM', boxes: t183Boxes(true, true, true) },
    ],
  }, { mode: 'auto' })
  const error2 = eq('R1: status', r.status, 'ready')
  const error3 = includes('R1: boxes 1 missing at round 1', r.trace || [], 'boxes-missing:1')
  const error4 = includes('R1: boxes 2 missing at round 1', r.trace || [], 'boxes-missing:2')
  const error5 = includes('R1: the LGTM of round 1 was refused', r.trace || [], 'acceptance-open-lgtm:1')
  // R1b: Morgan ticked everything herself (old habit) and answers LGTM with no boxes over a body already all [x].
  const allTicked = t183Body(T183_L3.map((l) => '- [x] ' + l.slice(6)))
  const b = await t183Review({ prBody: allTicked, morgan: [{ verdict: 'LGTM' }] })
  const error6 = eq('R1b: status', b.status, 'needs-revision')
  const error7 = eq('R1b: every box blocks', b.items, T183_L3)
  const error8 = eq('R1b: boxes-missing 1 2 3', (b.trace || []).filter((t) => String(t).startsWith('boxes-missing')), ['boxes-missing:1', 'boxes-missing:2', 'boxes-missing:3'])
  // The mapping itself: a ticked box nobody returned is missing, whatever the body shows.
  const fns = t182Block()
  if (!fns) return t182Skip('T183y')
  const m = fns.mapBoxes(fns.numberItems(T183_PLAIN), [{ id: 3, proven: true, proof: 'p3' }], [1, 2, 3])
  const error10 = eq('mapBoxes: missing', m.missing, [1, 2])
  return error2 || error3 || error4 || error5 || error6 || error7 || error8 || error10 || { ok: true }
})

await testCase('T183z a human-gate box is settled by the body alone: ticked by a person, never by Morgan\'s proven', async () => {
  const gateLines = t182Lines(T182_ITEMS)
  const gate = (body, boxes, extra = {}) => run({ mode: 'semi', entryStage: 'review', prNumber: 190, planText: t182Sam(T182_ITEMS).plan, simulate: { prBody: t183Body(body), morgan: [{ verdict: 'LGTM', boxes }], ...extra } })
  const proof = (id) => ({ id, proven: true, proof: 'proof ' + id })
  // (a) The gate is open in the body and Morgan says proven: the gate is still open, ready-pending-human, never ready, never ticked.
  const a = await gate(gateLines, [proof(1), proof(2), proof(3)])
  const error1 = eq('(a) status', a.status, 'ready-pending-human')
  const error2 = eq('(a) humanGateItems', a.humanGateItems, [gateLines[1]])
  const error4b = eq('(a) the gate box is not proven in the payload, whatever Morgan returned', (a.boxes || []).map((b) => [b.id, b.proven]), [[1, true], [2, false], [3, true]])
  // (b) The gate was ticked by a person: it is settled with an empty proof, with proven false, and with no entry at all.
  const ticked = [gateLines[0], '- [x] ' + gateLines[1].slice(6), gateLines[2]]
  const b1 = await gate(ticked, [proof(1), { id: 2, proven: true, proof: '' }, proof(3)])
  const error5 = eq('(b) empty proof: status', b1.status, 'ready')
  const error5b = eq('(b) empty proof: the gate box is proven in the payload', (b1.boxes || []).map((b) => [b.id, b.proven]), [[1, true], [2, true], [3, true]])
  const b2 = await gate(ticked, [proof(1), { id: 2, proven: false, proof: '' }, proof(3)])
  const error6 = eq('(b) proven false: status', b2.status, 'ready')
  const b3 = await gate(ticked, [proof(1), proof(3)])
  const error7 = eq('(b) no entry: status', b3.status, 'ready')
  const error8 = eq('(b) no entry: no boxes-missing for the gate', (b3.trace || []).filter((t) => String(t).startsWith('boxes-missing')), [])
  // (c) The gate was ticked by a person and Morgan returns a proof: ready, and the tick stays.
  const c = await gate(ticked, [proof(1), proof(2), proof(3)])
  const error9 = eq('(c) status', c.status, 'ready')
  // (d) A non-gate box is still missing when the gate is settled: the gate does not stand for it.
  const d = await gate(ticked, [proof(1)])
  const error11 = eq('(d) status', d.status, 'needs-revision')
  const error12 = eq('(d) trace', (d.trace || []).filter((t) => String(t).startsWith('boxes-missing')), ['boxes-missing:3'])
  return error1 || error2 || error4b || error5 || error5b || error6 || error7 || error8 || error9 || error11 || error12 || { ok: true }
})

await testCase('T183za the fence scanner: tilde and longer fences, a fence inside the block, a fence never closed (no block)', async () => {
  const E = '<!-- acceptance:start -->\n- [ ] an example box\n<!-- acceptance:end -->\n'
  const real = '<!-- acceptance:start -->\n' + T183_L3.join('\n') + '\n<!-- acceptance:end -->\n'
  const ticked3 = T183_L3.map((l) => '- [x] ' + l.slice(6)).join('\n')
  // The example comes AFTER the real block, so an unfenced reading of it would make it "the last pair" and the tick would hit it.
  const after = (fence) => 'Closes #183\n\n' + real + '\n' + fence + '\n'
  const shapes = {
    tilde: after('~~~\n' + E + '~~~'),
    'tilde, longer than 3': after('~~~~~\n' + E + '~~~~~'),
    '4 backticks holding a 3-backtick fence': after('````\n```\n' + E + '```\n````'),
    'backticks holding a tilde line': after('```\n~~~\n' + E + '```'),
    'tildes holding a backtick line': after('~~~\n```\n' + E + '~~~'),
    'indented by 3 spaces': after('   ```\n' + E + '   ```'),
    'never closed, after the block': after('```\n' + E.trimEnd()),
  }
  const fns = t183Splice()
  if (!fns) return t182Skip('T183za')
  for (const [name, body] of Object.entries(shapes)) {
    const p = String(fns.tickAcceptanceBlock(body, T183_L3.join('\n'), [1, 2, 3], []) || '')
    const error3 = includes(name + ': the example is intact', p, '<!-- acceptance:start -->\n- [ ] an example box\n<!-- acceptance:end -->')
    const error4 = includes(name + ': the real block is the ticked one', p, '<!-- acceptance:start -->\n' + ticked3 + '\n<!-- acceptance:end -->')
    const error5 = eq(name + ': checked ids are the real block\'s', fns.checkedAcceptanceIds(p), [1, 2, 3])
    const error6 = includes(name + ': splice replaces the real block only', fns.spliceAcceptanceBlock(body, '- [ ] <!-- ac:1 --> new'), real.replace(T183_L3.join('\n'), '- [ ] <!-- ac:1 --> new'))
    if (error3 || error4 || error5 || error6) return error3 || error4 || error5 || error6
  }
  // A fence inside the block itself: the marker pair it holds (the start would cut the block) is no marker, and the id-looking line it holds is no box.
  const inner = '```\n<!-- acceptance:start -->\n- [ ] <!-- ac:2 --> fenced id example\n<!-- acceptance:end -->\n```'
  const body = 'Closes #183\n\n<!-- acceptance:start -->\n' + [T183_L3[0], inner, T183_L3[1], T183_L3[2]].join('\n') + '\n<!-- acceptance:end -->\n'
  const p = String(fns.tickAcceptanceBlock(body, T183_L3.join('\n'), [1, 2, 3], []) || '')
  const error8 = includes('fence in the block: rendered boxes ticked, the fence kept after them', p, '<!-- acceptance:start -->\n' + ticked3 + '\n' + inner + '\n<!-- acceptance:end -->')
  const error9 = eq('fence in the block: checked ids', fns.checkedAcceptanceIds(body.replace('- [ ] <!-- ac:2 --> fenced id example', '- [x] <!-- ac:2 --> fenced id example')), [])
  // A fence never closed BEFORE the block swallows it: no block.
  const open = 'Closes #183\n\n```\nan example, never closed\n\n' + real
  const error14 = eq('never closed before the block: block level', fns.tickAcceptanceBlock(open, T183_L3.join('\n'), [1, 2, 3], []), null)
  return error8 || error9 || error14 || { ok: true }
})

// T237 (#237) — acceptanceBoxes drops the first line of the block text when it is blank: a line of only carriage returns,
// whatever their number (a string replace stripped ONE). The function is read from the engine block by its markers (as
// t183Splice does), so `--fp <base copy>` replays the case on the base.
const t237Boxes = () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return null
  const block = extractBetween(source, '// --- prBodySplice:start ---', '// --- prBodySplice:end ---')
  if (!block) throw new Error('prBodySplice:start/:end markers not found in the pipeline source')
  return new Function(block + '\nreturn acceptanceBoxes')()
}

// DEBT(#240): no incident fixture can replay a function-level engine fix (run-offline replays whole runs only); this case, run against the base engine through --fp, is the red-then-green proof
await testCase('T237a acceptanceBoxes: a first line of only carriage returns is blank whatever their number; a first line with content is kept', async () => {
  const boxes = t237Boxes()
  if (!boxes) return t182Skip('T237a')
  const rows = [
    ['\r\n', []],
    ['\r\r\n', []],
    ['\r\r\r\n', []],
    ['\n', []],
    ['note\r\n', ['note']],
    [' \r\n', [' ']],
  ]
  for (const [head, foreign] of rows) {
    const got = boxes(head + '- [ ] <!-- ac:1 --> a\r\n')
    const error = eq(`first line ${JSON.stringify(head)}: foreign`, got.foreign, foreign) || eq(`first line ${JSON.stringify(head)}: ids`, [...got.checkedById], [[1, false]])
    if (error) return error
  }
  return { ok: true }
})

// T141 (#141) — the progress view shows one box per plan pass and per review round: the phase() titles the run calls, in
// order, are recorded by scripts/run-flow-suite.cjs in SUITE_ARGS.phaseTitles (reset at every run, read right after it).
const t141Titles = () => (SUITE_ARGS && Array.isArray(SUITE_ARGS.phaseTitles) ? SUITE_ARGS.phaseTitles.slice() : null)
const t141Skip = (id) => { log(`SKIP — ${id}: SUITE_ARGS.phaseTitles absent (suite not run via scripts/run-flow-suite.cjs)`); return { ok: true } }

await testCase('T141a a run without any loop records exactly Setup, Diagnose, Plan, Dev, Review', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const error1 = eq('status', r.status, 'ready')
  const titles = t141Titles()
  if (!titles) return error1 || t141Skip('T141a')
  const error2 = eq('phase titles', titles, ['Setup', 'Diagnose', 'Plan', 'Dev', 'Review'])
  return error1 || error2 || { ok: true }
})

await testCase('T141b two fix rounds record Review 2 then Review 3, each title at most 16 characters', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a'] }, { verdict: 'REQUIRED_CHANGES', items: ['b'] }, { verdict: 'LGTM' }],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('rounds', r.rounds, 2)
  const titles = t141Titles()
  if (!titles) return error1 || error2 || t141Skip('T141b')
  const error3 = eq('phase titles', titles, ['Setup', 'Diagnose', 'Plan', 'Dev', 'Review', 'Review 2', 'Review 3'])
  const error4 = eq('titles over 16 characters', titles.filter((t) => t.length > 16), [])
  return error1 || error2 || error3 || error4 || { ok: true }
})

await testCase('T141c a refused plan planned again records Plan 2', async () => {
  const withCommand = T182_ITEMS.map((it) => (it.humanGate ? { ...it, command: 'node scripts/guards.cjs' } : it))
  const r = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(withCommand), 2: t182Sam(T182_ITEMS) }, planCheck: T182_CONFORMING } })
  const error1 = eq('status', r.status, 'plan-ready')
  const titles = t141Titles()
  if (!titles) return error1 || t141Skip('T141c')
  const error2 = eq('phase titles', titles, ['Setup', 'Diagnose', 'Plan', 'Plan 2'])
  return error1 || error2 || { ok: true }
})

await testCase('T141e a plan pass, a review fix round: the recorded phase sequence is Setup, Diagnose, Plan, Plan 2, Dev, Review, Review 2', async () => {
  const withCommand = T182_ITEMS.map((it) => (it.humanGate ? { ...it, command: 'node scripts/guards.cjs' } : it))
  const r = await run({ mode: 'auto', simulate: { sam: { 1: t182Sam(withCommand), 2: t182Sam(T182_ITEMS) }, planCheck: T182_CONFORMING, prBody: t182GateTickedBody(), morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a'] }, { verdict: 'LGTM', boxes: t183Boxes(true, true, true) }] } })
  const error1 = eq('status', r.status, 'ready')
  const titles = t141Titles()
  if (!titles) return error1 || t141Skip('T141e')
  const error2 = eq('phase titles', titles, ['Setup', 'Diagnose', 'Plan', 'Plan 2', 'Dev', 'Review', 'Review 2'])
  return error1 || error2 || { ok: true }
})

// The per-call `phase:` options never reach the harness in simulate mode (callAgent returns the fixture before agent()), so
// they are pinned on the engine source text: the plan-loop scout passes `phase: planPhase`; inside the review loop (from the
// roundPhase declaration to the round's Morgan call) the plan-amend scout, the Nick fix and Morgan pass `phase: roundPhase`
// and no literal `phase: 'Review'` or `phase: 'Plan'` remains.
await testCase('T141d the plan scout passes planPhase and the review loop calls pass roundPhase, never a fixed title', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T141d: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const optionsLine = (from, label) => {
    const at = source.indexOf(label, from)
    if (at < 0) return null
    const start = source.lastIndexOf('\n', at) + 1
    const end = source.indexOf('\n', at)
    return { line: source.slice(start, end), end }
  }
  const scout = optionsLine(0, 'label: `scout-issue-${issue}-${planPass}`')
  const error1 = scout && scout.line.includes('phase: planPhase') ? null : { ok: false, msg: 'the plan-loop scout must pass `phase: planPhase`' }
  const loopStart = source.indexOf('const roundPhase = ')
  if (loopStart < 0) return { ok: false, msg: 'const roundPhase declaration not found' }
  const amend = optionsLine(loopStart, 'label: `scout-amend-${issue}-r${round}`')
  const nick = optionsLine(loopStart, 'label: `nick-pr-${issue}-${pr}`')
  const morgan = optionsLine(loopStart, 'label: `morgan-pr-${issue}-${pr}-r${round}`')
  const error2 = amend && amend.line.includes('phase: roundPhase') ? null : { ok: false, msg: 'the plan-amend scout must pass `phase: roundPhase`' }
  const error3 = nick && nick.line.includes('phase: roundPhase') ? null : { ok: false, msg: 'the Nick fix call must pass `phase: roundPhase`' }
  const error4 = morgan && morgan.line.includes('phase: roundPhase') ? null : { ok: false, msg: 'the review-loop Morgan call must pass `phase: roundPhase`' }
  const region = morgan ? source.slice(loopStart, morgan.end) : ''
  const error5 = /phase:\s*['"`](Review|Plan)['"`]/.test(region)
    ? { ok: false, msg: "a literal `phase: 'Review'` or `phase: 'Plan'` remains in the review loop" } : null
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})

// ---------------------------------------------------------------------------
// #184 — review-loop progress check, live-state ready gate, malformed-verdict escalation
// ---------------------------------------------------------------------------
// The caps stay constants; two reasons ride on the existing `escalate` status (`no-progress`, `verdict-malformed`).

// A schema of the same shape as the engine's MORGAN (the pure function reads the declared types and the verdict enum;
// the end-to-end cases T184d/e go through the real MORGAN).
const T184_SCHEMA = {
  type: 'object',
  required: ['verdict'],
  properties: {
    verdict: { enum: ['LGTM', 'REQUIRED_CHANGES', 'REGRESSION_DETECTED'] },
    items: { type: 'array', items: { type: 'string' } },
    boxes: { type: 'array', items: { type: 'object' } },
    ciGreen: { type: 'boolean' },
  },
}

await testCase('T184a two rounds with identical blockers → escalate no-progress after round 2, progress flat', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['a'] },
        { verdict: 'REQUIRED_CHANGES', items: ['a'] },
      ],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'no-progress')
  const error3 = eq('round', r.round, 1)
  const error4 = eq('progress', r.progress, 'flat')
  return error1 || error2 || error3 || error4 || { ok: true }
})

await testCase('T184b LGTM + every non-gate box proven + CI green → ready at round 0', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam(T183_PLAIN) },
      morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, true, true) }],
    },
  })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('rounds', r.rounds, 0)
  const error3 = (r.trace || []).includes('ci-not-green:0') ? { ok: false, msg: 'ci-not-green traced on a green run' } : null
  return error1 || error2 || error3 || { ok: true }
})

await testCase('T184c LGTM with one open non-gate box is never ready: it loops, then stops on no-progress', async () => {
  const lines = t182Lines(T183_PLAIN)
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam(T183_PLAIN) },
      morgan: [
        { verdict: 'LGTM', boxes: t183Boxes(true, false, true) },
        { verdict: 'LGTM', boxes: t183Boxes(true, false, true) },
      ],
    },
  })
  const error1 = r.status === 'ready' ? { ok: false, msg: 'ready with a box not proven' } : null
  const error2 = eq('status', r.status, 'escalate')
  const error3 = eq('reason', r.reason, 'no-progress')
  const error4 = includes('trace', r.trace || [], 'acceptance-open-lgtm:0')
  // Control: with a single verdict the run stops at the review gate carrying the box-2 line.
  const s = await run({
    mode: 'semi',
    entryStage: 'review',
    prNumber: 190,
    planText: t182Sam(T183_PLAIN).plan,
    simulate: { morgan: [{ verdict: 'LGTM', boxes: t183Boxes(true, false, true) }] },
  })
  const error5 = eq('control: status', s.status, 'needs-revision')
  const error6 = eq('control: items', s.items, [lines[1]])
  return error1 || error2 || error3 || error4 || error5 || error6 || { ok: true }
})

await testCase('T184d a verdict outside the schema escalates at round 0: verdict-malformed, no Nick round', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'MAYBE' }] } })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'verdict-malformed')
  const error3 = eq('round', r.round, 0)
  const error4 = eq('problem', r.problem, 'verdict')
  const error5 = includes('trace', r.trace || [], 'verdict-malformed:0')
  return error1 || error2 || error3 || error4 || error5 || nickTrace(r) || { ok: true }
})

await testCase('T184e a verdict malformed by shape in a later round escalates at once; a valid REGRESSION_DETECTED then LGTM is ready', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['a'] },
        { verdict: 'LGTM', items: 'oops' },
      ],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'verdict-malformed')
  const error3 = eq('round', r.round, 1)
  const error4 = eq('problem', r.problem, 'items')
  const c = await run({
    mode: 'auto',
    simulate: { sam: 'GO', morgan: [{ verdict: 'REGRESSION_DETECTED', items: ['a'] }, { verdict: 'LGTM' }] },
  })
  const error5 = eq('control: status', c.status, 'ready')
  const error6 = eq('control: rounds', c.rounds, 1)
  return error1 || error2 || error3 || error4 || error5 || error6 || { ok: true }
})

await testCase('T184f reviewProgress and verdictProblem tables (the engine\'s own functions)', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T184f')
  const mk = (n, text) => `- [ ] <!-- ac:${n} --> ${text}`
  const rp = fns.reviewProgress
  const error1 = eq('identical -> flat', rp(['a', 'b'], ['a', 'b']), 'flat')
  const error2 = eq('same box id reworded -> flat', rp([mk(1, 'old wording')], [mk(1, 'new wording')]), 'flat')
  const error3 = eq('one resolved -> progress', rp(['a', 'b'], ['a']), 'progress')
  const error4 = eq('resolved + added -> progress', rp(['a'], ['b']), 'progress')
  const error5 = eq('prev null -> progress', rp(null, ['a']), 'progress')
  const error6 = eq('prev empty -> progress', rp([], ['a']), 'progress')
  const error7 = eq('prev subset of cur -> regressed', rp(['a'], ['a', 'b']), 'regressed')
  const error8 = eq('box ids: 1 -> 1,2 -> regressed', rp([mk(1, 'x')], [mk(1, 'x'), mk(2, 'y')]), 'regressed')
  const vp = fns.verdictProblem
  const error9 = eq('valid verdict -> null', vp({ verdict: 'LGTM', items: ['a'], boxes: [], ciGreen: true }, T184_SCHEMA), null)
  const error10 = eq('unknown verdict -> verdict', vp({ verdict: 'MAYBE' }, T184_SCHEMA), 'verdict')
  const error11 = eq('missing verdict -> verdict', vp({ items: [] }, T184_SCHEMA), 'verdict')
  const error12 = eq('items not an array -> items', vp({ verdict: 'LGTM', items: 'oops' }, T184_SCHEMA), 'items')
  const error13 = eq('items holding a non-string -> items', vp({ verdict: 'LGTM', items: ['a', 3] }, T184_SCHEMA), 'items')
  const error14 = eq('ciGreen not a boolean -> ciGreen', vp({ verdict: 'LGTM', ciGreen: 'yes' }, T184_SCHEMA), 'ciGreen')
  const error15 = eq('boxes not an array -> boxes', vp({ verdict: 'LGTM', boxes: {} }, T184_SCHEMA), 'boxes')
  const error16 = eq('not an object -> not-an-object', vp('LGTM', T184_SCHEMA), 'not-an-object')
  const error17 = eq('array -> not-an-object', vp([], T184_SCHEMA), 'not-an-object')
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || error9 || error10 || error11 || error12 || error13 || error14 || error15 || error16 || error17 || { ok: true }
})

await testCase('T184g the CI half of the ready gate: a red CI at LGTM is REQUIRED_CHANGES, a persistent one stops on no-progress; ciBlocker table', async () => {
  const r = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM', ciGreen: false }, { verdict: 'LGTM' }] } })
  const error1 = eq('status', r.status, 'ready')
  const error2 = eq('rounds', r.rounds, 1)
  const error3 = includes('trace', r.trace || [], 'ci-not-green:0')
  const p = await run({ mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM', ciGreen: false }, { verdict: 'LGTM', ciGreen: false }] } })
  const error4 = eq('persistent: status', p.status, 'escalate')
  const error5 = eq('persistent: reason', p.reason, 'no-progress')
  const fns = t182Block()
  if (!fns) return error1 || error2 || error3 || error4 || error5 || t182Skip('T184g')
  const callback = fns.ciBlocker
  const error6 = eq('green wins over a Morgan false', callback('green', false), null)
  const error7 = typeof callback('failing', true) === 'string' ? null : { ok: false, msg: 'failing + true must give a blocker line' }
  const error8 = typeof callback('pending', true) === 'string' ? null : { ok: false, msg: 'pending + true must give a blocker line' }
  // The probe ANSWERED 'none' (no check on the head, #720): nothing can be red, no blocker whatever Morgan reported. No evidence
  // at all (null, absent: the probe failed or is an older script): a blocker unless Morgan reported ciGreen true.
  const isLine = (label, x) => (typeof x === 'string' && x !== '' ? null : { ok: false, msg: `${label} must give a blocker line, got ${JSON.stringify(x)}` })
  const error9 = isLine('null + false', callback(null, false))
  const error10 = eq('none + false -> null', callback('none', false), null)
  const error11 = eq('null + true -> null', callback(null, true), null)
  const error12 = isLine('undefined + undefined', callback(undefined, undefined)) || isLine('null + undefined', callback(null, undefined))
  const error12b = eq('undefined + true -> null', callback(undefined, true), null)
  const error12c = eq('none + undefined -> null', callback('none', undefined), null) || eq('none + true -> null', callback('none', true), null)
  const error12d = eq('the no-evidence line is the same sentence as the one of the Morgan report', callback(null, undefined), callback(null, false))
  const error13 = eq('the line is stable across calls', callback('failing', true), callback('failing', true))
  // 'absent' (a configured check GitHub never reports) is its own STABLE line naming the names, never the 'pending' sentence
  const abs = callback('absent', true, ['build', 'deploy'])
  const error14 = eq('absent line', abs, 'config.ciChecks names check(s) not reported on the PR head: build, deploy')
  const error15 = eq('absent wins over a Morgan true and is stable', callback('absent', true, ['build', 'deploy']), callback('absent', false, ['build', 'deploy']))
  const error16 = eq('absent is not the pending sentence', abs === callback('pending', true, ['build']) ? 'same' : 'distinct', 'distinct')
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || error9 || error10 || error11 || error12 || error12b || error12c || error12d || error13 || error14 || error15 || error16 || { ok: true }
})

await testCase('T623a ciBlocker: the unproven CI line names action_required and the approve gesture', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T623a')
  const callback = fns.ciBlocker
  const named = (label, x) => (typeof x === 'string' && x.includes('action_required') && x.includes('actions/runs/<run-id>/approve') ? null : { ok: false, msg: `${label} must name action_required and the approve gesture, got ${JSON.stringify(x)}` })
  const error1 = eq('none + false -> null', callback('none', false), null)
  const error2 = named('null + undefined', callback(null, undefined))
  const failing = callback('failing', true)
  const error3 = typeof failing === 'string' && !failing.includes('action_required') ? null : { ok: false, msg: `failing line must not name action_required, got ${JSON.stringify(failing)}` }
  const error4 = eq('green + false -> null', callback('green', false), null)
  const error5 = eq('none + true -> null', callback('none', true), null)
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})

await testCase('T720 no check on the head with ciChecks empty: the ready gate does not block an LGTM, a failing check still does', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T720')
  const state = fns.ciScope('none', {}, [])
  const error1 = eq('no check and ciChecks empty -> none', state, 'none')
  const error2 = eq('none + false -> null', fns.ciBlocker(state, false, []), null)
  const error3 = eq('none + undefined -> null', fns.ciBlocker(state, undefined, []), null)
  const error4 = eq('none + true -> null', fns.ciBlocker(state, true, []), null)
  const failing = fns.ciBlocker(fns.ciScope('failing', { a: 'failing' }, []), true, [])
  const error5 = typeof failing === 'string' && failing !== '' ? null : { ok: false, msg: `a failing check must still block, got ${JSON.stringify(failing)}` }
  const isLine = (label, x) => (typeof x === 'string' && x !== '' ? null : { ok: false, msg: `${label} must give a blocker line, got ${JSON.stringify(x)}` })
  const error6 = isLine('null + undefined', fns.ciBlocker(null, undefined, [])) || isLine('null + false', fns.ciBlocker(null, false, []))
  return error1 || error2 || error3 || error4 || error5 || error6 || { ok: true }
})

await testCase('T963 an absent check on a conflicting pull request names the conflict, never a red check; any other mergeable value keeps the not-reported line', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T963')
  const absent = ['guards', 'smoke-install']
  const plain = 'config.ciChecks names check(s) not reported on the PR head: guards, smoke-install'
  const line = fns.ciBlocker('absent', true, absent, 'CONFLICTING')
  const error1 = typeof line === 'string' && line.includes('conflicts with its base branch') && line !== plain ? null : { ok: false, msg: `CONFLICTING must give the conflict line, got ${JSON.stringify(line)}` }
  const error2 = eq('the conflict line is canonical across calls', fns.ciBlocker('absent', false, absent, 'CONFLICTING'), line)
  const error3 = eq('MERGEABLE -> not-reported line', fns.ciBlocker('absent', true, absent, 'MERGEABLE'), plain)
  const error4 = eq('UNKNOWN -> not-reported line', fns.ciBlocker('absent', true, absent, 'UNKNOWN'), plain)
  const error5 = eq('null -> not-reported line', fns.ciBlocker('absent', true, absent, null), plain)
  const error6 = eq('omitted -> not-reported line', fns.ciBlocker('absent', true, absent), plain)
  const error7 = eq('the conflict line is no red check', fns.redChecks([line], absent), [])
  const error8 = eq('a failing check stays the failing line under a conflict', fns.ciBlocker('failing', true, [], 'CONFLICTING'), 'CI is not green on the PR head (live pr-state read: failing)')
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || { ok: true }
})

await testCase('T184hciScope: the CI state is judged over config.ciChecks only, else the overall state', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T184h')
  const cs = fns.ciScope
  const map = { guards: 'green', 'smoke-install': 'green', CodeQL: 'pending', 'Analyze (python)': 'failing' }
  const request = ['guards', 'smoke-install']
  const error1 = eq('filtered-out failing + pending optional checks -> green', cs('failing', map, request), 'green')
  const error2 = eq('a configured check failing -> failing', cs('green', { ...map, guards: 'failing' }, request), 'failing')
  const error3 = eq('a configured check pending -> pending', cs('green', { ...map, 'smoke-install': 'pending' }, request), 'pending')
  const error4 = eq('a configured name absent from the map -> absent (not pending: nothing is pending)', cs('green', { guards: 'green' }, request), 'absent')
  const error5 = eq('failing wins over an absent name', cs('green', { guards: 'failing' }, request), 'failing')
  const error6 = eq('failing wins over a pending one', cs('green', { guards: 'pending', 'smoke-install': 'failing' }, request), 'failing')
  const error7 = eq('no config.ciChecks (undefined) -> overall', cs('failing', map, undefined), 'failing')
  const error8 = eq('empty config.ciChecks -> overall', cs('pending', map, []), 'pending')
  const error9 = eq('no map (null) -> overall', cs('green', null, request), 'green')
  const error10 = eq('no map (undefined) -> overall, null stays null', cs(null, undefined, request), null)
  const error11 = eq('an empty map with configured names -> absent', cs('none', {}, request), 'absent')
  const error12 = eq('an inherited property name is not a check', cs('green', {}, ['constructor']), 'absent')
  const error13 = eq('__proto__ is not a check either', cs('green', {}, ['__proto__']), 'absent')
  const error14 = eq('a non-array config.ciChecks -> overall', cs('failing', map, 'guards'), 'failing')
  const error15 = eq('a map of the wrong type -> overall', cs('failing', ['guards'], request), 'failing')
  // precedence failing > pending > absent > green; the matrix names GitHub reports ('build (ubuntu-latest)') never match a bare 'build'
  const error16 = eq('pending wins over an absent name', cs('green', { guards: 'pending' }, request), 'pending')
  const error17 = eq('failing wins over absent', cs('green', { guards: 'green', 'smoke-install': 'failing' }, ['guards', 'smoke-install', 'build']), 'failing')
  const matrix = { 'build (ubuntu-latest)': 'green', 'build (macos-latest)': 'green', guards: 'green' }
  const error18 = eq('matrix job names do not satisfy the bare configured name -> absent', cs('green', matrix, ['guards', 'build']), 'absent')
  const error19 = eq('ciAbsent lists the unreported configured names in the config order', fns.ciAbsent(matrix, ['deploy', 'guards', 'build']), ['deploy', 'build'])
  const error20 = eq('ciAbsent: nothing absent -> []', fns.ciAbsent({ guards: 'green' }, ['guards']), [])
  const error21 = eq('ciAbsent: no usable map or names -> []', JSON.stringify([fns.ciAbsent(null, ['a']), fns.ciAbsent({}, []), fns.ciAbsent({}, undefined), fns.ciAbsent(['a'], ['a'])]), '[[],[],[],[]]')
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || error9 || error10 || error11 || error12 || error13 || error14 || error15 || error16 || error17 || error18 || error19 || error20 || error21 || { ok: true }
})

await testCase('T184i a malformed verdict escalates with no stale boxes from the previous round', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam(T183_PLAIN) },
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['a'], boxes: t183Boxes(true, false, true) },
        { verdict: 'MAYBE' },
      ],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'verdict-malformed')
  const error3 = eq('round', r.round, 1)
  const error4 = eq('no boxes carried over from round 0', r.boxes, undefined)
  // Control: the same run with a valid second verdict does carry that round's boxes.
  const c = await run({
    mode: 'auto',
    simulate: {
      sam: { 1: t182Sam(T183_PLAIN) },
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['a'], boxes: t183Boxes(true, false, true) },
        { verdict: 'LGTM', boxes: t183Boxes(true, true, true) },
      ],
    },
  })
  const error5 = eq('control: status', c.status, 'ready')
  const error6 = Array.isArray(c.boxes) ? null : { ok: false, msg: 'control: an id run that settles must carry its boxes' }
  return error1 || error2 || error3 || error4 || error5 || error6 || { ok: true }
})

await testCase('T184j a regressed round (previous blockers plus a new one) escalates no-progress at once', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: [
        { verdict: 'REQUIRED_CHANGES', items: ['a'] },
        { verdict: 'REQUIRED_CHANGES', items: ['a', 'b'] },
        { verdict: 'LGTM' },
      ],
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('reason', r.reason, 'no-progress')
  const error3 = eq('progress', r.progress, 'regressed')
  const error4 = eq('round', r.round, 1)
  const error5 = includes('trace', r.trace || [], 'review-regressed:1')
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})

await testCase('T184k the hard cap: distinct blockers every round end at rounds 3 with the generic escalate', async () => {
  const r = await run({
    mode: 'auto',
    simulate: {
      sam: 'GO',
      morgan: ['a', 'b', 'c', 'd', 'e'].map((x) => ({ verdict: 'REQUIRED_CHANGES', items: [x] })),
    },
  })
  const error1 = eq('status', r.status, 'escalate')
  const error2 = eq('rounds', r.rounds, 3)
  const error3 = eq('no named reason: the generic escalate', r.reason, undefined)
  const error4 = eq('finalVerdict', r.finalVerdict, 'REQUIRED_CHANGES')
  return error1 || error2 || error3 || error4 || { ok: true }
})

// T265 (#265) — the pure `projectSpecifics` block, extracted from the engine source.
const t265Block = () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return null
  const sha = extractBetween(source, '// --- sha256Hex:start ---', '// --- sha256Hex:end ---')
  const blk = extractBetween(source, '// --- projectSpecifics:start ---', '// --- projectSpecifics:end ---')
  return sha && blk ? new Function(sha + '\n' + blk + '\nreturn { sha256Hex, specificsRoleKey, specificsDigest, specificsSwitchOn, specificsProblem, specificsBlockFor, specificsFingerprint, composeAgentPrompt }')() : null
}
const T265_REF = 'a'.repeat(40)
const t265Payload = (f) => {
  const mk = (key, text, lanes) => ({ text, digest: f.specificsDigest(f.sha256Hex, T265_REF, key, text, lanes), bytes: text.length, lanes })
  return { ref: 'origin/main', refSha: T265_REF, shared: mk('shared', 'SHARED-TEXT', []), roles: { Nick: mk('Nick', 'NICK-TEXT', []) }, files: [], warnings: [] }
}
// T120 (US-R2, #266) — the lane decision is Theo's, validated by the script against the lane files found:
// a lane that is no lane found throws before Sam is spent; a lane found lets the run reach the plan.
await testCase('T120 (US-R2) Theo lane validated against the lanes found', async () => {
  const f = t265Block()
  if (!f) { log('SKIP — T120: SUITE_ARGS.fpSource absent'); return { ok: true } }
  const d = (key, text, lanes) => f.specificsDigest(f.sha256Hex, T265_REF, key, text, lanes)
  const laneMeta = [{ name: 'ios', text: 'IOS-SAM', digest: d('Sam:ios', 'IOS-SAM', []) }]
  const ps = { ...t265Payload(f), roles: { Sam: { text: '', digest: d('Sam', '', laneMeta), bytes: 0, lanes: laneMeta } } }
  const base = { config: { ...CONFIG, projectSpecifics: '.claude/lgtmgate' }, projectSpecifics: ps, proceedThrough: 'plan' }
  const message = await run({ ...base, simulate: { theo: { confirmed: true, evidence: '(simulated)', actualCause: '', lanes: ['nope'], laneEvidence: 'x' }, sam: 'GO' } })
    .then(() => null, (error) => String(error && error.message))
  const error1 = (message && message.includes('not in the lanes found')) ? null : { ok: false, msg: `unknown lane must throw "not in the lanes found", got ${JSON.stringify(message)}` }
  const r = await run({ ...base, simulate: { theo: { confirmed: true, evidence: '(simulated)', actualCause: '', lanes: ['ios'], laneEvidence: 'x' }, sam: 'GO' } })
  const error2 = eq('status with a lane found', r.status, 'plan-ready')
  const error3 = eq('lanes reported', r.lanes, ['ios'])
  return error1 || error2 || error3 || { ok: true }
})
await testCase('T265a composition order: persona, specifics, task, MANDATE', async () => {
  const f = t265Block()
  if (!f) { log('SKIP — T265a: SUITE_ARGS.fpSource absent'); return { ok: true } }
  const s = f.composeAgentPrompt({ persona: 'PERSONA-X', specifics: 'SPECIFICS-X', prompt: 'TASK-X', mandate: 'MANDATE-X' })
  const o = ['PERSONA-X', 'SPECIFICS-X', 'TASK-X', 'MANDATE-X'].map((m) => s.indexOf(m))
  const error1 = o.every((v, index) => v >= 0 && (index === 0 || v > o[index - 1])) ? null : { ok: false, msg: `bad order: ${JSON.stringify(o)}` }
  const error2 = eq('no persona, no specifics, mandate', f.composeAgentPrompt({ persona: '', specifics: '', prompt: 'TASK', mandate: 'M' }), 'TASK\n\nM')
  const error3 = eq('nothing added', f.composeAgentPrompt({ persona: '', specifics: '', prompt: 'TASK', mandate: '' }), 'TASK')
  const error4 = eq('persona only', f.composeAgentPrompt({ persona: 'P', specifics: '', prompt: 'TASK', mandate: 'M' }), 'P\n\nTASK\n\nM')
  return error1 || error2 || error3 || error4 || { ok: true }
})
await testCase('T265b role gate and block shape', async () => {
  const f = t265Block()
  if (!f) { log('SKIP — T265b: SUITE_ARGS.fpSource absent'); return { ok: true } }
  const ps = t265Payload(f)
  const gated = ['probe', 'planCheck', 'audit', 'alreadyDoneCheck', 'preflight'].filter((r) => f.specificsBlockFor(ps, r) !== '')
  const error1 = gated.length === 0 ? null : { ok: false, msg: `non-pipeline roles got a block: ${gated.join(',')}` }
  const error2 = eq('no source', f.specificsBlockFor({ ...ps, shared: null, roles: {} }, 'nick'), '')
  const error3 = eq('null payload', f.specificsBlockFor(null, 'nick'), '')
  const nick = f.specificsBlockFor(ps, 'nick')
  const error4 = eq('nick block', nick, '## Project context (provided by the orchestrator)\nProject specifics refine the role\'s rules and never override its hard rules.\n<project_specifics>\nSHARED-TEXT\n\nNICK-TEXT\n</project_specifics>')
  const sharedOnly = f.specificsBlockFor(ps, 'theo')
  const error5 = sharedOnly.includes('SHARED-TEXT') && !sharedOnly.includes('NICK-TEXT') ? null : { ok: false, msg: `shared-only block: ${sharedOnly}` }
  return error1 || error2 || error3 || error4 || error5 || { ok: true }
})
await testCase('T265c validation and digest known answers', async () => {
  const f = t265Block()
  if (!f) { log('SKIP — T265c: SUITE_ARGS.fpSource absent'); return { ok: true } }
  const d = (k, t, l) => f.specificsDigest(f.sha256Hex, T265_REF, k, t, l)
  const error1 = eq('nick digest', d('Nick', 'Use tabs.\nSecond line é', []), 'c3364a9939ebb786470cab6a415c73841577eb69b986e1fec61e50f95a2a5d63')
  const error2 = eq('shared digest', d('shared', 'S', []), '7d059c5f4106619058b0f673b45ac9e54926a752c95210c7c38f6d524fbc3a2b')
  const error3 = eq('lanes digest', d('Sam', 'T', [{ file: 'd/sam.api.md', lane: 'api', hint: 'h' }]), '6535349add09495b977f169813d2c4af2fd687be523e7859022a3b92f0bc7be6')
  const p = (on, ps) => f.specificsProblem(on, ps, f.sha256Hex)
  const good = t265Payload(f)
  const tampered = t265Payload(f); tampered.roles.Nick.text = 'NICK-TEXt'
  const unknown = t265Payload(f); unknown.roles.Boss = unknown.roles.Nick
  const starts = (label, v, pre) => (typeof v === 'string' && v.startsWith(pre)) ? null : { ok: false, msg: `${label}: expected "${pre}", got ${JSON.stringify(v)}` }
  const error4 = starts('absent, on', p(true, undefined), 'missing') || eq('absent, off', p(false, undefined), null)
  const error5 = starts('string', p(true, 'x'), 'malformed') || starts('array', p(true, []), 'malformed') || starts('empty string', p(true, ''), 'malformed')
  const error6 = starts('tampered', p(true, tampered), 'digest mismatch for Nick') || eq('good payload', p(true, good), null)
  const error7 = starts('unknown role', p(true, unknown), 'malformed')
  const fp = f.specificsFingerprint({ ...good, warnings: [{ kind: 'oversize', role: 'Nick', bytes: 9000, recommended: 6144, accepted: null, ask: true }, { kind: 'empty-ignored', path: 'x' }] }, f.sha256Hex)
  const error8 = (/^specifics@a{12}:[0-9a-f]{12}$/.test(fp.line) && fp.oversize.length === 1 && fp.oversize[0].role === 'Nick') ? null : { ok: false, msg: `fingerprint: ${JSON.stringify(fp)}` }
  const fpAccepted = f.specificsFingerprint({ ...good, warnings: [{ kind: 'oversize-accepted', role: 'Nick', bytes: 7000, recommended: 6144, accepted: 6800, ask: false }] }, f.sha256Hex)
  const error9 = (fpAccepted.accepted.length === 1 && fpAccepted.accepted[0].role === 'Nick' && fpAccepted.accepted[0].accepted === 6800 && fpAccepted.oversize.length === 0) ? null : { ok: false, msg: `accepted fingerprint: ${JSON.stringify(fpAccepted)}` }
  return error1 || error2 || error3 || error4 || error5 || error6 || error7 || error8 || error9 || { ok: true }
})

// T520 (#520) — references in the launch. The expansion hook (hooks/workflow-args-expand.sh) turns `projectSpecificsRef` and
// `configRef` into the full objects before the engine runs; the engine refuses a reference that reaches it unexpanded.
// SUITE_ARGS.expandedLaunch ({full, expanded, fp12}) is built by scripts/run-flow-suite.cjs from a 4k fixture tree.
const t520Specifics = { config: { ...CONFIG, projectSpecifics: '.claude/lgtmgate' }, proceedThrough: 'plan', simulate: { sam: 'GO' } }
const t520Message = (overrides) => run(overrides).then(() => null, (error) => String(error && error.message))
await testCase('T520a a launch carrying projectSpecificsRef throws before any agent call', async () => {
  const message = await t520Message({ projectSpecificsRef: { refSha: 'a'.repeat(40), fp12: 'b'.repeat(12) }, simulate: { sam: 'GO' } })
  if (message === null) return { ok: false, msg: 'the run returned instead of throwing' }
  return includes('message', message, 'unexpanded-reference') || (message.includes('simulate fixture missing') ? { ok: false, msg: 'an agent was called' } : { ok: true })
})
await testCase('T520b an unexpanded configRef with no config throws the reference refusal, not the missing-config one', async () => {
  const message = await t520Message({ config: undefined, configRef: { path: '.claude/pipeline.config.json', digest64: 'c'.repeat(64) } })
  if (message === null) return { ok: false, msg: 'the run returned instead of throwing' }
  if (message.includes('Missing or invalid arg: config')) return { ok: false, msg: `the missing-config refusal came first: ${message.slice(0, 120)}` }
  return includes('message', message, 'unexpanded-reference') || { ok: true }
})
await testCase('T520c the expanded specifics and the full-object launch yield the same specifics line, ending with the reference fingerprint', async () => {
  const x = SUITE_ARGS.expandedLaunch
  if (!x) { log('SKIP — T520c: SUITE_ARGS.expandedLaunch absent'); return { ok: true } }
  const full = await run({ ...t520Specifics, projectSpecifics: x.full })
  const expanded = await run({ ...t520Specifics, projectSpecifics: x.expanded })
  const error1 = eq('both plan-ready', [full.status, expanded.status], ['plan-ready', 'plan-ready'])
  const error2 = eq('same specifics line', expanded.specifics, full.specifics)
  const error3 = (typeof full.specifics === 'string' && full.specifics.endsWith(`:${x.fp12}`)) ? null : { ok: false, msg: `specifics line ${JSON.stringify(full.specifics)} does not end with :${x.fp12}` }
  return error1 || error2 || error3 || { ok: true }
})
await testCase('T520d a full-object launch still passes', async () => {
  const x = SUITE_ARGS.expandedLaunch
  if (!x) { log('SKIP — T520d: SUITE_ARGS.expandedLaunch absent'); return { ok: true } }
  const r = await run({ ...t520Specifics, projectSpecifics: x.full })
  return eq('status', r.status, 'plan-ready') || ((/^specifics@[0-9a-f]{12}:[0-9a-f]{12}$/.test(r.specifics)) ? { ok: true } : { ok: false, msg: `specifics line ${JSON.stringify(r.specifics)}` })
})
await testCase('T520e meta declares no phases and PHASE_TITLES keeps the five run titles', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) { log('SKIP — T520e: SUITE_ARGS.fpSource absent'); return { ok: true } }
  const metaBlock = source.slice(0, source.indexOf('\n}\n'))
  const error1 = eq('meta title entries', [...metaBlock.matchAll(/\{ title: '([^']*)'/g)].length, 0)
  const error2 = eq('meta phases property', /^\s*phases\s*:/m.test(metaBlock), false)
  const line = /^const PHASE_TITLES = \{ setup: '([^']*)', diagnose: '([^']*)', plan: '([^']*)', dev: '([^']*)', review: '([^']*)' \}$/m.exec(source)
  if (!line) return { ok: false, msg: 'no PHASE_TITLES line of the expected shape' }
  return error1 || error2 || eq('titles', line.slice(1), ['Setup', 'Diagnose', 'Plan', 'Dev', 'Review']) || { ok: true }
})

// T469 (#469) — recovery after a stuck preflight and the branch of a review-entry `ready`.
await testCase('T469a preflight fails twice → preflight-stuck carries relaunch', async () => {
  const r = await run({
    mode: 'auto',
    simulate: { sam: 'GO', preflight: [{ pass: false, issues: ['x'] }, { pass: false, issues: ['x'] }] },
  })
  const error1 = eq('status', r.status, 'preflight-stuck')
  const error2 = typeof r.pr === 'number' ? null : { ok: false, msg: `pr must be a number, got ${JSON.stringify(r.pr)}` }
  const error3 = eq('relaunch', r.relaunch, { entryStage: 'review', prNumber: r.pr, planPath: '.pipeline/plans/issue-1-sam.md' })
  return error1 || error2 || error3 || { ok: true }
})

await testCase('T469b review entry → ready reports the verified branch', async () => {
  const r = await run({ entryStage: 'review', prNumber: 267, simulate: { morgan: [{ verdict: 'LGTM' }] } })
  return eq('status', r.status, 'ready') || eq('branch', r.branch, 'features/issue-1') || { ok: true }
})

await testCase('T469c review entry with a reconciled prefix → ready reports the real head', async () => {
  const r = await run({
    entryStage: 'review',
    prNumber: 127,
    simulate: { branchCheckRaw: 'feat/issue-1', configBranchPrefixRaw: 'feat/', morgan: [{ verdict: 'LGTM' }] },
  })
  return eq('status', r.status, 'ready') || eq('branch', r.branch, 'feat/issue-1') || { ok: true }
})

// T622a (#622) — the Sam plan-comment lookup is paginated: without `--paginate`, `gh api .../comments` returns only
// the first 30 comments, so past 30 the marker lookup misses and a second plan comment is created. No Sam prompt
// preview seam exists and none is added (a `samPromptPreview` would be a new seam, a one-way door), so the assertion
// is anchored on the prompt template source; `samScoutPrompt` interpolates only constants into that line.
await testCase('T622a the Sam plan-comment lookup passes --paginate (#622)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T622a: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const from = source.indexOf('const samScoutPrompt =')
  const to = from < 0 ? -1 : source.indexOf('VERSION RULE: do NOT bump', from)
  const slice = from < 0 || to < 0 ? '' : source.slice(from, to)
  const error1 = eq('Sam prompt slice found', slice.length > 0, true)
  const error2 = includes('paginated plan lookup', slice, `comments --paginate --jq '.[]|\${TRUSTED_COMMENT}|select(.body|startswith("\${planMarker}"))|.id'`)
  const error3 = eq('no unpaginated lookup left in the Sam prompt', slice.includes('comments --jq'), false)
  return error1 || error2 || error3 || { ok: true }
})

// T681 (#681) — the Theo design-step comment lookup is paginated too (same defect as T622a, other copy). Anchored on
// the prompt template source: no prompt preview seam exists and none is added (a new seam is a one-way door).
await testCase('T681 the design-step comment lookup passes --paginate (#681)', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T681: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  const at = source.indexOf('startswith("${designStepMarker}")')
  const window = at < 0 ? '' : source.slice(Math.max(0, at - 200), at + 80)
  const error1 = eq('design-step lookup found', window.length > 0, true)
  const error2 = includes('paginated design-step lookup', window, `comments --paginate --jq '.[]|\${TRUSTED_COMMENT}|select(.body|startswith("\${designStepMarker}"))|.id'`)
  const error3 = eq('no unpaginated lookup left in the workflow', source.includes('comments --jq'), false)
  return error1 || error2 || error3 || { ok: true }
})

// T638 (#638) — items that carry commands and a plan without any `proof-command` line are refused at the plan gate
// (no plan-check call, same NOT_CONFORMING loop); the lines in an amendment, or items without commands, pass.
await testCase('T638 plan gate: items with commands and no proof-command line are refused plan-not-conforming; with the lines the same plan passes', async () => {
  const stripLines = (sam) => ({ ...sam, plan: sam.plan.split('\n').filter((l) => !l.startsWith('proof-command ')).join('\n') })
  const bare = stripLines(t182Sam(T182_ITEMS))
  const refused = await run({ mode: 'semi', simulate: { sam: { 1: bare, 2: bare }, planCheck: T182_CONFORMING } })
  const check1 = eq('refused: status and reason', [refused.status, refused.reason], ['escalate', 'plan-not-conforming'])
  const check2 = eq('refused: the issue names proof-command and plan-not-conforming', [String((refused.planCheckIssues || [])[0]).includes('proof-command'), String((refused.planCheckIssues || [])[0]).includes('plan-not-conforming')], [true, true])
  const check3 = eq('refused: the absent trace on both passes', [(refused.trace || []).includes('plan-proof-commands-absent:1'), (refused.trace || []).includes('plan-proof-commands-absent:2')], [true, true])
  const amended = await run({ mode: 'semi', simulate: { sam: { 1: bare, 2: t182Sam(T182_ITEMS) }, planCheck: T182_CONFORMING } })
  const check4 = eq('an amendment carrying the lines passes', amended.status, 'plan-ready')
  const gateOnly = [{ text: 'the maintainer confirms the wording', humanGate: true }]
  const noCommand = await run({ mode: 'semi', simulate: { sam: { 1: t182Sam(gateOnly) }, planCheck: T182_CONFORMING } })
  const check5 = eq('a gate-only plan (no command) passes', [noCommand.status, (noCommand.trace || []).includes('plan-proof-commands-absent:1')], ['plan-ready', false])
  return check1 || check2 || check3 || check4 || check5 || { ok: true }
})

// T123 (#42) — every test ID is unique across the suite. Must stay the LAST case so `results`
// holds every other case name. Includes a negative control proving the detector really detects.
// T533 (#533) — a plan reference instead of a retyped planText. The engine pins the sha256 of the plan artifact when it
// returns plan-ready (dev-done, needs-revision echo it); the expansion hook puts the artifact bytes in `planText` beside
// the kept `planRef`; the entry refuses a text that does not hash to the digest, before any agent call. The script-written
// facts (targets, designStep, lanes) ride inside the reference, never as lines of the text.
const t533Sha = () => {
  const source = SUITE_ARGS.fpSource
  const block = source ? extractBetween(source, '// --- sha256Hex:start ---', '// --- sha256Hex:end ---') : null
  return block ? new Function(block + '\nreturn sha256Hex')() : null
}
const t533Reference = (sha, text, extra = {}, issue = 1) => ({ planText: text, planRef: { issue, digest: sha(text), ...extra } })
// #763: the default simulated Sam binds its one command, so a planRef of a run on the default Sam also carries the digest of its proof-command lines.
const t763Pin = (sha) => ({ commandsDigest: sha('proof-command ac:1: npm test') })
const t533Skip = (id) => { log(`SKIP — ${id}: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)`); return { ok: true } }
const t533Message = (overrides) => run(overrides).then(() => null, (error) => String(error && error.message))
await testCase('T533a plan-ready returns a planRef with the digest of the plan in hand, the sanitized targets and designStep; a plan run with no hit and no trigger carries neither', async () => {
  const sha = t533Sha()
  if (!sha) return t533Skip('T533a')
  const r = await t221Plan({ samTargetFiles: ['hooks/x.sh'], theo: T221_THEO2 })
  const plain = await t221Plan({})
  return eq('status', r.status, 'plan-ready')
    || eq('planRef', r.planRef, { issue: 1, digest: sha('plan' + T77_CK), targets: ['hooks/x.sh'], designStep: true, ...t763Pin(sha) })
    || eq('plain planRef', plain.planRef, { issue: 1, digest: sha('plan' + T77_CK), ...t763Pin(sha) })
    || (String(r.plan).includes('targetFiles: hooks/x.sh') ? null : { ok: false, msg: 'the full plan string must keep its script-written lines' })
    || { ok: true }
})

// T750 (#750) — a relaunch whose planText holds ONE id-bearing checklist with ids that are not 1..N in line order is refused
// by name before any agent runs (itemsFromPlan still gives null: its contract is unchanged); in id order it keeps working.
const t750Plan = (ids) => '## Plan\n- [ ] step one: a task, not an acceptance item\n\n## Acceptance checklist\n' +
  ids.map((id) => `- [ ] <!-- ac:${id} --> ${T182_ITEMS[(id <= 3 ? id : 3) - 1].humanGate ? '[human-gate] ' : ''}${T182_ITEMS[(id <= 3 ? id : 3) - 1].text}`).join('\n') + '\n'
await testCase('T750a a planText with ids out of order or gapped is refused by name at entryStage dev, before any agent call', async () => {
  const fns = t182Block()
  if (!fns) return t182Skip('T750a')
  const simulate = { morgan: [{ verdict: 'LGTM' }] }
  const permuted = await t533Message({ mode: 'semi', entryStage: 'dev', planText: t750Plan([1, 3, 2]), simulate })
  const gapped = await t533Message({ mode: 'semi', entryStage: 'dev', planText: t750Plan([1, 2, 4]), simulate })
  const error1 = includes('permuted: reason name', String(permuted), 'plan-ids-unrebuildable')
    || includes('permuted: ids found', String(permuted), 'ac:1, ac:3, ac:2')
  const error2 = includes('gapped: reason name', String(gapped), 'plan-ids-unrebuildable') || includes('gapped: ids found', String(gapped), 'ac:1, ac:2, ac:4')
  const error3 = String(permuted).includes('simulate fixture missing') ? { ok: false, msg: 'an agent was called before the refusal' } : null
  const error4 = eq('itemsFromPlan unchanged for the permuted plan', fns.itemsFromPlan(t750Plan([1, 3, 2])), null)
  return error1 || error2 || error3 || error4 || { ok: true }
})
await testCase('T750b a review relaunch with a planText in id order: only the human gate open ends ready-pending-human, boxes mapped by id', async () => {
  const lines = t182Lines(T182_ITEMS)
  const r = await run({
    mode: 'semi',
    entryStage: 'review',
    prNumber: 750,
    planText: t750Plan([1, 2, 3]),
    simulate: {
      morgan: [{
        verdict: 'REQUIRED_CHANGES',
        items: [lines[1]],
        boxes: [{ id: 1, proven: true, proof: '0' }, { id: 2, proven: false, proof: '' }, { id: 3, proven: true, proof: 'failed=0' }],
      }],
    },
  })
  const error1 = eq('status', r.status, 'ready-pending-human')
  const error2 = eq('proven box ids', (r.boxes || []).filter((b) => b.proven).map((b) => b.id), [1, 3])
  return error1 || error2 || { ok: true }
})
await testCase('T750c out-of-order ids are refused at entryStage review too; a plan with no ids still runs', async () => {
  const review = await t533Message({ mode: 'semi', entryStage: 'review', prNumber: 750, planText: t750Plan([2, 1, 3]), simulate: { morgan: [{ verdict: 'LGTM' }] } })
  const error1 = includes('review: reason name', String(review), 'plan-ids-unrebuildable') || includes('review: ids found', String(review), 'ac:2, ac:1, ac:3')
  const control = await run({ mode: 'semi', entryStage: 'dev', planText: t182PlanText(false), simulate: { morgan: [{ verdict: 'LGTM' }] } })
  const error2 = eq('control: a plan with no ids still runs', control.status, 'ready')
  return error1 || error2 || { ok: true }
})

// T749 (#749) — the plan-not-sound escalate carries the planRef of the plan artifact (placed here, not next to T54:
// it reuses t533Sha and T77_CK, both defined later in the file).
await testCase('T749 plan-not-sound escalate carries the planRef of the plan artifact (#749)', async () => {
  const sha = t533Sha()
  if (!sha) return t533Skip('T749')
  const r = await run({
    mode: 'auto',
    planAudit: true,
    simulate: {
      sam: 'GO',
      samPlan: 'plan' + T77_CK,
      morgan: [{ verdict: 'LGTM' }],
      planCheck: [{ verdict: 'CONFORMING' }, { verdict: 'CONFORMING' }],
      audit: {
        1: { verdict: 'NOT_SOUND', findings: [{ severity: 'blocking', title: 'bad', finding: 'f', fix: 'x' }] },
        2: { verdict: 'NOT_SOUND', findings: [{ severity: 'blocking', title: 'still bad', finding: 'f2', fix: 'x2' }] },
      },
    },
  })
  return eq('status', r.status, 'escalate')
    || eq('reason', r.reason, 'plan-not-sound')
    || eq('planRef', r.planRef, { issue: 1, digest: sha('plan' + T77_CK), ...t763Pin(sha) })
    || { ok: true }
})

await testCase('T533b the relaunch through planRef reads the same plan as the full form: same status, same Nick prompt', async () => {
  const sha = t533Sha()
  if (!sha) return t533Skip('T533b')
  const text = t182PlanText()
  const full = await run({ mode: 'semi', entryStage: 'dev', planText: text, simulate: { morgan: [{ verdict: 'LGTM' }] } })
  const viaReference = await run({ mode: 'semi', entryStage: 'dev', ...t533Reference(sha, text), simulate: { morgan: [{ verdict: 'LGTM' }] } })
  return eq('status', viaReference.status, full.status)
    || ((viaReference.nickPromptPreview || '') !== '' && viaReference.nickPromptPreview === full.nickPromptPreview ? null : { ok: false, msg: 'the Nick prompt differs between the reference and the full form' })
    || { ok: true }
})

await testCase('T533c one byte changed in the plan text throws plan-ref-mismatch before any agent call; so do a wrong issue and a malformed digest', async () => {
  const sha = t533Sha()
  if (!sha) return t533Skip('T533c')
  const text = t182PlanText()
  const good = t533Reference(sha, text)
  const cases = {
    'one byte': { ...good, planText: text + 'x' },
    'other issue': { ...good, planRef: { ...good.planRef, issue: 2 } },
    'short digest': { ...good, planRef: { ...good.planRef, digest: 'abc' } },
    'path in the reference': { ...good, planRef: { ...good.planRef, designStep: 'yes' } },
  }
  for (const [label, extra] of Object.entries(cases)) {
    const message = await t533Message({ mode: 'semi', entryStage: 'dev', ...extra, simulate: { morgan: [{ verdict: 'LGTM' }] } })
    if (message === null) return { ok: false, msg: `${label}: the run returned instead of throwing` }
    const error = includes(label, message, 'plan-ref-mismatch')
    if (error) return error
    if (message.includes('simulate fixture missing')) return { ok: false, msg: `${label}: an agent was called` }
  }
  return { ok: true }
})

await testCase('T533d a planRef without planText (the hook did not run) throws unexpanded-reference naming planRef', async () => {
  const message = await t533Message({ mode: 'semi', entryStage: 'dev', planRef: { issue: 1, digest: 'a'.repeat(64) }, simulate: { morgan: [{ verdict: 'LGTM' }] } })
  if (message === null) return { ok: false, msg: 'the run returned instead of throwing' }
  return includes('message', message, 'unexpanded-reference') || includes('message', message, 'planRef') || { ok: true }
})

await testCase('T533e the design-step relaunch cases (T208e-h) through planRef: the door in the text stops the entry, approval lifts it, a blank text is no reference', async () => {
  const sha = t533Sha()
  if (!sha) return t533Skip('T533e')
  const sim = { sam: 'GO', morgan: [{ verdict: 'LGTM' }] }
  const stopped = await run({ entryStage: 'dev', mode: 'semi', config: T77_KCONFIG, ...t533Reference(sha, T208_PLAN), simulate: sim })
  const approved = await run({ entryStage: 'dev', mode: 'semi', config: T77_KCONFIG, architectureDecisionApproved: true, ...t533Reference(sha, T208_PLAN), simulate: sim })
  const none = await run({ entryStage: 'dev', mode: 'semi', config: T77_KCONFIG, ...t533Reference(sha, 'one-way-door: none\n' + T77_CK), simulate: sim })
  const review = await run({ entryStage: 'review', prNumber: 190, mode: 'semi', config: T77_KCONFIG, ...t533Reference(sha, T208_PLAN), simulate: sim })
  const blank = await run({ entryStage: 'dev', mode: 'auto', config: T77_KCONFIG, ...t533Reference(sha, '  \n '), simulate: sim })
  return eq('stopped', stopped.status, 'design-step-required')
    || eq('oneWayDoorHits', JSON.stringify(stopped.oneWayDoorHits), JSON.stringify(['status']))
    || t208NoDevelopment(stopped)
    || eq('approved', approved.status, 'ready')
    || eq('announces none', none.status, 'ready')
    || eq('review', review.status, 'design-step-required')
    || eq('blank text with a reference', blank.status, 'design-step-required')
    || includes('blank reason names planText', String(blank.reason || ''), 'planText')
    || { ok: true }
})

await testCase('T533f the facts T221b-c read from script-written lines come from the planRef: targets and designStep stop the entry, approval lifts them, the text holds no such line', async () => {
  const sha = t533Sha()
  if (!sha) return t533Skip('T533f')
  const text = 'plan' + T77_CK
  const noLine = text.split('\n').some((line) => /^(targetFiles: hooks|design-step:|lanes:)/.test(line))
  if (noLine) return { ok: false, msg: 'the artifact text of this case must hold no script-written line' }
  for (const entry of [{ entryStage: 'dev' }, { entryStage: 'review', prNumber: 190 }]) {
    const byPath = await run({ ...entry, mode: 'semi', config: T221_CONFIG, ...t533Reference(sha, text, { targets: ['hooks/x.sh'] }), simulate: T221_SIM })
    const error = eq(`path status (${entry.entryStage})`, byPath.status, 'design-step-required')
      || eq('oneWayDoorHits', JSON.stringify(byPath.oneWayDoorHits), JSON.stringify(['path']))
      || (String(byPath.reason).includes('hooks/x.sh') ? null : { ok: false, msg: `reason must name hooks/x.sh, got ${JSON.stringify(byPath.reason)}` })
    if (error) return error
    const byTheo = await run({ ...entry, mode: 'semi', config: T221_CONFIG, ...t533Reference(sha, text, { designStep: true }), simulate: T221_SIM })
    const approved = await run({ ...entry, mode: 'semi', config: T221_CONFIG, architectureDecisionApproved: true, ...t533Reference(sha, text, { targets: ['hooks/x.sh'], designStep: true }), simulate: T221_SIM })
    const excluded = await run({ ...entry, mode: 'semi', config: T221_CONFIG, ...t533Reference(sha, text, { targets: ['hooks/test-a.sh', '../etc/passwd'] }), simulate: T221_SIM })
    const failure = eq(`design-step status (${entry.entryStage})`, byTheo.status, 'design-step-required')
      || ((byTheo.trace || []).includes('one-way-door-entry:design-step') ? null : { ok: false, msg: `trace must carry one-way-door-entry:design-step, got ${JSON.stringify(byTheo.trace)}` })
      || eq('approved', approved.status, 'ready')
      || eq('excluded and hostile targets', excluded.status, 'ready')
    if (failure) return failure
  }
  return { ok: true }
})

await testCase('T533g the acceptance ids (T182e, T182i) survive the reference: the relaunch rebuilds the items from the text and Morgan boxes map by id', async () => {
  const sha = t533Sha()
  if (!sha) return t533Skip('T533g')
  const r = await run({
    mode: 'auto', entryStage: 'review', prNumber: 190, ...t533Reference(sha, t182PlanText()),
    simulate: { morgan: [{ verdict: 'REQUIRED_CHANGES', items: [t182Lines(T182_ITEMS)[1]], boxes: [{ id: 3, proven: true, proof: 'failed=0' }, { id: 1, proven: true, proof: 'p1' }, { id: 2, proven: false, proof: '' }] }] },
  })
  return eq('box ids', (r.boxes || []).map((b) => b.id), [1, 2, 3])
    || eq('box proven', (r.boxes || []).map((b) => b.proven), [true, false, true])
    || { ok: true }
})

await testCase('T533h dev-done and needs-revision carry the planRef: an echoed one unchanged, an in-process run the digest of the plan in hand', async () => {
  const sha = t533Sha()
  if (!sha) return t533Skip('T533h')
  const text = t182PlanText()
  const given = t533Reference(sha, text, { targets: ['workflows/x.js'], lanes: [] })
  const done = await run({ mode: 'manual', entryStage: 'dev', ...given, proceedThrough: 'dev', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } })
  const revise = await run({ mode: 'auto', entryStage: 'dev', proceedThrough: 'dev', ...given, simulate: { sam: 'GO', morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['x'] }, { verdict: 'LGTM' }] } })
  const inProcess = await run({ mode: 'manual', proceedThrough: 'dev', simulate: { sam: 'GO', samPlan: 'plan' + T77_CK, morgan: [{ verdict: 'LGTM' }] } })
  return eq('dev-done status', done.status, 'dev-done')
    || eq('dev-done planRef', done.planRef, given.planRef)
    || eq('needs-revision status', revise.status, 'needs-revision')
    || eq('needs-revision planRef', revise.planRef, given.planRef)
    || eq('in-process dev-done planRef', inProcess.planRef, { issue: 1, digest: sha('plan' + T77_CK), ...t763Pin(sha) })
    || { ok: true }
})

// T933 (#933) — a non-terminal review-stage result carries a usable planRef, or planRefAbsent (reason + rebuild command).
const t933Stops = (text) => {
  const lines = t182Lines(T182_ITEMS)
  return [
    ['review-died', 'review-died', { mode: 'auto', simulate: { morgan: [null] } }],
    ['escalate', 'escalate', { mode: 'auto', simulate: { morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['a', 'b'] }, { verdict: 'REQUIRED_CHANGES', items: ['a', 'b'] }] } }],
    ['needs-revision', 'needs-revision', { mode: 'semi', simulate: { morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['x'] }] } }],
    ['preflight-stuck', 'preflight-stuck', { mode: 'auto', simulate: { preflight: [{ pass: false, issues: ['x'] }, { pass: false, issues: ['x'] }], morgan: [{ verdict: 'LGTM' }] } }],
    ['ready-pending-human', 'ready-pending-human', { mode: 'semi', simulate: { morgan: [{ verdict: 'REQUIRED_CHANGES', items: [lines[1]], boxes: [{ id: 1, proven: true, proof: '0' }, { id: 2, proven: false, proof: '' }, { id: 3, proven: true, proof: 'failed=0' }] }] } }],
  ].map(([name, status, overrides]) => ({ name, status, overrides: { entryStage: 'review', prNumber: 933, ...overrides }, text, bare: name !== 'ready-pending-human' }))
}
await testCase('T933a every non-terminal review-stage result carries a well formed planRef, or planRefAbsent with the rebuild command', async () => {
  const sha = t533Sha()
  if (!sha) return t533Skip('T933a')
  const text = t750Plan([1, 2, 3])
  for (const stop of t933Stops(text)) {
    const withText = await run({ ...stop.overrides, planText: text })
    const failure = eq(`${stop.name} status`, withText.status, stop.status)
      || eq(`${stop.name} planRef`, withText.planRef, { issue: 1, digest: sha(text) })
      || ((withText.planRefAbsent === undefined) ? null : { ok: false, msg: `${stop.name}: planRefAbsent beside a planRef` })
    if (failure) return failure
    if (!stop.bare) continue // box ids come from the plan text: a human-gate stop cannot happen without one
    const withoutText = await run(stop.overrides)
    const absent = withoutText.planRefAbsent
    const failure2 = eq(`${stop.name} bare status`, withoutText.status, stop.status)
      || ((withoutText.planRef === undefined) ? null : { ok: false, msg: `${stop.name}: planRef with no plan in hand` })
      || ((absent && typeof absent.reason === 'string' && absent.reason !== '') ? null : { ok: false, msg: `${stop.name}: planRefAbsent.reason missing` })
      || includes(`${stop.name} rebuild`, String(absent && absent.rebuild), '--stage review')
      || includes(`${stop.name} rebuild`, String(absent && absent.rebuild), '--pr 933')
      || includes(`${stop.name} rebuild`, String(absent && absent.rebuild), '--plan-file')
      || includes(`${stop.name} rebuild`, String(absent && absent.rebuild), '.pipeline/plans/issue-1-sam.md')
      || includes(`${stop.name} rebuild script (no pluginRoot: the worktree copy)`, String(absent && absent.rebuild), `node '${BASE.worktreePath}/scripts/runtime/launch-args.cjs' `)
      || eq(`${stop.name} rebuild holds no environment variable`, String(absent && absent.rebuild).includes('CLAUDE_PLUGIN_ROOT'), false)
    if (failure2) return failure2
    const rooted = await run({ ...stop.overrides, pluginRoot: "/plug in/it's" })
    const rebuilt = String(rooted.planRefAbsent && rooted.planRefAbsent.rebuild)
    const failure3 = eq(`${stop.name} rooted status`, rooted.status, stop.status)
      || includes(`${stop.name} rebuild script (pluginRoot given, quoted)`, rebuilt, `node '/plug in/it'\\''s/scripts/runtime/launch-args.cjs' `)
      || eq(`${stop.name} rooted rebuild holds no environment variable`, rebuilt.includes('CLAUDE_PLUGIN_ROOT'), false)
    if (failure3) return failure3
  }
  return { ok: true }
})
await testCase('T933b a review relaunch from the planRef of a result alone gives the status of the full form', async () => {
  const sha = t533Sha()
  if (!sha) return t533Skip('T933b')
  const text = t750Plan([1, 2, 3])
  const overrides = { entryStage: 'review', prNumber: 933, mode: 'semi', simulate: { morgan: [{ verdict: 'REQUIRED_CHANGES', items: ['x'] }] } }
  const first = await run({ ...overrides, planText: text })
  if (!first.planRef) return { ok: false, msg: 'the first result carries no planRef' }
  const message = await t533Message({ ...overrides, ...{ planText: text, planRef: first.planRef } })
  const again = await run({ ...overrides, planText: text, planRef: first.planRef })
  return (message === null ? null : { ok: false, msg: `relaunch from the planRef threw: ${message}` })
    || eq('same status', again.status, first.status)
    || eq('same planRef', again.planRef, first.planRef)
    || { ok: true }
})

// T545 (#545) — run-state launch arguments. `title`, `parallel` and `decided` are checked by the engine before any agent call
// (`launch-argument-invalid`); `merged` and `epic` are written by the expansion hook (never typed) and rendered as lines in the
// Theo, Sam and Nick prompts. The hook side is tested in tests/hooks/test-workflow-args-expand.sh.
const t545Refusal = async (label, overrides, needle) => {
  const message = await t520Message(overrides)
  if (message === null) return { ok: false, msg: `${label}: the run returned instead of throwing` }
  if (message.includes('simulate fixture missing')) return { ok: false, msg: `${label}: an agent was called` }
  return includes(label, message, 'launch-argument-invalid') || includes(label, message, needle) || includes(label, message, 'docs/consumer-reference.md (launch-argument-invalid)') || { ok: true }
}
const t545Development = { entryStage: 'dev', mode: 'auto', simulate: { sam: 'GO', morgan: [{ verdict: 'LGTM' }] } }
await testCase('T545a a title of 81 bytes throws launch-argument-invalid naming title, before any agent call; a newline too', async () => {
  return await t545Refusal('81 bytes', { title: 'x'.repeat(81), simulate: { sam: 'GO' } }, 'title')
    || await t545Refusal('newline', { title: 'two\nlines', simulate: { sam: 'GO' } }, 'title')
    || await t545Refusal('multibyte', { title: 'é'.repeat(41), simulate: { sam: 'GO' } }, '82 bytes')
})
await testCase('T545b a decided text of 201 bytes throws launch-argument-invalid naming decided, before any agent call', async () => {
  return await t545Refusal('201 bytes', { decided: 'd'.repeat(201), simulate: { sam: 'GO' } }, 'decided')
})
await testCase('T545c eleven numbers in parallel throw launch-argument-invalid, before any agent call', async () => {
  return await t545Refusal('11 numbers', { parallel: [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12], simulate: { sam: 'GO' } }, 'parallel')
})
await testCase('T545d parallel refuses a non-integer, a duplicate and the run own issue', async () => {
  return await t545Refusal('non-integer', { parallel: [2.5], simulate: { sam: 'GO' } }, 'not a positive integer')
    || await t545Refusal('zero', { parallel: [0], simulate: { sam: 'GO' } }, 'not a positive integer')
    || await t545Refusal('duplicate', { parallel: [2, 2], simulate: { sam: 'GO' } }, 'twice')
    || await t545Refusal('own issue', { parallel: [BASE.issue], simulate: { sam: 'GO' } }, 'own issue')
    || await t545Refusal('typed merged that is no list', { merged: 'none', simulate: { sam: 'GO' } }, 'merged')
})
await testCase('T545e merged and epic render merged: and epic: in the Nick prompt; a run without them has no such line', async () => {
  const withState = await run({ ...t545Development, merged: [530, 531, 532], epic: 528 })
  const without = await run(t545Development)
  const p = withState.nickPromptPreview
  return includes('nickPromptPreview', p, 'merged: #530, #531, #532\n')
    || includes('nickPromptPreview', p, 'epic: #528\n')
    || (without.nickPromptPreview.includes('merged:') || without.nickPromptPreview.includes('epic:') || without.nickPromptPreview.includes('parallel:') || without.nickPromptPreview.includes('decided:')
      ? { ok: false, msg: 'a run without run state must carry no run-state line' } : null)
    || { ok: true }
})
await testCase('T545f decided and parallel render in the Nick prompt, and the prompt without them is the prompt with empty values', async () => {
  const r = await run({ ...t545Development, decided: 'ship the hook side first (comment on #532)', parallel: [546, 547] })
  const p = r.nickPromptPreview
  const empty = await run({ ...t545Development, parallel: [] })
  const plain = await run(t545Development)
  return includes('nickPromptPreview', p, 'decided: ship the hook side first (comment on #532)\n')
    || includes('nickPromptPreview', p, 'parallel: #546, #547 (launches in flight next to this one; do not touch their files)\n')
    || eq('empty parallel leaves the prompt byte-identical', empty.nickPromptPreview, plain.nickPromptPreview)
    || { ok: true }
})
await testCase('T545g the bounds are accepted: an 80-byte title, a 200-byte decided, ten numbers in parallel, twenty merged', async () => {
  const r = await run({
    ...t545Development, title: 'é'.repeat(40), decided: 'd'.repeat(200), parallel: [2, 3, 4, 5, 6, 7, 8, 9, 10, 11],
    merged: Array.from({ length: 20 }, (unused, index) => index + 100), epic: 3,
  })
  return eq('status', r.status === 'ready' || r.status === 'dev-done' || r.status === 'plan-ready' ? 'accepted' : r.status, 'accepted') || { ok: true }
})
await testCase('T545h the run-state lines are interpolated in the Theo, Sam and Nick prompts, once each', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) {
    log('SKIP — T545h: SUITE_ARGS.fpSource absent (suite not run via scripts/run-flow-suite.cjs)')
    return { ok: true }
  }
  return eq('interpolations of RUN_STATE_LINES', source.split('${RUN_STATE_LINES}').length - 1, 3)
    || eq('header rows of the five arguments', source.split('\n').filter((line) => /^\/\/ \| `(title|parallel|decided|merged|epic)` \|/.test(line)).length, 5)
    || { ok: true }
})

// T631a-i (#631) — a proven box of a bound run counts only when Morgan executed the exact command of its item.
// Vectors are literals checked through the extracted sha256Hex; the source-anchored cases skip without SUITE_ARGS.fpSource.
const T631_ITEMS = [
  { id: 1, text: 'a', humanGate: false, command: 'git grep -c foo -- a.txt' },
  { id: 2, text: 'the maintainer confirms the wording', humanGate: true },
  { id: 3, text: 'b', humanGate: false, command: 'bash t.sh' },
]
const T631_LINES = 'proof-command ac:1: git grep -c foo -- a.txt\nproof-command ac:3: bash t.sh'
const T631_ENTRIES = [{ text: 'a', command: 'git grep -c foo -- a.txt' }, { text: 'the maintainer confirms the wording', humanGate: true }, { text: 'b', command: 'bash t.sh' }]
const t631Fns = () => t182Block()
await testCase('T631a binding pure functions: reviewLine, proof lines, issues table, note, window traces', async () => {
  const f = t631Fns()
  const sha = t533Sha()
  if (!f || !sha) return t182Skip('T631a')
  const hash = (s) => sha(s)
  const check1 = eq('reviewLine plain', f.reviewLine('/w/x', 'git status --porcelain'), "cd '/w/x' && git status --porcelain")
  const check2 = eq('reviewLine quote', f.reviewLine("/w/o'b", 'git status --porcelain'), "cd '/w/o'\\''b' && git status --porcelain")
  const check3 = eq('reviewLine space', f.reviewLine('/w/a b', 'ls'), "cd '/w/a b' && ls")
  const check4 = eq('proofLinesText', f.proofLinesText(T631_ITEMS), T631_LINES)
  const check5 = eq('proofLinesText none', f.proofLinesText([{ id: 1, text: 'a', humanGate: false }]), '')
  const check6 = eq('proofLinesOf', f.proofLinesOf('x\r\n' + T631_LINES.split('\n')[0] + '\r\n  proof-command indented\n' + T631_LINES.split('\n')[1]), T631_LINES)
  const cm = f.commandsFromPlan(T631_LINES + '\nproof-command ac:3: other')
  const check7 = eq('commandsFromPlan', [...f.commandsFromPlan(T631_LINES).entries()], [[1, 'git grep -c foo -- a.txt'], [3, 'bash t.sh']])
  const check8 = eq('commandsFromPlan conflict', cm.get(3), null)
  const pi = (items, plan, digest) => f.proofCommandIssues(items, plan, digest, hash, 'p.md').length
  const good = hash(T631_LINES)
  const check9 = eq('no line gives []', pi(T631_ITEMS, 'no contract here', good), 0)
  const check10 = eq('equal lines', pi(T631_ITEMS, 'x\n' + T631_LINES + '\n', good), 0)
  const check11 = eq('missing line', pi(T631_ITEMS, 'x\n' + T631_LINES.split('\n')[0], null), 1)
  const check12 = eq('altered line', pi(T631_ITEMS, T631_LINES + ' ', null), 1)
  const check13 = eq('line while no command', pi([{ id: 1, text: 'a', humanGate: false }], T631_LINES, null), 1)
  const check14 = eq('command with newline', pi([{ id: 1, text: 'a', humanGate: false, command: 'a\nb' }], 'proof-command ac:1: a', null) >= 1, true)
  const check15 = eq('differing artifact digest', pi(T631_ITEMS, T631_LINES, hash('other')), 1)
  const check16 = eq('null digest adds nothing', pi(T631_ITEMS, T631_LINES, null), 0)
  const note = f.reviewAttestNote('0123456789abcdef', T631_ITEMS, '/w/x')
  const phrase = 'never run a box line in the background'
  const check17 = eq('note phrase once', note.split(phrase).length - 1, 1)
  const check18 = eq('note lines', note.includes("ac:1: cd '/w/x' && git grep -c foo -- a.txt\nac:3: cd '/w/x' && bash t.sh") && note.includes('<!-- pipeline-attest nonce=0123456789abcdef -->'), true)
  const check19 = eq('note empty', [f.reviewAttestNote('', T631_ITEMS, '/w/x'), f.reviewAttestNote('0123456789abcdef', [{ id: 1, text: 'a', humanGate: false }], '/w/x')], ['', ''])
  const check20 = eq('windowStartTraces', [f.windowStartTraces(null, 0), f.windowStartTraces({ nonce: 'n' }, 1), f.windowStartTraces({ nonce: 'n', forgeable: true }, 2), f.windowStartTraces({ forgeable: true }, 3)],
    [['review-nonce-unavailable:0'], [], ['review-attest-forgeable:2'], ['review-nonce-unavailable:3', 'review-attest-forgeable:3']])
  const check21 = eq('recordEmptyTraces', [f.recordEmptyTraces([1], [], 0), f.recordEmptyTraces([1], undefined, 1), f.recordEmptyTraces([1], ['k'], 2), f.recordEmptyTraces([], [], 3)], [['review-record-empty:0'], ['review-record-empty:1'], [], []])
  return check1 || check2 || check3 || check4 || check5 || check6 || check7 || check8 || check9 || check10 || check11 || check12 || check13 || check14 || check15 || check16 || check17 || check18 || check19 || check20 || check21 || { ok: true }
})

await testCase('T631b commandsDigest vectors and a resume that binds only lines hashing to planRef.commandsDigest', async () => {
  const f = t631Fns()
  const sha = t533Sha()
  if (!f || !sha) return t182Skip('T631b')
  const items = T631_ITEMS
  const good = 'c00f0946f1ea366f85676dc85b566e66cabb5bb31c14f8c4c548f6c78f55f664'
  const check1 = eq('digest vector', f.commandsDigest(items, sha), good)
  const altered = [items[0], items[1], { ...items[2], command: 'bash t.sh ' }]
  const check2 = eq('altered byte', f.commandsDigest(altered, sha), 'be56f6f364fdf4ee6f980e91da37242dbc6590daf1121629100129fb8c6b70d5')
  const check3 = eq('no command gives null', f.commandsDigest([{ id: 1, text: 'a', humanGate: false }], sha), null)
  const planText = t182Sam(T182_ITEMS).plan.split('\n').filter((l) => !l.startsWith('proof-command ')).join('\n')
  const withLines = (lines) => planText + lines + '\n'
  const base = t182Sam(T182_ITEMS)
  const plan = (lines) => withLines(lines)
  const itemsOfPlan = f.itemsFromPlan(plan(T631_LINES))
  const idsOk = itemsOfPlan !== null && itemsOfPlan.length === 3
  const resume = (text, digest) => t533Message({
    entryStage: 'review', prNumber: 7, planText: text,
    planRef: { issue: 1, digest: sha(text), ...(digest ? { commandsDigest: digest } : {}) },
    simulate: { morgan: [{ verdict: 'LGTM' }] },
  })
  const heldItems = f.withCommands(itemsOfPlan, f.commandsFromPlan(plan(T631_LINES)))
  const tokenDigest = f.commandsDigest(heldItems, sha)
  const check4 = eq('lines hash back to the vector', idsOk && tokenDigest, good)
  const bad = await resume(plan(T631_LINES.replace('bash t.sh', 'bash t.sh ')), tokenDigest)
  const missing = await resume(plan(T631_LINES.split('\n')[0]), tokenDigest)
  const check5 = eq('altered line throws', typeof bad === 'string' && bad.startsWith('plan-ref-mismatch'), true)
  const check6 = eq('missing line throws', typeof missing === 'string' && missing.startsWith('plan-ref-mismatch'), true)
  const none = await resume(plan(T631_LINES), null)
  const check7 = eq('no digest binds nothing and does not throw', none, null)
  return check1 || check2 || check3 || check4 || check5 || check6 || check7 || { ok: true }
})

// A plan whose items carry the T631 commands: the plan text holds the item lines and, optionally, proof-command lines.
const t631Plan = (items, lines) => ({
  plan: '## Plan\n1. change it\ntargetFiles: none\n\n## Acceptance checklist\n' + t182Lines(items, true, false).join('\n') + '\n' + (lines ? lines + '\n' : ''),
  acceptanceItems: t752Contract(items.map((item) => (item.command ? { text: item.text, humanGate: item.humanGate, command: item.command } : { text: item.text, humanGate: item.humanGate }))),
})
const T631_PLAN_ITEMS = [
  { text: 'item one', humanGate: false, command: 'git grep -c foo -- a.txt' },
  { text: 'item two', humanGate: false, command: 'bash t.sh' },
]
await testCase('T631c plan gate: no line is unbound, a partial contract is refused, exact lines pass, the artifact read is real', async () => {
  const f = t631Fns()
  const sha = t533Sha()
  const source = SUITE_ARGS.fpSource
  if (!f || !sha || !source) return t182Skip('T631c')
  const lines2 = 'proof-command ac:1: git grep -c foo -- a.txt\nproof-command ac:2: bash t.sh'
  const refusals = (r) => (r.trace || []).filter((t) => String(t).startsWith('plan-proof-commands-refused:'))
  const none = await run({ mode: 'semi', simulate: { sam: { 1: t631Plan(T631_PLAN_ITEMS, ''), 2: t631Plan(T631_PLAN_ITEMS, '') }, planCheck: T182_CONFORMING } })
  const check1 = eq('no contract: refused plan-not-conforming (#638)', [none.status, none.reason, (none.trace || []).includes('plan-proof-commands-absent:1')], ['escalate', 'plan-not-conforming', true])
  const check1b = eq('no contract: the issue names proof-command', String((none.planCheckIssues || [])[0]).includes('proof-command'), true)
  const partial = await run({ mode: 'semi', simulate: { sam: { 1: t631Plan(T631_PLAN_ITEMS, lines2.split('\n')[0]), 2: t631Plan(T631_PLAN_ITEMS, lines2.split('\n')[0]) }, planCheck: T182_CONFORMING } })
  const check2 = eq('partial contract refused at pass 1', refusals(partial)[0], 'plan-proof-commands-refused:1')
  const noCommand = await run({ mode: 'semi', simulate: { sam: { 1: t631Plan([{ text: 'item one', humanGate: true }], 'proof-command ac:1: x'), 2: t631Plan([{ text: 'item one', humanGate: true }], 'proof-command ac:1: x') }, planCheck: T182_CONFORMING } })
  const check3 = eq('a line while no item carries a command is refused', refusals(noCommand)[0], 'plan-proof-commands-refused:1')
  const exact = await run({ mode: 'semi', simulate: { sam: { 1: t631Plan(T631_PLAN_ITEMS, lines2) }, planCheck: T182_CONFORMING } })
  const check4 = eq('exact lines: no refusal', refusals(exact), [])
  const check5 = eq('exact lines pin the digest', exact.planRef && exact.planRef.commandsDigest, sha(lines2))
  // #700: the real templates/plan-digest.cjs, run in a temp dir that holds .pipeline/plans/issue-7-sam.md
  const cp = process.getBuiltinModule('child_process')
  const fsm = process.getBuiltinModule('fs')
  const osm = process.getBuiltinModule('os')
  const pathm = process.getBuiltinModule('path')
  const templatesDirectory = pathm.join(pathm.dirname(pathm.dirname(SUITE_ARGS.fpScriptPath)), 'templates')
  const temporary = fsm.mkdtempSync(pathm.join(osm.tmpdir(), 't631c-'))
  const emptyDirectory = fsm.mkdtempSync(pathm.join(osm.tmpdir(), 't631c-empty-'))
  try {
    fsm.mkdirSync(pathm.join(temporary, '.pipeline', 'plans'), { recursive: true })
    const runScript = (directory, argument) => cp.execFileSync('node', [pathm.join(templatesDirectory, 'plan-digest.cjs'), argument], { cwd: directory, encoding: 'utf8' }).split('\n').filter((l) => l !== '')
    const art = 'x\n' + lines2 + '\n'
    fsm.writeFileSync(pathm.join(temporary, '.pipeline', 'plans', 'issue-7-sam.md'), art)
    const same = runScript(temporary, '7')
    fsm.writeFileSync(pathm.join(temporary, '.pipeline', 'plans', 'issue-7-sam.md'), art.replace('bash t.sh', 'bash t.sh '))
    const diff = runScript(temporary, '7')
    const check6 = eq('lines digest equals the plan\'s, and a missing items data file is the third line (#804)', same, [sha(art), sha(lines2), 'FILE-ITEMS -'])
    const check7 = eq('one byte differs', diff[1] !== same[1], true)
    const check8 = eq('read failure (no file)', runScript(emptyDirectory, '7'), ['PLAN-DIGEST-ERROR'])
    const check8b = eq('a non-numeric argument', [runScript(temporary, '../7'), runScript(temporary, '')], [['PLAN-DIGEST-ERROR'], ['PLAN-DIGEST-ERROR']])
    const check8c = eq('the engine plan path is the one the script reads', source.includes('const planPath = `.pipeline/plans/issue-${issue}-sam.md`'), true)
    const check8d = eq('the engine holds no inline plan program', source.includes('PLAN_ARTIFACT_JS'), false)
    const indexCheck = source.indexOf('await checkProofLines(samAcceptanceItems, sam.plan)')
    const indexPlanCheck = source.indexOf('const planCheck = scriptIssues.length > 0')
    const check9 = eq('checkProofLines awaited before the plan check, its issues join scriptIssues', indexCheck > 0 && indexCheck < indexPlanCheck && source.includes('itemsAbsentIssues.concat(itemIssues, targetIssues, documentIssues, proofIssues, listIssues, criteriaIssues, absentIssues, fileIssues, assumption.issues)'), true)
    const check10 = eq('planDigestPinned is read by planReferenceFor', source.includes('planDigestPinned !== null'), true)
    return check1 || check1b || check2 || check3 || check4 || check5 || check6 || check7 || check8 || check8b || check8c || check8d || check9 || check10 || { ok: true }
  } finally {
    fsm.rmSync(temporary, { recursive: true, force: true })
    fsm.rmSync(emptyDirectory, { recursive: true, force: true })
  }
})

await testCase('T631d demotion: a proven bound box whose exact command is not in reviewKeys is demoted', async () => {
  const f = t631Fns()
  const sha = t533Sha()
  if (!f || !sha) return t182Skip('T631d')
  const keyOf = (s) => sha(s).slice(0, 16)
  const check0 = eq('key vector plain', keyOf("cd '/w/x' && git status --porcelain"), 'ea2b8547dee67be2')
  const check0b = eq('key vector quoted', keyOf("cd '/w/o'\\''b' && git status --porcelain"), 'aac05bf38d926eac')
  const items = [
    { id: 1, text: 'a', humanGate: false, command: 'git status --porcelain' },
    { id: 2, text: 'g', humanGate: true },
    { id: 3, text: 'c', humanGate: false, command: 'bash t.sh' },
    { id: 4, text: 'd', humanGate: false },
  ]
  const boxes = [
    { id: 1, humanGate: false, proven: true }, { id: 2, humanGate: true, proven: true },
    { id: 3, humanGate: false, proven: false }, { id: 4, humanGate: false, proven: true },
  ]
  const k1 = keyOf("cd '/w/x' && git status --porcelain")
  const check1 = eq('recorded key keeps the box', f.attestDemotions(boxes, items, [k1], keyOf, '/w/x'), [])
  const check2 = eq('a key of no item is ignored, the box is demoted', f.attestDemotions(boxes, items, ['0123456789abcdef'], keyOf, '/w/x'), [1])
  const check3 = eq('empty, absent, not a list demote every proven bound box', [f.attestDemotions(boxes, items, [], keyOf, '/w/x'), f.attestDemotions(boxes, items, undefined, keyOf, '/w/x'), f.attestDemotions(boxes, items, 'k', keyOf, '/w/x')], [[1], [1], [1]])
  const check4 = eq('unbound, gate and unproven boxes are kept', f.attestDemotions(boxes, items, [], keyOf, '/w/x').includes(4) || f.attestDemotions(boxes, items, [], keyOf, '/w/x').includes(2) || f.attestDemotions(boxes, items, [], keyOf, '/w/x').includes(3), false)
  const check5 = eq('another worktree is another key', f.attestDemotions(boxes, items, [k1], keyOf, '/w/y'), [1])
  // an LGTM carrying a demoted box becomes REQUIRED_CHANGES (the engine path under simulate has the gate off; the table is the proof)
  return check0 || check0b || check1 || check2 || check3 || check4 || check5 || { ok: true }
})

await testCase('T631e review window: mint on the window start only, nonce on the window end only, note only with a nonce, nothing under simulate', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return t182Skip('T631e')
  const start = source.indexOf('const reviewerWindowStart = async')
  const startEnd = source.indexOf('const flagReviewerWindowIssues')
  const win = source.slice(start, startEnd)
  const check1 = eq('mintNonce passed on the window start, once', source.split('mintNonce: true').length - 1, 1)
  const check2 = eq('window start passes it', win.includes("prState('window-start', round, bound ? { mintNonce: true } : {})"), true)
  const check3 = eq('windowNonce reset first, before the simulate return', win.indexOf('windowNonce = null') > 0 && win.indexOf('windowNonce = null') < win.indexOf('if (simulate)'), true)
  const check4 = eq('window end passes the nonce', source.includes("prState('window-end', round, { ...(windowStart ? { since: windowStart } : {}), ...(windowNonce ? { nonce: windowNonce } : {}) })"), true)
  const check5 = eq('note appended only when the nonce is set', source.includes('if (windowNonce) prompt += reviewAttestNote(windowNonce, samAcceptanceItems, worktreePath)'), true)
  const check6 = eq('window start traces pushed', win.includes('windowStartTraces(st, round)'), true)
  const check7 = eq('attestBound is false under simulate', source.includes('const attestBound = () => !simulate &&'), true)
  const check8 = eq('--mint-nonce and --nonce only behind a flag of prState', source.split("'--mint-nonce'").length - 1 === 1 && source.split("'--nonce', nonce").length - 1 === 1, true)
  return check1 || check2 || check3 || check4 || check5 || check6 || check7 || check8 || { ok: true }
})

await testCase('T631f box mapping: the review keys come from the probe alone, box-unbound traces the proven boxes with no command', async () => {
  const f = t631Fns()
  const source = SUITE_ARGS.fpSource
  if (!f || !source) return t182Skip('T631f')
  const a = source.indexOf('const mapMorganBoxes = ')
  const body = source.slice(a, source.indexOf('const callMorganGuarded', a))
  const check2 = eq('keys only from the probe reviewKeys', body.includes('const keys = endState && endState.reviewKeys') && !body.includes('planText') && !body.includes('prBody'), true)
  const items = [
    { id: 1, text: 'a', humanGate: false, command: 'x' }, { id: 2, text: 'g', humanGate: true },
    { id: 3, text: 'u', humanGate: false }, { id: 4, text: 'p', humanGate: false }, { id: 5, text: 'v', humanGate: false },
  ]
  const boxes = [
    { id: 1, humanGate: false, proven: true }, { id: 2, humanGate: true, proven: true }, { id: 3, humanGate: false, proven: true },
    { id: 4, humanGate: false, proven: false }, { id: 5, humanGate: false, proven: true },
  ]
  const check3 = eq('only proven non-gate boxes with no command are traced', f.unboundTraces(boxes, items), ['box-unbound:3', 'box-unbound:5'])
  return check2 || check3 || { ok: true }
})

await testCase('T631h the only agent type the engine can give Morgan is lgtmgate:Morgan', async () => {
  const source = SUITE_ARGS.fpSource
  if (!source) return t182Skip('T631h')
  const a = source.indexOf('const PIPELINE_ROLES')
  const b = source.indexOf('// --- projectSpecifics:start')
  const normalize = new Function(source.slice(a, b) + '; return normalizeAgentType')()
  const check1 = eq("agentType: 'Morgan' occurs twice", source.split("agentType: 'Morgan'").length - 1, 2)
  const check2 = eq('no personaFallback beside Morgan', source.split('\n').filter((l) => l.includes("agentType: 'Morgan'") && l.includes('personaFallback')).length, 0)
  const check3 = eq('callAgent, not callAgentSafe', source.includes("callAgent('morgan'") && !source.includes("callAgentSafe('morgan'"), true)
  const check4 = eq('normalized', [normalize('Morgan'), normalize('morgan'), normalize('lgtmgate:probe')], ['lgtmgate:Morgan', 'morgan', 'lgtmgate:probe'])
  return check1 || check2 || check3 || check4 || { ok: true }
})

await testCase('T631i binding rule on the recorded shape: a placeholder command and no proof-command line binds nothing', async () => {
  const f = t631Fns()
  const sha = t533Sha()
  const source = SUITE_ARGS.fpSource
  if (!f || !sha || !source) return t182Skip('T631i')
  const entries = [0, 1, 2, 3].map((n) => ({ text: 'item ' + n, humanGate: false, command: '_' }))
  const plan = 'plan with no contract line\n'
  const check1 = eq('bindCommands equals numberItems', f.bindCommands(f.numberItems(entries), entries, plan), f.numberItems(entries))
  const check2 = eq('no command key', f.bindCommands(f.numberItems(entries), entries, plan).some((item) => 'command' in item), false)
  const check3 = eq('contractAbsent', f.contractAbsent(entries, plan), true)
  const check4 = eq('proofCommandIssues empty', f.proofCommandIssues(f.numberItems(entries), plan, null, sha, 'p.md'), [])
  const check5 = eq('commandsDigest null', f.commandsDigest(f.bindCommands(f.numberItems(entries), entries, plan), sha), null)
  const withLine = 'proof-command ac:1: _\nproof-command ac:2: _\nproof-command ac:3: _\nproof-command ac:4: _\n'
  const bound = f.bindCommands(f.numberItems(entries), entries, withLine)
  const check6 = eq('with a line the commands are kept', bound.map((item) => item.command), ['_', '_', '_', '_'])
  // every engine occurrence of the new flags and labels sits behind attestBound() or proofLinesOf(
  const lines = source.split('\n')
  const bad = []
  lines.forEach((l, index) => {
    for (const needle of ["'--mint-nonce'", "'--nonce'", "'--expect-block'", "label: 'plan-artifact'", "'box-unbound:", '`box-unbound:']) {
      if (!l.includes(needle) || l.trimStart().startsWith('//')) continue
      const around = lines.slice(Math.max(0, index - 40), index + 1).join('\n')
      if (!around.includes('attestBound()') && !around.includes('proofLinesOf(') && !around.includes('mintNonce') && !around.includes('if (nonce)') && !around.includes('blockDigest') && !around.includes('readPlanArtifact')) bad.push(`${index + 1}: ${needle}`)
    }
  })
  const check7 = eq('no unguarded occurrence', bad, [])
  return check1 || check2 || check3 || check4 || check5 || check6 || check7 || { ok: true }
})

await testCase('T123 test IDs are unique across the suite (no duplicated T<n>)', async () => {
  const control = eq('negative control', duplicateTestIds(['T1 a', 'T1 b', 'T1a c', 'F2 x']), ['T1'])
  if (control) return control
  const dups = duplicateTestIds(results.map(r => r.name))
  if (dups.length !== 0) {
    return { ok: false, msg: `duplicated test IDs: ${dups.join(', ')}` }
  }
  return { ok: true }
})

// ---------------------------------------------------------------------------
// Tally
// ---------------------------------------------------------------------------

const passed = results.filter(r => r.ok).length
const failed = results.filter(r => !r.ok).length
const total = results.length

log(`\nResults: ${passed}/${total} passed${failed > 0 ? `, ${failed} failed` : ''}`)
if (failed > 0) {
  for (const r of results.filter(x => !x.ok)) log(`  FAIL: ${r.name} — ${r.msg}`)
}

return {
  status: failed === 0 ? 'test-ok' : 'test-failed',
  passed,
  failed,
  total,
  results,
}
