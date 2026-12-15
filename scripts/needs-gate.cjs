#!/usr/bin/env node
// Aggregate gate of the `guards` job (#910): NEEDS_JSON is `toJSON(needs)` (an object keyed by job id,
// each value carrying `result`); argv holds the job ids the guards job must need.
// Exit 0 only when the key set equals the expected ids and every result is exactly "success".
// Anything else (failure, cancelled, skipped, another shape, bad or missing input) exits 1: fail closed.
const POINTER = 'see .github/workflows/guards.yml, job guards'
const expected = process.argv.slice(2)

function fail(message) {
  console.error(`FAIL: needs-gate: ${message} (${POINTER})`)
  process.exit(1)
}

if (expected.length === 0) fail('no expected job ids given')
const raw = process.env.NEEDS_JSON
if (raw === undefined || raw === '') fail('NEEDS_JSON is not set')
let needs
try { needs = JSON.parse(raw) } catch { fail('NEEDS_JSON is not valid JSON') }
if (needs === null || typeof needs !== 'object' || Array.isArray(needs)) fail('NEEDS_JSON is not an object keyed by job id')

const keys = Object.keys(needs)
const missing = expected.filter((id) => !keys.includes(id))
const extra = keys.filter((id) => !expected.includes(id))
if (missing.length || extra.length) fail(`job set differs, missing: [${missing.join(', ')}], unexpected: [${extra.join(', ')}]`)

const notOk = expected.filter((id) => {
  const value = needs[id]
  return value === null || typeof value !== 'object' || value.result !== 'success'
})
if (notOk.length) {
  const shown = notOk.map((id) => `${id}=${needs[id] !== null && typeof needs[id] === 'object' ? JSON.stringify(needs[id].result) : 'not an object'}`)
  fail(`not every needed job succeeded: ${shown.join(', ')}`)
}
console.log(`PASS: needs-gate: ${expected.length} needed job(s) succeeded`)
