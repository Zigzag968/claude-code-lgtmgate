#!/usr/bin/env node
'use strict'
// readme-recount.cjs — rewrites the test counts README.md states from the suites' own counts (#677).
//   node scripts/readme-recount.cjs            writes README.md when a number differs
//   node scripts/readme-recount.cjs --replay <before-file> <after-file>   exits 0 iff <after-file> is <before-file> recounted (writes nothing)
//   node scripts/readme-recount.cjs --check    exits 1 (prints `README.md would change`) when README.md differs, writes nothing
// Counts: the JSON map named by GUARDS_TEST_COUNTS when set (the seam of scripts/guards.cjs), else the suites themselves.
const fs = require('fs')
const path = require('path')
const { SUITES, countAll, recountReadme } = require('./lib/count-tests.cjs')

const root = path.resolve(__dirname, '..')
const argv = process.argv.slice(2)
const check = argv.includes('--check')

// --replay <before-file> <after-file>: exit 0 iff <after-file> is <before-file> with its test counts rewritten by recountReadme, the counts
// being the ones <after-file> states (#931: review_is_recount_commit). Writes nothing, runs no suite, reads no GUARDS_TEST_COUNTS.
if (argv[0] === '--replay') {
  try {
    const [beforeFile, afterFile] = argv.slice(1)
    const before = fs.readFileSync(beforeFile, 'utf8')
    const after = fs.readFileSync(afterFile, 'utf8')
    const counts = {}
    for (const suite of SUITES) {
      const found = new RegExp('`' + suite.label.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '` \\((\\d+)').exec(after)
      if (!found || !/^\d+$/.test(found[1])) throw new Error(`no count for ${suite.label}`)
      counts[suite.label] = Number(found[1])
    }
    if (recountReadme(before, counts) !== after) {
      console.log('FAIL: readme-recount --replay: README differs')
      process.exit(1)
    }
    process.exit(0)
  } catch (error) {
    console.log(`FAIL: readme-recount --replay: ${error.message}`)
    process.exit(1)
  }
}

try {
  const readmeFile = path.join(root, 'README.md')
  const readme = fs.readFileSync(readmeFile, 'utf8')
  if (!/(\d+) offline test cases across (\d+) suites/.test(readme)) {
    console.log('FAIL: README.md has no "<n> offline test cases across <k> suites" statement')
    process.exit(1)
  }
  const counts = process.env.GUARDS_TEST_COUNTS ? JSON.parse(fs.readFileSync(process.env.GUARDS_TEST_COUNTS, 'utf8')) : countAll(root).counts
  const next = recountReadme(readme, counts)
  if (next === readme) {
    console.log('[readme-recount] README.md already matches')
  } else if (check) {
    console.log('[readme-recount] README.md would change')
    process.exit(1)
  } else {
    fs.writeFileSync(readmeFile, next)
    console.log('[readme-recount] README.md updated')
  }
} catch (error) {
  console.log(`FAIL: readme-recount: ${error.message}`)
  process.exit(1)
}
