#!/usr/bin/env node
'use strict'
// npm postinstall of this repository's dev tooling (#784): put one fixed ShellCheck release where scripts/audit.cjs
// reads it, so an upstream release never changes a verdict. The npm wrapper (4.1.0) downloads the latest release and
// ignores SHELLCHECKJS_RELEASE when it does, so the release is passed to its download function here.
const path = require('node:path')

const SHELLCHECK_RELEASE = 'v0.11.0'

async function main() {
  const { download, buildURL } = await import('shellcheck')
  const url = await buildURL({ release: SHELLCHECK_RELEASE, platform: process.platform, architecture: process.arch, token: process.env.GITHUB_TOKEN })
  await download({ destination: path.resolve(__dirname, '..', 'node_modules', 'shellcheck', 'bin', 'shellcheck'), url })
  process.stdout.write(`pin-shellcheck: ShellCheck ${SHELLCHECK_RELEASE} installed\n`)
}

main().catch((error) => {
  process.stderr.write(`pin-shellcheck: cannot install ShellCheck ${SHELLCHECK_RELEASE}: ${error.message}\n`)
  process.exitCode = 1
})
