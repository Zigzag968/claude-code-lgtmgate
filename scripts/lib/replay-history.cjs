#!/usr/bin/env node
'use strict'
// #824: the replay records of a pull request (the machine line of a proof replay comment): the one reader of them, and what they say
// about a red replay. Stdlib only, string operations only.
//
//   node replay-history.cjs judge <pr> <comments.json> <login> <list.json> <results.json> <head> <hollow yes|no> <after-no-change yes|no> <sandbox yes|no>
//        a red ready replay before its record is posted, as tab separated lines: `wrong yes|no`, `twice yes|no`, `codes <box codes>`,
//        and `cause <text>` when wrong. A box is a wrong proof only outside a sandbox (docs/proof-replay.md, Ready replay).
//   node replay-history.cjs standing <pr> <comments.json> <login> <head>
//        one JSON line {verdict, current, list, boxes, proofWrong} when the latest trusted record was made outside a sandbox and is not
//        green, else nothing. `current` = it was made on <head>; `proofWrong` = trusted proof-wrong records made outside a sandbox.
// Box codes: `id:expected:first:final:old` per red box, comma separated, `-` for a code that does not exist.

const fs = require('fs')
const { parseConcatenated } = require('./list-check.cjs')

const RECORD_START = '<!-- pipeline-proof-replay '
const RECORD_END = ' -->'

// The fields of a comment whose first line is a record line of this pull request, else null.
function recordOf(comment, pr) {
  const first = String(comment.body ?? '').split('\n')[0].trim()
  if (!first.startsWith(RECORD_START) || !first.endsWith(RECORD_END)) return null
  const record = {}
  for (const field of first.slice(RECORD_START.length, -RECORD_END.length).split(' ')) {
    const at = field.indexOf('=')
    if (at > 0) record[field.slice(0, at)] = field.slice(at + 1)
  }
  return record.pr === pr && record.verdict !== undefined ? record : null
}

// Why a record comment is not trusted: [name, cause], or null.
function distrust(comment, login) {
  if (!comment.updated_at || comment.updated_at !== comment.created_at) return ['record-edited', `the record of ${comment.created_at} was edited after it was posted`]
  if (!login || comment.user?.login !== login) return ['record-account', `the record of ${comment.created_at} was not posted by the account that merges`]
  return null
}

// Every record of the pull request, oldest first; `ignored` says why one is not trusted, else null.
function recordsOf(comments, pr, login) {
  return comments
    .map((comment) => ({ comment, record: recordOf(comment, pr) }))
    .filter((entry) => entry.record !== null)
    .map(({ comment, record }) => ({ record, ignored: distrust(comment, login) }))
}

const trustedRecords = (comments, pr, login) => recordsOf(comments, pr, login).filter((entry) => !entry.ignored).map((entry) => entry.record)

// The red boxes of a replay; a fixture refusal runs no box and leaves no results: the red box is the fixture box.
const redIdsOf = (list, results) => results.red || list.items.filter((item) => item.fixture).map((item) => item.id)

function boxCodes(list, results) {
  return redIdsOf(list, results)
    .map((id) => {
      const item = list.items.find((entry) => entry.id === id) || {}
      const box = (results.boxes || {})[id] || {}
      return [id, item.expectedExit, box.first, box.code, box.old].map((value) => value ?? '-').join(':')
    })
    .join(',')
}

const isRedOutside = (record) => record.sandbox === 'no' && record.verdict !== 'green'
const isProofWrong = (record) => record.sandbox === 'no' && record.verdict === 'proof-wrong'

// The first of `ids` that one of these records also names red, else undefined.
function sharedRed(records, ids) {
  const named = new Set(records.flatMap((record) => String(record.red ?? '').split(',')))
  return ids.find((id) => named.has(String(id)))
}

// Why a red box is a wrong proof, or null.
function wrongCause(run) {
  const { list, results, head, records, hollow, afterNoChange } = run
  const ids = redIdsOf(list, results)
  if (hollow) {
    const item = list.items.find((entry) => ids.includes(entry.id) && entry.type === 'change' && (results.boxes || {})[entry.id]?.old === entry.expectedExit)
    return `change box ${item ? `ac:${item.id}` : 'of the list'} already passes on the old version`
  }
  const same = records.filter((record) => isRedOutside(record) && record.list === String(list.version))
  const other = sharedRed(same.filter((record) => record.sha !== head), ids)
  if (other !== undefined) return `box ac:${other} is red on two heads of list version ${list.version}`
  const again = afterNoChange ? sharedRed(same.filter((record) => record.sha === head), ids) : undefined
  return again === undefined ? null : `box ac:${again} is still red after a fix round that changed nothing (list version ${list.version})`
}

const readJson = (file) => JSON.parse(fs.readFileSync(file, 'utf8'))
const readComments = (file) => parseConcatenated(fs.readFileSync(file, 'utf8'))

function judgeCommandLine(parameters) {
  const [pr, commentsFile, login, listFile, resultsFile, head, hollow, afterNoChange, sandbox] = parameters
  const list = readJson(listFile)
  const results = fs.existsSync(resultsFile) ? readJson(resultsFile) : {}
  const records = trustedRecords(readComments(commentsFile), pr, login)
  const cause = sandbox === 'yes' ? null : wrongCause({ list, results, head, records, hollow: hollow === 'yes', afterNoChange: afterNoChange === 'yes' })
  const lines = [['wrong', cause ? 'yes' : 'no'], ['twice', cause && records.some(isProofWrong) ? 'yes' : 'no'], ['codes', boxCodes(list, results)]]
  if (cause) lines.push(['cause', cause])
  for (const line of lines) console.log(line.join('\t'))
  return 0
}

// A record posted before the codes field existed still names its red boxes.
const codesOf = (record) => record.codes ?? String(record.red ?? '').split(',').filter((id) => id !== 'none' && id !== '').map((id) => `${id}:-:-:-:-`).join(',')

function standingCommandLine(parameters) {
  const [pr, commentsFile, login, head] = parameters
  const records = trustedRecords(readComments(commentsFile), pr, login)
  const latest = records[records.length - 1]
  if (!latest || !isRedOutside(latest)) return 0
  console.log(JSON.stringify({ verdict: latest.verdict, current: latest.sha === head, list: Number(latest.list), boxes: codesOf(latest), proofWrong: records.filter(isProofWrong).length }))
  return 0
}

function main(argv) {
  const [command, ...parameters] = argv
  if (command === 'judge') return judgeCommandLine(parameters)
  if (command === 'standing') return standingCommandLine(parameters)
  console.error('usage: replay-history.cjs judge|standing ...')
  return 2
}

module.exports = { RECORD_START, RECORD_END, recordsOf, redIdsOf, boxCodes }

if (require.main === module) {
  try {
    process.exitCode = main(process.argv.slice(2))
  } catch (error) {
    console.error(`replay-history: ${error.message}`)
    process.exitCode = 2
  }
}
