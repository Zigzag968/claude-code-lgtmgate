#!/usr/bin/env node
// #753: the frozen acceptance list read, as a short script run by path (a read probe, like plan-digest.cjs).
//   node frozen-list.cjs read <issue>
// Lists the comments of the issue (`gh api repos/{owner}/{repo}/issues/<issue>/comments`, from the current directory's
// repository), keeps the ones whose FIRST line starts with `<!-- pipeline-frozen-list:issue-<issue> v=` (a mention of the marker
// later in a comment, or another issue's marker, is not a version), takes the fenced `json` block of the highest version and
// prints ONE compact JSON line: {"version":K,"items":[...]} (with "expectedBranchName" after the version when the published json carries a string one, #755). No version published prints nothing and exits 0. Any failure prints
// the single line FROZEN-LIST-ERROR. Never prints a path, never writes. Run as a module (`require`), it only exports versionOfFirstLine, fencedJson and pickLatest (the merge gate reads
// the full comment objects with it: scripts/lib/list-check.cjs). The engine owns the shape check (latestFrozenList).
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


// The latest published list among full comment objects ({ body, id?, created_at?, updated_at? }) of the issue: { version, items,
// expectedBranchName?, reasons?, diff?, id, created_at, updated_at, duplicate } or null; `duplicate` is true when two comments carry the highest version.
function pickLatest(comments, issue) {
  const prefix = `<!-- pipeline-frozen-list:issue-${issue} v=`
  let best = null
  for (const comment of comments) {
    const body = typeof comment.body === 'string' ? comment.body : ''
    const version = versionOfFirstLine(body.split('\n')[0].replace('\r', ''), prefix)
    if (version === null) continue
    const json = fencedJson(body)
    if (json === null) continue
    const parsed = JSON.parse(json)
    if (best !== null && version === best.version) { best.duplicate = true; continue }
    if (best === null || version > best.version) {
      best = { version, items: parsed.items, id: comment.id ?? null, 'created_at': comment.created_at ?? null, 'updated_at': comment.updated_at ?? null, duplicate: false }
      if (typeof parsed.expectedBranchName === 'string') best.expectedBranchName = parsed.expectedBranchName
      if (parsed.reasons !== undefined) best.reasons = parsed.reasons
      if (parsed.diff !== undefined) best.diff = parsed.diff
    }
  }
  return best
}

module.exports = { versionOfFirstLine, fencedJson, pickLatest }

if (require.main === module) {
  try {
    if (process.argv[2] !== 'read') throw new Error('usage')
    const issue = String(process.argv[3] ?? '')
    if (!isDigits(issue)) throw new Error('issue')
    const raw = execFileSync('gh', ['api', `repos/{owner}/{repo}/issues/${issue}/comments`, '--paginate', '--jq', '.[] | (.body // "") | @json'], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, stdio: ['ignore', 'pipe', 'ignore'] })
    const bodies = []
    for (const row of raw.split('\n')) {
      if (row.trim() === '') continue
      const body = JSON.parse(row)
      if (typeof body !== 'string') throw new Error('body')
      bodies.push({ body })
    }
    const best = pickLatest(bodies, issue)
    if (best !== null) {
      const out = { version: best.version }
      if (best.expectedBranchName !== undefined) out.expectedBranchName = best.expectedBranchName
      out.items = best.items
      console.log(JSON.stringify(out))
    }
  } catch (error) {
    console.log('FROZEN-LIST-ERROR')
  }
}
