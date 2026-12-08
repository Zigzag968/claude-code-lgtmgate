#!/usr/bin/env node
'use strict'
// #756: the proof replay of scripts/lead-merge.sh (wired by scripts/lib/proof-replay.sh). It runs the commands of the FROZEN list of a
// linked pull request in a fresh, full clone of the pushed SHA, and renders the pull request comment. Stdlib only, string operations only.
//
//   node proof-replay.cjs keys                     the four configuration keys the replay reads, one per line
//   node proof-replay.cjs config < config.json     the replay settings of a pipeline.config.json, defaults applied; rc 1 names a wrong type
//   node proof-replay.cjs run <list.json> <settings.json> <base> <base-sha> <sha> <results.json>   (cwd: a checkout whose origin is cloned)
//        rc 0 every box passed; rc 1 a proof refusal, rc 3 an environment refusal, each printed on stdout as `<name><TAB><cause>`
//        optional flags after the results file (#822): `--source <dir>` clones from that folder (its commit need not be on origin);
//        `--all-reds` runs every box and prints one line per refused box instead of stopping at the first; `--before <command>` runs in
//        the clone after replayPrepare and before the first box, a failure being the refusal `ready-audit`
//   node proof-replay.cjs ids <list.json> <gates|fixture|proven> [results.json]   a comma list of ids
//   node proof-replay.cjs comment --out <file> --list <list.json> --results <results.json> --verdict <text> --pr N --issue N
//        --base <name> --base-sha <sha> --sha <sha> --fixture <text> --exceptions <file>
//        [--tree <sha> --settings <settings.json> --sandbox no --fixture-state none|waived|proven]   the record fields (#821)
//        [--by <script that posts> --gates-open <ids>]   the poster and the human gates left unticked (#822)
//   node proof-replay.cjs record <pr> <comments.json> <login> <list.json> <settings.json> <base-sha> <tree> <waived yes|no>
//        the replay record the merge may reuse, as tab separated lines: `none`, `ignored <name> <cause>`, `invalid <name> <cause>`,
//        `valid <proved sha> <ids to tick>`. Only the last unedited record of <login> is judged (docs/proof-replay.md).
// `list.json` is the output of `list-check.cjs list`. Command output never enters the results file or the comment.

const crypto = require('crypto')
const fs = require('fs')
const os = require('os')
const path = require('path')
const { spawn, spawnSync } = require('child_process')
const { cleanGitEnvironment } = require('./git-env.cjs')
const { parseConcatenated } = require('./list-check.cjs')

const KEYS = ['replayPrepare', 'replayEnv', 'replayTimeout', 'testPaths']
const DEFAULT_TIMEOUT = 600
const ENVIRONMENT_ALLOWED = ['HOME', 'PATH', 'USER', 'LOGNAME', 'SHELL', 'LANG', 'LC_ALL', 'LC_CTYPE', 'TERM', 'GH_TOKEN', 'GITHUB_TOKEN', 'GH_CONFIG_DIR', 'SSH_AUTH_SOCK']
const MIN_FREE_KILOBYTES = 2 * 1024 * 1024
const COMMENT_LIMIT = 60000
const OUTPUT_TAIL_LINES = 20
const RECORD_START = '<!-- pipeline-proof-replay '
const RECORD_END = ' -->'
// The verdicts that state a proof outcome; any other one (environment, base-moved, replay-body) leaves the marker bare.
const RECORD_VERDICTS = { GREEN: 'green', 'REFUSED replay-red': 'red', 'REFUSED replay-timeout': 'red', 'REFUSED replay-fixture': 'red', 'REFUSED replay-hollow': 'proof-wrong' }
const WORD_BREAKS = ' \t\r\n;&|()<>\'"`'

class Refusal extends Error {
  constructor(name, cause, environment) {
    super(cause)
    this.refusal = name
    this.exitCode = environment ? 3 : 1
  }
}
const environmentRefusal = (name, cause) => new Refusal(name, cause, true)
const proofRefusal = (name, cause, box) => Object.assign(new Refusal(name, cause, false), { box })

const isTextList = (value) => Array.isArray(value) && value.every((entry) => typeof entry === 'string' && entry !== '')

// The settings of a parsed pipeline.config.json; throws on a wrong type.
function settingsOf(config) {
  if (config === null || typeof config !== 'object' || Array.isArray(config)) throw new Error('the configuration file is not a JSON object')
  const settings = { replayPrepare: '', replayEnv: [], replayTimeout: DEFAULT_TIMEOUT, testPaths: [] }
  for (const key of KEYS) if (config[key] !== undefined) settings[key] = config[key]
  if (typeof settings.replayPrepare !== 'string') throw new Error('replayPrepare must be a string')
  if (!isTextList(settings.replayEnv)) throw new Error('replayEnv must be an array of environment variable names')
  if (!Number.isInteger(settings.replayTimeout) || settings.replayTimeout <= 0) throw new Error('replayTimeout must be a positive integer (seconds)')
  if (!isTextList(settings.testPaths)) throw new Error('testPaths must be an array of paths')
  return settings
}

// What a record was replayed with: the four keys, defaults applied.
const keysDigest = (settings) => crypto.createHash('sha256').update(JSON.stringify(KEYS.map((key) => settings[key]))).digest('hex').slice(0, 16)

// ---- processes -----------------------------------------------------------------------------
const state = { workFolder: null, child: null }

function killGroup(child) {
  if (!child || child.pid === undefined) return
  try { process.kill(-child.pid, 'SIGKILL') } catch (error) { /* the group is already gone */ }
}

function cleanUp() {
  killGroup(state.child)
  if (state.workFolder) fs.rmSync(state.workFolder, { recursive: true, force: true })
  state.workFolder = null
}

function git(folder, parameters) {
  return spawnSync('git', parameters, { cwd: folder, encoding: 'utf8', env: cleanGitEnvironment(), stdio: ['ignore', 'pipe', 'pipe'] })
}

function lastLine(text) {
  const lines = String(text ?? '').split('\n').filter((line) => line.trim() !== '')
  return lines.length > 0 ? lines[lines.length - 1].trim() : 'no message'
}

function gitOrRefuse(folder, parameters, name, what) {
  const result = git(folder, parameters)
  if (result.status !== 0) throw environmentRefusal(name, `${what}: ${lastLine(result.stderr)}`)
  return result.stdout.trim()
}

// One command in its own process group: { code, timedOut }. A signal reads as 128 + its number, as a shell reports it.
function runShell(command, options) {
  return new Promise((resolve) => {
    const log = fs.openSync(options.log, 'w')
    const child = spawn('bash', ['-o', 'pipefail', '-c', command], { cwd: options.cwd, env: options.environment, detached: true, stdio: ['ignore', log, log] })
    state.child = child
    let timedOut = false
    const timer = setTimeout(() => { timedOut = true; killGroup(child) }, options.timeout * 1000)
    const done = (code) => {
      clearTimeout(timer)
      fs.closeSync(log)
      state.child = null
      resolve({ code, timedOut })
    }
    child.on('error', () => done(127))
    child.on('exit', (code, signal) => done(code === null ? 128 + (os.constants.signals[signal] || 0) : code))
  })
}

// The end of a command's output, on stderr only: for the person who launched the merge, never for GitHub.
function showOutput(log, title) {
  const lines = fs.readFileSync(log, 'utf8').split('\n')
  process.stderr.write(`--- ${title} (last lines) ---\n${lines.slice(-OUTPUT_TAIL_LINES).join('\n')}\n---\n`)
}

// ---- replay ----------------------------------------------------------------------------------
function checkDisk() {
  const result = spawnSync('df', ['-Pk', os.tmpdir()], { encoding: 'utf8' })
  const cells = lastLine(result.stdout).split(' ').filter((cell) => cell !== '')
  const free = Number(cells[3])
  if (result.status !== 0 || !Number.isFinite(free)) throw environmentRefusal('replay-disk', 'the free space cannot be read with df -Pk')
  if (free < MIN_FREE_KILOBYTES) throw environmentRefusal('replay-disk', `less than 2 GiB free in ${os.tmpdir()}`)
}

function makeClone(run) {
  const url = gitOrRefuse(process.cwd(), ['remote', 'get-url', 'origin'], 'replay-clone', 'the origin URL cannot be read')
  gitOrRefuse(process.cwd(), ['ls-remote', '--heads', 'origin', run.base], 'replay-network', 'origin cannot be reached')
  state.workFolder = fs.mkdtempSync(path.join(os.tmpdir(), 'lead-replay-'))
  const folders = { tree: path.join(state.workFolder, 'tree'), temporary: path.join(state.workFolder, 'tmp'), log: path.join(state.workFolder, 'output.log') }
  fs.mkdirSync(folders.temporary)
  gitOrRefuse(process.cwd(), ['clone', '--quiet', '--no-checkout', run.flags.source || url, folders.tree], 'replay-clone', 'git clone of origin failed')
  if (run.flags.source) gitOrRefuse(folders.tree, ['remote', 'set-url', 'origin', url], 'replay-clone', 'the origin URL cannot be set')
  // A clone of `--source` holds that folder's branches under origin/*: every head of the real origin replaces them (#822).
  const heads = run.flags.source ? ['--prune', 'origin', '+refs/heads/*:refs/remotes/origin/*'] : ['origin', `+refs/heads/${run.base}:refs/remotes/origin/${run.base}`]
  gitOrRefuse(folders.tree, ['fetch', '--quiet', ...heads], 'replay-clone', `origin/${run.base} cannot be fetched`)
  gitOrRefuse(folders.tree, ['checkout', '--quiet', '--detach', run.sha], 'replay-clone', `the pushed SHA ${run.sha} cannot be checked out`)
  return folders
}

function commandEnvironment(settings, temporary) {
  const environment = {}
  for (const name of [...ENVIRONMENT_ALLOWED, ...settings.replayEnv]) if (process.env[name] !== undefined) environment[name] = process.env[name]
  environment.TMPDIR = temporary
  return environment
}

async function prepare(run) {
  if (run.settings.replayPrepare === '') return
  const result = await runShell(run.settings.replayPrepare, run.shell)
  if (result.code === 0 && !result.timedOut) return
  showOutput(run.shell.log, 'replayPrepare')
  throw environmentRefusal('replay-prepare', result.timedOut ? `replayPrepare ran over ${run.settings.replayTimeout} s` : `replayPrepare exited ${result.code}`)
}

async function runBefore(run) {
  if (run.flags.before === '') return
  const result = await runShell(run.flags.before, run.shell)
  if (result.code === 0 && !result.timedOut) return
  showOutput(run.shell.log, 'the check before the boxes')
  const outcome = result.timedOut ? `ran over ${run.settings.replayTimeout} s` : `exited ${result.code}`
  throw proofRefusal('ready-audit', `\`${run.flags.before}\` ${outcome} on the merged tree, before any box`)
}

// With --all-reds the proof refusal of a box is kept and the replay goes on; any other refusal still stops it.
async function judgeBox(run, prove) {
  try {
    await prove()
  } catch (error) {
    if (!run.flags.allReds || !(error instanceof Refusal) || error.box === undefined) throw error
    run.refused.push(error)
  }
}

// One run of a box; over the timeout the replay stops (no retry).
async function runBox(run, item, where) {
  const result = await runShell(item.command, run.shell)
  if (result.timedOut) throw proofRefusal('replay-timeout', `box ac:${item.id} ran over ${run.settings.replayTimeout} s on the ${where}; its process group was killed`, item.id)
  return result.code
}

const PIPE_NOTE = ' (code 141: a pipe reader stopped before its writer, which bash -o pipefail reports)'

async function proveFinal(run, item) {
  const box = run.results.boxes[item.id]
  box.first = await runBox(run, item, 'final tree')
  box.code = box.first
  if (box.first === item.expectedExit) return
  showOutput(run.shell.log, `ac:${item.id} exited ${box.first}`)
  box.retried = true
  box.code = await runBox(run, item, 'final tree')
  if (box.code === item.expectedExit) return
  showOutput(run.shell.log, `ac:${item.id} exited ${box.code} (retry)`)
  const note = box.first === 141 || box.code === 141 ? PIPE_NOTE : ''
  throw proofRefusal('replay-red', `box ac:${item.id} expected ${item.expectedExit}, got ${box.first} then ${box.code} (retry)${note}`, item.id)
}

// The old version: the base the head was merged with, overlaid with the pull request's test files. Ignored files stay.
function checkOutOldVersion(run) {
  gitOrRefuse(run.shell.cwd, ['checkout', '--quiet', '-f', '--detach', run.baseSha], 'replay-clone', 'the base cannot be checked out')
  gitOrRefuse(run.shell.cwd, ['clean', '--quiet', '-fd'], 'replay-clone', 'the tree cannot be cleaned')
  const present = run.settings.testPaths
    .map((entry) => (entry.endsWith('/') ? entry.slice(0, -1) : entry))
    .filter((entry) => git(run.shell.cwd, ['cat-file', '-e', `${run.sha}:${entry}`]).status === 0)
  if (present.length > 0) gitOrRefuse(run.shell.cwd, ['checkout', '--quiet', run.sha, '--', ...present], 'replay-clone', 'the test files cannot be overlaid')
}

async function proveOld(run, item) {
  const code = await runBox(run, item, 'old version')
  run.results.boxes[item.id].old = code
  if (code === item.expectedExit) throw proofRefusal('replay-hollow', `change box ac:${item.id} already gives its expected code ${code} on the old version`, item.id)
}

async function proveNotHollow(run, items) {
  const changes = items.filter((item) => item.type === 'change' && !run.refused.some((refusal) => refusal.box === item.id))
  if (changes.length === 0) return
  checkOutOldVersion(run)
  for (const item of changes) await judgeBox(run, () => proveOld(run, item))
}

const commandItems = (list) => list.items.filter((item) => !item.humanGate && !item.fixture && typeof item.command === 'string' && item.command !== '')

async function replay(list, run) {
  const items = commandItems(list)
  for (const item of items) run.results.boxes[item.id] = {}
  checkDisk()
  const folders = makeClone(run)
  run.shell = { cwd: folders.tree, log: folders.log, timeout: run.settings.replayTimeout, environment: commandEnvironment(run.settings, folders.temporary) }
  await prepare(run)
  await runBefore(run)
  for (const item of items) await judgeBox(run, () => proveFinal(run, item))
  await proveNotHollow(run, items)
}

function runFlags(parameters) {
  const flags = { source: '', allReds: false, before: '' }
  for (let index = 0; index < parameters.length; index += 1) {
    if (parameters[index] === '--all-reds') flags.allReds = true
    else if (parameters[index] === '--source') flags.source = parameters[++index]
    else if (parameters[index] === '--before') flags.before = parameters[++index]
    else throw new Error(`unknown flag of run: ${parameters[index]}`)
  }
  return flags
}

// The outcome of a replay that ran to its end: green, or (--all-reds only) one line per refused box.
function conclude(run) {
  if (run.refused.length === 0) {
    run.results.green = true
    return 0
  }
  run.results.red = run.refused.map((refusal) => refusal.box)
  for (const refusal of run.refused) process.stdout.write(`${refusal.refusal}\t${refusal.message}\n`)
  return 1
}

async function runCommandLine(parameters) {
  const [listFile, settingsFile, base, baseSha, sha, resultsFile, ...rest] = parameters
  const run = { base, baseSha, sha, settings: readJson(settingsFile), results: { boxes: {}, testPaths: [] }, shell: null, flags: runFlags(rest), refused: [] }
  run.results.testPaths = run.settings.testPaths
  for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
    process.on(signal, () => { cleanUp(); process.exit(128 + os.constants.signals[signal]) })
  }
  try {
    await replay(readJson(listFile), run)
    return conclude(run)
  } catch (error) {
    if (!(error instanceof Refusal)) throw error
    if (error.box !== undefined) run.results.red = [error.box]
    process.stdout.write(`${error.refusal}\t${error.message}\n`)
    return error.exitCode
  } finally {
    fs.writeFileSync(resultsFile, JSON.stringify(run.results))
    cleanUp()
  }
}

// ---- comment ---------------------------------------------------------------------------------
const readJson = (file) => JSON.parse(fs.readFileSync(file, 'utf8'))
const code = (text) => (text.includes('`') ? `\`\` ${text} \`\`` : `\`${text}\``)
const idList = (ids) => (ids.length > 0 ? ids.map((id) => `ac:${id}`).join(' ') : 'none')

function finalCode(box) {
  if (box.code === undefined) return 'not run'
  return box.retried ? `got ${box.first} then ${box.code} (retry)` : `got ${box.code}`
}

function boxLine(item, box) {
  const old = item.type === 'change' ? `, old version ${box.old === undefined ? 'not run' : box.old}` : ''
  return `- ac:${item.id} ${item.type}: ${code(item.command)} expected ${item.expectedExit}, ${finalCode(box)}${old}`
}

function oldVersionLine(testPaths) {
  if (testPaths.length > 0) return `Old version: base overlaid with testPaths (${testPaths.join(', ')})`
  return 'Old version: base alone (testPaths is not set, so a change box whose command needs a new test file fails there whatever it checks)'
}

function diffLines(list) {
  const diff = list.diff && typeof list.diff === 'object' ? list.diff : {}
  const changed = Array.isArray(diff.changed) ? diff.changed : []
  const reasons = changed.map((entry) => `ac:${entry.from}: ${entry.reason ?? 'no reason written'}`)
  const kept = (Array.isArray(diff.kept) ? diff.kept : []).map((entry) => entry.to)
  return [
    `Removed or modified boxes: ${reasons.length > 0 ? reasons.join('; ') : 'none'}`,
    `Diff with the previous list: kept ${idList(kept)}, changed ${idList(changed.map((entry) => entry.from))}, added ${idList(Array.isArray(diff.added) ? diff.added : [])}`,
  ]
}

// The machine line (first line of the comment). The record fields only for a proof outcome whose tree and settings are known.
function markerLine(facts, list, results) {
  const fields = [`pr=${facts.pr}`, `sha=${facts.sha}`]
  const verdict = RECORD_VERDICTS[facts.verdict]
  if (verdict && facts.tree && facts.settings) {
    const fixtureRed = facts.verdict === 'REFUSED replay-fixture' ? list.items.filter((item) => item.fixture).map((item) => item.id) : []
    const red = results.red || fixtureRed
    fields.push(`base=${facts['base-sha']}`, `tree=${facts.tree}`, `list=${list.version}`, `keys=${keysDigest(facts.settings)}`,
      `sandbox=${facts.sandbox || 'yes'}`, `verdict=${verdict}`, `red=${red.length > 0 ? red.join(',') : 'none'}`, `fixture=${facts['fixture-state'] || 'unproven'}`)
  }
  return `${RECORD_START}${fields.join(' ')}${RECORD_END}`
}

// The human gates of the list as the comment states them; `open` holds the ids left unticked (#822, none for the merge).
function gatesLine(list, open) {
  const gates = list.items.filter((item) => item.humanGate).map((item) => item.id)
  if (gates.length === 0) return 'Human gates: none'
  return open ? `Human gates: ${idList(gates)}; not ticked: ${idList(open.split(','))}` : `Human gates: ${idList(gates)} ticked`
}

// The comment text: codes only, cut at a line boundary under COMMENT_LIMIT with a pointer to the list.
function renderComment(facts, list, results) {
  const boxes = results.boxes || {}
  const lines = [
    markerLine(facts, list, results),
    `Proof replay posted by ${facts.by || 'scripts/lead-merge.sh'}: ${facts.verdict}`,
    `List used: issue #${facts.issue} version ${list.version}. Replayed SHA: ${facts.sha}. Base: ${facts.base} at ${facts['base-sha']}.`,
    'Boxes (command, expected, final code, old version):',
    ...commandItems(list).map((item) => boxLine(item, boxes[item.id] || {})),
    oldVersionLine(results.testPaths || []),
    `Fixture box: ${facts.fixture || 'none'}`,
    gatesLine(list, facts['gates-open']),
    `Exceptions: ${facts.exceptionLines.length > 0 ? facts.exceptionLines.join('; ') : 'none'}`,
    ...diffLines(list),
  ]
  const text = `${lines.join('\n')}\n`
  if (text.length <= COMMENT_LIMIT) return text
  const pointer = `[truncated: this comment would pass ${COMMENT_LIMIT} characters; the boxes are in the frozen list comment of issue #${facts.issue}, version ${list.version}]\n`
  const head = text.slice(0, COMMENT_LIMIT - pointer.length - 1)
  return `${head.slice(0, head.lastIndexOf('\n'))}\n${pointer}`
}

function commentCommandLine(parameters) {
  const facts = {}
  for (let index = 0; index + 1 < parameters.length; index += 2) facts[parameters[index].slice(2)] = parameters[index + 1]
  facts.exceptionLines = fs.existsSync(facts.exceptions || '') ? fs.readFileSync(facts.exceptions, 'utf8').split('\n').filter((line) => line !== '') : []
  const results = fs.existsSync(facts.results) ? readJson(facts.results) : {}
  facts.settings = fs.existsSync(facts.settings || '') ? readJson(facts.settings) : null
  fs.writeFileSync(facts.out, renderComment(facts, readJson(facts.list), results))
  return 0
}

// ---- record ----------------------------------------------------------------------------------
// The fields of a comment whose first line is a record line of this pull request, else null.
function recordOf(comment, pr) {
  const first = String(comment.body ?? '').split('\n')[0].trim()
  if (!first.startsWith(RECORD_START) || !first.endsWith(RECORD_END)) return null
  const record = {}
  for (const field of first.slice(RECORD_START.length, -RECORD_END.length).split(' ')) {
    const at = field.indexOf('=')
    if (at > 0) record[field.slice(0, at)] = field.slice(at + 1)
  }
  return record.pr === pr && record.verdict !== undefined ? record : null
}

// True when a shell word of the command is exactly `!`. Reads more words than a shell would: over-rejecting only costs a replay.
function hasNegation(command) {
  let word = ''
  for (const character of `${command} `) {
    if (character === '\\') continue
    if (!WORD_BREAKS.includes(character)) { word += character; continue }
    if (word === '!') return true
    word = ''
  }
  return false
}

// Why a record does not stand for the replay of this merge: [name, cause], or null.
function recordRefusal(record, merge) {
  const { list, settings, baseSha, tree, waived } = merge
  if (record.verdict !== 'green') return ['record-red', `the latest replay record reads ${record.verdict}`]
  if (record.base !== baseSha) return ['record-base', `it was made on base ${record.base}, the base merged now is ${baseSha}`]
  if (record.list !== String(list.version)) return ['record-list', `it was made on list version ${record.list}, the list is at version ${list.version}`]
  if (record.keys !== keysDigest(settings)) return ['record-keys', 'it was made with other replay keys']
  if (record.tree !== tree) return ['record-tree', `it proved tree ${record.tree}, the merged head holds tree ${tree}`]
  const inverted = commandItems(list).some((item) => item.expectedExit !== 0 || hasNegation(item.command))
  if (record.sandbox !== 'no' && inverted) return ['record-sandbox', 'it was made in a sandbox and a box expects a failure (non-zero expected exit or `!`)']
  if (list.items.some((item) => item.fixture) && !waived && record.fixture !== 'proven') return ['record-fixture', 'it did not prove the fixture box and no exception line waives it']
  return null
}

function recordCommandLine(parameters) {
  const [pr, commentsFile, login, listFile, settingsFile, baseSha, tree, waived] = parameters
  const print = (...cells) => console.log(cells.join('\t'))
  const candidates = parseConcatenated(fs.readFileSync(commentsFile, 'utf8'))
    .map((comment) => ({ comment, record: recordOf(comment, pr) }))
    .filter((entry) => entry.record !== null)
  if (candidates.length === 0) { print('none'); return 0 }
  if (!login) { print('invalid', 'record-unread', 'the login of the gh account cannot be read'); return 0 }
  let latest = null
  for (const { comment, record } of candidates) {
    if (!comment.updated_at || comment.updated_at !== comment.created_at) print('ignored', 'record-edited', `the record of ${comment.created_at} was edited after it was posted`)
    else if (comment.user?.login !== login) print('ignored', 'record-account', `the record of ${comment.created_at} was not posted by the account that merges`)
    else latest = record
  }
  if (latest === null) { print('none'); return 0 }
  const merge = { list: readJson(listFile), settings: readJson(settingsFile), baseSha, tree, waived: waived === 'yes' }
  const refusal = recordRefusal(latest, merge)
  if (refusal) { print('invalid', ...refusal); return 0 }
  const proven = [...commandItems(merge.list), ...merge.list.items.filter((item) => item.fixture && !merge.waived)]
  print('valid', latest.sha || 'unknown', proven.map((item) => item.id).join(','))
  return 0
}

function idsCommandLine(parameters) {
  const [listFile, kind, resultsFile] = parameters
  const list = readJson(listFile)
  let items = list.items.filter((item) => (kind === 'gates' ? item.humanGate : item.fixture))
  if (kind === 'proven') {
    const results = readJson(resultsFile)
    items = results.green ? commandItems(list) : []
  }
  console.log(items.map((item) => item.id).join(','))
  return 0
}

function configCommandLine() {
  try {
    console.log(JSON.stringify(settingsOf(JSON.parse(fs.readFileSync(0, 'utf8')))))
    return 0
  } catch (error) {
    console.error(error.message)
    return 1
  }
}

async function main(argv) {
  const [command, ...parameters] = argv
  if (command === 'keys') { console.log(KEYS.join('\n')); return 0 }
  if (command === 'config') return configCommandLine()
  if (command === 'run') return runCommandLine(parameters)
  if (command === 'ids') return idsCommandLine(parameters)
  if (command === 'comment') return commentCommandLine(parameters)
  if (command === 'record') return recordCommandLine(parameters)
  console.error('usage: proof-replay.cjs keys|config|run|ids|comment|record ...')
  return 2
}

module.exports = { KEYS, settingsOf, keysDigest, renderComment }

if (require.main === module) {
  main(process.argv.slice(2)).then((status) => { process.exitCode = status }, (error) => {
    console.error(`proof-replay: ${error.message}`)
    cleanUp()
    process.exitCode = 2
  })
}
