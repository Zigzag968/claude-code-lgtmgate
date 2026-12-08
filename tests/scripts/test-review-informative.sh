#!/usr/bin/env bash
# The review record is informative (#756, P-07): a box whose command is not recorded as run is traced, the run is not parked and
# no run ends with the status the engine no longer has. The expectations live here, not only in the fixtures: the real engine
# replays recorded runs offline.
# Trailer: [test-review-informative] passed=<n> failed=<n>
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/review-informative.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/replay.cjs" <<'JS'
const fs = require('fs')
const path = require('path')
const root = process.env.ROOT
const { stripExports, buildPipelineRunner, replayFixture } = require(path.join(root, 'scripts/run-offline.cjs'))
const run = buildPipelineRunner(stripExports(fs.readFileSync(path.join(root, 'workflows/deliver-pipeline.js'), 'utf8')))
const load = (f) => JSON.parse(fs.readFileSync(path.join(root, f), 'utf8'))
const REMOVED = ['verified', 'untickable'].join('-')

async function main() {
  const informative = await replayFixture(load('fixtures/incidents/699-attest-demoted-parks-no-nick.json'), run)
  const trace = informative.result.trace || []
  const expecting = load('fixtures/incidents/699-attest-demoted-parks-no-nick.json')
  expecting.expect = { status: REMOVED }
  const met = await replayFixture(expecting, run)
  const parked = []
  const folder = path.join(root, 'fixtures/incidents')
  for (const name of fs.readdirSync(folder).filter((n) => n.endsWith('.json'))) {
    const fx = load('fixtures/incidents/' + name)
    if (fx.runs || !fx.calls) continue
    const r = await replayFixture(fx, run)
    if (r.result && r.result.status === REMOVED) parked.push(name)
  }
  console.log(JSON.stringify({
    status: informative.result.status,
    unattested: trace.filter((t) => String(t).startsWith('box-unattested:')).length,
    parkTraces: trace.filter((t) => String(t).startsWith('attest-parked') || String(t).startsWith(REMOVED)).length,
    nick: informative.calls.filter((c) => String(c.label).startsWith('nick-pr-')).length,
    metStatus: met.result.status === REMOVED,
    parked,
  }))
}
main().catch((e) => { console.log(String(e && e.stack || e)); process.exit(1) })
JS

out="$(OFFLINE_STRICT=1 node "$TMP/replay.cjs" 2>&1 | tail -n 1)"
field() { printf '%s' "$out" | node -e 'const o=JSON.parse(require("fs").readFileSync(0,"utf8"));process.stdout.write(JSON.stringify(o[process.argv[1]]))' "$1" 2>/dev/null; }
expect() { if [ "$(field "$2")" = "$3" ]; then ok "$1"; else bad "$1 (got $(field "$2"), run: $out)"; fi; }

expect "a run with boxes absent from the review record is ready, not parked" status '"ready"'
expect "each of the five boxes is shown as informative in the trace" unattested 5
expect "nothing is parked" parkTraces 0
expect "no Nick fix round starts after the review" nick 0
expect "a fixture expecting the removed status is met by no run" metStatus false
expect "no replayed incident ends with the removed status" parked '[]'

echo "[test-review-informative] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
