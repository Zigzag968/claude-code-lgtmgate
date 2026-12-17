'use strict'

// downgrade-check.cjs <page> <repo root>: prints one problem per line, nothing when the page is conforming (#725).
// Run by tests/scripts/test-downgrade-list.sh, which registers this file as its counter-test subject.
const fs = require('fs')
const path = require('path')
const [, , page, root] = process.argv
const wanted = ['711', '591', '714', '609', '686', '703']
const rows = fs.readFileSync(page, 'utf8').split('\n').filter((l) => l.startsWith('| #'))
const found = []
for (const row of rows) {
  const cells = row.split('|').slice(1, -1).map((c) => c.trim())
  const number = cells[0].slice(1)
  found.push(number)
  if (cells.length !== 4) { console.log(`#${number}: ${cells.length} cells, 4 wanted`); continue }
  if (cells[1] === '') console.log(`#${number}: no original wording`)
  const reference = cells[3]
  const isIssue = reference.startsWith('#') && reference.length > 1 && [...reference.slice(1)].every((c) => '0123456789'.includes(c))
  const file = reference.startsWith('`') && reference.endsWith('`') ? reference.slice(1, -1) : null
  if (isIssue) continue
  if (file === null || !fs.existsSync(path.join(root, file))) console.log(`#${number}: reference "${reference}" is neither an existing path in backticks nor #<number>`)
}
for (const n of wanted) if (!found.includes(n)) console.log(`#${n}: missing`)
if (found.length !== wanted.length) console.log(`${found.length} rows, ${wanted.length} wanted`)
