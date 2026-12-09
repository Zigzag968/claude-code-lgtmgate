#!/usr/bin/env node
'use strict'

// run-configured: runs a command READ FROM THE REPOSITORY CONFIGURATION, never one an agent wrote (#867).
//
// The review preflight (check 3) used to hand `commands.test` to a model to type in its own shell; the
// guard of a worktree-isolated session refuses some compound git forms, so the suite never ran. Here a
// script reads the command and runs it as written; the model only runs this one short line and judges the output.
//
// Usage:
//   node run-configured.cjs test --worktree /abs/dir --base <branch> --expect <sha256 hex>
//   node run-configured.cjs baseline --worktree /abs/dir --base <branch> --expect <sha256 hex>
//
// --expect is the sha256 (lowercase hex) of the command the engine launched with. The reference is the configuration
// committed on origin/<base> (`git show`, local ref, no network), never the worktree: the script refuses when the base
// command hashes to anything else, and when the worktree command differs from the base command, so a pull request that
// edits `commands.test` or `regressionGuard.baselineCmd` cannot run a different command through the preflight; the change
// goes through a reviewed config change on the base branch.
//
// key `test`     -> commands.test of .claude/pipeline.config.json on origin/<base> (equal to the worktree one)
// key `baseline` -> regressionGuard.baselineCmd of the same file; WORKTREE and BASE_BRANCH are exported to it.
// The command runs with `bash -c`, cwd = the worktree, stdout and stderr inherited (unchanged), and its own
// exit code (a signal: `run-configured: command ended by signal <name>` on stderr, exit 1).
// Refusal (nothing runs): first stderr line `run-configured: refused: <reason>`, exit 125. Refused: any key other
// than test/baseline, any other flag (--cmd, -c, ...), an extra positional, a relative or missing worktree, an
// unreadable or invalid config (worktree or origin/<base>), a missing, non-string or blank command, a missing --base or one outside letters, digits and ._/-.
// Also refused: a branch head that is an ancestor of origin/<base> (already in the base, or equal to it).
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

// Parses a configuration text and returns { command } or { error }.
const commandOf = (text, key, label) => {
  let config
  try {
    config = JSON.parse(text)
  } catch (error) {
    return { error: `the ${label} configuration .claude/pipeline.config.json is unreadable or invalid` }
  }
  const [section, name] = KEYS[key]
  const command = config && config[section] ? config[section][name] : undefined
  if (typeof command !== 'string' || command.trim() === '') {
    return { error: `${section}.${name} is missing, not a string or blank in the ${label} configuration` }
  }
  return { command }
}

const readWorktreeConfig = (worktree) => {
  try {
    return fs.readFileSync(path.join(worktree, '.claude', 'pipeline.config.json'), 'utf8')
  } catch (error) {
    return ''
  }
}

// The reviewed reference: the configuration committed on origin/<base>, read from the local ref (no network).
const readBaseConfig = (worktree, base) => {
  const result = spawnSync('git', ['-C', worktree, 'show', `origin/${base}:.claude/pipeline.config.json`], { encoding: 'utf8' })
  if (result.error || result.status !== 0) return null
  return result.stdout
}

function main(argv) {
  const parsed = parseArguments(argv)
  if (parsed.error) return refuse(parsed.error)
  if (!Object.prototype.hasOwnProperty.call(KEYS, parsed.key || '')) return refuse('the key must be test or baseline')
  if (!parsed.worktree || !path.isAbsolute(parsed.worktree) || !fs.existsSync(parsed.worktree)) {
    return refuse('--worktree must be an existing absolute directory')
  }
  if (!parsed.base) return refuse('--base is required')
  for (const character of parsed.base) if (!BASE_CHARS.includes(character)) return refuse('--base holds a character outside letters, digits and ._/-')
  const environment = { ...process.env }
  if (parsed.key === 'baseline') {
    environment.WORKTREE = parsed.worktree
    environment.BASE_BRANCH = parsed.base
  }
  if (typeof parsed.expect !== 'string' || !/^[0-9a-f]{64}$/.test(parsed.expect)) return refuse('--expect must be the sha256 (64 lowercase hex) of the launch command')
  const baseText = readBaseConfig(parsed.worktree, parsed.base)
  if (baseText === null) return refuse(`.claude/pipeline.config.json on origin/${parsed.base} is unreadable: run git fetch origin ${parsed.base}`)
  const fromBase = commandOf(baseText, parsed.key, `origin/${parsed.base}`)
  if (fromBase.error) return refuse(fromBase.error)
  // A branch head already part of origin/<base> is no reviewed reference: a configuration pushed on the branch itself would guard itself.
  const ancestry = spawnSync('git', ['-C', parsed.worktree, 'merge-base', '--is-ancestor', 'HEAD', `origin/${parsed.base}`], { encoding: 'utf8' })
  if (ancestry.error || (ancestry.status !== 0 && ancestry.status !== 1)) return refuse(`HEAD could not be compared with origin/${parsed.base}`)
  if (ancestry.status === 0) {
    return refuse(`the branch head is an ancestor of origin/${parsed.base}: it is already part of the base, so that configuration is no reviewed reference for this pull request; check the baseBranch of the launch configuration`)
  }
  if (crypto.createHash('sha256').update(fromBase.command, 'utf8').digest('hex') !== parsed.expect) {
    return refuse(`the configured command differs from the one this run launched with (origin/${parsed.base} configuration)`)
  }
  const fromWorktree = commandOf(readWorktreeConfig(parsed.worktree), parsed.key, 'worktree')
  if (fromWorktree.error) return refuse(fromWorktree.error)
  if (fromWorktree.command !== fromBase.command) {
    return refuse(`the worktree configuration differs from origin/${parsed.base} (commands.test or regressionGuard.baselineCmd edited): change it on the base branch`)
  }
  const read = fromBase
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
