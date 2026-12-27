#!/usr/bin/env node
// #753: the frozen acceptance list read, as a short script run by path (a read probe, like plan-digest.cjs).
//   node frozen-list.cjs read <issue> [k|-] [round]   (#976: `-` = the header; round 1 = pages of 1000 characters, 0 = 3000)
// Lists the comments of the issue (`gh api repos/{owner}/{repo}/issues/<issue>/comments`, from the current directory's
// repository), keeps the ones whose FIRST line starts with `<!-- pipeline-frozen-list:issue-<issue> v=` (a mention of the marker
// later in a comment, or another issue's marker, is not a version), takes the fenced `json` block of the highest version and
// prints ONE compact JSON line (#804: above 3000 code points, a pages header `{"pages":P,"digest":...}` instead, then `read <issue> <k>` prints page k, encoded by the engine): {"version":K,"items":[...]} (with "expectedBranchName" after the version when the published json carries a string one, #755). No version published prints nothing and exits 0, except (#725) when the issue body states acceptance criteria: then ONE line `{"criteria":[<head>,...]}` (the engine's `issueCriteriaOf` of the issue body; a body that cannot be read prints nothing). Any failure prints
// the single line FROZEN-LIST-ERROR. Never prints a path, `read` never writes. Run as a module (`require`), it only exports versionOfFirstLine, fencedJson, pickLatest, fileFingerprint (#804), printPaged (#990) and isTrustedComment (the merge gate reads
// the full comment objects with it: scripts/lib/list-check.cjs). The engine owns the shape check (latestFrozenList).
//
// #798: the publication, so no list body travels on a command line (op `frozen-list` of scripts/runtime/pr-write.sh):
//   node frozen-list.cjs render <issue> <version> <out> <branch> [repo] [fixtureDir] [digest]
//        writes to <out> the comment body of that version, rendered by the engine's own marked regions from
//        .pipeline/plans/issue-<issue>-items.json ({acceptanceItems, listChangeReasons}) and -sam.md of the current directory,
//        compared with the highest published version below <version>. Prints nothing; any failure exits non-zero.
//        A non-empty [fixtureDir] (#809) appends the engine's fixture box (the engine decides the scope, the digest check guards);
//        an empty [repo] is the current directory's repository.
//        [digest] (#881) is the engine's: when the file as read does not give it, the file with every literal `\uXXXX` sequence read
//        as its character is written instead, only if that body gives it.
//   node frozen-list.cjs digest <file>        sha256 of the text, every CR removed and the end trimmed
//   node frozen-list.cjs verify <issue> <version> <digest> [repo]
//        `ok` | `mismatch` | `error`: the published comment of that version against <digest> (same digest rule).
// #1024: the pre-review list sync, so no list text travels on a command line (op `body-splice` of scripts/runtime/pr-write.sh):
//   node frozen-list.cjs block <issue> <digest> <out> [repo] [fixtureDir]
//        writes to <out> the checklist block of the latest PUBLISHED list, rendered by the engine (renderChecklist), with the
//        fixture box when [fixtureDir] is non-empty, only when its digest is <digest> (exit 3 otherwise, nothing written).
//        Prints nothing; any other failure exits 1.
'use strict'
const { execFileSync } = require('child_process')
const fs = require('fs')
const path = require('path')
const crypto = require('crypto')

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


// The comments the engine reads as data: those of an account tied to the repository (REST `author_association`, `authorAssociation`
// in `gh ... --json comments`; same set as scripts/lib/review-check.sh). Any other comment, or one without the field, is not read.
const TRUSTED_ASSOCIATIONS = ['OWNER', 'MEMBER', 'COLLABORATOR']
const isTrustedComment = (comment) => TRUSTED_ASSOCIATIONS.includes(comment.author_association ?? comment.authorAssociation)

// The latest published list among full comment objects ({ body, id?, created_at?, updated_at? }) of the issue: { version, items,
// expectedBranchName?, reasons?, diff?, id, created_at, updated_at, duplicate } or null; `duplicate` is true when two comments carry the highest version.
function pickLatest(comments, issue) {
  const prefix = `<!-- pipeline-frozen-list:issue-${issue} v=`
  let best = null
  for (const comment of comments.filter(isTrustedComment)) {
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


// The trusted comments of the issue ({ body, author_association } objects), of the current directory's repository unless `repository` is given.
function fetchBodies(issue, repository) {
  const route = `repos/${repository || '{owner}/{repo}'}/issues/${issue}/comments`
  const raw = execFileSync('gh', ['api', route, '--paginate', '--jq', '.[] | {body: (.body // ""), author_association} | @json'], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, stdio: ['ignore', 'pipe', 'ignore'] })
  const bodies = []
  for (const row of raw.split('\n')) {
    if (row.trim() === '') continue
    const comment = JSON.parse(row)
    if (typeof comment?.body !== 'string') throw new Error('body')
    bodies.push(comment)
  }
  return bodies.filter(isTrustedComment)
}

// #725: the body of the issue itself, or '' when it cannot be read (the criteria row is then simply not printed).
function fetchIssueBody(issue) {
  try {
    const raw = execFileSync('gh', ['api', `repos/{owner}/{repo}/issues/${issue}`, '--jq', '.body // "" | @json'], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, stdio: ['ignore', 'pipe', 'ignore'] })
    const body = JSON.parse(raw.trim())
    return typeof body === 'string' ? body : ''
  } catch (error) {
    return ''
  }
}

const versionOf = (body, issue) => versionOfFirstLine(body.split('\n')[0].split('\r').join(''), `<!-- pipeline-frozen-list:issue-${issue} v=`)

const digestOf = (text) => crypto.createHash('sha256').update(text.split('\r').join('').trimEnd(), 'utf8').digest('hex')

// The engine's rules, loaded from its marked regions (nothing copied), as scripts/lib/list-check.cjs does.
function loadEngine() {
  const source = fs.readFileSync(path.join(__dirname, '..', 'workflows', 'deliver-pipeline.js'), 'utf8')
  const region = (name) => {
    const from = source.indexOf(`// --- ${name}:start ---`)
    const to = source.indexOf(`// --- ${name}:end ---`)
    if (from < 0 || to < from) throw new Error(`region ${name}`)
    return source.slice(from, to)
  }
  return new Function(`${region('acceptanceItems')}\n${region('frozenList')}\nreturn { numberItems, withContract, bindCommands, withR2Item, fixtureItemText, renderChecklist, diffFrozenList, renderFrozenList, latestFrozenList, unescapedItemsData, frozenListPageChars, frozenListPageEncode, frozenListPageDecode, frozenFileFingerprint, issueCriteriaOf }`)()
}

// The comment body of one version, from the files Sam wrote and the latest version published below it.
function renderVersion(issue, version, branch, repository, fixtureDirectory, digest) {
  const engine = loadEngine()
  const base = path.join('.pipeline', 'plans', `issue-${issue}`)
  const data = JSON.parse(fs.readFileSync(`${base}-items.json`, 'utf8'))
  const plan = fs.readFileSync(`${base}-sam.md`, 'utf8')
  const below = fetchBodies(issue, repository).filter((comment) => {
    const published = versionOf(comment.body, issue)
    return published !== null && published < Number(version)
  })
  const best = pickLatest(below, issue)
  let previous = null
  if (best !== null) {
    previous = engine.latestFrozenList([JSON.stringify({ version: best.version, expectedBranchName: best.expectedBranchName, items: best.items })]).list
    if (previous === null) throw new Error('previous')
  }
  const bodyOf = (read) => {
    const entries = read.acceptanceItems
    if (!Array.isArray(entries) || entries.length === 0) throw new Error('items')
    const own = engine.bindCommands(engine.withContract(engine.numberItems(entries), entries), entries, plan)
    const items = fixtureDirectory ? engine.withR2Item(own, engine.fixtureItemText(fixtureDirectory, issue)) : own
    const diff = engine.diffFrozenList(previous, items, read.listChangeReasons)
    return engine.renderFrozenList({ issue, version, items, reasons: read.listChangeReasons, diff, expectedBranchName: branch })
  }
  const asRead = bodyOf(data)
  if (!digest || digestOf(asRead) === digest) return asRead
  const decoded = bodyOf(engine.unescapedItemsData(data))
  return digestOf(decoded) === digest ? decoded : asRead
}

// #1024: the checklist block of the latest published list, or null when its digest is not the engine's.
function renderBlock(issue, digest, repository, fixtureDirectory) {
  const engine = loadEngine()
  const best = pickLatest(fetchBodies(issue, repository), issue)
  if (best === null) throw new Error('unpublished')
  const list = engine.latestFrozenList([JSON.stringify({ version: best.version, items: best.items })]).list
  if (list === null) throw new Error('list')
  const items = fixtureDirectory ? engine.withR2Item(list.items, engine.fixtureItemText(fixtureDirectory, issue)) : list.items
  const text = engine.renderChecklist(items)
  return digestOf(text) === digest ? text : null
}

// #804: a line within one page is printed as it is; above it, `read <issue>` prints the pages header and `read <issue> <k>` page k.
function readLatest(issue, page, round) {
  const best = pickLatest(fetchBodies(issue), issue)
  if (best === null) {
    if (page !== undefined) return
    const criteria = loadEngine().issueCriteriaOf(fetchIssueBody(issue))
    if (criteria.length > 0) console.log(JSON.stringify({ criteria }))
    return
  }
  const out = { version: best.version }
  if (best.expectedBranchName !== undefined) out.expectedBranchName = best.expectedBranchName
  out.items = best.items
  printPaged(JSON.stringify(out), page, round)
}

// #804: a line within one page is printed as it is; above it `page` undefined prints the pages header, `page` k the encoded page k.
// #990: shared with templates/pr-files.cjs (the changed paths of a pull request travel the same way).
function printPaged(line, page, round) {
  const engine = loadEngine()
  const chars = Array.from(line)
  const size = engine.frozenListPageChars(round)
  if (page === undefined && chars.length <= size) { console.log(line); return }
  const pages = Math.ceil(chars.length / size)
  if (page === undefined) { console.log(JSON.stringify({ pages, digest: crypto.createHash('sha256').update(line, 'utf8').digest('hex') })); return }
  if (page < 1 || page > pages) throw new Error('page')
  console.log(engine.frozenListPageEncode(chars.slice((page - 1) * size, page * size).join('')))
}

// #804: the third line of plan-digest.cjs: `FILE-ITEMS <digest> <decodedDigest> <boxes> <reasons>` of .pipeline/plans/issue-<issue>-items.json
// (current directory), or `FILE-ITEMS -` when it is missing or holds no acceptanceItems. The fingerprint is the engine's own.
function fileFingerprint(issue) {
  const hash = (text) => crypto.createHash('sha256').update(text, 'utf8').digest('hex')
  const data = JSON.parse(fs.readFileSync(path.join('.pipeline', 'plans', `issue-${issue}-items.json`), 'utf8'))
  if (!data || !Array.isArray(data.acceptanceItems) || data.acceptanceItems.length === 0) return 'FILE-ITEMS -'
  const engine = loadEngine()
  const read = engine.frozenFileFingerprint(data, hash)
  const decoded = engine.frozenFileFingerprint(engine.unescapedItemsData(data), hash)
  return `FILE-ITEMS ${read.digest} ${decoded.digest} ${read.boxes.join(',')} ${read.reasons}`
}

module.exports = { versionOfFirstLine, fencedJson, pickLatest, fileFingerprint, printPaged, isTrustedComment }

function main([command, ...parameters]) {
  if (command === 'digest') {
    console.log(digestOf(fs.readFileSync(parameters[0], 'utf8')))
    return
  }
  const issue = String(parameters[0] ?? '')
  if (!isDigits(issue)) throw new Error('issue')
  if (command === 'read') {
    const page = parameters[1]
    const round = parameters[2]
    if (page !== undefined && page !== '-' && !isDigits(String(page))) throw new Error('page')
    if (round !== undefined && round !== '0' && round !== '1') throw new Error('round')
    readLatest(issue, page === undefined || page === '-' ? undefined : Number(page), round === undefined ? 0 : Number(round))
    return
  }
  if (command === 'block') {
    const [, digest, out, repository, fixtureDirectory] = parameters
    if (!digest || !out) throw new Error('usage')
    const text = renderBlock(issue, digest, repository, fixtureDirectory)
    if (text === null) { process.exitCode = 3; return }
    fs.mkdirSync(path.dirname(out), { recursive: true })
    fs.writeFileSync(out, text)
    return
  }
  const version = String(parameters[1] ?? '')
  if (!isDigits(version)) throw new Error('version')
  if (command === 'render') {
    const [, , out, branch, repository, fixtureDirectory, digest] = parameters
    if (!out || !branch) throw new Error('usage')
    const body = renderVersion(issue, version, branch, repository, fixtureDirectory, digest)
    fs.mkdirSync(path.dirname(out), { recursive: true })
    fs.writeFileSync(out, body)
    return
  }
  if (command === 'verify') {
    const [, , digest, repository] = parameters
    const found = fetchBodies(issue, repository).find((comment) => versionOf(comment.body, issue) === Number(version))
    console.log(found && digestOf(found.body) === digest ? 'ok' : 'mismatch')
    return
  }
  throw new Error('usage')
}

if (require.main === module) {
  const argv = process.argv.slice(2)
  try {
    main(argv)
  } catch (error) {
    // `read` and `verify` answer on stdout; `render`, `block` and `digest` only by their exit code (never a path)
    if (argv[0] === 'render' || argv[0] === 'block' || argv[0] === 'digest') process.exitCode = 1
    else console.log(argv[0] === 'verify' ? 'error' : 'FROZEN-LIST-ERROR')
  }
}
