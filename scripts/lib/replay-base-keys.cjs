'use strict'
// #1022: which branch the replay keys come from. The default branch wins. The base of the pull request fills only BASE_KEYS,
// and only where the default branch leaves them unset (absent, blank or empty). replayEnv, replayPath and replayTimeout are
// read on the default branch only, and the branch of the pull request is never read. Used by proof-replay.cjs.
const fs = require('node:fs')

const BASE_KEYS = ['replayPrepare', 'testPaths']
const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value)
const isSet = (value) => {
  if (value === undefined) return false
  if (typeof value === 'string') return value.trim() !== ''
  return !Array.isArray(value) || value.length > 0
}

function readObject(file) {
  try {
    const value = JSON.parse(fs.readFileSync(file, 'utf8'))
    return isObject(value) ? value : null
  } catch {
    return null
  }
}

// config: the parsed file of the default branch. Returns it with the filled keys, the keys filled and the base keys ignored.
// An unreadable base file is an error only when a key would have to come from it.
function withBaseKeys(config, baseFile) {
  const unchanged = { config, filled: [], ignored: [] }
  if (!isObject(config)) return unchanged
  const base = readObject(baseFile)
  if (base === null) {
    if (BASE_KEYS.some((key) => !isSet(config[key]))) throw new Error('the configuration file of the base branch is not a JSON object')
    return unchanged
  }
  const filled = BASE_KEYS.filter((key) => !isSet(config[key]) && isSet(base[key]))
  const ignored = BASE_KEYS.filter((key) => isSet(config[key]) && isSet(base[key]) && JSON.stringify(config[key]) !== JSON.stringify(base[key]))
  return { config: { ...config, ...Object.fromEntries(filled.map((key) => [key, base[key]])) }, filled, ignored }
}

// The settings of the default branch, filled from the base file when one is given. Where the keys came from is kept in the
// settings and printed on stderr only once the types are accepted: on a refusal the first stderr line is its cause.
function resolveSettings(defaultConfig, baseFile, settingsOf) {
  if (!baseFile) return settingsOf(defaultConfig)
  const { config, filled, ignored } = withBaseKeys(defaultConfig, baseFile)
  const source = { ...(filled.length > 0 && { baseKeys: filled }), ...(ignored.length > 0 && { ignoredBaseKeys: ignored }) }
  const settings = { ...settingsOf(config), ...source }
  for (const line of sourceLines(source)) console.error(line)
  return settings
}

// The lines that say where the keys came from, for the replay comment and the output of the run.
function sourceLines({ baseKeys = [], ignoredBaseKeys = [] } = {}) {
  const lines = []
  if (baseKeys.length > 0) lines.push(`Replay keys taken from the base branch (unset on the default branch): ${baseKeys.join(', ')}`)
  if (ignoredBaseKeys.length > 0) lines.push(`Replay keys of the base branch ignored (the default branch sets them): ${ignoredBaseKeys.join(', ')}`)
  return lines
}

function oldVersionLine(testPaths) {
  if (testPaths.length > 0) return `Old version: base overlaid with testPaths (${testPaths.join(', ')})`
  return 'Old version: base alone (testPaths is not set, so a change box whose command needs a new test file fails there whatever it checks)'
}

module.exports = { resolveSettings, sourceLines, oldVersionLine }
