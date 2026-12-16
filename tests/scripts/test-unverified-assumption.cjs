#!/usr/bin/env node
// #803: the written way out of the observed-payload rule. Usage: node tests/scripts/test-unverified-assumption.cjs <case>
// cases: accepted | undeclared | no-reader | way-out. Prints PASS/FAIL, exits 1 on failure.
const fs = require('fs')
const path = require('path')
const source = fs.readFileSync(path.join(__dirname, '..', '..', 'workflows', 'deliver-pipeline.js'), 'utf8')
// Run the subject's body once with empty args, so the counter-test sees the launcher execute it: the body refuses
// at its args check (offline, no agent call) and the result is ignored. The checks below read its text.
const body = source.replace(/^export\s+(const|async function|function)/gm, '$1')
new Function('require', 'args', 'agent', 'log', 'phase', 'workflow', 'bash', 'parallel', 'return (async () => {\n' + body + '\n})()')(
  require, {}, async () => { throw new Error('agent() not available here') }, () => {}, () => {}, async () => ({}), async () => ({}), async () => [],
).catch(() => {})
const START = '// --- planCheckPrompt:start ---'
const END = '// --- planCheckPrompt:end ---'
const a = source.indexOf(START)
const b = source.indexOf(END)
if (a < 0 || b < a) { console.log('FAIL: planCheckPrompt markers not found'); process.exit(1) }
const block = source.slice(a, b)
const { planCheckPrompt, unverifiedAssumptionIssues, UNVERIFIED_ASSUMPTION_FORMAT } = new Function(
  block + '\nreturn { planCheckPrompt, unverifiedAssumptionIssues, UNVERIFIED_ASSUMPTION_FORMAT }')()

const entries = [
  { text: 'reader handles the payload', humanGate: false, command: 'node tests/reader.cjs', expectedExit: 0, type: 'change' },
  { text: 'a judgement', humanGate: true },
  { text: 'no command here', humanGate: false },
]
const line = (id) => `unverified-assumption: PreToolUse tool_input.command — reader ac:${id} — nested sessions are silent under the sandbox`
const prompt = (plan, declared) => planCheckPrompt(803, plan, 'RO', 'GATE', entries, null, (t) => t, declared)
const fails = []
const check = (ok, message) => { if (!ok) fails.push(message) }

const cases = {
  accepted() {
    const plan = `## Plan\n${line(1)}\n`
    const r = unverifiedAssumptionIssues(plan, entries)
    check(r.issues.length === 0, `no issue expected, got ${JSON.stringify(r.issues)}`)
    check(r.declared.length === 1 && r.declared[0].id === 1, 'one declaration naming ac:1 expected')
    const p = prompt(plan, r.declared)
    check(p.includes('DECLARED UNVERIFIED INPUTS:'), 'prompt must list DECLARED UNVERIFIED INPUTS')
    check(p.includes('PreToolUse tool_input.command (reader box ac:1): nested sessions'), 'prompt must name the input, box and reason')
  },
  undeclared() {
    const plan = '## Plan\n1. read tool_input.command from the hook payload\n'
    const r = unverifiedAssumptionIssues(plan, entries)
    check(r.issues.length === 0 && r.declared.length === 0, 'script leaves an undeclared plan to the model')
    const p = prompt(plan, r.declared)
    check(!p.includes('DECLARED UNVERIFIED INPUTS:'), 'no exemption block without a declaration')
    check(p.includes('REAL observed payload'), 'REAL observed payload must stay required')
    check(!p.includes('EXCEPTION:'), 'no exception sentence without a declaration')
  },
  'no-reader'() {
    const bad = [line(9), line(2), line(3), 'unverified-assumption: foo bar', 'Unverified-Assumption: x — reader ac:1 —  ']
    for (const l of bad) {
      const r = unverifiedAssumptionIssues(`## Plan\n${l}\n`, entries)
      check(r.issues.length === 1 && r.declared.length === 0, `must refuse: ${l}`)
      check(r.issues[0] && r.issues[0].includes(UNVERIFIED_ASSUMPTION_FORMAT) && r.issues[0].includes('plan-unverified-assumption-refused'), `issue must name the format and the entry: ${l}`)
    }
    const none = unverifiedAssumptionIssues('x', null)
    check(none.issues.length === 0 && none.declared.length === 0, 'null entries give nothing')
  },
  'way-out'() {
    const rule = source.match(/OBSERVED-INTERFACES RULE:[^\n]*/)
    check(rule && rule[0].includes('${UNVERIFIED_ASSUMPTION_RULE}'), 'Sam prompt must interpolate UNVERIFIED_ASSUMPTION_RULE')
    const p = prompt('## Plan\n', [])
    check(p.includes(UNVERIFIED_ASSUMPTION_FORMAT), 'plan check prompt must hold the same format string')
  },
}
const name = process.argv[2]
if (!cases[name]) { console.log(`FAIL: unknown case ${name}`); process.exit(1) }
cases[name]()
if (fails.length) { console.log(`FAIL ${name}: ${fails.join('; ')}`); process.exit(1) }
console.log(`PASS ${name}`)
