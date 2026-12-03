#!/usr/bin/env node
'use strict'
// #756: the proof replay of scripts/lead-merge.sh (wired by scripts/lib/proof-replay.sh). It runs the commands of the FROZEN list of a
// linked pull request in a fresh, full clone of the pushed SHA, and renders the pull request comment. Stdlib only, string operations only.
//
//   node proof-replay.cjs keys                     the four configuration keys the replay reads, one per line
//   node proof-replay.cjs config < config.json     the replay settings of a pipeline.config.json, defaults applied; rc 1 names a wrong type
//   node proof-replay.cjs run <list.json> <settings.json> <base> <base-sha> <sha> <results.json>   (cwd: a checkout whose origin is cloned)
//        rc 0 every box passed; rc 1 a proof refusal, rc 3 an environment refusal, each printed on stdout as `<name><TAB><cause>`
//   node proof-replay.cjs ids <list.json> <gates|fixture|proven> [results.json]   a comma list of ids
//   node proof-replay.cjs comment --out <file> --list <list.json> --results <results.json> --verdict <text> --pr N --issue N
//        --base <name> --base-sha <sha> --sha <sha> --fixture <text> --exceptions <file>
// `list.json` is the output of `list-check.cjs list`. Command output never enters the results file or the comment.

const fs = require('fs')
const os = require('os')
const path = require('path')
const { spawn, spawnSync } = require('child_process')
const { cleanGitEnvironment } = require('./git-env.cjs')

const KEYS = ['replayPrepare', 'replayEnv', 'replayTimeout', 'testPaths']
const DEFAULT_TIMEOUT = 600
const ENVIRONMENT_ALLOWED = ['HOME', 'PATH', 'USER', 'LOGNAME', 'SHELL', 'LANG', 'LC_ALL', 'LC_CTYPE', 'TERM', 'GH_TOKEN', 'GITHUB_TOKEN', 'GH_CONFIG_DIR', 'SSH_AUTH_SOCK']
const MIN_FREE_KILOBYTES = 2 * 1024 * 1024
const COMMENT_LIMIT = 60000
const OUTPUT_TAIL_LINES = 20

class Refusal extends Error {
  constructor(name, cause, environment) {
    super(cause)
    this.refusal = name
    this.exitCode = environment ? 3 : 1
  }
}
const environmentRefusal = (name, cause) => new Refusal(name, cause, true)
const proofRefusal = (name, cause) => new Refusal(name, cause, false)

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
  gitOrRefuse(process.cwd(), ['clone', '--quiet', '--no-checkout', url, folders.tree], 'replay-clone', 'git clone of origin failed')
  gitOrRefuse(folders.tree, ['fetch', '--quiet', 'origin', `+refs/heads/${run.base}:refs/remotes/origin/${run.base}`], 'replay-clone', `origin/${run.base} cannot be fetched`)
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

// One run of a box; over the timeout the replay stops (no retry).
async function runBox(run, item, where) {
  const result = await runShell(item.command, run.shell)
  if (result.timedOut) throw proofRefusal('replay-timeout', `box ac:${item.id} ran over ${run.settings.replayTimeout} s on the ${where}; its process group was killed`)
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
  throw proofRefusal('replay-red', `box ac:${item.id} expected ${item.expectedExit}, got ${box.first} then ${box.code} (retry)${note}`)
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

async function proveNotHollow(run, items) {
  const changes = items.filter((item) => item.type === 'change')
  if (changes.length === 0) return
  checkOutOldVersion(run)
  for (const item of changes) {
    const code = await runBox(run, item, 'old version')
    run.results.boxes[item.id].old = code
    if (code === item.expectedExit) throw proofRefusal('replay-hollow', `change box ac:${item.id} already gives its expected code ${code} on the old version`)
  }
}

const commandItems = (list) => list.items.filter((item) => !item.humanGate && !item.fixture && typeof item.command === 'string' && item.command !== '')

async function replay(list, run) {
  const items = commandItems(list)
  for (const item of items) run.results.boxes[item.id] = {}
  checkDisk()
  const folders = makeClone(run)
  run.shell = { cwd: folders.tree, log: folders.log, timeout: run.settings.replayTimeout, environment: commandEnvironment(run.settings, folders.temporary) }
  await prepare(run)
  for (const item of items) await proveFinal(run, item)
  await proveNotHollow(run, items)
}

async function runCommandLine(parameters) {
  const [listFile, settingsFile, base, baseSha, sha, resultsFile] = parameters
  const run = { base, baseSha, sha, settings: readJson(settingsFile), results: { boxes: {}, testPaths: [] }, shell: null }
  run.results.testPaths = run.settings.testPaths
  for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
    process.on(signal, () => { cleanUp(); process.exit(128 + os.constants.signals[signal]) })
  }
  try {
    await replay(readJson(listFile), run)
    run.results.green = true
    return 0
  } catch (error) {
    if (!(error instanceof Refusal)) throw error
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

// The comment text: codes only, cut at a line boundary under COMMENT_LIMIT with a pointer to the list.
function renderComment(facts, list, results) {
  const boxes = results.boxes || {}
  const gates = list.items.filter((item) => item.humanGate).map((item) => item.id)
  const lines = [
    `<!-- pipeline-proof-replay pr=${facts.pr} sha=${facts.sha} -->`,
    `Proof replay posted by scripts/lead-merge.sh: ${facts.verdict}`,
    `List used: issue #${facts.issue} version ${list.version}. Replayed SHA: ${facts.sha}. Base: ${facts.base} at ${facts['base-sha']}.`,
    'Boxes (command, expected, final code, old version):',
    ...commandItems(list).map((item) => boxLine(item, boxes[item.id] || {})),
    oldVersionLine(results.testPaths || []),
    `Fixture box: ${facts.fixture || 'none'}`,
    `Human gates: ${gates.length > 0 ? `${idList(gates)} ticked` : 'none'}`,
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
  fs.writeFileSync(facts.out, renderComment(facts, readJson(facts.list), results))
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
  console.error('usage: proof-replay.cjs keys|config|run|ids|comment ...')
  return 2
}

module.exports = { KEYS, settingsOf, renderComment }

if (require.main === module) {
  main(process.argv.slice(2)).then((status) => { process.exitCode = status }, (error) => {
    console.error(`proof-replay: ${error.message}`)
    cleanUp()
    process.exitCode = 2
  })
}
