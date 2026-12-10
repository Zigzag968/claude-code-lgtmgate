#!/usr/bin/env node
'use strict'
// #830: the variables a harness sandbox injects. A ready replay run inside one gives them to its git calls and to the box commands,
// and keeps their values out of its output. Names are listed one by one, never matched by pattern. stdlib only.
//   node sandbox-env.cjs redact     copy stdin to stdout line by line, each secret replaced by [NAME_OF_THE_VARIABLE]

const readline = require('readline')
const { cleanGitEnvironment } = require('./git-env.cjs')

const MARKER = 'SANDBOX_RUNTIME'
const NAMES = [
  'NODE_EXTRA_CA_CERTS', 'SSL_CERT_FILE', 'CURL_CA_BUNDLE', 'REQUESTS_CA_BUNDLE', 'PIP_CERT', 'GIT_SSL_CAINFO', 'AWS_CA_BUNDLE',
  'CARGO_HTTP_CAINFO', 'DENO_CERT', 'CLOUDSDK_CORE_CUSTOM_CA_CERTS_FILE', 'NIX_SSL_CERT_FILE',
  'HTTP_PROXY', 'HTTPS_PROXY', 'NO_PROXY', 'ALL_PROXY', 'FTP_PROXY', 'RSYNC_PROXY', 'GRPC_PROXY',
  'http_proxy', 'https_proxy', 'no_proxy', 'all_proxy', 'ftp_proxy', 'grpc_proxy', 'DOCKER_HTTP_PROXY', 'DOCKER_HTTPS_PROXY',
  'CLOUDSDK_PROXY_ADDRESS', 'CLOUDSDK_PROXY_PORT', 'CLOUDSDK_PROXY_TYPE', 'CLOUDSDK_PROXY_USERNAME', 'CLOUDSDK_PROXY_PASSWORD',
  'GIT_SSH_COMMAND', 'SRT_SSH_PROXY_COMMAND', 'GIT_CONFIG_PARAMETERS',
]
const SECRET_LENGTH = 12 // a shorter value (a port, a proxy type) is no secret and would blank ordinary words

// The names to pass on top of the usual ones: none outside a sandbox.
const sandboxNames = (environment = process.env) => (environment[MARKER] ? [MARKER, ...NAMES] : [])

// The environment of the replay's own git calls: the clean one, plus the injected git settings inside a sandbox.
function replayGitEnvironment(environment = process.env) {
  const result = cleanGitEnvironment(environment)
  if (environment[MARKER] && environment.GIT_CONFIG_PARAMETERS !== undefined) result.GIT_CONFIG_PARAMETERS = environment.GIT_CONFIG_PARAMETERS
  return result
}

// The password of a value that is a URL, as written there and decoded; none otherwise.
function passwordsOf(value) {
  try {
    const { password } = new URL(value)
    return password === '' ? [] : [password, decodeURIComponent(password)]
  } catch (error) {
    return []
  }
}

// [secret, name] pairs, the longest secret first.
function secretsOf(environment) {
  const secrets = []
  for (const name of NAMES) {
    const value = environment[name] ?? ''
    if (value.length >= SECRET_LENGTH) secrets.push([value, name])
    for (const password of passwordsOf(value)) secrets.push([password, name])
  }
  return secrets.sort((first, second) => second[0].length - first[0].length)
}

function redact(input, output, environment) {
  const secrets = secretsOf(environment)
  const clean = (line) => secrets.reduce((text, [secret, name]) => text.split(secret).join(`[${name}]`), line)
  readline.createInterface({ input, crlfDelay: Infinity }).on('line', (line) => output.write(`${clean(line)}\n`))
}

module.exports = { sandboxNames, replayGitEnvironment }

if (require.main === module) {
  if (process.argv[2] === 'redact') {
    redact(process.stdin, process.stdout, process.env)
  } else {
    console.error('usage: sandbox-env.cjs redact')
    process.exitCode = 2
  }
}
