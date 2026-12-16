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
