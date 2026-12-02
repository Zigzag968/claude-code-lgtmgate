#!/usr/bin/env node
// #753: the frozen acceptance list read, as a short script run by path (a read probe, like plan-digest.cjs).
//   node frozen-list.cjs read <issue>
// Lists the comments of the issue (`gh api repos/{owner}/{repo}/issues/<issue>/comments`, from the current directory's
// repository), keeps the ones whose FIRST line starts with `<!-- pipeline-frozen-list:issue-<issue> v=` (a mention of the marker
// later in a comment, or another issue's marker, is not a version), takes the fenced `json` block of the highest version and
// prints ONE compact JSON line: {"version":K,"items":[...]}. No version published prints nothing and exits 0. Any failure prints
// the single line FROZEN-LIST-ERROR. Never prints a path, never writes. The engine owns the shape check (latestFrozenList).
'use strict'
const { execFileSync } = require('child_process')

const DIGITS = '0123456789'
const isDigits = (text) => text !== '' && text.split('').every((c) => DIGITS.includes(c))

// The version number K of a first line `<prefix>K -->`, or null when the line is not a marker of this issue.
function versionOfFirstLine(line, prefix) {
  if (!line.startsWith(prefix)) return null
  const rest = line.slice(prefix.length)
  const end = rest.indexOf(' -->')
  if (end < 1 || rest.slice(end) !== ' -->') return null
  const digits = rest.slice(0, end)
  return isDigits(digits) ? Number(digits) : null
}

// The text of the first fenced json block of a body, or null.
function fencedJson(body) {
  const lines = body.split('\n').map((l) => (l.endsWith('\r') ? l.slice(0, -1) : l))
  const open = lines.findIndex((l) => l.trimEnd() === '```json')
  if (open < 0) return null
  const close = lines.findIndex((l, index) => index > open && l.trimEnd() === '```')
  return close < 0 ? null : lines.slice(open + 1, close).join('\n')
}

try {
  if (process.argv[2] !== 'read') throw new Error('usage')
  const issue = String(process.argv[3] ?? '')
  if (!isDigits(issue)) throw new Error('issue')
  const raw = execFileSync('gh', ['api', `repos/{owner}/{repo}/issues/${issue}/comments`, '--paginate', '--jq', '.[] | (.body // "") | @json'], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, stdio: ['ignore', 'pipe', 'ignore'] })
  const prefix = `<!-- pipeline-frozen-list:issue-${issue} v=`
  let best = null
  for (const row of raw.split('\n')) {
    if (row.trim() === '') continue
    const body = JSON.parse(row)
    if (typeof body !== 'string') throw new Error('body')
    const version = versionOfFirstLine(body.split('\n')[0].replace('\r', ''), prefix)
    if (version === null) continue
    const json = fencedJson(body)
    if (json === null) continue
    const parsed = JSON.parse(json)
    if (best === null || version > best.version) best = { version, items: parsed.items }
  }
  if (best !== null) console.log(JSON.stringify(best))
} catch (error) {
  console.log('FROZEN-LIST-ERROR')
}
