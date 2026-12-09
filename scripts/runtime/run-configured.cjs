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
//
// key `test`     -> commands.test of <worktree>/.claude/pipeline.config.json
// key `baseline` -> regressionGuard.baselineCmd of the same file; WORKTREE and BASE_BRANCH are exported to it.
// The command runs with `bash -c`, cwd = the worktree, stdout and stderr inherited (unchanged), and its own
// exit code (a signal: `run-configured: command ended by signal <name>` on stderr, exit 1).
// Refusal (nothing runs): first stderr line `run-configured: refused: <reason>`, exit 125. Refused: any key other
// than test/baseline, any other flag (--cmd, -c, ...), an extra positional, a relative or missing worktree, an
// unreadable or invalid config, a missing, non-string or blank command, a --base outside letters, digits and ._/-.
// The command text is never read from an argument or the environment and never printed on stdout.

const fs = require('fs')
const path = require('path')
const { spawnSync } = require('child_process')

const REFUSED = 125
const KEYS = { test: ['commands', 'test'], baseline: ['regressionGuard', 'baselineCmd'] }
const BASE_CHARS = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/-'

const refuse = (reason) => {
  process.stderr.write(`run-configured: refused: ${reason}\n`)
  return REFUSED
}

// Returns { key, worktree, base } or { error }.
const parseArguments = (argv) => {
  const out = { key: null, worktree: null, base: null }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--worktree' || a === '--base') {
      if (i + 1 >= argv.length) return { error: `${a} needs a value` }
      out[a.slice(2)] = argv[++i]
    } else if (a.startsWith('-')) {
      return { error: `unknown flag ${a}` }
    } else if (out.key === null) {
      out.key = a
    } else {
      return { error: 'unexpected extra argument' }
    }
  }
  return out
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
  const args = parseArguments(argv)
  if (args.error) return refuse(args.error)
  if (!Object.prototype.hasOwnProperty.call(KEYS, args.key || '')) return refuse('the key must be test or baseline')
  if (!args.worktree || !path.isAbsolute(args.worktree) || !fs.existsSync(args.worktree)) {
    return refuse('--worktree must be an existing absolute directory')
  }
  const env = { ...process.env }
  if (args.key === 'baseline') {
    if (!args.base) return refuse('--base is required for baseline')
    for (const ch of args.base) if (!BASE_CHARS.includes(ch)) return refuse('--base holds a character outside letters, digits and ._/-')
    env.WORKTREE = args.worktree
    env.BASE_BRANCH = args.base
  } else if (args.base !== null) {
    return refuse('--base is only for baseline')
  }
  const read = readCommand(args.worktree, args.key)
  if (read.error) return refuse(read.error)
  const result = spawnSync('bash', ['-c', read.command], { cwd: args.worktree, env, stdio: 'inherit' })
  if (result.error) return refuse(`bash could not start: ${result.error.message}`)
  if (result.signal) {
    process.stderr.write(`run-configured: command ended by signal ${result.signal}\n`)
    return 1
  }
  return result.status === null ? 1 : result.status
}

if (require.main === module) process.exit(main(process.argv.slice(2)))

module.exports = { main, parseArguments }
