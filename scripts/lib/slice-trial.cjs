'use strict'

// Guard `slice-trial` (#898): this repository's rules file (.claude/rules/slice-trial.md) must ask whether a slice
// touches replay or a hook and require one real-environment trial as a normal acceptance box; the shipped Sam persona
// (agents/sam.md) must NOT carry the rule (a repo concern is never imposed on a consumer); and
// .claude/pipeline.config.json must deliver the rules file to Sam through `agentContext`.
//
// Output: one FAIL line per problem, else one PASS line. Returns the failure count.
// CLI: `node scripts/lib/slice-trial.cjs [--rule <path>] [--sam <path>]`; exit 0 ok, exit 3 on a failure (distinct from 1,
// so a missing module never reads as a guard refusal).
// Rule module of scripts/guards.cjs, which cannot grow (MAX_LINES).

const fs = require('fs')
const path = require('path')

const RULE_PHRASES = ['touches replay or a hook', 'real-environment trial', 'normal acceptance box']
const SAM_FORBIDDEN = ['touches replay or a hook', 'real-environment trial', 'REAL TRIAL RULE:']
const RULE_REL = '.claude/rules/slice-trial.md'

function read(file) {
  try { return fs.readFileSync(file, 'utf8') } catch { return null }
}

function run(root, out, options = {}) {
  const rulePath = options.rule || path.join(root, RULE_REL)
  const samPath = options.sam || path.join(root, 'agents/sam.md')
  const problems = []
  const rule = read(rulePath)
  if (rule === null) problems.push(`${rulePath} unreadable`)
  else for (const phrase of RULE_PHRASES) if (!rule.includes(phrase)) problems.push(`${rulePath} lacks "${phrase}"`)
  const sam = read(samPath)
  if (sam === null) problems.push(`${samPath} unreadable`)
  else for (const phrase of SAM_FORBIDDEN) if (sam.includes(phrase)) problems.push(`${samPath} carries "${phrase}"; the rule lives in ${RULE_REL}, never in the shipped persona`)
  const configPath = path.join(root, '.claude/pipeline.config.json')
  let listed = []
  try { listed = JSON.parse(fs.readFileSync(configPath, 'utf8')).agentContext.Sam } catch { listed = [] }
  if (!Array.isArray(listed) || !listed.includes(RULE_REL)) problems.push(`${configPath} agentContext.Sam does not list ${RULE_REL}; Sam would not receive the rule`)
  for (const problem of problems) out(`FAIL: slice-trial: ${problem} (#898)`)
  if (problems.length === 0) out('PASS: slice-trial: the repo rules file asks about replay or hook slices, reaches Sam through agentContext, and the shipped persona stays neutral')
  return problems.length
}

module.exports = { RULE_PHRASES, SAM_FORBIDDEN, run }

if (require.main === module) {
  const argumentOf = (name) => { const at = process.argv.indexOf(name); return at > -1 ? process.argv[at + 1] : undefined }
  const root = path.resolve(__dirname, '../..')
  process.exitCode = run(root, console.log, { rule: argumentOf('--rule'), sam: argumentOf('--sam') }) > 0 ? 3 : 0
}
