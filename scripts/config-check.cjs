#!/usr/bin/env node
'use strict'

// Warns when a project's .claude/pipeline.config.json is out of date for this engine (#398).
// Single source of truth for "which keys are recommended, which are retired": the SessionStart hook and
// /lgtmgate:deliver step 1 both run this script and show its output unchanged.
// Also warns (#769, #770) about a rule file the engine refuses as agent context and about a commands.test that is not a command, and (#826) about an unset replayPrepare.
// Read-only, stdlib only, no network, no model call, ALWAYS exit 0 (a failure is a warn line, never a throw).
//
// Usage: node scripts/config-check.cjs <path to .claude/pipeline.config.json>
// Stdout: zero or more `warn: ...` lines, then the last line
//         [config-check] status=ok|warn retired=<n> missing=<n>

const fs = require('fs')
const path = require('path')
const { normalise, parseFrontmatter, checkContent } = require('./lib/agent-context-text.cjs')
const { ownsName } = require('./lib/agent-context-lanes.cjs')

// Keys the engine ignores today, with what replaces them.
const RETIRED = [{ key: 'conventionsRule', replacement: 'agentContext["*"]' }]

// Keys init writes and the README documents as the way to feed project conventions / refuse an old engine.
// `anyOf` : one present key is enough (both turn the same injection on). `gesture` states the effect on the run
// and what to do, so a consumer session never has to ask.
const INIT = 'run /lgtmgate:init and choose "complete" (an existing config is never overwritten)'
const RECOMMENDED = [
  { anyOf: ['agentContext', 'projectSpecifics'], label: 'agentContext or projectSpecifics', gesture: `the run starts but no project conventions reach the agents; fix before the run: add one of them to .claude/pipeline.config.json, or ${INIT}, then commit and push on the base branch` },
  { anyOf: ['minPluginVersion'], label: 'minPluginVersion', gesture: `no effect on the run: an older engine is not refused; to refuse one, add the key with the plugin version, or ${INIT}` }
]

function present(config, key) {
  const v = config[key]
  if (key === 'agentContext') return v !== null && typeof v === 'object' && !Array.isArray(v) && Object.keys(v).length > 0
  return typeof v === 'string' && v.trim() !== ''
}

function check(file) {
  let config
  try {
    config = JSON.parse(fs.readFileSync(file, 'utf8'))
    if (config === null || typeof config !== 'object' || Array.isArray(config)) throw new Error('not a JSON object')
  } catch (error) {
    return { lines: [`warn: ${file} is absent or not a readable JSON object (${error.message}); the run cannot read its settings; fix before the run: run /lgtmgate:init`], retired: 0, missing: 0 }
  }
  const lines = []
  let retired = 0
  let missing = 0
  for (const r of RETIRED) {
    if (Object.prototype.hasOwnProperty.call(config, r.key)) {
      retired++
      lines.push(`warn: retired key ${r.key} is ignored by the engine, so the rule file it names reaches no agent; fix before the run: replace it with ${r.replacement} (list the rule file there), then commit and push on the base branch`)
    }
  }
  for (const r of RECOMMENDED) {
    if (!r.anyOf.some((k) => present(config, k))) {
      missing++
      lines.push(`warn: recommended key missing: ${r.label}; ${r.gesture}`)
    }
  }
  const environmentLine = environmentFileLine(file, config)
  if (environmentLine) lines.push(environmentLine)
  const testLine = testCommandLine(config)
  if (testLine) lines.push(testLine)
  const prepareLine = replayPrepareLine(config)
  if (prepareLine) lines.push(prepareLine)
  lines.push(...ruleFileLines(file, config))
  return { lines, retired, missing }
}

// #467: preflight.envSymlink `required` (the engine default when the key is absent) with no .env in the repository
// ends the first run at the preflight, after planning and development. Only stats the file, never reads it.
// A config outside <root>/.claude/ has no known root: skipped. Any stat error but ENOENT counts as present.
function environmentFileAbsent(p) {
  try {
    fs.lstatSync(p)
    return false
  } catch (error) {
    return Boolean(error) && error.code === 'ENOENT'
  }
}

function environmentFileLine(file, config) {
  const effective = (config.preflight && config.preflight.envSymlink) || 'required'
  if (effective !== 'required') return null
  const directory = path.dirname(path.resolve(file))
  if (path.basename(file) !== 'pipeline.config.json' || path.basename(directory) !== '.claude') return null
  const root = path.dirname(directory)
  if (!environmentFileAbsent(path.join(root, '.env'))) return null
  try {
    const git = fs.readFileSync(path.join(root, '.git'), 'utf8').match(/^gitdir:\s*(.+)$/m)
    if (git && !environmentFileAbsent(path.join(path.resolve(root, git[1].trim()), '..', '..', '..', '.env'))) return null
  } catch (error) {
    // .git is a directory or unreadable: this is the main checkout
  }
  return 'warn: preflight.envSymlink is required but the repository has no .env file, so the first preflight stops the run after planning and development; fix before the run: set preflight.envSymlink to "ignore" in .claude/pipeline.config.json (or create the .env file at the repository root), then commit and push the config on the base branch with git'
}

// #770: a commands.test that is blank or starts with N/A cannot run, so check 3 of the preflight ends the run preflight-stuck.
// Absent or non-string values are left to the engine (run-configured.cjs readCommand). No other value is judged.
function testCommandLine(config) {
  const value = config.commands && config.commands.test
  if (typeof value !== 'string') return null
  const trimmed = value.trim()
  if (trimmed !== '' && !/^n\/a(?![\w/])/i.test(trimmed)) return null
  const shown = trimmed === '' ? 'empty' : JSON.stringify(value)
  return `warn: commands.test is not a command (${shown}), so check 3 of the preflight cannot run it and the run ends preflight-stuck; fix before the run: set commands.test to the command that runs your suite (for a repository with no suite, a command that exits 0 such as true) in .claude/pipeline.config.json, then commit and push on the base branch`
}

// #826: an absent or blank replayPrepare leaves the replay of the first linked pull request with nothing installed in its fresh clone.
// A line, never a refusal, and not a RECOMMENDED key: the missing counter does not move.
function replayPrepareLine(config) {
  if (typeof config.replayPrepare === 'string' && config.replayPrepare.trim() !== '') return null
  return 'warn: replayPrepare is not set, so the replay of the first linked pull request runs in a fresh clone with nothing installed and the merge is refused (replay-prepare) when every command box is red; fix before the run: set replayPrepare in .claude/pipeline.config.json to the command a fresh clone needs (true when it needs none), then commit and push on the base branch (replay settings are read from the base branch, so a pull request that adds the key does not apply it to its own merge)'
}

// #769: rule files the engine would refuse. Candidates: agentContext paths and, with projectSpecifics, shared.md and the role files.
const ROLE_NAMES = ['Mia', 'Sam', 'Nick', 'Morgan', 'Theo']
const RULE_FILE_CEILING = 1024 * 1024

function safeRulePath(candidate) {
  if (typeof candidate !== 'string' || !candidate.endsWith('.md') || path.isAbsolute(candidate)) return false
  return candidate.split('/').every((segment) => segment !== '' && segment !== '.' && segment !== '..')
}

function agentContextPaths(config) {
  const paths = []
  const context = config.agentContext
  if (context === null || typeof context !== 'object' || Array.isArray(context)) return paths
  for (const list of Object.values(context)) {
    if (Array.isArray(list)) paths.push(...list.filter(safeRulePath))
  }
  return paths
}

function specificsPaths(root, config) {
  const specifics = config.projectSpecifics
  if (typeof specifics !== 'string' || specifics.trim() === '') return []
  const folder = specifics.replace(/\/+$/, '')
  if (folder === '' || folder.split('/').some((segment) => segment === '' || segment === '.' || segment === '..') || path.isAbsolute(folder)) return []
  let names
  try {
    names = fs.readdirSync(path.join(root, folder), { withFileTypes: true }).filter((entry) => !entry.isDirectory()).map((entry) => entry.name)
  } catch (error) {
    return []
  }
  const owned = names.filter((name) => name === 'shared.md' || ROLE_NAMES.some((role) => ownsName(role.toLowerCase(), name)))
  return owned.map((name) => `${folder}/${name}`)
}

function refusalReasons(absolute) {
  try {
    const status = fs.lstatSync(absolute)
    if (!status.isFile() || status.size > RULE_FILE_CEILING) return []
    let text
    try {
      text = normalise(fs.readFileSync(absolute))
    } catch (error) {
      return ['invalid-utf8']
    }
    return checkContent(text).concat(parseFrontmatter(text).errors)
  } catch (error) {
    return []
  }
}

function ruleFileLines(file, config) {
  const directory = path.dirname(path.resolve(file))
  if (path.basename(file) !== 'pipeline.config.json' || path.basename(directory) !== '.claude') return []
  const root = path.dirname(directory)
  const candidates = new Set([...agentContextPaths(config), ...specificsPaths(root, config)])
  const lines = []
  for (const candidate of candidates) {
    const reasons = refusalReasons(path.join(root, candidate))
    if (reasons.length === 0) continue
    lines.push(`warn: rule file ${candidate} is refused as agent context (${reasons.join(', ')}), so its rules reach no agent; fix before the run: remove what the reason names from the file, or take it out of agentContext in .claude/pipeline.config.json, then commit and push on the base branch`)
  }
  return lines
}

function main() {
  let result
  try {
    const file = process.argv[2]
    result = file ? check(file) : { lines: ['warn: no config path given; fix before the run: node scripts/config-check.cjs <path to .claude/pipeline.config.json>'], retired: 0, missing: 0 }
  } catch (error) {
    result = { lines: [`warn: config check failed (${error && error.message})`], retired: 0, missing: 0 }
  }
  const status = result.lines.length ? 'warn' : 'ok'
  process.stdout.write(result.lines.concat(`[config-check] status=${status} retired=${result.retired} missing=${result.missing}`).join('\n') + '\n')
  process.exitCode = 0
}

main()
