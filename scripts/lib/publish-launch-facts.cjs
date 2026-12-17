'use strict'
// #725: the launch facts (`args.launchFacts`, #581) of a capture, for scripts/publish-fixture.cjs.
// A fact answers a Setup check only when its `for` digest is the sha256 of the binding the engine composes for THIS launch,
// and the binding holds paths the publisher redacts: the digest of a fact that matched in the capture is recomputed from the
// redacted paths; a fact that did not match stays as it is. The version of the plugin-version fact becomes the engine token.
const crypto = require('crypto')

const sha256 = (s) => crypto.createHash('sha256').update(s, 'utf8').digest('hex')
const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v)

// The bindings, copied from the `launchFactFor` call sites of workflows/deliver-pipeline.js.
const bindingsOf = (arguments_) => ({
  pluginVersion: `plugin-version\n${arguments_.pluginRoot}`,
  sessionRoot: `session-root\n${arguments_.sessionRoot}\n${arguments_.worktreePath}`,
  configBaseBranch: `config-base-branch\n${arguments_.worktreePath}`,
})

// The names of the facts whose `for` matches the binding of the raw capture.
function matchedLaunchFacts(arguments_) {
  const matched = new Set()
  if (!isObject(arguments_) || !isObject(arguments_.launchFacts)) return matched
  const bindings = bindingsOf(arguments_)
  for (const name of Object.keys(bindings)) {
    const fact = arguments_.launchFacts[name]
    if (isObject(fact) && fact.for === sha256(bindings[name])) matched.add(name)
  }
  return matched
}

// The candidate's version in the plugin-version fact becomes the token, like the version of a probe line.
function tokenizeLaunchFacts(arguments_, version, token) {
  const fact = isObject(arguments_.launchFacts) ? arguments_.launchFacts.pluginVersion : null
  if (!isObject(fact) || !Array.isArray(fact.lines) || !version) return
  fact.lines = fact.lines.map((line) => (typeof line === 'string' ? line.split(version).join(token) : line))
}

// Rebinds the matched facts to the paths as they are now, through `put` (journalled, so a refused change rolls it back).
function bindLaunchFacts(session, fx, put) {
  if (!isObject(fx.args) || !isObject(fx.args.launchFacts)) return fx
  const bindings = bindingsOf(fx.args)
  for (const name of session.matchedFacts) {
    const fact = fx.args.launchFacts[name]
    if (isObject(fact) && fact.for !== sha256(bindings[name])) put(fact, 'for', sha256(bindings[name]))
  }
  return fx
}

module.exports = { matchedLaunchFacts, tokenizeLaunchFacts, bindLaunchFacts }
