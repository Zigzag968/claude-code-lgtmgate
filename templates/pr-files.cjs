#!/usr/bin/env node
// #990: the changed paths of a pull request, read as a short script run by path (a read probe, like frozen-list.cjs).
//   node pr-files.cjs read <pr> [k|-] [round 0|1] [<owner/repo>]   (`-` or absent = the header; round 1 = pages of 1000 characters, 0 = 3000)
// Why it exists: the paths used to travel in the one PROBE line of pr-state.sh, which a model copies; an unbounded list of similar paths
// loses a path in the copy, the copy no longer hashes to its digest and the read is refused (#973). Here the list travels the way the
// frozen list does (#804, #976): ONE compact JSON array line; above one page a header `{"pages":P,"digest":...}`, then page k encoded by
// the engine; the engine checks the whole by the digest.
// Reads `gh pr view <pr> [-R repo] --json files` of the current directory's repository. A list of 100 entries or more (gh's cap on that
// field: it may be truncated) prints PR-FILES-UNKNOWN; any failure prints PR-FILES-ERROR. Always exits 0, never prints a path outside
// the answer, never writes.
'use strict'
const { execFileSync } = require('child_process')
const { printPaged } = require('./frozen-list.cjs')

const DIGITS = '0123456789'
const isDigits = (text) => text !== '' && text.split('').every((c) => DIGITS.includes(c))
const GH_FILES_CAP = 100

function changedPaths(pr, repository) {
  const viewArguments = ['pr', 'view', pr]
  if (repository) viewArguments.push('-R', repository)
  viewArguments.push('--json', 'files', '--jq', '[.files[].path]')
  const raw = execFileSync('gh', viewArguments, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, stdio: ['ignore', 'pipe', 'ignore'] })
  const paths = JSON.parse(raw.trim())
  if (!Array.isArray(paths) || paths.some((p) => typeof p !== 'string')) throw new Error('files')
  return paths
}

function main([command, pr, page, round, repository]) {
  if (command !== 'read' || !isDigits(String(pr ?? ''))) throw new Error('usage')
  if (page !== undefined && page !== '-' && !isDigits(String(page))) throw new Error('page')
  if (round !== undefined && round !== '0' && round !== '1') throw new Error('round')
  const paths = changedPaths(pr, repository)
  if (paths.length >= GH_FILES_CAP) { console.log('PR-FILES-UNKNOWN'); return }
  printPaged(JSON.stringify(paths), page === undefined || page === '-' ? undefined : Number(page), round === undefined ? 0 : Number(round))
}

if (require.main === module) {
  try {
    main(process.argv.slice(2))
  } catch (error) {
    console.log('PR-FILES-ERROR')
  }
}
