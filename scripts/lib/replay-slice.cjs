'use strict'
// #830: the lock and the progress of a sliced replay, in the folder that outlives one call (used by proof-replay.cjs). stdlib only.
// The progress holds step exit codes only; verdicts, refusals and box results are derived again from them at each call.
//   { key, sha, parents, baseSha, running, tools: [<replayPath folders, resolved once>], done: { <step>: { code, timedOut } } }

const crypto = require('crypto')
const fs = require('fs')
const path = require('path')

const LOCK = 'lock.'
const PROGRESS = 'progress.json'

const lockFile = (folder, number) => path.join(folder, `${LOCK}${number}`)

function pidIn(file) {
  try { return Number(fs.readFileSync(file, 'utf8')) } catch (error) { return 0 }
}

// Only ESRCH reads as gone: a process of another sandboxed command answers EPERM. An unreadable pid counts as alive.
function isAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return true
  try {
    process.kill(pid, 0)
    return true
  } catch (error) {
    return error.code !== 'ESRCH'
  }
}

// null when this process now holds the folder, else the pid of the holder. A stale lock is never removed or rewritten: the next one
// is created beside it, exclusively, so two callers cannot both take over.
function claim(folder) {
  fs.mkdirSync(folder, { recursive: true, mode: 0o700 })
  const status = fs.lstatSync(folder)
  if (!status.isDirectory() || status.uid !== process.getuid()) throw new Error(`${folder} is not a folder of the current user`)
  const numbers = fs.readdirSync(folder).filter((name) => name.startsWith(LOCK)).map((name) => Number(name.slice(LOCK.length)))
  const highest = Math.max(0, ...numbers.filter((number) => Number.isInteger(number)))
  if (highest > 0 && isAlive(pidIn(lockFile(folder, highest)))) return pidIn(lockFile(folder, highest)) || 'unknown'
  try {
    fs.writeFileSync(lockFile(folder, highest + 1), String(process.pid), { flag: 'wx' })
    return null
  } catch (error) {
    if (error.code !== 'EEXIST') throw error
    return pidIn(lockFile(folder, highest + 1)) || 'unknown'
  }
}

// Everything but the locks.
function clearFolder(folder) {
  for (const name of fs.readdirSync(folder)) if (!name.startsWith(LOCK)) fs.rmSync(path.join(folder, name), { recursive: true, force: true })
}

function readProgress(folder) {
  try {
    const progress = JSON.parse(fs.readFileSync(path.join(folder, PROGRESS), 'utf8'))
    return progress && typeof progress.done === 'object' && Array.isArray(progress.parents) ? progress : null
  } catch (error) {
    return null
  }
}

function writeProgress(folder, progress) {
  const file = path.join(folder, PROGRESS)
  fs.writeFileSync(`${file}.new`, JSON.stringify(progress))
  fs.renameSync(`${file}.new`, file)
}

const keyOf = (parts) => crypto.createHash('sha256').update(JSON.stringify(parts)).digest('hex')

// The base a paused replay of <head> started with, else empty.
function pinnedBase(folder, head) {
  const progress = readProgress(folder)
  return progress && (progress.sha === head || progress.parents.includes(head)) ? progress.baseSha : ''
}

module.exports = { claim, clearFolder, readProgress, writeProgress, keyOf, pinnedBase }
