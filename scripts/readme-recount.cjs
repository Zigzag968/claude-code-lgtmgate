#!/usr/bin/env node
'use strict'
// readme-recount.cjs — rewrites the test counts README.md states from the suites' own counts (#677).
//   node scripts/readme-recount.cjs            writes README.md when a number differs
//   node scripts/readme-recount.cjs --check    exits 1 (prints `README.md would change`) when README.md differs, writes nothing
// Counts: the JSON map named by GUARDS_TEST_COUNTS when set (the seam of scripts/guards.cjs), else the suites themselves.
const fs = require('fs')
const path = require('path')
const { countAll, recountReadme } = require('./lib/count-tests.cjs')

const root = path.resolve(__dirname, '..')
const check = process.argv.slice(2).includes('--check')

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
