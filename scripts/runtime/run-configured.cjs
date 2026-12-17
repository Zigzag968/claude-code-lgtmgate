#!/usr/bin/env node
'use strict'

// run-configured: runs a command READ FROM THE REPOSITORY CONFIGURATION, never one an agent wrote (#867).
//
// The review preflight (check 3) used to hand `commands.test` to a model to type in its own shell; the
// guard of a worktree-isolated session refuses some compound git forms, so the suite never ran. Here a
// script reads the command and runs it as written; the model only runs this one short line and judges the output.
//
// Usage:
//   node run-configured.cjs test --worktree /abs/dir
//   node run-configured.cjs baseline --worktree /abs/dir --base <branch> [--pr <n>]
//   node run-configured.cjs test --worktree /abs/dir --pr <n>
//   node run-configured.cjs test|baseline --worktree /abs/dir [--pr <n>] --timeout <seconds>
//   node run-configured.cjs build --worktree /abs/dir
//   node run-configured.cjs format --worktree /abs/dir [--file <relative path>]...
//
// key `test`     -> commands.test of <worktree>/.claude/pipeline.config.json
// key `baseline` -> regressionGuard.baselineCmd of the same file; WORKTREE and BASE_BRANCH are exported to it.
// key `build`    -> commands.build of the same file.
// key `format`   -> commands.format of the same file; each --file (format only, repeatable) is appended to it as a
// positional parameter (`bash -c '<command> "$@"' run-configured <file>...`), never re-parsed by the shell.
// Before it runs, the baseline command is shown on one stderr line, for information only (`run-configured:
// baseline command (information only, do not run it): <command>`, a newline shown as \n), so the caller can
// see which file it writes the baseline log to.
// The command runs with `bash -c`, cwd = the worktree, stdout and stderr inherited (unchanged), and its own
// exit code (a signal: `run-configured: command ended by signal <name>` on stderr, exit 1).
// Refusal (nothing runs): first stderr line `run-configured: refused: <reason>`, exit 125. Refused: any key other
// than test/baseline/build/format, --file on another key, a --file that is empty, absolute, has a `..` segment,
// starts with `-` or does not exist under the worktree, any other flag (--cmd, -c, ...), an extra positional, a relative or missing worktree, an
// unreadable or invalid config, a missing, non-string or blank command, a baseline without --base.
// An INSTRUCTION is not run (#869): a configured value that is a sentence (`build via the MCP build tool`,
// `N/A - no build step`) is judged before any launch, without executing it: `bash -n` (the text on stdin) refuses it,
// or its first word, after leading `X=...` assignments, is neither a bash keyword/builtin nor a program found (PATH,
// or an existing path from the worktree). A first word that is not a literal (`$X`, a sub-shell, a brace) counts as a
// command. Then nothing runs: exit 125, first stderr line `run-configured: refused: <key> is an instruction, not a
// runnable command`, then `run-configured: instruction: <text, newline shown as \n>` for the caller to follow, then a
// `note:` line (a real command whose program is missing, e.g. a venv not created, lands here too).
// Limit: a sentence whose first word is a real program (`make the build`) is run as a command.
// The command text is never read from an argument or the environment and never printed on stdout.
// --pr <n> (test and baseline only, #879): the base ref comes from the pull request (`gh api repos/{owner}/{repo}/pulls/<n>`,
// .base.ref, gh run in the worktree), the config is read at that ref over REST (`contents/.claude/pipeline.config.json?ref=<ref>`),
// and the command that runs is the one of that ref. Refused (exit 125): --pr on another key or not a positive integer, a base ref
// or a config that cannot be read (gh failing, invalid JSON, a key missing or blank at the ref), a --base that differs from the
// base ref, a worktree text of the key that differs from the base ref (`... differs from the base ref ...; land the edit on <ref>
// first, then relaunch`). Without --pr nothing changes. Limit: build and format are read from the worktree (no PR at dev time).
// --timeout <seconds> (test and baseline only, #613; a positive integer, otherwise refused): the command is killed (SIGKILL of the
// `bash`) after that many seconds; the last stderr line is then `run-configured: timeout: <key> exceeded <N>s` and the exit code 124.
// Without --timeout there is no limit. Declared limit: only the `bash` is killed; a grandchild of the suite may outlive it.

const fs = require('fs')
const path = require('path')
const { spawnSync } = require('child_process')

const REFUSED = 125
const KEYS = {
  test: ['commands', 'test'],
  baseline: ['regressionGuard', 'baselineCmd'],
  build: ['commands', 'build'],
  format: ['commands', 'format'],
}

const refuse = (reason) => {
  process.stderr.write(`run-configured: refused: ${reason}\n`)
  return REFUSED
}

// Returns { key, worktree, base } or { error }.
const parseArguments = (argv) => {
  const parsed = { key: null, worktree: null, base: null, pr: null, timeout: null, files: [] }
  for (let index = 0; index < argv.length; index++) {
    const argument_ = argv[index]
    if (argument_ === '--worktree' || argument_ === '--base') {
      if (index + 1 >= argv.length) return { error: `${argument_} needs a value` }
      parsed[argument_.slice(2)] = argv[++index]
    } else if (argument_ === '--pr') {
      if (index + 1 >= argv.length) return { error: '--pr needs a value' }
      parsed.pr = argv[++index]
    } else if (argument_ === '--timeout') {
      if (index + 1 >= argv.length) return { error: '--timeout needs a value' }
      parsed.timeout = argv[++index]
    } else if (argument_ === '--file') {
      if (index + 1 >= argv.length) return { error: '--file needs a value' }
      parsed.files.push(argv[++index])
    } else if (argument_.startsWith('-')) {
      return { error: `unknown flag ${argument_}` }
    } else if (parsed.key === null) {
      parsed.key = argument_
    } else {
      return { error: 'unexpected extra argument' }
    }
  }
  return parsed
}

const OPERATOR = /^[;&|]/
// Splits the first token off `text` from `from`: a word (quotes, \x, $(...), ${...}, backticks kept inside) or an
// operator run. Returns { token, end, literal } or null at the end of the text.
const nextToken = (text, from) => {
  let index = from
  while (index < text.length && /[ \t]/.test(text[index])) index++
  if (index >= text.length) return null
  const start = index
  if (text[index] === '\n' || OPERATOR.test(text[index])) {
    while (index < text.length && (text[index] === '\n' || OPERATOR.test(text[index]))) index++
    return { token: text.slice(start, index), end: index, literal: false, operator: true }
  }
  let depth = 0
  let literal = true
  while (index < text.length) {
    const character = text[index]
    if (depth === 0 && (/[ \t\n]/.test(character) || OPERATOR.test(character))) break
    if (character === '\\') { literal = false; index += 2; continue }
    if (character === "'") {
      literal = false
      const close = text.indexOf("'", index + 1)
      index = close === -1 ? text.length : close + 1
      continue
    }
    if (character === '"') {
      literal = false
      index++
      while (index < text.length && text[index] !== '"') index += text[index] === '\\' ? 2 : 1
      index++
      continue
    }
    if (character === '`') {
      literal = false
      const close = text.indexOf('`', index + 1)
      index = close === -1 ? text.length : close + 1
      continue
    }
    if (character === '$' || character === '(' || character === '{') literal = false
    if (character === '(' || character === '{') depth++
    if ((character === ')' || character === '}') && depth > 0) depth--
    index++
  }
  return { token: text.slice(start, index), end: index, literal, operator: false }
}

// The first word of the command, after leading assignments. Returns a literal word to look up, or null when the
// value is to be run as a command without a lookup (assignment-only, an operator or a non-literal first word).
const firstWord = (text) => {
  let position = 0
  for (;;) {
    const next = nextToken(text, position)
    if (next === null || next.operator) return null
    if (/^[A-Za-z_][A-Za-z0-9_]*(\+)?=/.test(next.token)) { position = next.end; continue }
    return next.literal && /^[A-Za-z0-9_.\/+@%:,-]+$/.test(next.token) ? next.token : null
  }
}

// true when the value is an instruction (never executes it).
const isInstruction = (text, worktree, environment) => {
  const syntax = spawnSync('bash', ['-n'], { input: text, cwd: worktree, env: environment, encoding: 'utf8' })
  if (syntax.error || syntax.status !== 0) return !syntax.error
  const word = firstWord(text)
  if (word === null) return false
  if (word.includes('/')) return !fs.existsSync(path.resolve(worktree, word))
  const kind = spawnSync('bash', ['-c', 'type -t -- "$1"', 'run-configured', word], { cwd: worktree, env: environment, encoding: 'utf8' })
  return kind.status !== 0
}

// The command of KEYS[key] in a parsed config, or { error }.
const extractCommand = (config, key) => {
  const [section, name] = KEYS[key]
  const command = config && config[section] ? config[section][name] : undefined
  if (typeof command !== 'string' || command.trim() === '') {
    return { error: `${section}.${name} is missing, not a string or blank` }
  }
  return { command }
}

const readCommand = (worktree, key) => {
  let config
  try {
    config = JSON.parse(fs.readFileSync(path.join(worktree, '.claude', 'pipeline.config.json'), 'utf8'))
  } catch (error) {
    return { error: 'the worktree configuration .claude/pipeline.config.json is unreadable or invalid' }
  }
  return extractCommand(config, key)
}

// #879: the trust anchor is the pull request's base ref, read over REST (gh resolves owner/repo from the worktree).
const ghRead = (worktree, endpoint, extra) => {
  const result = spawnSync('gh', ['api', ...extra, endpoint], { cwd: worktree, encoding: 'utf8' })
  if (result.error) return { error: result.error.message }
  if (result.status !== 0) return { error: (String(result.stderr || '').split('\n')[0] || `gh exited ${result.status}`).trim() }
  return { text: String(result.stdout) }
}

// Returns { command, ref } (the command of the base ref) or { error } (the refusal reason).
const readBaseAnchor = (worktree, pr, key, base, worktreeCommand) => {
  const reference = ghRead(worktree, `repos/{owner}/{repo}/pulls/${pr}`, ['--jq', '.base.ref'])
  const baseReference = reference.error ? '' : reference.text.trim()
  if (reference.error || baseReference === '') return { error: `cannot read the base ref of pull request #${pr}: ${reference.error || 'empty answer'}` }
  if (base !== null && base !== baseReference) return { error: `--base ${base} differs from the base ref ${baseReference} of pull request #${pr}` }
  const where = `.claude/pipeline.config.json at the base ref ${baseReference} of pull request #${pr}`
  const raw = ghRead(worktree, `repos/{owner}/{repo}/contents/.claude/pipeline.config.json?ref=${encodeURIComponent(baseReference)}`, ['-H', 'Accept: application/vnd.github.raw'])
  if (raw.error) return { error: `cannot read ${where}: ${raw.error}` }
  let config
  try { config = JSON.parse(raw.text) } catch (error) { return { error: `cannot read ${where}: invalid JSON` } }
  const read = extractCommand(config, key)
  if (read.error) return { error: `cannot read ${where}: ${read.error}` }
  if (worktreeCommand !== read.command) {
    const [section, name] = KEYS[key]
    return { error: `${section}.${name} of the worktree differs from the base ref ${baseReference} of pull request #${pr}; land the edit on ${baseReference} first, then relaunch` }
  }
  return { command: read.command, ref: baseReference }
}

function main(argv) {
  const parsed = parseArguments(argv)
  if (parsed.error) return refuse(parsed.error)
  if (!Object.prototype.hasOwnProperty.call(KEYS, parsed.key || '')) return refuse('the key must be test, baseline, build or format')
  if (!parsed.worktree || !path.isAbsolute(parsed.worktree) || !fs.existsSync(parsed.worktree)) {
    return refuse('--worktree must be an existing absolute directory')
  }
  if (parsed.pr !== null) {
    if (parsed.key !== 'test' && parsed.key !== 'baseline') return refuse('--pr is only for test or baseline')
    if (!/^[1-9][0-9]*$/.test(parsed.pr)) return refuse('--pr must be a positive integer')
  }
  if (parsed.timeout !== null) {
    if (parsed.key !== 'test' && parsed.key !== 'baseline') return refuse('--timeout is only for test or baseline')
    if (!/^[1-9][0-9]*$/.test(parsed.timeout)) return refuse('--timeout must be a positive integer (seconds)')
  }
  const environment = { ...process.env }
  if (parsed.key === 'baseline') {
    if (!parsed.base) return refuse('--base is required for baseline')
    environment.WORKTREE = parsed.worktree
    environment.BASE_BRANCH = parsed.base
  } else if (parsed.base !== null) {
    return refuse('--base is only for baseline')
  }
  if (parsed.files.length > 0) {
    if (parsed.key !== 'format') return refuse('--file is only for format')
    for (const file of parsed.files) {
      if (file === '' || path.isAbsolute(file) || file.startsWith('-') || file.split(/[\\/]/).includes('..')) {
        return refuse(`--file must be a non-empty relative path with no .. segment and no leading -: ${file}`)
      }
      if (!fs.existsSync(path.join(parsed.worktree, file))) return refuse(`--file does not exist under the worktree: ${file}`)
    }
  }
  let read = readCommand(parsed.worktree, parsed.key)
  if (parsed.pr !== null) {
    // the base ref is the PR's, never the worktree's: BASE_BRANCH of the baseline command is the one read from the PR
    const anchor = readBaseAnchor(parsed.worktree, parsed.pr, parsed.key, parsed.base, read.error ? null : read.command)
    if (anchor.error) return refuse(anchor.error)
    read = { command: anchor.command }
    if (parsed.key === 'baseline') environment.BASE_BRANCH = anchor.ref
  } else if (read.error) return refuse(read.error)
  if (isInstruction(read.command, parsed.worktree, environment)) {
    fs.writeSync(2, `run-configured: refused: ${parsed.key} is an instruction, not a runnable command\n`)
    fs.writeSync(2, `run-configured: instruction: ${read.command.trim().split('\n').join('\\n')}\n`)
    fs.writeSync(2, 'run-configured: note: if this is a command, its program is missing or the text is not valid bash\n')
    return REFUSED
  }
  // writeSync: the line must be out before the command writes to the same stream.
  if (parsed.key === 'baseline') {
    fs.writeSync(2, `run-configured: baseline command (information only, do not run it): ${read.command.split('\n').join('\\n')}\n`)
  }
  const bashArguments = parsed.files.length > 0
    ? ['-c', `${read.command.trimEnd()} "$@"`, 'run-configured', ...parsed.files]
    : ['-c', read.command]
  const options = { cwd: parsed.worktree, env: environment, stdio: 'inherit' }
  if (parsed.timeout !== null) Object.assign(options, { timeout: Number(parsed.timeout) * 1000, killSignal: 'SIGKILL' })
  const result = spawnSync('bash', bashArguments, options)
  if (result.error && result.error.code === 'ETIMEDOUT') {
    fs.writeSync(2, `run-configured: timeout: ${parsed.key} exceeded ${parsed.timeout}s\n`)
    return 124
  }
  if (result.error) return refuse(`bash could not start: ${result.error.message}`)
  if (result.signal) {
    process.stderr.write(`run-configured: command ended by signal ${result.signal}\n`)
    return 1
  }
  return result.status === null ? 1 : result.status
}

if (require.main === module) process.exit(main(process.argv.slice(2)))

module.exports = { main, parseArguments }
