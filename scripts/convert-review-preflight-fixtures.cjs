#!/usr/bin/env node
'use strict'
// Converts the recorded fixtures of the removed review-preflight agent call (#613) to the probe that replaced it.
//
//   node scripts/convert-review-preflight-fixtures.cjs [--fp <engine>] [<fixtures dir>]   convert in place (default dir: fixtures)
//   node scripts/convert-review-preflight-fixtures.cjs --check [<fixtures dir>]             exit 0 when no fixture answers the old label
//
// Before: the engine asked an agent `preflight-<issue>-<pr>-<n>` and a fixture answered `{pass, issues, failedChecks, testCommandRun}`.
// After: the engine runs `preflight.sh review` through the preflight probe, label `probe-<issue>-preflight-review-<pr>-r<n>`, and a fixture
// answers `{line, verify}` as for any probe. The PROBE line is built by the real `probeLine` of scripts/runtime/probe-run.cjs from the review
// JSON the old answer maps to; its `cmd=` digest is settled by replaying the fixture until the engine asks for nothing more (as
// scripts/lib/rehash-fixtures.cjs does), a multi-run fixture run by run with `carry` applied.
//
// The rules, printed in the report, apply to every fixture alike (never a hand edit):
//   R1 calls          `preflight-I-PR-N` -> `probe-I-preflight-review-PR-rN` (a single answer or an array of answers)
//   R2 answer         pass, issues, failedChecks kept; check3 = not-run (first issue `check-3-not-run:`), red (pass false and an issue
//                     names check 3), else pass; `testCommandRun` dropped (nothing types that line any more)
//   R3 expect         callLabels and callLabelsAbsent entries follow R1; a promptIncludes / promptExcludes / promptOrder entry whose label
//                     was the removed preflight prompt is dropped (its checks live in tests/scripts/test-review-preflight.sh)
//   R4 expect.logsInclude  the log line of the no-Nick shortcut follows the engine's new wording
//   R5 expect.trace  the probe of the review preflight adds `probe:preflight:haiku` per attempt: it is inserted into the expected
//                     trace where the replayed trace holds it (every other entry must match as recorded, otherwise the fixture is listed)
//   R6 calls the new path never consumes (a Nick fix and its second review after a no-Nick prefix) are not touched: a fixture entry
//                     the run does not ask for is harmless, and the report lists it
// A fixture whose replay ends with another status or reason than its old expect is listed and NOT written; the script then exits 1.
// Idempotent: a converted fixture holds no old label and is left alone. Last stdout line: `[convert-review-preflight] status=ok|fail ...`.

const fs = require('fs')
const path = require('path')
const crypto = require('crypto')
const { digestAnswer, syncLineDigest } = require('./lib/line-digest.cjs')
const { stripExports, buildPipelineRunner, replayFixture, commandOfPrompt, firstCommandHash, setCommandHash } = require('./run-offline.cjs')
const { probeLine } = require('./runtime/probe-run.cjs')

const OLD_LABEL = /^preflight-(\d+)-(\d+)-(\d+)$/
const MAX_PASSES = 8
const sha256 = (text) => crypto.createHash('sha256').update(text, 'utf8').digest('hex')
const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value)
const clone = (value) => (value === null || typeof value !== 'object' ? value : JSON.parse(JSON.stringify(value)))
// R4: the old log text (a prefix) -> the new one
const LOG_RULES = [['Preflight check 3 did not run (session guard refusal)', 'Preflight check 3 did not judge the suite']]

const newLabel = (label) => {
  const match = OLD_LABEL.exec(label)
  return match ? `probe-${match[1]}-preflight-review-${match[2]}-r${match[3]}` : label
}
const mapPrefix = (prefix) => {
  const match = /^preflight-(\d+)-(\d+)-(\d+)$/.exec(prefix)
  return match ? newLabel(prefix) : prefix
}

function reviewAnswer(old) {
  const issues = Array.isArray(old.issues) ? old.issues : []
  const notRun = issues.some((issue) => String(issue).startsWith('check-3-not-run:'))
  const check3 = notRun ? 'not-run' : old.pass === false && issues.some((issue) => /check[ -]3/.test(String(issue))) ? 'red' : 'pass'
  const failedChecks = Array.isArray(old.failedChecks)
    ? old.failedChecks.filter((entry) => isObject(entry) && ['name', 'step', 'logTail'].every((key) => typeof entry[key] === 'string'))
    : []
  return { mode: 'review', checkFailed: false, pass: old.pass === true, issues, failedChecks, check3 }
}

function entryFor(old) {
  const stdout = JSON.stringify(reviewAnswer(old)) + '\n'
  const line = probeLine('preflight', { stdout, exit: 0, cmd: 'review' })
  return { line, verify: digestAnswer(line) }
}

function listJson(directory) {
  return fs.readdirSync(directory, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name)).flatMap((entry) => {
    const full = path.join(directory, entry.name)
    return entry.isDirectory() ? listJson(full) : entry.name.endsWith('.json') ? [full] : []
  })
}

// R1/R2: converts the calls of one unit (a fixture or one run); returns the new labels it created
function convertCalls(calls, report) {
  const created = []
  for (const label of Object.keys(calls)) {
    if (!OLD_LABEL.test(label)) continue
    const value = calls[label]
    const replacement = Array.isArray(value) ? value.map(entryFor) : entryFor(value)
    const entries = Object.entries(calls).map(([key, entry]) => (key === label ? [newLabel(label), replacement] : [key, entry]))
    for (const key of Object.keys(calls)) delete calls[key]
    for (const [key, entry] of entries) calls[key] = entry
    created.push(newLabel(label))
    report.push(`R1/R2 ${label} -> ${newLabel(label)}`)
  }
  return created
}

function convertExpect(expect, report) {
  if (!isObject(expect)) return
  if (Array.isArray(expect.callLabels)) expect.callLabels = expect.callLabels.map((label) => { const next = newLabel(label); if (next !== label) report.push(`R3 callLabels ${label} -> ${next}`); return next })
  if (Array.isArray(expect.callLabelsAbsent)) expect.callLabelsAbsent = expect.callLabelsAbsent.map((label) => mapPrefix(label))
  for (const key of ['promptIncludes', 'promptExcludes', 'promptOrder']) {
    if (expect[key] === undefined) continue
    const entries = Array.isArray(expect[key]) ? expect[key] : [expect[key]]
    const kept = entries.filter((entry) => !(isObject(entry) && OLD_LABEL.test(String(entry.label))))
    if (kept.length !== entries.length) report.push(`R3 ${key}: dropped ${entries.length - kept.length} entr${entries.length - kept.length === 1 ? 'y' : 'ies'} of the removed preflight prompt (labels ${entries.filter((entry) => isObject(entry) && OLD_LABEL.test(String(entry.label))).map((entry) => entry.label).join(', ')})`)
    if (kept.length === 0) delete expect[key]
    else expect[key] = Array.isArray(expect[key]) ? kept : kept[0]
  }
  if (Array.isArray(expect.logsInclude)) {
    expect.logsInclude = expect.logsInclude.map((text) => {
      const rule = LOG_RULES.find(([old]) => String(text).includes(old))
      if (!rule) return text
      report.push(`R4 logsInclude "${text}" -> "${String(text).split(rule[0]).join(rule[1])}"`)
      return String(text).split(rule[0]).join(rule[1])
    })
  }
}

// Replays the working copy with the engine, rewriting the digests of the converted keys until none changes.
async function settle(label, arguments_, calls, keys, run) {
  for (let pass = 0; pass < MAX_PASSES; pass++) {
    const replay = await replayFixture({ name: label, args: arguments_, calls }, run, { prompts: true })
    let changed = false
    const counts = new Map()
    for (const call of replay.calls) {
      if (!keys.includes(call.label)) continue
      const occurrence = counts.get(call.label) || 0
      counts.set(call.label, occurrence + 1)
      const entry = Array.isArray(calls[call.label]) ? calls[call.label][occurrence] : calls[call.label]
      const command = commandOfPrompt(call.prompt)
      if (!isObject(entry) || command === null) continue
      const want = sha256(command)
      const current = firstCommandHash(entry.line)
      if (current === null || current === want) continue
      entry.line = setCommandHash(entry.line, want)
      syncLineDigest(entry)
      changed = true
    }
    if (!changed) return replay
  }
  throw new Error(`${label}: the digests do not settle in ${MAX_PASSES} passes`)
}

// Serialises like the recorded file: \u escapes only when the original used them, the same final newline.
function serialise(fixture, original) {
  let text = JSON.stringify(fixture, null, 2)
  if (/\\u[0-9a-fA-F]{4}/.test(original)) text = text.replace(/[\u0080-\uffff]/g, (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, '0')}`)
  return original.endsWith('\n') ? text + '\n' : text
}

// R5: inserts the probe entries of the review preflight into expect.trace, at the places the replayed trace holds them.
function fixTrace(expect, result, report) {
  if (!isObject(expect) || !Array.isArray(expect.trace) || !result || !Array.isArray(result.trace)) return
  const wanted = expect.trace
  const merged = []
  let at = 0
  let inserted = 0
  for (const entry of result.trace) {
    if (at >= wanted.length) break
    if (entry === wanted[at]) { merged.push(entry); at++ }
    else if (entry === 'probe:preflight:haiku') { merged.push(entry); inserted++ }
    else return
  }
  if (inserted === 0 || at < wanted.length) return
  expect.trace = merged
  report.push(`R5 expect.trace: inserted ${inserted} x probe:preflight:haiku`)
}

async function convertFile(file, run, summary) {
  const original = fs.readFileSync(file, 'utf8')
  if (!/"preflight-\d+-\d+-\d+"/.test(original)) return false
  const fixture = JSON.parse(original)
  const units = Array.isArray(fixture.runs) ? fixture.runs : [fixture]
  const report = []
  const problems = []
  let previous = null
  units.forEach((unit, index) => {
    if (isObject(unit.calls)) unit.keys = convertCalls(unit.calls, report)
    convertExpect(unit.expect, report)
  })
  for (let index = 0; index < units.length; index++) {
    const unit = units[index]
    const label = units.length > 1 ? `${path.basename(file, '.json')}#${index + 1}` : path.basename(file, '.json')
    const arguments_ = clone(unit.args || {})
    if (isObject(unit.carry) && previous) for (const [name, field] of Object.entries(unit.carry)) if (previous[field] !== undefined) arguments_[name] = clone(previous[field])
    const replay = await settle(label, arguments_, unit.calls, unit.keys || [], run)
    delete unit.keys
    fixTrace(unit.expect, replay.result, report)
    previous = replay.result
    const expected = unit.expect || {}
    const got = replay.result || {}
    if (typeof expected.throws === 'string') {
      if (!replay.error || !String(replay.error.message).includes(expected.throws)) problems.push(`${label}: expected a throw containing "${expected.throws}"`)
    } else if (replay.error) problems.push(`${label}: the replay threw ${replay.error.message}`)
    else {
      if (typeof expected.status === 'string' && got.status !== expected.status) problems.push(`${label}: status ${expected.status} became ${got.status}`)
      if (expected.reason !== undefined && got.reason !== expected.reason) problems.push(`${label}: reason ${expected.reason} became ${got.reason}`)
      for (const m of replay.missing) problems.push(`${label}: unanswered call ${m}`)
    }
  }
  summary.files.push({ file, report, problems })
  if (problems.length === 0) fs.writeFileSync(file, serialise(fixture, original))
  return true
}

async function main() {
  const argv = process.argv.slice(2)
  const checkOnly = argv.includes('--check')
  const fpAt = argv.indexOf('--fp')
  const fp = fpAt >= 0 ? argv[fpAt + 1] : path.join(__dirname, '..', 'workflows', 'deliver-pipeline.js')
  const rest = argv.filter((value, index) => !value.startsWith('--') && !(fpAt >= 0 && index === fpAt + 1))
  const directory = path.resolve(rest[0] || path.join(__dirname, '..', 'fixtures'))
  const files = listJson(directory)
  if (checkOnly) {
    const old = files.filter((file) => /"preflight-\d+-\d+-\d+"/.test(fs.readFileSync(file, 'utf8')))
    for (const file of old) process.stdout.write(`old label: ${path.relative(process.cwd(), file)}\n`)
    process.stdout.write(`[convert-review-preflight] status=${old.length === 0 ? 'ok' : 'fail'} old=${old.length}\n`)
    process.exitCode = old.length === 0 ? 0 : 1
    return
  }
  const run = buildPipelineRunner(stripExports(fs.readFileSync(path.resolve(fp), 'utf8')))
  const summary = { files: [] }
  for (const file of files) await convertFile(file, run, summary)
  let failed = 0
  for (const { file, report, problems } of summary.files) {
    process.stdout.write(`${problems.length ? 'NOT WRITTEN' : 'converted'}: ${path.relative(process.cwd(), file)}\n`)
    for (const line of report) process.stdout.write(`  ${line}\n`)
    for (const problem of problems) { failed++; process.stdout.write(`  PROBLEM ${problem}\n`) }
  }
  process.stdout.write(`[convert-review-preflight] status=${failed === 0 ? 'ok' : 'fail'} files=${summary.files.length} problems=${failed}\n`)
  process.exitCode = failed === 0 ? 0 : 1
}

if (require.main === module) main().catch((error) => { process.stderr.write(`[convert-review-preflight] ${error && error.message ? error.message : error}\n`); process.exitCode = 1 })
