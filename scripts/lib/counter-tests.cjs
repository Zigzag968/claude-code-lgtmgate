'use strict'

// Counter-test registry (#899): every test launcher (a test-*.sh|cjs|js file of the tree, the same walk as
// scripts/guards.cjs:walkTestFiles) has a row in tests/counter-tests.tsv: `launcher<TAB>subject[<TAB>runner]`.
// The subject is a code file the launcher must run. The counter-test replaces the subject, in a scratch copy of the
// repository, by a stub that records a hit and exits 97; the launcher passes only if the stub ran (the launcher does
// exercise its subject) AND the launcher exited non-zero (it fails when its subject is broken).
//   runner   optional command run in the scratch (default: bash for .sh, node for .cjs/.js, on the launcher).
//   subject `-` is a declared exception: the third column must then read `DEBT(#N): <reason>`; `run` skips it.
//
// CLI (exit 0 ok, exit 3 on a refusal, distinct from 1 so a missing module never reads as one):
//   node scripts/lib/counter-tests.cjs check [--registry <file>]
//   node scripts/lib/counter-tests.cjs run [--only <launcher>]... [--shard i/n] [--registry <file>]
// Rule module of scripts/guards.cjs (static `check` only), which cannot grow (MAX_LINES).

const fs = require('fs')
const os = require('os')
const path = require('path')
const { spawnSync } = require('child_process')
const { cleanGitEnvironment } = require('./git-env.cjs')

const SKIPPED = new Set(['.git', 'node_modules', '.venv', '.pipeline', '.probes', 'fixtures', '__pycache__'])
const REGISTRY = 'tests/counter-tests.tsv'
const STUB_EXIT = 97
const TIMEOUT_MS = 300000
const DEBT = /^DEBT\(#\d+\):\s*\S/

function walk(root, relative) {
  const found = []
  for (const entry of fs.readdirSync(path.join(root, relative), { withFileTypes: true })) {
    const child = relative === '' ? entry.name : `${relative}/${entry.name}`
    if (entry.isDirectory() && !SKIPPED.has(entry.name)) found.push(...walk(root, child))
    else if (entry.isFile() && /^test-.*\.(sh|cjs|js)$/.test(entry.name)) found.push(child)
  }
  return found.sort()
}

function readRows(file) {
  return fs.readFileSync(file, 'utf8').split('\n').filter((line) => line.trim() !== '' && !line.startsWith('#'))
    .map((line) => { const [launcher, subject, runner] = line.split('\t').map((cell) => cell.trim()); return { launcher, subject, runner: runner || '' } })
}

// Static check: returns the failure count.
function check(root, out, registry) {
  const file = registry || path.join(root, REGISTRY)
  if (!fs.existsSync(file)) { out(`FAIL: counter-tests: ${file} missing`); return 1 }
  const rows = readRows(file)
  const problems = []
  const seen = new Set()
  for (const { launcher, subject, runner } of rows) {
    if (seen.has(launcher)) problems.push(`duplicate row for ${launcher}`)
    seen.add(launcher)
    if (!fs.existsSync(path.join(root, launcher))) problems.push(`row names a missing launcher ${launcher}`)
    if (!subject) problems.push(`${launcher}: no subject`)
    else if (subject === '-') { if (!DEBT.test(runner)) problems.push(`${launcher}: subject "-" needs a third column "DEBT(#N): <reason>"`) }
    else if (!fs.existsSync(path.join(root, subject))) problems.push(`${launcher}: subject ${subject} is missing`)
  }
  for (const launcher of walk(root, '')) if (!seen.has(launcher)) problems.push(`launcher ${launcher} has no row`)
  for (const problem of problems) out(`FAIL: counter-tests: ${problem}; every test launcher needs a row in ${REGISTRY} (see MAINTAINING.md, counter-tests)`)
  if (problems.length === 0) out(`PASS: counter-tests: ${rows.length} rows, every launcher has its row and a live subject`)
  return problems.length
}

function overlay(root, scratch, environment) {
  const listed = spawnSync('git', ['ls-files', '-z', '--cached', '--others', '--exclude-standard'], { cwd: root, env: environment, encoding: 'utf8', maxBuffer: 1 << 28 })
  if (listed.status !== 0) throw new Error(`git ls-files failed: ${listed.stderr}`)
  for (const relative of listed.stdout.split('\0').filter(Boolean)) {
    const from = path.join(root, relative)
    const to = path.join(scratch, relative)
    let stat
    try { stat = fs.lstatSync(from) } catch { continue }
    fs.mkdirSync(path.dirname(to), { recursive: true })
    fs.rmSync(to, { force: true })
    if (stat.isSymbolicLink()) fs.symlinkSync(fs.readlinkSync(from), to)
    else if (stat.isFile()) fs.copyFileSync(from, to)
  }
  for (const folder of ['node_modules', '.venv']) if (fs.existsSync(path.join(root, folder))) fs.symlinkSync(path.join(root, folder), path.join(scratch, folder))
}

function stubFor(subject, hit) {
  if (/\.(cjs|js)$/.test(subject)) return `require('fs').appendFileSync(${JSON.stringify(hit)}, '')\nprocess.exit(${STUB_EXIT})\n`
  return `#!/usr/bin/env bash\n: >> '${hit}'\nexit ${STUB_EXIT}\n`
}

// Counter-test of one row: returns '' when the launcher passes, else the reason.
function counter(root, row) {
  const environment = cleanGitEnvironment(process.env)
  const holder = fs.mkdtempSync(path.join(process.env.TMPDIR || os.tmpdir(), 'counter-test.'))
  const scratch = path.join(holder, 'repo')
  try {
    const cloned = spawnSync('git', ['clone', '-q', '--local', '--no-hardlinks', root, scratch], { env: environment, encoding: 'utf8' })
    if (cloned.status !== 0) return `scratch clone failed: ${cloned.stderr.trim()}`
    overlay(root, scratch, environment)
    const hit = path.join(scratch, '.counter-hit')
    const target = path.join(scratch, row.subject)
    fs.writeFileSync(target, stubFor(row.subject, hit), { mode: 0o755 })
    const command = row.runner || `${/\.sh$/.test(row.launcher) ? 'bash' : 'node'} ${row.launcher}`
    const result = spawnSync('bash', ['-c', command], { cwd: scratch, env: environment, encoding: 'utf8', timeout: TIMEOUT_MS, maxBuffer: 1 << 28 })
    const ran = fs.existsSync(hit)
    const failed = result.status !== 0
    if (ran && failed) return ''
    return [ran ? '' : `never ran its subject ${row.subject}`, failed ? '' : `exited 0 with its subject broken (stub exit ${STUB_EXIT})`].filter(Boolean).join(' and ')
  } finally {
    fs.rmSync(holder, { recursive: true, force: true })
  }
}

// Dynamic run: returns the failure count.
function run(root, out, { only = [], shard = null, registry = null } = {}) {
  const file = registry || path.join(root, REGISTRY)
  let rows = readRows(file).filter((row) => row.subject !== '-')
  if (only.length) rows = rows.filter((row) => only.includes(row.launcher))
  if (shard) rows = rows.filter((_, index) => index % shard.n === shard.i - 1)
  let failures = 0
  for (const row of rows) {
    const reason = counter(root, row)
    if (reason) { failures++; out(`FAIL: counter-test: ${row.launcher}: ${reason}`) } else out(`PASS: counter-test: ${row.launcher} fails when ${row.subject} is broken`)
  }
  out(`counter-tests: ${rows.length} launchers, ${failures} failed`)
  return failures
}

module.exports = { check, run, walk, readRows }

if (require.main === module) {
  const root = path.resolve(__dirname, '../..')
  const rest = process.argv.slice(3)
  const options = { only: [], shard: null, registry: null }
  for (let index = 0; index < rest.length; index++) {
    if (rest[index] === '--only') options.only.push(rest[++index])
    else if (rest[index] === '--registry') options.registry = path.resolve(rest[++index])
    else if (rest[index] === '--shard') { const [position, total] = String(rest[++index]).split('/').map(Number); options.shard = { i: position, n: total } }
  }
  const mode = process.argv[2]
  if (mode === 'check') process.exitCode = check(root, console.log, options.registry) > 0 ? 3 : 0
  else if (mode === 'run') process.exitCode = run(root, console.log, options) > 0 ? 3 : 0
  else { console.error('usage: counter-tests.cjs check|run [--only <launcher>]... [--shard i/n] [--registry <file>]'); process.exitCode = 2 }
}
