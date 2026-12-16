'use strict'

// Guard `slice-trial` (#898): the Sam persona (agents/sam.md) must ask whether a slice touches replay or a hook and
// must carry the REAL TRIAL RULE (one real-environment trial in the first slice of the epic). The rule text is the
// only copy of the instruction: a removal fails here, naming the missing phrase.
//
// Output: one FAIL line per missing phrase, else one PASS line. Returns the failure count.
// CLI: `node scripts/lib/slice-trial.cjs [--file <path>]`; exit 0 ok, exit 3 when a phrase is missing (distinct from 1,
// so a missing module never reads as a guard refusal).
// Rule module of scripts/guards.cjs, which cannot grow (MAX_LINES).

const fs = require('fs')
const path = require('path')

const PHRASES = ['touches replay or a hook', 'REAL TRIAL RULE:', 'real-environment trial']

function run(root, out, file) {
  const target = file || path.join(root, 'agents/sam.md')
  let text
  try { text = fs.readFileSync(target, 'utf8') } catch { out(`FAIL: slice-trial: ${target} unreadable`); return 1 }
  const missing = PHRASES.filter((phrase) => !text.includes(phrase))
  for (const phrase of missing) out(`FAIL: slice-trial: ${target} lacks "${phrase}"; the Sam persona must ask whether a slice touches replay or a hook and require one real-environment trial in the first slice (#898)`)
  if (missing.length === 0) out('PASS: slice-trial: the Sam persona asks about replay or hook slices and carries the real trial rule')
  return missing.length
}

module.exports = { PHRASES, run }

if (require.main === module) {
  const at = process.argv.indexOf('--file')
  const root = path.resolve(__dirname, '../..')
  process.exitCode = run(root, console.log, at > -1 ? process.argv[at + 1] : null) > 0 ? 3 : 0
}
