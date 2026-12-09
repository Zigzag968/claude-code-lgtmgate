#!/usr/bin/env node
'use strict'

// run-configured: runs a command READ FROM THE REPOSITORY CONFIGURATION, never one an agent wrote (#867).
//
// The review preflight (check 3) used to hand `commands.test` to a model to type in its own shell; the
// guard of a worktree-isolated session refuses some compound git forms, so the suite never ran. Here a
// script reads the command and runs it as written; the model only runs this one short line and judges the output.
//
// Usage:
//   node run-configured.cjs test --worktree /abs/dir --expect <sha256 hex>
//   node run-configured.cjs baseline --worktree /abs/dir --base <branch> --expect <sha256 hex>
//
// --expect is the sha256 (lowercase hex) of the command the engine launched with: the script refuses when the command it
// reads from the worktree configuration hashes to anything else, so a pull request that edits `commands.test` or
// `regressionGuard.baselineCmd` cannot run a different command through the preflight.
//
// key `test`     -> commands.test of <worktree>/.claude/pipeline.config.json
// key `baseline` -> regressionGuard.baselineCmd of the same file; WORKTREE and BASE_BRANCH are exported to it.
// The command runs with `bash -c`, cwd = the worktree, stdout and stderr inherited (unchanged), and its own
// exit code (a signal: `run-configured: command ended by signal <name>` on stderr, exit 1).
// Refusal (nothing runs): first stderr line `run-configured: refused: <reason>`, exit 125. Refused: any key other
// than test/baseline, any other flag (--cmd, -c, ...), an extra positional, a relative or missing worktree, an
// unreadable or invalid config, a missing, non-string or blank command, a --base outside letters, digits and ._/-.
// The command text is never read from an argument or the environment and never printed on stdout.

const crypto = require('crypto')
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
  const parsed = { key: null, worktree: null, base: null, expect: null }
  for (let index = 0; index < argv.length; index++) {
    const argument_ = argv[index]
    if (argument_ === '--worktree' || argument_ === '--base' || argument_ === '--expect') {
      if (index + 1 >= argv.length) return { error: `${argument_} needs argument_ value` }
      parsed[argument_.slice(2)] = argv[++index]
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
  if (!Object.prototype.hasOwnProperty.call(KEYS, parsed.key || '')) return refuse('the key must be test or baseline')
  if (!parsed.worktree || !path.isAbsolute(parsed.worktree) || !fs.existsSync(parsed.worktree)) {
    return refuse('--worktree must be an existing absolute directory')
  }
  const environment = { ...process.env }
  if (parsed.key === 'baseline') {
    if (!parsed.base) return refuse('--base is required for baseline')
    for (const character of parsed.base) if (!BASE_CHARS.includes(character)) return refuse('--base holds a character outside letters, digits and ._/-')
    environment.WORKTREE = parsed.worktree
    environment.BASE_BRANCH = parsed.base
  } else if (parsed.base !== null) {
    return refuse('--base is only for baseline')
  }
  if (typeof parsed.expect !== 'string' || !/^[0-9a-f]{64}$/.test(parsed.expect)) return refuse('--expect must be the sha256 (64 lowercase hex) of the launch command')
  const read = readCommand(parsed.worktree, parsed.key)
  if (read.error) return refuse(read.error)
  if (crypto.createHash('sha256').update(read.command, 'utf8').digest('hex') !== parsed.expect) {
    return refuse('the configured command differs from the one this run launched with (the worktree configuration changed)')
  }
  const result = spawnSync('bash', ['-c', read.command], { cwd: parsed.worktree, env: environment, stdio: 'inherit' })
  if (result.error) return refuse(`bash could not start: ${result.error.message}`)
  if (result.signal) {
    process.stderr.write(`run-configured: command ended by signal ${result.signal}\n`)
    return 1
  }
  return result.status === null ? 1 : result.status
}

if (require.main === module) process.exit(main(process.argv.slice(2)))

module.exports = { main, parseArguments }
