#!/usr/bin/env node
'use strict'

// Candidate architecture-decision comment of the parent issue (#627). When the design-step gate stops a run, the engine runs
// this script (through the `lines` probe) to name, in the result reason, the parent's comment the owner may already have written.
//
// Usage: node design-decision.cjs <issue>
// The parent is `issues/<issue>/parent` (GitHub link), else the first body line `parent: #M` or `epic: #M`. A candidate is a
// comment of the parent whose first non-blank line, once leading `#`, `*`, `_` and spaces are stripped, starts (case-insensitive)
// with `decision` or `architecture decision`; the LATEST candidate wins.
// Stdout: ONE line, the `html_url` of that comment when it is a github.com issue-comment URL, otherwise nothing. Never a body, a
// title or a path. Exit 0 on every failure (fail open: no parent, no candidate, gh failing, bad JSON, timeout). Calls `gh` by name
// from PATH (the tests stub it), the repository is the current directory's. Writes no file. No GraphQL, no model.

const { execFileSync } = require('child_process')
const { isTrustedComment } = require('./frozen-list.cjs')

const TIMEOUT_MS = 8000
const LINK = /^https:\/\/github\.com\/[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+\/issues\/[0-9]+#issuecomment-[0-9]+$/

function gh(arguments_) {
  return execFileSync('gh', arguments_, { encoding: 'utf8', timeout: TIMEOUT_MS, maxBuffer: 64 * 1024 * 1024, stdio: ['ignore', 'pipe', 'ignore'] })
}

function digitsToNumber(text) {
  return text !== '' && text.length <= 9 && [...text].every((c) => c >= '0' && c <= '9') && Number(text) >= 1 ? Number(text) : null
}

// -> the parent number named by the first `parent: #M` / `epic: #M` line of a body, or null.
function parentOfBody(body) {
  if (typeof body !== 'string') return null
  for (const line of body.split('\n')) {
    const trimmed = line.trim()
    const lower = trimmed.toLowerCase()
    const key = ['parent:', 'epic:'].find((k) => lower.startsWith(k))
    if (!key) continue
    const token = trimmed.slice(key.length).trim().split(/[\s,;]+/)[0] || ''
    if (!token.startsWith('#')) continue
    const found = digitsToNumber(token.slice(1))
    if (found !== null) return found
  }
  return null
}

function parentNumber(issue) {
  try {
    const found = digitsToNumber(gh(['api', `repos/{owner}/{repo}/issues/${issue}/parent`, '--jq', '.number']).trim())
    if (found !== null) return found
  } catch (error) {
    // no GitHub parent: try the body
  }
  try {
    const body = JSON.parse(gh(['api', `repos/{owner}/{repo}/issues/${issue}`, '--jq', '(.body // "") | @json']))
    return parentOfBody(body)
  } catch (error) {
    return null
  }
}

function isCandidate(body) {
  if (typeof body !== 'string') return false
  const first = body.split('\n').find((line) => line.trim() !== '')
  if (first === undefined) return false
  let text = first.trim()
  while (text !== '' && '#*_ '.includes(text[0])) text = text.slice(1)
  text = text.toLowerCase()
  return text.startsWith('decision') || text.startsWith('architecture decision')
}

// -> the link of the latest candidate comment of the issue, or null.
function candidateLink(parent) {
  const raw = gh(['api', `repos/{owner}/{repo}/issues/${parent}/comments`, '--paginate', '--jq', '.[] | [.html_url, (.body // ""), .author_association] | @json'])
  let latest = null
  for (const row of raw.split('\n')) {
    if (row.trim() === '') continue
    const entry = JSON.parse(row)
    if (Array.isArray(entry) && typeof entry[0] === 'string' && isTrustedComment({ 'author_association': entry[2] }) && isCandidate(entry[1])) latest = entry[0]
  }
  return latest !== null && LINK.test(latest) ? latest : null
}

function main(list) {
  const issue = digitsToNumber(list[0] || '')
  if (issue === null) return 0
  try {
    const parent = parentNumber(issue)
    if (parent === null) return 0
    const link = candidateLink(parent)
    if (link !== null) process.stdout.write(`${link}\n`)
  } catch (error) {
    // fail open: print nothing
  }
  return 0
}

module.exports = { isCandidate, parentOfBody }

if (require.main === module) process.exitCode = main(process.argv.slice(2))
