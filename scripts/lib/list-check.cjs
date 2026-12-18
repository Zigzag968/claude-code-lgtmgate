#!/usr/bin/env node
// #755: the merge-time reading of the frozen acceptance list, one entry point for scripts/lib/list-gates.sh (the merge script) and
// hooks/block-merge-unchecked.sh (the merge hook). Stdlib only; reads no network and no git, only the files named on the command line.
//
// The rules are the engine's, never a copy: this file extracts the marked regions `acceptanceItems` and `frozenList` of
// workflows/deliver-pipeline.js (found at <this dir>/../../workflows/deliver-pipeline.js) and runs them through `new Function`, exactly
// as templates/test-deliver-pipeline.js does, then calls planContractIssues (the refusals of the plan check, P-01) and diffFrozenList.
// The comment reader is templates/frozen-list.cjs (pickLatest). The fence rule of the acceptance block stays in
// scripts/lib/acceptance-check.sh: the block text arrives already extracted.
//
//   node list-check.cjs link <head-branch> <branch-prefix> [<issue>:<comments-file> ...]
//        -> `linked <N>` | `unlinked` (rc 0). Rule (P-20): the head branch is exactly `<prefix>issue-<N>` (N: digits, no leading zero);
//        else a candidate issue M (a `<M>:<file>` argument, its comments as `gh api .../comments --paginate` printed them) links when
//        the latest frozen list of M records `expectedBranchName` equal to the head branch; else unlinked.
//   node list-check.cjs refs < body     -> the candidate issue numbers of the body header (`Closes|Fixes|Resolves|Refs|see #N`), one per line
//   node list-check.cjs gates < block   -> the ids of the unticked human-gate boxes of an acceptance block, one per line; rc 1 when any
//   node list-check.cjs verify <issue> <comments-file> <lgtm-created-at> <block-file> <r2scope-json> [gates-open|hollow-only]
//        (`gates-open`, #822: the human-gate ticks are not checked; `hollow-only`, #1001: the human-gate ticks and the LGTM date are
//        not checked, since no LGTM exists before the first review; published, unedited, unique and conforming are still checked)
//        -> rc 0: the list of the issue is published, unedited, not newer than the LGTM, conforming, and its human gates are ticked in
//        the block with the same id and text; rc 1: one refusal per stdout line; rc 2: this tool could not run.
//   node list-check.cjs list <issue> <comments-file> <r2scope-json> <rendered-out>
//        -> one JSON line { version, items (the engine's fixture box flagged `fixture`), reasons, diff } and the rendered checklist lines
//        written to <rendered-out>, for the proof replay (#756)
//   node list-check.cjs stray <list-json-file> < body     (the list as `list` printed it)
//        -> rc 0: every id box line of the PR body (what the block rewrite replaces) is one of the list's lines, same id, tag and text,
//        each list line matched once; rc 1: one line naming the first box that is not; rc 2: this tool could not run (#756).
'use strict'
const fs = require('fs')
const path = require('path')
const { pickLatest } = require('../../templates/frozen-list.cjs')

const DIGITS = '0123456789'
const isDigits = (text) => text !== '' && [...text].every((c) => DIGITS.includes(c))

// The engine's rules, loaded from its marked regions (nothing copied).
function loadEngine() {
  const source = fs.readFileSync(path.join(__dirname, '..', '..', 'workflows', 'deliver-pipeline.js'), 'utf8')
  const region = (name) => {
    const from = source.indexOf(`// --- ${name}:start ---`)
    const to = source.indexOf(`// --- ${name}:end ---`)
    if (from < 0 || to < from) throw new Error(`region ${name} not found in workflows/deliver-pipeline.js`)
    return source.slice(from, to)
  }
  return new Function(`${region('acceptanceItems')}\n${region('frozenList')}\nreturn { planContractIssues, r2ItemTextFor, parseChecklist, diffFrozenList, renderChecklist }`)()
}

// `gh api ... --paginate` prints one JSON array per page, concatenated: the comment objects of all pages.
function parseConcatenated(raw) {
  const out = []
  let start = 0
  while (start < raw.length) {
    if (' \t\r\n'.includes(raw[start])) { start += 1; continue }
    if (raw[start] !== '[' && raw[start] !== '{') throw new Error('not JSON')
    let depth = 0
    let inString = false
    let end = start
    for (; end < raw.length; end += 1) {
      const char = raw[end]
      if (inString) {
        if (char === '\\') end += 1
        else if (char === '"') inString = false
      } else if (char === '"') inString = true
      else if (char === '[' || char === '{') depth += 1
      else if (char === ']' || char === '}') { depth -= 1; if (depth === 0) break }
    }
    if (depth !== 0) throw new Error('truncated JSON')
    const value = JSON.parse(raw.slice(start, end + 1))
    if (Array.isArray(value)) out.push(...value)
    else out.push(value)
    start = end + 1
  }
  return out
}

// P-20: the issue a pull request is linked to, or null. `candidates` = [{ issue, list }] with the latest list of each candidate issue.
// An empty prefix (a repository with no pipeline configuration) links no branch by name; the recorded branch still links.
function link(head, prefix, candidates) {
  const own = `${prefix}issue-`
  if (prefix !== '' && head.startsWith(own)) {
    const digits = head.slice(own.length)
    if (isDigits(digits) && digits[0] !== '0') return Number(digits)
  }
  for (const candidate of candidates) {
    if (candidate.list && typeof candidate.list.expectedBranchName === 'string' && candidate.list.expectedBranchName === head) return candidate.issue
  }
  return null
}

function leadingDigits(text) {
  let end = 0
  while (end < text.length && DIGITS.includes(text[end])) end += 1
  return text.slice(0, end)
}

// The candidate issues of a PR body: `Closes|Fixes|Resolves #N` (and the other tenses), `Refs #N` and `see #N`, in the lines before the
// first `## `, outside fences and inline code. The keyword may open a parenthesis or end with `:`; a comma list after it is followed.
function headerReferences(body) {
  const keywords = ['close', 'closes', 'closed', 'fix', 'fixes', 'fixed', 'resolve', 'resolves', 'resolved', 'refs', 'see']
  const seen = []
  let fenced = false
  for (const raw of body.split('\n')) {
    const line = raw.endsWith('\r') ? raw.slice(0, -1) : raw
    if (!fenced && line.startsWith('## ')) break
    const t = line.trimStart()
    if (t.startsWith('```') || t.startsWith('~~~')) { fenced = !fenced; continue }
    if (fenced) continue
    const words = line.split('`').filter((_, index) => index % 2 === 0).join(' ').split(' ').filter((w) => w !== '')
    words.forEach((word, index) => {
      let key = word.startsWith('(') ? word.slice(1) : word
      if (key.endsWith(':')) key = key.slice(0, -1)
      if (!keywords.includes(key.toLowerCase())) return
      for (let at = index + 1; at < words.length; at += 1) {
        const digits = words[at].startsWith('#') ? leadingDigits(words[at].slice(1)) : ''
        if (digits === '') break
        if (!seen.includes(digits)) seen.push(digits)
        if (!words[at].endsWith(',')) break
      }
    })
  }
  return seen
}

// The boxes of an acceptance block: [{ id, text, humanGate, ticked }], read with the engine's parseChecklist (id comment, visible id, tag).
function bodyBoxes(engine, block) {
  const boxes = []
  for (const raw of block.split('\n')) {
    const t = raw.trimStart()
    const open = t.startsWith('- [ ]')
    const done = t.startsWith('- [x]') || t.startsWith('- [X]')
    if (!open && !done) continue
    const one = engine.parseChecklist(t)
    if (one.length === 1) boxes.push({ ...one[0], ticked: done })
  }
  return boxes
}

// P-12/P-17: the human-gate boxes of the list that the body does NOT show ticked with the same id AND the same text.
function humanGateCarry(list, boxes) {
  return list.items
    .filter((item) => item.humanGate === true)
    .filter((item) => !boxes.some((box) => box.humanGate && box.ticked && box.id === item.id && box.text.trim() === String(item.text).trim()))
    .map((item) => item.id)
}

function unticked(engine, block) {
  return bodyBoxes(engine, block).filter((box) => box.humanGate && !box.ticked).map((box) => box.id)
}

// The index of the engine's fixture box in the list (the last box, command-less, with the exact R2 text), -1 when there is none.
function fixtureIndex(engine, items, issue, r2Scope) {
  let fixtureText = null
  try { fixtureText = r2Scope && Array.isArray(r2Scope.paths) ? engine.r2ItemTextFor(r2Scope, r2Scope.issueType, issue, r2Scope.paths) : null } catch (error) { fixtureText = null }
  const last = items.length - 1
  return fixtureText !== null && last >= 0 && !items[last].command && String(items[last].text).trim() === fixtureText ? last : -1
}

// The latest list of `issue` as the proof replay reads it, or null when none is published.
function replayList(engine, issue, comments, r2Scope) {
  const picked = pickLatest(comments, issue)
  if (picked === null || !Array.isArray(picked.items)) return null
  const fixture = fixtureIndex(engine, picked.items, issue, r2Scope)
  const items = picked.items.map((item, index) => ({ ...item, fixture: index === fixture }))
  return { version: picked.version, items, reasons: picked.reasons ?? [], diff: picked.diff ?? {} }
}

// The first id box line of `body` that is not a line of the list (a multiset match), as a refusal text; null when there is none.
function strayBoxes(engine, items, body) {
  // required here: the merge list suite runs a copy of this file without scripts/runtime/
  const { idBoxLines } = require('../runtime/pr-body-splice.cjs')
  const rendered = `<!-- acceptance:start -->\n${engine.renderChecklist(items.items)}\n<!-- acceptance:end -->\n`
  const left = (idBoxLines(rendered) ?? '').split('\n')
  for (const line of (idBoxLines(body) ?? '').split('\n').filter((one) => one !== '')) {
    const at = left.indexOf(line)
    if (at < 0) return `body box ac:${leadingDigits(line.slice(line.indexOf('ac:') + 3).trimStart())} is not in the frozen list v${items.version}; publish the list again`
    left.splice(at, 1)
  }
  return null
}

// The refusals (strings) of a pull request linked to `issue`; [] when the list holds.
function verify(engine, issue, comments, lgtmCreatedAt, block, r2Scope, gatesOpen = false, hollowOnly = false) {
  const picked = pickLatest(comments, issue)
  if (picked === null) return [`issue #${issue} has no published frozen acceptance list`]
  if (picked.duplicate) return [`issue #${issue} has two frozen-list comments at the highest version (${picked.version}); the latest list cannot be told`]
  const refusals = []
  if (!picked.created_at || !picked.updated_at || picked.updated_at !== picked.created_at) refusals.push(`the frozen list (version ${picked.version}) of issue #${issue} was edited after its publication (updated_at differs from created_at)`)
  if (!picked.created_at || (!hollowOnly && (!lgtmCreatedAt || picked.created_at > lgtmCreatedAt))) refusals.push(`the frozen list (version ${picked.version}) of issue #${issue} is newer than the last LGTM (list ${picked.created_at}, LGTM ${lgtmCreatedAt || 'unknown'})`)
  if (!Array.isArray(picked.items) || picked.items.length === 0) { refusals.push(`the frozen list (version ${picked.version}) of issue #${issue} holds no box`); return refusals }
  const fixture = fixtureIndex(engine, picked.items, issue, r2Scope)
  const entries = picked.items.map((item, index) => (index === fixture ? { ...item, humanGate: true } : item))
  for (const defect of engine.planContractIssues(entries, [], r2Scope && Array.isArray(r2Scope.paths) ? r2Scope.paths : [])) refusals.push(`the frozen list of issue #${issue} is not conforming, ${defect}`)
  const carried = gatesOpen || hollowOnly ? [] : humanGateCarry(picked, bodyBoxes(engine, block))
  for (const id of carried) refusals.push(`human gate ac:${id} is not ticked in the PR body with the id and text of the frozen list`)
  return refusals
}

function readComments(file) {
  return parseConcatenated(fs.readFileSync(file, 'utf8'))
}

function main(argv) {
  const [command, ...parameters] = argv
  if (command === 'refs') {
    process.stdout.write(headerReferences(fs.readFileSync(0, 'utf8')).map((n) => `${n}\n`).join(''))
    return 0
  }
  const engine = loadEngine()
  if (command === 'stray') {
    const stray = strayBoxes(engine, JSON.parse(fs.readFileSync(parameters[0], 'utf8')), fs.readFileSync(0, 'utf8'))
    if (stray === null) return 0
    console.log(stray)
    return 1
  }
  if (command === 'gates') {
    const ids = unticked(engine, fs.readFileSync(0, 'utf8'))
    process.stdout.write(ids.map((id) => `${id}\n`).join(''))
    return ids.length > 0 ? 1 : 0
  }
  if (command === 'link') {
    const [head, prefix, ...specs] = parameters
    const candidates = specs.map((spec) => {
      const at = spec.indexOf(':')
      const issue = Number(spec.slice(0, at))
      return { issue, list: pickLatest(readComments(spec.slice(at + 1)), String(issue)) }
    })
    const linked = link(head, prefix, candidates)
    console.log(linked === null ? 'unlinked' : `linked ${linked}`)
    return 0
  }
  if (command === 'verify') {
    const [issue, commentsFile, lgtmCreatedAt, blockFile, r2, gatesOpen] = parameters
    const refusals = verify(engine, Number(issue), readComments(commentsFile), lgtmCreatedAt, fs.readFileSync(blockFile, 'utf8'), r2 ? JSON.parse(r2) : null, gatesOpen === 'gates-open', gatesOpen === 'hollow-only')
    process.stdout.write(refusals.map((r) => `${r}\n`).join(''))
    return refusals.length > 0 ? 1 : 0
  }
  if (command === 'list') {
    const [issue, commentsFile, r2, renderedFile] = parameters
    const list = replayList(engine, Number(issue), readComments(commentsFile), r2 ? JSON.parse(r2) : null)
    if (list === null) return 2
    fs.writeFileSync(renderedFile, `${engine.renderChecklist(list.items)}\n`)
    console.log(JSON.stringify(list))
    return 0
  }
  console.error('usage: list-check.cjs link|refs|gates|verify|list|stray ...')
  return 2
}

module.exports = { loadEngine, parseConcatenated, link, headerReferences, bodyBoxes, humanGateCarry, verify, replayList, strayBoxes }

if (require.main === module) {
  try {
    process.exitCode = main(process.argv.slice(2))
  } catch (error) {
    console.error(`list-check: ${error.message}`)
    process.exitCode = 2
  }
}
