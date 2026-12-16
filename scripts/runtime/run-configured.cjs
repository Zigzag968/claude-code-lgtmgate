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
//   node run-configured.cjs baseline --worktree /abs/dir --base <branch>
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
// Limit: nothing here detects an edit of the configured command in the worktree (#879); docs/consumer-reference.md says so.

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
  const parsed = { key: null, worktree: null, base: null, files: [] }
  for (let index = 0; index < argv.length; index++) {
    const argument_ = argv[index]
    if (argument_ === '--worktree' || argument_ === '--base') {
      if (index + 1 >= argv.length) return { error: `${argument_} needs a value` }
      parsed[argument_.slice(2)] = argv[++index]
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

const readCommand = (worktree, key) => {
  let config
  try {
    config = JSON.parse(fs.readFileSync(path.join(worktree, '.claude', 'pipeline.config.json'), 'utf8'))
  } catch (error) {
    return { error: 'the worktree configuration .claude/pipeline.config.json is unreadable or invalid' }
  }
  const [section, name] = KEYS[key]
  const command = config && config[section] ? config[section][name] : undefined
  if (typeof command !== 'string' || command.trim() === '') {
    return { error: `${section}.${name} is missing, not a string or blank` }
  }
  return { command }
}

function main(argv) {
  const parsed = parseArguments(argv)
  if (parsed.error) return refuse(parsed.error)
  if (!Object.prototype.hasOwnProperty.call(KEYS, parsed.key || '')) return refuse('the key must be test, baseline, build or format')
  if (!parsed.worktree || !path.isAbsolute(parsed.worktree) || !fs.existsSync(parsed.worktree)) {
    return refuse('--worktree must be an existing absolute directory')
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
  const read = readCommand(parsed.worktree, parsed.key)
  if (read.error) return refuse(read.error)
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
  const result = spawnSync('bash', bashArguments, { cwd: parsed.worktree, env: environment, stdio: 'inherit' })
  if (result.error) return refuse(`bash could not start: ${result.error.message}`)
  if (result.signal) {
    process.stderr.write(`run-configured: command ended by signal ${result.signal}\n`)
    return 1
  }
  return result.status === null ? 1 : result.status
}

if (require.main === module) process.exit(main(process.argv.slice(2)))

module.exports = { main, parseArguments }
