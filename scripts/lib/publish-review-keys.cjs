'use strict'
// #840: the `reviewKeys` of a `pr-state` answer in a capture, for scripts/publish-fixture.cjs.
// A key attests that Morgan ran the exact line `cd '<worktree>' && <command>` of a box, and that line holds the worktree path
// the publisher redacts: the key of a box that matched in the capture is recomputed from the redacted path; a key that matched
// no command stays as it is, so a real `box-unattested` stays visible in the published trace.
const crypto = require('crypto')

const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v)

// The key of a box, copied from `reviewLine` and the `attestDemotions` call site of workflows/deliver-pipeline.js.
function reviewKeyOf(worktreePath, command) {
  const line = 'cd \'' + String(worktreePath).split('\'').join('\'\\\'\'') + '\' && ' + command
  return crypto.createHash('sha256').update(line, 'utf8').digest('hex').slice(0, 16)
}

const JSON_MARK = ' json='

// The payload of a PROBE name=pr-state line, or null.
function stateOf(line) {
  if (typeof line !== 'string' || !/^PROBE name=pr-state\b/.test(line) || !line.includes(JSON_MARK)) return null
  try {
    const payload = JSON.parse(line.slice(line.indexOf(JSON_MARK) + JSON_MARK.length))
    return isObject(payload) && Array.isArray(payload.reviewKeys) ? payload : null
  } catch (error) { return null }
}

// Every `command` of the items of every `acceptanceItems` array, at any depth.
function commandsOf(value, out) {
  if (Array.isArray(value)) value.forEach((v) => commandsOf(v, out))
  else if (isObject(value)) {
    for (const [k, v] of Object.entries(value)) {
      if (k === 'acceptanceItems' && Array.isArray(v)) v.forEach((item) => { if (isObject(item) && typeof item.command === 'string' && item.command) out.add(item.command) })
      else commandsOf(v, out)
    }
  }
  return out
}

// The slots of the raw capture whose key is the key of a box command: { label, index, pos, command }.
function matchedReviewKeys(raw) {
  const slots = []
  if (!isObject(raw) || !isObject(raw.args) || !isObject(raw.calls) || typeof raw.args.worktreePath !== 'string') return slots
  const commands = [...commandsOf(raw.calls, new Set())]
  for (const [label, value] of Object.entries(raw.calls)) {
    const entries = Array.isArray(value) ? value : [value]
    entries.forEach((entry, at) => {
      const payload = isObject(entry) ? stateOf(entry.line) : null
      if (!payload) return
      payload.reviewKeys.forEach((key, pos) => {
        const command = commands.find((c) => reviewKeyOf(raw.args.worktreePath, c) === key)
        if (command !== undefined) slots.push({ label, index: Array.isArray(value) ? at : null, pos, command })
      })
    })
  }
  return slots
}

// Rebinds the matched keys to the worktree path as it is now, through `put` (journalled, so a refused change rolls it back).
function bindReviewKeys(session, fx, put) {
  if (!isObject(fx.args) || !isObject(fx.calls)) return fx
  for (const slot of session.matchedKeys) {
    const value = fx.calls[slot.label]
    const entry = slot.index === null ? value : Array.isArray(value) ? value[slot.index] : undefined
    const payload = isObject(entry) ? stateOf(entry.line) : null
    if (!payload || typeof payload.reviewKeys[slot.pos] !== 'string') continue
    const want = reviewKeyOf(fx.args.worktreePath, slot.command)
    if (payload.reviewKeys[slot.pos] === want) continue
    payload.reviewKeys[slot.pos] = want
    put(entry, 'line', entry.line.slice(0, entry.line.indexOf(JSON_MARK) + JSON_MARK.length) + JSON.stringify(payload))
  }
  return fx
}

module.exports = { matchedReviewKeys, bindReviewKeys, reviewKeyOf }
