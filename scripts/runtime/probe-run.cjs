#!/usr/bin/env node
'use strict'

// probe-run: the single gate to the world for engine probes (E2.2, #80).
//
// A script EXECUTES the command and keeps the RAW output on disk; an LLM (agents/probe.md) only
// copies ONE line; a hook (hooks/PostToolUse-probe-attest.sh) attests that the line came out of this
// script. Parsing lives here, as pure functions replayed against fixtures/probes/*.raw.
//
// Usage:
//   node probe-run.cjs --label L --round N --out /abs/dir --parser NAME [--model M] --cmd '<shell cmd>'
//
// Record: <out>/<label>-r<round>.json = { label, cmd, exit, stdout, stderr, ts, model, truncated }.
// Reuse rule: an existing record is reused (command NOT re-run) ONLY for an identical, successful
// replay (record.cmd === --cmd AND record.exit === 0). A different --cmd, or a stored failure
// (exit != 0), is rebuilt and overwritten: a Lead who fixes the cause and relaunches on the same
// worktree must never get the old failed record back.
// --no-reuse (#83): never reuse a stored record, always re-execute and overwrite. For probes of LIVE
// state (preflight reads: git-dir writable, plan-stale list, open sub-issues, branchPrefix; pr-state reads
// (#84): head sha, body digest, mergeability, commit count, review comments, open issues) where a
// stored exit-0 record from an earlier launch would be a stale read. Default behaviour is unchanged.
// --expect-cmd <sha256 hex> (#212): the digest of the command the caller composed. The command is copied by a
// model, so before it runs the script hashes the --cmd it was typed; a different digest means the copy is not the
// composed command and NOTHING is executed: the record gets exit -1 and stderr `expect-cmd-mismatch`, and the PROBE
// line is printed as usual. Its cmd= is the digest of `refused:` + the typed text, which can never equal the digest the
// caller wanted, so the engine names a refused write `cmd-mismatch` and retries it, and a refused read (exit -1, empty-output digest)
// `command-not-run` (#478); the typed text stays in the record.
// The digest is compared in lowercase; a malformed one (not 64 hex characters) is a REFUSAL, not a usage error. A write
// parser (WRITE_PARSERS) with no --expect-cmd at all is refused the same way: a dropped flag never gives an unchecked write.
// Exec mode only (with --verify: usage).
// --call <token> (#848, #874): the id of ONE probe call of a gated write, given by the engine (a digest of label, round
// and expected command digest; the same on the retry of that call, another for another probe). Exec with --call and
// --no-reuse runs as usual, stores `call` in the record, then retires every OTHER record of this out directory that
// carries the same call (an earlier launch's record of the same probe, whatever its label). Exec with --call and no
// --no-reuse is REPLAY-ONLY: it prints the stored record only when that record holds this call and this command, else
// it prints a refusal line (exit -1), writes NOTHING (the stored record stays) and runs NOTHING, so a record of another
// call is never reprinted and a gated write never runs twice (#932). Limit: the call id is the same call id across launches
// for the same label, round and command, and a mis-copied label or round targets another file and leaves the earlier
// record in place. --verify with --call accepts only a record that holds this call (else reason=no-record).
// Without --call every path above is unchanged and records keep their keys.
// --cmd-b64 <token> (#338): the same command as --cmd, delivered as the standard base64 of its UTF-8 bytes (one bare
// token, nothing to quote), so a model copying the invocation has no nested single quotes to drop. It replaces --cmd
// (both together: usage) and REQUIRES --expect-cmd (without it: usage): the script decodes the token, then the record,
// the digest gate and the cmd= hash all use the decoded command exactly as with --cmd. A token altered in the copy
// decodes to another text, fails the digest and runs nothing. Exec mode only (with --verify: usage).
// The executed command sees LGTMGATE_TEMPLATES (#546): the plugin `templates` directory of this script, so a command
// never has to carry a plugin path the model would copy.
// Output (exactly one line, exit 0 whenever it is printed):
//   PROBE name=<parser> exit=<cmd exit> sha=<sha256 of record.stdout> cmd=<sha256 of the executed --cmd> json=<compact JSON>
// Exit 2 + usage on stderr for an invalid invocation. No network, nothing read outside --out.
//
// Verify mode (#82): node probe-run.cjs --verify --label L --round N --out /abs/dir --parser NAME
//   --attest /abs/probe-attest.jsonl
// Does NOT re-run the command. Prints ONE line (exit 0):
//   VERIFY ok linesha=<sha256 of the PROBE line>     the record exists and the attestation file
//                                                    holds an entry equal to that recomputed line,
//                                                    attested for the SAME label and round (#83).
//   #699: the line itself is NOT repeated (a model copying ~890 characters twice lost a byte in 6 of 10 probes):
//   the engine compares this digest to the sha256 of the PROBE line the agent copied. The former form
//   `VERIFY ok line=<PROBE line>` is no longer printed; the engine still parses it (stored fixtures and records).
//   Binding to the agent (#83): when the matching entries carry an agent_id, the MOST RECENT entry
//   (file order) for this label/round must equal the recomputed line AND have ts >= the record's ts
//   (floored to the second: the hook stamps whole seconds), i.e. it was written after this call's own
//   execution. Bound: this call's attestation is the latest one and postdates the record, so an
//   attestation left by an earlier run/agent cannot satisfy it. NOT bound: WHICH agent wrote it (any
//   lgtmgate:probe agent_id passes; ids are not given to the engine), nor entries without agent_id
//   (legacy files: any equal entry counts). Failure reason: stale-attestation.
//   VERIFY fail reason=no-record|no-attestation|sha-mismatch
// The engine has no filesystem, so this is how it learns the copied PROBE line is the one the
// script printed (hooks/PostToolUse-probe-attest.sh wrote the attestation).

const fs = require('fs')
const path = require('path')
const crypto = require('crypto')
const { spawnSync } = require('child_process')

const MAX_BYTES = 65536
const TOKEN = /^[A-Za-z0-9._-]+$/
const USAGE =
  "usage: node probe-run.cjs --label L --round N --out /abs/dir --parser NAME [--model M] [--no-reuse] [--call TOKEN] [--expect-cmd SHA256 (required by write parsers)] --cmd '<shell cmd>' | --expect-cmd SHA256 --cmd-b64 TOKEN\n" +
  '       node probe-run.cjs --verify --label L --round N --out /abs/dir --parser NAME [--call TOKEN] --attest /abs/file.jsonl\n'

// #239: the cause of a failed `gh` read, as scripts/runtime/gh-read-class.sh names it. A closed set: a script prints a class,
// never the stderr text, and a parser keeps one only when it is in the set.
const READ_CLASSES = ['tls', 'auth', 'rate-limit', 'not-found', 'other']
const readClass = (x) => (typeof x === 'string' && READ_CLASSES.includes(x) ? x : null)

// ---- pure PARSERS: (stdout, stderr, exit) -> JSON-able value ----------------------------------
const PARSERS = {
  lines(stdout) {
    const ls = String(stdout).split('\n')
    if (ls.length && ls[ls.length - 1] === '') ls.pop()
    return { lines: ls }
  },
  'git-status-porcelain'(stdout) {
    const entries = String(stdout).split('\n').filter((l) => l.length >= 3)
      .map((l) => ({ xy: l.slice(0, 2), path: l.slice(3) }))
    return { clean: entries.length === 0, entries }
  },
  'git-rev-list-count'(stdout) {
    const t = String(stdout).trim()
    return /^\d+$/.test(t) ? { count: Number(t) } : { error: 'bad-count' }
  },
  'gh-pr-view-json'(stdout) {
    try {
      const v = JSON.parse(String(stdout))
      return v !== null && typeof v === 'object' && !Array.isArray(v) ? v : { error: 'bad-json' }
    } catch (_) {
      return { error: 'bad-json' }
    }
  },
  // provision-worktree.sh output (#82). Independent of exit: the call site merges stderr (2>&1).
  // No PROVISION-VERSION line = v1; 1 and 2 are accepted, anything else is an error.
  provision(stdout) {
    const text = String(stdout)
    const vm = text.match(/^PROVISION-VERSION:(\S*)$/m)
    const version = vm ? vm[1] : '1'
    if (version !== '1' && version !== '2') return { error: 'unknown-version' }
    const linked = [...text.matchAll(/^LINKED\s+(\S+)\s+->/gm)].map((m) => m[1])
    const missing = [...text.matchAll(/^MISSING-SRC\s+(\S+)/gm)].map((m) => m[1])
    const skipped = /^PROVISION-SKIPPED-NO-SCRIPT/m.test(text)
    return { version: Number(version), linked, missing, skipped }
  },
  // Last PROVISION-FRESHNESS:<ffwd|fresh|stale>:<behind>[:<own>] line (#40).
  'provision-freshness'(stdout) {
    const ls = String(stdout).split('\n').map((l) => l.trim()).reverse()
    for (const l of ls) {
      const m = l.match(/^PROVISION-FRESHNESS:(ffwd|fresh|stale):(\d+)(?::(\d+))?$/)
      if (m) return { state: m[1], behind: Number(m[2]), own: m[3] === undefined ? null : Number(m[3]) }
    }
    return { error: 'bad-freshness' }
  },
  // preflight.sh output (E2.4, #83): ONE JSON object, mode dev|branch|already-done|review. Fields that could not be read are
  // null; a malformed field is normalised to null, never trusted. No regex.
  preflight(stdout) {
    let v
    try { v = JSON.parse(String(stdout)) } catch (_) { return { error: 'bad-json' } }
    if (v === null || typeof v !== 'object' || Array.isArray(v)) return { error: 'bad-json' }
    const stringArray = (x) => (Array.isArray(x) && x.every((index) => typeof index === 'string') ? x : null)
    const string_ = (x) => (typeof x === 'string' && x.length > 0 ? x : null)
    if (v.mode === 'dev') {
      // #307: the layout verdict of the planned paths, kept only when well formed.
      const ly = v.layout
      const layout = ly !== null && typeof ly === 'object' && !Array.isArray(ly) && (ly.verdict === 'CONFORMING' || ly.verdict === 'NOT_CONFORMING') && stringArray(ly.issues)
        ? { verdict: ly.verdict, issues: ly.issues }
        : null
      return {
        mode: 'dev',
        planStale: stringArray(v.planStale),
        openSubIssues: stringArray(v.openSubIssues),
        gitDir: string_(v.gitDir),
        writable: typeof v.writable === 'boolean' ? v.writable : null,
        layout,
        // #643: the captured touch stderr, only with writable:false, bounded, no key when absent.
        ...(v.writable === false && string_(v.writeError) ? { writeError: v.writeError.slice(0, 300) } : {}),
      }
    }
    if (v.mode === 'branch') {
      // #239: `readFailed` (the named cause of a failed PR read) only from the closed set, no key when absent.
      // #824: `replay` (the standing red replay record of the PR) only when every field is well formed.
      const r = v.replay
      const replay = r !== null && typeof r === 'object' && (r.verdict === 'red' || r.verdict === 'proof-wrong') && typeof r.current === 'boolean' &&
        Number.isInteger(r.list) && Number.isInteger(r.proofWrong) && typeof r.boxes === 'string' && r.boxes.split('').every((c) => '0123456789-:,'.includes(c))
        ? { verdict: r.verdict, current: r.current, list: r.list, boxes: r.boxes, proofWrong: r.proofWrong }
        : null
      return { mode: 'branch', headRef: string_(v.headRef), branchPrefix: typeof v.branchPrefix === 'string' ? v.branchPrefix : null, ...(readClass(v.readFailed) ? { readFailed: v.readFailed } : {}), ...(replay ? { replay } : {}) }
    }
    if (v.mode === 'already-done') {
      // #585: the already-done guard's reads. A tool failure keeps only its named class; every malformed
      // field normalises to the NON-accepting value (false, null, empty), never to one acceptAlreadyDone accepts.
      if (v.checkFailed === true) return { mode: 'already-done', checkFailed: true, ...(readClass(v.error) ? { error: v.error } : {}) }
      return {
        mode: 'already-done',
        isAlreadyDone: v.isAlreadyDone === true,
        isIssueClosed: v.isIssueClosed === true,
        issueState: string_(v.issueState),
        issueCreatedAt: string_(v.issueCreatedAt),
        isMerged: v.isMerged === true,
        mergedAt: typeof v.mergedAt === 'string' ? v.mergedAt : '',
        mergedPr: Number.isInteger(v.mergedPr) && v.mergedPr >= 1 ? v.mergedPr : null,
        mergedHeadRef: typeof v.mergedHeadRef === 'string' ? v.mergedHeadRef : '',
        mergedPrClosesIssue: v.mergedPrClosesIssue === true,
        checkFailed: false,
      }
    }
    if (v.mode === 'review') {
      // #613: the review preflight (checks 1-5 before Morgan). A tool failure keeps only its named class. A malformed `pass`
      // is false (non-accepting), never true; malformed failedChecks entries are dropped; check3 outside the closed set is null.
      if (v.checkFailed === true) return { mode: 'review', checkFailed: true, ...(readClass(v.error) ? { error: v.error } : {}) }
      const failedChecks = Array.isArray(v.failedChecks)
        ? v.failedChecks
          .filter((entry) => entry !== null && typeof entry === 'object' && typeof entry.name === 'string' && typeof entry.step === 'string' && typeof entry.logTail === 'string')
          .map((entry) => ({ name: entry.name, step: entry.step, logTail: entry.logTail }))
        : []
      return {
        mode: 'review',
        checkFailed: false,
        pass: v.pass === true,
        issues: stringArray(v.issues) ?? [],
        failedChecks,
        check3: ['pass', 'red', 'pre-existing', 'not-run', 'timeout', 'tls-deps', 'skipped'].includes(v.check3) ? v.check3 : null,
        check3Seconds: Number.isInteger(v.check3Seconds) && v.check3Seconds >= 0 ? v.check3Seconds : null,
      }
    }
    return { error: 'bad-mode' }
  },
  // pr-state.sh output (E2.5, #84): ONE JSON object. Fields that could not be read are null; a malformed
  // field is normalised to null, never trusted (one malformed openIssues entry nulls the whole list). No regex.
  'pr-state'(stdout) {
    let v
    try { v = JSON.parse(String(stdout)) } catch (_) { return { error: 'bad-json' } }
    if (v === null || typeof v !== 'object' || Array.isArray(v)) return { error: 'bad-json' }
    const string_ = (x) => (typeof x === 'string' && x.length > 0 ? x : null)
    const stringArray = (x) => (Array.isArray(x) && x.every((index) => typeof index === 'string') ? x : null)
    const hex16 = (x) => typeof x === 'string' && x.length === 16 && x.split('').every((c) => '0123456789abcdef'.includes(c))
    // #965: the latest review marker's sha as pr-state.sh read it: 'none' or 40 lowercase hex, anything else null.
    const marker = (x) => (x === 'none' || (typeof x === 'string' && x.length === 40 && x.split('').every((c) => '0123456789abcdef'.includes(c))) ? x : null)
    const idArray = (x) => (Array.isArray(x) && x.every((index) => Number.isInteger(index) && index >= 1) ? x : null)
    const issues = (x) => {
      if (!Array.isArray(x)) return null
      const out = []
      for (const index of x) {
        if (index === null || typeof index !== 'object' || !Number.isInteger(index.number) || typeof index.createdAt !== 'string') return null
        out.push({ number: index.number, createdAt: index.createdAt, url: string_(index.url) })
      }
      return out
    }
    const ciChecksMap = (x) => {
      if (x === null || typeof x !== 'object' || Array.isArray(x)) return null
      const out = {}
      for (const k of Object.keys(x)) {
        if (k === '__proto__' || k === 'constructor') continue
        if (x[k] === 'green' || x[k] === 'failing' || x[k] === 'pending') out[k] = x[k]
      }
      return out
    }
    return {
      now: string_(v.now),
      headRefName: string_(v.headRefName),
      headRefOid: string_(v.headRefOid),
      bodyDigest: string_(v.bodyDigest),
      acceptanceChecked: idArray(v.acceptanceChecked),
      decisionLog: stringArray(v.decisionLog),
      mergeable: string_(v.mergeable),
      mergeStateStatus: string_(v.mergeStateStatus),
      lastCommitDate: string_(v.lastCommitDate),
      commitCount: Number.isInteger(v.commitCount) && v.commitCount >= 0 ? v.commitCount : null,
      // #184: the CI state of the PR head as pr-state.sh derived it; anything else (absent, unknown) is null.
      ciState: ['green', 'failing', 'pending', 'none'].includes(v.ciState) ? v.ciState : null,
      // #184: the same classification per check name, {"<name>": green|failing|pending}; kept only as a plain object, and
      // only the entries whose value is in that set (a dropped entry reads as an absent check: pending for the engine);
      // a non-object or an absent field -> null; a __proto__ / constructor key is dropped, never copied.
      ciChecks: ciChecksMap(v.ciChecks),
      reviewCommentIds: stringArray(v.reviewCommentIds),
      openIssues: issues(v.openIssues),
      openIssuesTruncated: typeof v.openIssuesTruncated === 'boolean' ? v.openIssuesTruncated : false,
      // #965: the latest sha-bearing review marker; the key is absent when the record has none (a record from before the key).
      ...('reviewMarker' in v ? { reviewMarker: marker(v.reviewMarker) } : {}),
      // #229: the PR's changed paths, kept only as a list of strings; the key is absent otherwise (fixtures stay byte-identical).
      ...(stringArray(v.files) ? { files: v.files } : {}),
      // #405: the count of open acceptance boxes in the body; the key is absent unless it is an integer >= 0 (fixtures stay byte-identical).
      ...(Number.isInteger(v.acceptanceOpen) && v.acceptanceOpen >= 0 ? { acceptanceOpen: v.acceptanceOpen } : {}),
      // #786: the tracked-tree strays, the body's first line and the acceptance-marker flag; each key is absent unless well formed.
      ...(stringArray(v.strayFiles) ? { strayFiles: v.strayFiles } : {}),
      ...(typeof v.bodyFirstLine === 'string' ? { bodyFirstLine: v.bodyFirstLine } : {}),
      ...(typeof v.bodyHasAcceptance === 'boolean' ? { bodyHasAcceptance: v.bodyHasAcceptance } : {}),
      // #631: the review window's nonce, its forgeable sample and the record keys; each key is absent unless well formed.
      ...(hex16(v.nonce) ? { nonce: v.nonce } : {}),
      ...(typeof v.forgeable === 'boolean' ? { forgeable: v.forgeable } : {}),
      ...(Array.isArray(v.reviewKeys) && v.reviewKeys.every(hex16) ? { reviewKeys: v.reviewKeys } : {}),
    }
  },
  // pr-write.sh output (E2.6a, #85): ONE JSON object {op, result, reason, bytes}. result must be one of
  // written|skipped|failed, anything else is an error; a malformed op/reason/bytes is normalised to null. No regex.
  // #239: `detail` (the named cause of a failed read) is kept only from the closed set, and the key is absent otherwise.
  'pr-write'(stdout) {
    let v
    try { v = JSON.parse(String(stdout)) } catch (_) { return { error: 'bad-json' } }
    if (v === null || typeof v !== 'object' || Array.isArray(v)) return { error: 'bad-json' }
    if (v.result !== 'written' && v.result !== 'skipped' && v.result !== 'failed') return { error: 'bad-result' }
    const string_ = (x) => (typeof x === 'string' && x.length > 0 ? x : null)
    return {
      op: string_(v.op),
      result: v.result,
      reason: string_(v.reason),
      bytes: Number.isInteger(v.bytes) && v.bytes >= 0 ? v.bytes : null,
      ...(readClass(v.detail) ? { detail: v.detail } : {}),
    }
  },
}

const sha256 = (s) => crypto.createHash('sha256').update(s).digest('hex')

function cut(buffer) {
  if (buffer.length <= MAX_BYTES) return { text: buffer.toString('utf8'), cut: false }
  return { text: buffer.subarray(0, MAX_BYTES).toString('utf8'), cut: true }
}

function buildRecord({ label, cmd, model, call }) {
  const r = spawnSync('sh', ['-c', cmd], { maxBuffer: 256 * 1024 * 1024, env: Object.assign({}, process.env, { LGTMGATE_TEMPLATES: path.join(__dirname, '..', '..', 'templates') }) })
  const stdoutCut = cut(r.stdout || Buffer.alloc(0))
  const stderrCut = cut(r.stderr || Buffer.alloc(0))
  return {
    label,
    cmd,
    exit: typeof r.status === 'number' ? r.status : -1,
    stdout: stdoutCut.text,
    stderr: stderrCut.text,
    ts: new Date().toISOString(),
    model: model || null,
    truncated: stdoutCut.cut || stderrCut.cut,
    ...(call === undefined ? {} : { call }),
  }
}

function probeLine(parser, record) {
  const function_ = Object.prototype.hasOwnProperty.call(PARSERS, parser) ? PARSERS[parser] : null
  // #1024: a refused copy ran nothing: the line names that cause, not what a parser says of the empty output
  const refused = record.exit === -1 && record.stderr === 'expect-cmd-mismatch'
  const parsed = () => (function_ ? function_(record.stdout, record.stderr, record.exit) : { error: 'unknown-parser' })
  const json = refused ? { error: 'expect-cmd-mismatch' } : parsed()
  return `PROBE name=${parser} exit=${record.exit} sha=${sha256(record.stdout)} cmd=${sha256(String(record.cmd))} json=${JSON.stringify(json)}`
}

// Pure: record (or null) + attestation entries [{line,label,round}] (+ optional bind {label,round})
// -> {ok:true,line} | {ok:false,reason} (#82). With bind, only entries attested for the same call
// (same label and round) count (#83).
function verifyRecord(parser, record, entries, bind) {
  if (!record) return { ok: false, reason: 'no-record' }
  // #848/#874: under a call id only a record made by that call counts, whatever its PROBE line says.
  if (bind && bind.call !== undefined && record.call !== bind.call) return { ok: false, reason: 'no-record' }
  const prefix = `PROBE name=${parser} `
  const mine = (entries || []).filter((entry) => entry && typeof entry.line === 'string' && entry.line.startsWith(prefix) &&
    (!bind || (entry.label === bind.label && entry.round === bind.round)))
  if (mine.length === 0) return { ok: false, reason: 'no-attestation' }
  const line = probeLine(parser, record)
  const withAgent = mine.filter((entry) => typeof entry.agent_id === 'string' && entry.agent_id !== '')
  if (withAgent.length === 0) return mine.some((entry) => entry.line === line) ? { ok: true, line } : { ok: false, reason: 'sha-mismatch' }
  // #83: bind to the call — the latest entry must match and postdate the record (second resolution).
  const last = withAgent[withAgent.length - 1]
  if (last.line !== line) return { ok: false, reason: 'sha-mismatch' }
  const floor = Math.floor(Date.parse(record.ts) / 1000) * 1000
  const at = Date.parse(last.ts)
  if (!Number.isFinite(floor) || !Number.isFinite(at) || at < floor) return { ok: false, reason: 'stale-attestation' }
  return { ok: true, line }
}

function readJsonl(file) {
  let text = ''
  try { text = fs.readFileSync(file, 'utf8') } catch (_) { return [] }
  const out = []
  for (const l of text.split('\n')) {
    if (!l.trim()) continue
    try { out.push(JSON.parse(l)) } catch (_) { /* skip a torn line */ }
  }
  return out
}

function parseArguments(argv) {
  const out = {}
  for (let index = 0; index < argv.length; index++) {
    const k = argv[index]
    if (k === '--verify') out.verify = true
    else if (k === '--no-reuse') out.noReuse = true
    else if (['--label', '--round', '--out', '--parser', '--model', '--cmd', '--cmd-b64', '--attest', '--expect-cmd', '--call'].includes(k) && index + 1 < argv.length) {
      out[k.slice(2)] = argv[++index]
    } else return null
  }
  return out
}

// Pure: a sha256 as printed by hex digests: 64 lowercase hex characters (no regex).
const isSha256Hex = (s) => typeof s === 'string' && s.length === 64 && [...s].every((c) => '0123456789abcdef'.includes(c))

// Parsers of probes that WRITE: their command must carry --expect-cmd or it is refused (a small named set).
const WRITE_PARSERS = new Set(['pr-write'])

// Pure: must this exec invocation be refused (nothing run)? expect = the --expect-cmd value or undefined.
function mustRefuse(parser, command, expect) {
  if (expect === undefined) return WRITE_PARSERS.has(parser)
  const want = String(expect).toLowerCase()
  return !isSha256Hex(want) || sha256(command) !== want
}

// Pure: the record of a command that was NOT run (its copy misses the expected digest, or the digest is missing or
// malformed). cmd keeps the received text visible but never hashes to the digest that was wanted.
function refusedRecord({ label, cmd, model, call }) {
  return { label, cmd: `refused:${cmd}`, exit: -1, stdout: '', stderr: 'expect-cmd-mismatch', ts: new Date().toISOString(), model: model || null, truncated: false, ...(call === undefined ? {} : { call }) }
}

function readRecord(file) {
  if (!fs.existsSync(file)) return null
  try { return JSON.parse(fs.readFileSync(file, 'utf8')) } catch (_) { return null }
}

// Pure: may a stored record answer this invocation without re-running? (identical cmd AND success)
function canReuse(record, command) {
  return !!record && record.cmd === command && record.exit === 0
}

// Pure: is the stored record the result of THIS call (#848)? Whatever its exit: it is this call's own result.
function ownCall(record, command, call) {
  return !!record && record.call === call && record.cmd === command
}

// #848: after a write under --call, drop every other record of this out directory made by the same call (an earlier
// launch's record of the same probe under another label). Unreadable files are skipped.
function retireCall(out, keep, call) {
  let names = []
  try { names = fs.readdirSync(out) } catch (_) { return }
  for (const entry of names) {
    const full = path.join(out, entry)
    if (full === keep || !/-r\d+\.json$/.test(entry)) continue
    const other = readRecord(full)
    if (other && other.call === call) {
      try { fs.unlinkSync(full) } catch (_) { /* already gone */ }
    }
  }
}

function main() {
  const a = parseArguments(process.argv.slice(2))
  const common = a && a.label && a.parser && a.out && a.round !== undefined &&
    TOKEN.test(a.label) && TOKEN.test(a.parser) && /^\d+$/.test(a.round) && path.isAbsolute(a.out)
  const bad = !common || (a.call !== undefined && !TOKEN.test(a.call)) || (a.verify
    ? (!a.attest || !path.isAbsolute(a.attest) || a.cmd !== undefined || a['cmd-b64'] !== undefined || a.noReuse || a['expect-cmd'] !== undefined)
    : (a['cmd-b64'] !== undefined
      ? (a.cmd !== undefined || a['expect-cmd'] === undefined)
      : a.cmd === undefined))
  if (bad) {
    process.stderr.write(USAGE)
    process.exit(2)
  }
  // #338: the base64 form carries the same command as --cmd; decode once, everything below sees the plain text.
  if (a['cmd-b64'] !== undefined) a.cmd = Buffer.from(a['cmd-b64'], 'base64').toString('utf8')
  const file = path.join(a.out, `${a.label}-r${Number(a.round)}.json`)
  if (a.verify) {
    const v = verifyRecord(a.parser, readRecord(file), readJsonl(a.attest), { label: a.label, round: Number(a.round), call: a.call })
    process.stdout.write((v.ok ? `VERIFY ok linesha=${sha256(v.line)}` : `VERIFY fail reason=${v.reason}`) + '\n')
    process.exit(0)
  }
  let record = readRecord(file)
  const refuse = mustRefuse(a.parser, a.cmd, a['expect-cmd'])
  // #848: with --call and no --no-reuse the invocation is replay-only: it never executes.
  const replayOnly = a.call !== undefined && !a.noReuse
  const reuse = replayOnly ? ownCall(record, a.cmd, a.call) : !a.noReuse && canReuse(record, a.cmd)
  if (refuse || !reuse) {
    const fields = { label: a.label, cmd: a.cmd, model: a.model, call: a.call }
    record = refuse || replayOnly ? refusedRecord(fields) : buildRecord(fields)
    if (replayOnly) {
      // #932: a replay-only refusal is printed, never stored: the record of the first, real run stays as it was.
      process.stderr.write('probe-run: replay-only refused: no command was run by this attempt; the stored record of this call is unchanged\n')
    } else {
      fs.mkdirSync(a.out, { recursive: true })
      const temporary = `${file}.${process.pid}.tmp`
      fs.writeFileSync(temporary, JSON.stringify(record))
      fs.renameSync(temporary, file)
      if (a.call !== undefined && a.noReuse) retireCall(a.out, file, a.call)
    }
  }
  process.stdout.write(probeLine(a.parser, record) + '\n')
  process.exit(0)
}

if (require.main === module) main()

module.exports = { PARSERS, canReuse, ownCall, buildRecord, probeLine, verifyRecord, mustRefuse, refusedRecord }
