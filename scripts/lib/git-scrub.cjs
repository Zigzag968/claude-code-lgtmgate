'use strict'

// Guard `git-scrub` (#687): a test file under tests/ that runs `git init` or `git commit` builds a scratch repo.
// git exports GIT_DIR, GIT_INDEX_FILE, GIT_WORK_TREE... to hooks and aliases; a suite that inherits them makes
// `git -C <scratch>` act on the surrounding repo, and its fixture commits land there. Each such file must carry,
// on a line of its own (not in a comment), the scrub below: git's own list of the repo-bound variables, the same
// one scripts/lib/git-env.cjs:localNames reads.
//
// Output: one FAIL line per flagged file without the scrub, else one PASS line. Returns the failure count.
// `node scripts/lib/git-scrub.cjs suites <root>` prints the entry suites to run (one per line) for the
// tests/scripts/test-git-env-scrub.sh `all` mode.
// Rule module of scripts/guards.cjs, which cannot grow (MAX_LINES).

const fs = require('fs')
const path = require('path')

const SCRUB = 'for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv'
const SKIPPED = new Set(['.git', 'node_modules', '.venv', '.pipeline', '.probes', 'fixtures', '__pycache__'])
const GIT_WRITE = /\bgit\s+(-C\s+\S+\s+|-c\s+\S+\s+)*(init|commit)\b|commit\s+-q\b/
const NOT_ENTRY = new Set(['tests/scripts/test-guards.sh', 'tests/scripts/test-git-env-scrub.sh'])

function walk(root, relative) {
  const found = []
  for (const entry of fs.readdirSync(path.join(root, relative), { withFileTypes: true })) {
    const child = `${relative}/${entry.name}`
    if (entry.isDirectory() && !SKIPPED.has(entry.name)) found.push(...walk(root, child))
    else if (entry.isFile() && entry.name.endsWith('.sh')) found.push(child)
  }
  return found.sort()
}

const codeLines = (text) => text.split('\n').filter((line) => !line.trim().startsWith('#'))

function flagged(root) {
  if (!fs.existsSync(path.join(root, 'tests'))) return []
  return walk(root, 'tests').filter((file) => codeLines(fs.readFileSync(path.join(root, file), 'utf8')).some((line) => GIT_WRITE.test(line)))
}

const scrubs = (root, file) => fs.readFileSync(path.join(root, file), 'utf8').split('\n').some((line) => line.trim() === SCRUB)

function suites(root) {
  const marked = flagged(root)
  const names = marked.map((file) => path.basename(file))
  const entries = walk(root, 'tests').filter((file) => /^test-.*\.sh$/.test(path.basename(file)) && !NOT_ENTRY.has(file))
  return entries.filter((file) => marked.includes(file) || names.some((name) => fs.readFileSync(path.join(root, file), 'utf8').includes(name)))
}

function run(root, out) {
  const marked = flagged(root)
  const missing = marked.filter((file) => !scrubs(root, file))
  for (const file of missing) out(`FAIL: git-scrub: ${file} runs git init or git commit without the scrub; add the line "${SCRUB}" after the file header (see scripts/lib/git-scrub.cjs)`)
  if (missing.length === 0) out(`PASS: git-scrub: ${marked.length} test files run git init or git commit, each scrubs the repo-bound variables`)
  return missing.length
}

module.exports = { SCRUB, flagged, suites, run }

if (require.main === module) {
  const root = path.resolve(process.argv[3] || '.')
  if (process.argv[2] === 'suites') console.log(suites(root).join('\n'))
  else process.exitCode = run(root, console.log) > 0 ? 1 : 0
}
