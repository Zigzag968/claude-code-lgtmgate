'use strict'

// The full mode of scripts/runtime/init-specifics.cjs (#669): init without a question, from an answers file.
// Everything is validated before the first write; every write is create-if-absent or append-only, and every write
// that answers a question of init is off unless its gate key asks for it. Never .claude/settings.json,
// .claude/scripts/ or .gitignore (sections 1 and 3bis of skills/init/SKILL.md), no network, no commit.

const fs = require('fs')
const nodePath = require('path')
const { execFileSync } = require('child_process')
const { normalise, parseFrontmatter, checkContent } = require('./agent-context-text.cjs')
const { ownsName, classifyLanes } = require('./agent-context-lanes.cjs')
const { cleanGitEnvironment } = require('./git-env.cjs')
const init = require('../runtime/init-specifics.cjs')

const CONFIG = '.claude/pipeline.config.json'
const TEMPLATES = nodePath.join(__dirname, '..', '..', 'templates')
const DEFAULT = 'default'
const ROLES = ['Mia', 'Sam', 'Nick', 'Morgan', 'Theo']
const MAX_FILES = 8
const COMMANDS = ['commands.build', 'commands.test', 'commands.format']
const GUARD_KEYS = ['testGlob', 'testFnPattern', 'baselineCmd']
const LANE_KEYS = ['paths', 'hint', 'persona']
const DOCS = [['VISION.md', 'vision'], ['ARCHITECTURE.md', 'architecture'], ['docs/codemap.md', 'codemap']]
const IMPORTED = ['VISION.md', 'ARCHITECTURE.md']
const PR_TEMPLATE_PLACES = ['', '.github', 'docs']

const refuse = (message) => new Error(`answers: ${message} ${init.ANSWERS_POINTER}`)
const has = (o, key) => Object.prototype.hasOwnProperty.call(o, key)
const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v)
const isLine = (v) => typeof v === 'string' && !/[\r\n]/.test(v)
const isText = (v) => isLine(v) && v.trim() !== ''
const isTextList = (v) => Array.isArray(v) && v.every(isText)
const orDefault = (test) => (v) => v === DEFAULT || test(v)

// ---- validate ----------------------------------------------------------------------------------

const TEXT = [isText, 'a non-empty one-line string']
const DATA_KEYS = {
  'commands.build': TEXT,
  'commands.test': TEXT,
  'commands.format': TEXT,
  baseBranch: TEXT,
  branchPrefix: TEXT,
  worktreeRoot: TEXT,
  'preflight.envSymlink': [orDefault((v) => v === 'required' || v === 'ignore'), '"required", "ignore" or "default"'],
  ciChecks: [orDefault(isTextList), 'an array of non-empty strings, or "default"'],
  replayPrepare: TEXT,
  testPaths: [orDefault(isTextList), 'an array of non-empty strings, or "default"'],
  regressionGuard: [orDefault((v) => isObject(v) && Object.keys(v).every((k) => GUARD_KEYS.includes(k) && isLine(v[k]))), `an object of strings among ${GUARD_KEYS.join(', ')}, or "default"`],
  ghProject: [orDefault(isObject), 'an object, or "default"'],
  planAudit: [orDefault((v) => typeof v === 'boolean'), 'true, false or "default"'],
  stack: [isLine, 'a one-line string'],
}
const SWITCH = [(v) => typeof v === 'boolean', 'true or false']
const GATE_KEYS = {
  lanes: [(v) => v === false || isObject(v), 'an object keyed by lane or lane:role, or false'],
  'direction docs': SWITCH,
  'CLAUDE.md imports': SWITCH,
  'GitHub templates': SWITCH,
}

// Unknown keys, the six questions and every value type; returns the answers of the six questions.
function checkKeys(data) {
  const questions = init.QUESTIONS.map((q) => q.name)
  const unknown = Object.keys(data).filter((k) => !questions.includes(k) && !has(DATA_KEYS, k) && !has(GATE_KEYS, k))
  if (unknown.length > 0) throw refuse(`unknown key(s) ${unknown.map((k) => JSON.stringify(k)).join(', ')}`)
  const answers = init.validateAnswers(Object.fromEntries(Object.entries(data).filter(([k]) => questions.includes(k))))
  for (const [key, [test, shape]] of Object.entries({ ...DATA_KEYS, ...GATE_KEYS })) {
    if (has(data, key) && !test(data[key])) throw refuse(`${JSON.stringify(key)} must be ${shape}`)
  }
  return answers
}

// ---- paths -------------------------------------------------------------------------------------

function lstatOr(path) {
  try { return fs.lstatSync(path) } catch (error) { return null }
}

// True when the deepest existing ancestor of the target is a directory inside the real root: a write never goes through a
// link that leaves the repository.
function isInside(root, relative) {
  let current = nodePath.dirname(nodePath.join(root, relative))
  while (current !== nodePath.dirname(current) && !lstatOr(current)) current = nodePath.dirname(current)
  try {
    const real = fs.realpathSync(current)
    return (real === root || real.startsWith(root + nodePath.sep)) && fs.statSync(real).isDirectory()
  } catch (error) {
    return false
  }
}

function create(context, relative, body) {
  if (!isInside(context.root, relative)) { context.kept.add(relative); return }
  const full = nodePath.join(context.root, relative)
  fs.mkdirSync(nodePath.dirname(full), { recursive: true })
  try {
    fs.writeFileSync(full, body, { flag: 'wx', mode: 0o644 })
  } catch (error) {
    if (!error || error.code !== 'EEXIST') throw error
    context.kept.add(relative)
    return
  }
  context.written.add(relative)
}

const readTemplate = (name) => fs.readFileSync(nodePath.join(TEMPLATES, name), 'utf8')

// ---- config ------------------------------------------------------------------------------------

// null when there is no config; else { rewritable }, after checking that it holds a JSON object.
function existingConfig(root) {
  const stat = lstatOr(nodePath.join(root, CONFIG))
  if (!stat) return null
  let config
  try { config = JSON.parse(fs.readFileSync(nodePath.join(root, CONFIG), 'utf8')) } catch (error) { config = null }
  if (!isObject(config)) throw refuse(`the existing ${CONFIG} is not a JSON object`)
  return { rewritable: stat.isFile() && isInside(root, CONFIG) }
}

function git(root, arguments_) {
  try {
    return execFileSync('git', ['-C', root, ...arguments_], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], env: cleanGitEnvironment() }).trim()
  } catch (error) {
    return null
  }
}

function detectBaseBranch(root) {
  if (git(root, ['rev-parse', '--verify', '--quiet', 'refs/remotes/origin/develop']) !== null) return 'develop'
  const head = git(root, ['symbolic-ref', '--quiet', 'refs/remotes/origin/HEAD'])
  if (head && head.startsWith('refs/remotes/origin/')) return head.slice('refs/remotes/origin/'.length)
  throw refuse('cannot detect "baseBranch" (no origin/develop and no origin/HEAD), give it in the file')
}

// The most frequent prefix before the first "/" of the origin branches.
function detectBranchPrefix(root) {
  const counts = new Map()
  for (const name of (git(root, ['for-each-ref', '--format=%(refname:lstrip=3)', 'refs/remotes/origin']) || '').split('\n')) {
    const slash = name.indexOf('/')
    if (slash > 0) counts.set(name.slice(0, slash + 1), (counts.get(name.slice(0, slash + 1)) || 0) + 1)
  }
  const [first, second] = [...counts].sort((a, b) => b[1] - a[1])
  if (!first || (second && second[1] === first[1])) throw refuse('cannot detect "branchPrefix" (no prefixed origin branch, or a tie), give it in the file')
  return first[0]
}

// The install command a fresh clone needs, from the lockfile at the root; 'true' when there is no dependency manifest; ''
// (the config check then warns) when a manifest has no lockfile this knows. Declared limit: the root only.
const LOCKFILES = [['package-lock.json', 'npm ci'], ['pnpm-lock.yaml', 'pnpm install --frozen-lockfile'], ['yarn.lock', 'yarn install --frozen-lockfile'], ['bun.lock', 'bun install --frozen-lockfile'], ['bun.lockb', 'bun install --frozen-lockfile']]
const MANIFESTS = ['package.json', 'requirements.txt', 'pyproject.toml', 'Pipfile', 'setup.py', 'Gemfile', 'composer.json']
function detectReplayPrepare(root) {
  const present = (name) => Boolean(lstatOr(nodePath.join(root, name)))
  const found = LOCKFILES.find(([name]) => present(name))
  if (found) return found[1]
  return MANIFESTS.some(present) ? '' : 'true'
}

// The test folders at the root, overlaid on the old version of a `change` box. Declared limit: tests beside the sources are not found.
// `spec/` counts only beside a Gemfile or a package.json: elsewhere it often holds documents.
function detectTestPaths(root) {
  const specIsTests = ['Gemfile', 'package.json'].some((name) => Boolean(lstatOr(nodePath.join(root, name))))
  return fs.readdirSync(root, { withFileTypes: true })
    .filter((entry) => entry.isDirectory() && /^(tests?|spec|__tests__)$|Tests$/.test(entry.name) && (entry.name !== 'spec' || specIsTests))
    .map((entry) => entry.name)
    .sort()
}

// The config of a repository that has none: the template, every data field assigned, no placeholder left.
function buildConfig(root, data, stacks) {
  const given = (key) => (has(data, key) && data[key] !== DEFAULT ? data[key] : undefined)
  const missing = COMMANDS.filter((key) => given(key) === undefined)
  if (missing.length > 0) throw refuse(`missing question(s): ${missing.map((k) => JSON.stringify(k)).join(', ')}`)
  const config = JSON.parse(readTemplate('pipeline.config.template.json'))
  delete config.repo
  delete config.ghProject
  if (given('ghProject') !== undefined) config.ghProject = given('ghProject')
  config.baseBranch = given('baseBranch') ?? detectBaseBranch(root)
  config.branchPrefix = given('branchPrefix') ?? detectBranchPrefix(root)
  config.worktreeRoot = given('worktreeRoot') ?? `../worktrees/${nodePath.basename(root)}`
  config.commands = { build: data['commands.build'], test: data['commands.test'], format: data['commands.format'] }
  const hasEnvironmentFile = ['.env', '.env.example'].some((name) => lstatOr(nodePath.join(root, name)))
  config.preflight.envSymlink = given('preflight.envSymlink') ?? (hasEnvironmentFile ? 'required' : 'ignore')
  config.ciChecks = given('ciChecks') ?? []
  config.replayPrepare = given('replayPrepare') ?? detectReplayPrepare(root)
  config.testPaths = given('testPaths') ?? detectTestPaths(root)
  config.regressionGuard = { testGlob: '', testFnPattern: '', baselineCmd: '', ...given('regressionGuard') }
  config.planAudit = given('planAudit') ?? false
  config.stack = given('stack') ?? stacks.join(', ')
  config.projectSpecifics = init.DIR
  config.minPluginVersion = init.pluginVersion()
  return config
}

// ---- lanes -------------------------------------------------------------------------------------

// Lane entries -> one {lane, role, fields} per (lane, role) pair. A lane:role key adds to its bare lane key; a field given
// by both is refused.
function lanePairs(lanes) {
  const pairs = new Map()
  for (const [key, value] of Object.entries(lanes)) {
    let expanded
    try { expanded = init.expandLanes([key]) } catch (error) { throw refuse(`lane ${JSON.stringify(key)}: ${error.message}`) }
    const shape = isObject(value) && Object.keys(value).every((k) => LANE_KEYS.includes(k))
      && (!has(value, 'paths') || isTextList(value.paths)) && ['hint', 'persona'].every((k) => !has(value, k) || isText(value[k]))
    if (!shape) throw refuse(`lane ${JSON.stringify(key)} must be an object with paths (array of strings), hint and persona (one-line strings)`)
    for (const [lane, role] of expanded) {
      const pair = pairs.get(`${lane}:${role}`) || { lane, role, fields: {} }
      for (const [field, given] of Object.entries(value)) {
        if (has(pair.fields, field)) throw refuse(`lane ${lane}, role ${role}: "${field}" is given twice`)
        pair.fields[field] = given
      }
      pairs.set(`${lane}:${role}`, pair)
    }
  }
  return [...pairs.values()]
}

function laneFile({ lane, role, fields }) {
  const extra = [
    has(fields, 'paths') ? `paths: ${JSON.stringify(fields.paths)}\n` : '',
    has(fields, 'hint') ? `hint: "${fields.hint}"\n` : '',
    has(fields, 'persona') ? `persona: "${fields.persona}"\n` : '',
  ].join('')
  return init.laneStub(role, lane).replace(`lane: ${lane}\n`, () => `lane: ${lane}\n${extra}`)
}

function folderTexts(root) {
  const texts = new Map()
  let entries = []
  try { entries = fs.readdirSync(nodePath.join(root, init.DIR), { withFileTypes: true }) } catch (error) { return texts }
  for (const entry of entries) {
    if (!entry.isFile()) continue
    try { texts.set(`${init.DIR}/${entry.name}`, normalise(fs.readFileSync(nodePath.join(root, init.DIR, entry.name)))) } catch (error) { continue }
  }
  return texts
}

// The assembler's own rules (frontmatter, content screen, lanes) on the folder as it would be once the lane files are written.
function planLanes(root, lanes) {
  const files = lanePairs(lanes || {}).map((pair) => [`${init.DIR}/${pair.role}.${pair.lane}.md`, laneFile(pair)])
  if (files.length === 0) return files
  const texts = folderTexts(root)
  const errors = []
  for (const [path, body] of files) {
    if (lstatOr(nodePath.join(root, path))) continue
    for (const rule of [...parseFrontmatter(body).errors, ...checkContent(body)]) errors.push(`${path}: ${rule}`)
    texts.set(path, body)
  }
  const done = new Map([...texts].map(([path, text]) => [path, { meta: parseFrontmatter(text).meta }]))
  const owned = {}
  for (const role of ROLES) {
    owned[role] = [...texts.keys()].filter((path) => ownsName(role.toLowerCase(), path.slice(init.DIR.length + 1))).sort()
    if (owned[role].length > MAX_FILES) errors.push(`${init.DIR}/${role.toLowerCase()}.*.md: too-many-files at line 0`)
  }
  errors.push(...classifyLanes(ROLES, done, owned, owned, init.DIR).errors)
  if (errors.length > 0) throw refuse(`lane file refused: ${errors.join('; ')}`)
  return files
}

// ---- write -------------------------------------------------------------------------------------

function writeSpecifics(context, answers) {
  const stubs = init.ROLE_FILES.map((role) => `${init.DIR}/${role}.md`)
  if (!isInside(context.root, stubs[0])) {
    for (const path of stubs) context.kept.add(path)
    return []
  }
  const first = init.writeStubs(context.root)
  const appended = init.writeAnswers(context.root, answers)
  for (const path of [...first.created, ...appended.written]) context.written.add(path)
  for (const path of [...first.kept, ...appended.kept]) context.kept.add(path)
  return appended.default
}

function appendImports(context) {
  const root = context.root
  const target = [['CLAUDE.md', ''], ['.claude/CLAUDE.md', '../']].find(([path]) => lstatOr(nodePath.join(root, path))) || ['CLAUDE.md', '']
  const [relative, up] = target
  const present = new Set()
  for (const path of ['CLAUDE.md', '.claude/CLAUDE.md']) {
    if (lstatOr(nodePath.join(root, path))?.isFile()) for (const line of fs.readFileSync(nodePath.join(root, path), 'utf8').split('\n')) present.add(line.trim())
  }
  const lines = IMPORTED.filter((name) => lstatOr(nodePath.join(root, name))?.isFile() && !present.has(`@${name}`) && !present.has(`@../${name}`))
    .map((name) => `@${up}${name}`)
  if (lines.length === 0) { if (lstatOr(nodePath.join(root, relative))) context.kept.add(relative); return }
  const stat = lstatOr(nodePath.join(root, relative))
  if (!stat) { create(context, relative, `${lines.join('\n')}\n`); return }
  if (!stat.isFile() || !isInside(root, relative)) { context.kept.add(relative); return }
  const full = nodePath.join(root, relative)
  const text = fs.readFileSync(full, 'utf8')
  const fd = fs.openSync(full, fs.constants.O_WRONLY | fs.constants.O_APPEND | fs.constants.O_NOFOLLOW)
  try { fs.writeSync(fd, `${text === '' || text.endsWith('\n') ? '' : '\n'}${lines.join('\n')}\n`) } finally { fs.closeSync(fd) }
  context.written.add(relative)
}

// The pull request template GitHub would already read, as a repo-relative path, or null.
function existingPrTemplate(root) {
  for (const place of PR_TEMPLATE_PLACES) {
    let entries = []
    try { entries = fs.readdirSync(nodePath.join(root, place), { withFileTypes: true }) } catch (error) { continue }
    const found = entries.find((entry) => entry.name.toLowerCase() === 'pull_request_template.md'
      || (entry.name.toLowerCase() === 'pull_request_template' && !entry.isFile()))
    if (found) return nodePath.posix.join(place, found.name)
  }
  return null
}

function writeGitHubTemplates(context) {
  const form = '.github/ISSUE_TEMPLATE/feature.yml'
  const present = [form, '.github/ISSUE_TEMPLATE/feature.yaml'].find((path) => lstatOr(nodePath.join(context.root, path)))
  if (present) context.kept.add(present)
  else create(context, form, `name: Feature\ndescription: A new feature\nbody:\n${readTemplate('github/feature-pm-review.snippet')}`)
  const template = existingPrTemplate(context.root)
  if (template) context.kept.add(template)
  else create(context, '.github/pull_request_template.md', readTemplate('github/pr-acceptance.snippet'))
}

// ---- agentContext ------------------------------------------------------------------------------

// Why a `rules to target` token cannot be listed (the assembler would refuse it), or null.
function listingProblem(root, token) {
  const segments = token.split('/')
  if (!/^[A-Za-z0-9._/-]+\.md$/.test(token) || segments.some((s) => s === '' || s === '.' || s === '..')) return 'not a repo-relative .md path'
  const full = nodePath.join(root, token)
  if (!lstatOr(full)?.isFile() || fs.realpathSync(full) !== full) return 'not a regular file of the repository'
  if (init.screenRefusals(root, [token]).length > 0) return 'refused by the content screen'
  if (init.contextFileRefusals(root, [token]).length > 0) return 'it has a frontmatter'
  return null
}

// Adds the files named by `rules to target` to config.agentContext; returns the entries added.
function addAgentContext(context, config, answers) {
  const added = []
  for (const answer of answers.filter((a) => a.question === 'rules to target' && a.value !== DEFAULT)) {
    const role = answer.role[0].toUpperCase() + answer.role.slice(1)
    for (const file of new Set(answer.value.split(',').map((s) => s.trim()).filter(Boolean))) {
      const skip = (reason) => context.notListed.push({ role, file, reason })
      const current = config.agentContext === undefined ? {} : config.agentContext
      const list = isObject(current) ? (current[role] === undefined ? [] : current[role]) : null
      if (!Array.isArray(list)) { skip('agentContext of the config is not an object of arrays'); continue }
      if (list.includes(file)) continue
      const problem = listingProblem(context.root, file) || (list.length >= MAX_FILES ? `the list of ${role} already holds ${MAX_FILES} files` : null)
      if (problem) { skip(problem); continue }
      config.agentContext = { ...current, [role]: [...list, file] }
      added.push({ role, file })
    }
  }
  return added
}

// A new config is created; an existing one only gains agentContext entries and the two keys of --config.
function writeConfig(context, existing, built, answers) {
  const full = nodePath.join(context.root, CONFIG)
  const config = existing ? JSON.parse(fs.readFileSync(full, 'utf8')) : built
  const added = addAgentContext(context, config, answers)
  if (!(existing ? existing.rewritable : isInside(context.root, CONFIG))) {
    for (const entry of added) context.notListed.push({ ...entry, reason: 'the config is not a writable file of the repository' })
    context.kept.add(CONFIG)
    return
  }
  if (!existing) {
    create(context, CONFIG, JSON.stringify(config, null, 2) + '\n')
    return
  }
  if (added.length > 0) fs.writeFileSync(full, JSON.stringify(config, null, 2) + '\n')
  const keys = init.setConfigKeys(context.root, init.pluginVersion())
  if (added.length > 0 || keys.set.length > 0) context.written.add(CONFIG)
  else context.kept.add(CONFIG)
}

// ---- run ---------------------------------------------------------------------------------------

function runFull(rootGiven, data) {
  const answers = checkKeys(data)
  let root
  try { root = fs.realpathSync(rootGiven) } catch (error) { throw refuse(`the root ${JSON.stringify(rootGiven)} is not a directory`) }
  const existing = existingConfig(root)
  const detection = init.detect(root)
  const config = existing ? null : buildConfig(root, data, detection.stacks)
  const screened = init.screenRefusals(root, init.ownedPaths(detection))
  if (screened.length > 0) throw refuse(`refused by the content screen, fix before init writes: ${screened.join('; ')}`)
  const lanes = planLanes(root, data.lanes)

  const context = { root, written: new Set(), kept: new Set(), notListed: [] }
  const defaulted = writeSpecifics(context, answers)
  for (const [path, body] of lanes) create(context, path, body)
  if (data['direction docs']) for (const [path, name] of DOCS) create(context, path, readTemplate(`${name}.template.md`))
  if (data['CLAUDE.md imports']) appendImports(context)
  if (data['GitHub templates']) writeGitHubTemplates(context)
  writeConfig(context, existing, config, answers)
  return {
    written: [...context.written],
    kept: [...context.kept].filter((path) => !context.written.has(path)),
    default: defaulted,
    ignored: existing ? Object.keys(data).filter((k) => has(DATA_KEYS, k)) : [],
    notListed: context.notListed,
  }
}

module.exports = { runFull }
