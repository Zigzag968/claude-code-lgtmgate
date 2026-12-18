#!/usr/bin/env bash
# The page encoding of a frozen list read in pages (#1003): the pages the shipped script prints (templates/frozen-list.cjs printPaged)
# never hold an escape that is a letter or a digit, so a copying model cannot read an escape into the word behind it (the incident of
# #1001: `~w` + `as` copied as `~wwas`). The old letter codes still decode (lists published before #1003); the digest still refuses a
# page copied with one changed character. Offline, bash 3.2 compatible.
# Usage: test-frozen-list-pages.sh [case name ...] (names verbatim: 0 only when each is a passing case)
# Trailer: [test-frozen-list-pages] passed=<n> failed=<n>
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT="$REPO_ROOT"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/tests/scripts/lib/harness.sh"
A="$(mktemp -d "${TMPDIR:-/tmp}/frozen-pages.XXXXXX")"
trap 'rm -rf "$A"' EXIT

for name in sha256Hex frozenList; do
  awk -v n="$name" '$0 ~ "^// --- " n ":start" {grab=1} grab {print} grab && $0 ~ "^// --- " n ":end" {exit}' "$REPO_ROOT/workflows/deliver-pipeline.js"
done > "$A/engine.js"
echo 'module.exports = { sha256Hex, frozenListAssemble, frozenListPageDecode, frozenListPageEncode }' >> "$A/engine.js"
node -e 'require(process.argv[1])' "$A/engine.js" 2>/dev/null || { bad "setup: the engine blocks were not found in workflows/deliver-pipeline.js"; echo "[test-frozen-list-pages] passed=$PASS failed=$FAIL"; exit 1; }

# the real page 2 of the published list of issue 1001, as the base script printed it (letter codes; public list text, cut at 1000 characters)
cat > "$A/old-page.txt" <<'PAGE'
on~q},{~qid~q:3,~qtext~q:~qissue~wcriterion~w2~wand~wthe~wLead~wconstraints:~wa~wrun~wwhose~w`change`~wboxes~wall~wfail~won~wthe~wold~wversion~wreaches~wthe~wreview~was~wtoday~w(status~w`ready`,~wMorgan~wcalled);~wa~wcheck~wthat~wdid~wnot~wrun~wgoes~won~wto~wthe~wreview~wwith~wthe~wtrace~w`hollow-check:not-run`;~wa~wsandbox~wcheck~wthat~wcould~wnot~wjudge~wa~wbox~wgoes~won~wto~wthe~wreview~wwith~wthe~wtrace~w`hollow-check:unjudged:<ids>`~w(status~w`ready`,~wMorgan~wcalled,~wno~wstop,~wno~wnew~wstatus,~wno~wnew~wreason)~q,~qhumanGate~q:false,~qexpectedExit~q:0,~qtype~q:~qchange~q,~qcommand~q:~qnode~wscripts/run-offline.cjs~w--all~wfixtures/ready-replay/hollow-before-review~q},{~qid~q:4,~qtext~q:~qissue~wcriterion~w3:~wthe~wreason~w`hollow-change-box`~whas~wa~wrow~wwith~wits~wremedy~win~wthe~wrun~wreasons~wof~w`docs/consumer-reference.md`~q,~qhumanGate~q:false,~qexpectedExit~q:0,~qtype~q:~qchange~q,~qcommand~q:~qcommand~wgrep~w-F~w'|~w`hollow-change-box`~w|'~wdocs/consumer-reference.md~q},{~qid~q:5,~qtext~q:~qissue~wcriterion~w4:~wa~wreplayed~wfixture~wshaped~won~wthe~wincident~wof~wpull~wrequest~w#998~w(three~w`change`~wboxes~wrunning~w`tes
PAGE

# one node program, one mode per case; the pages come from the shipped script (printPaged, captured from its stdout)
cat > "$A/run.js" <<'JS'
const fs = require('fs')
const { execFileSync } = require('child_process')
const [, , engine, root, oldFile, mode] = process.argv
const e = require(engine)
const frozen = require(`${root}/templates/frozen-list.cjs`)
const oldPage = fs.readFileSync(oldFile, 'utf8').replace(/\n$/, '')
const texts = ['', 'a b', 'x~', '~', '~~', '~_', '~w', '~t', '~q', '~s', '~~was', '~ was', '" as', '\\ as', ' as', ' was', '~ tilde', '"was"', '\\was\\', 'as ~w as', 'trail ~', 'é à ü 日本 ~ as', 'plain']
const printed = (line, k, round) => {
  const out = []
  const log = console.log
  console.log = (s) => out.push(s)
  try { frozen.printPaged(line, k, round) } finally { console.log = log }
  return out.join('\n')
}
const fail = (message) => { console.log(`FAIL ${message}`); process.exit(1) }
if (mode === 'roundtrip') {
  for (const t of texts) {
    if (e.frozenListPageDecode(e.frozenListPageEncode(t)) !== t) fail(`round trip ${JSON.stringify(t)}`)
  }
  console.log('PASS')
} else if (mode === 'nolettercode') {
  for (const t of texts) {
    const page = e.frozenListPageEncode(t)
    if (/[ "\\]/.test(page)) fail(`space, quote or backslash in ${JSON.stringify(page)}`)
    for (let i = 0; i < page.length; i++) {
      if (page[i] === '~' && !'~_=#'.includes(page[i + 1] ?? '')) fail(`escape not a symbol code in ${JSON.stringify(page)}`)
      if (page[i] === '~' && page[i + 1] !== undefined) i += 1
    }
  }
  const shipped = printed('he said "as" \\ was ~ here', 1, 1)
  if (/~[A-Za-z0-9]/.test(shipped) || /[ "\\]/.test(shipped)) fail(`shipped page ${shipped}`)
  console.log('PASS')
} else if (mode === 'old') {
  const text = e.frozenListPageDecode(oldPage)
  if (text === null || !text.includes('review as today')) fail('real page 2 of issue 1001 does not decode to the original text')
  if (e.frozenListPageDecode('~t~q~s~w') !== '~"\\ ') fail('old codes')
  if (e.frozenListPageDecode('a~z') !== null || e.frozenListPageDecode('a~') !== null) fail('malformed escape accepted')
  if (e.frozenListPageDecode('~~w~_~=~#') !== '~w "\\') fail('new codes')
  console.log('PASS')
} else if (mode === 'copy') {
  const miscopy = (page) => page.replace(/~([A-Za-z])(?=[A-Za-z])/g, '~$1$1')
  const original = e.frozenListPageDecode(oldPage)
  const altered = e.frozenListPageDecode(miscopy(oldPage))
  if (altered === original) fail('the simulated copy error does not change an old page')
  const line = (original + ' ').repeat(3)
  const header = JSON.parse(printed(line, undefined, 1))
  const pages = []
  for (let k = 1; k <= header.pages; k++) pages.push(printed(line, k, 1))
  if (pages.length < 2) fail('the line must span several pages')
  if (pages.map(miscopy).join('\n') !== pages.join('\n')) fail('the simulated copy error changes a new page')
  if (e.frozenListAssemble(pages.map(miscopy), header.digest, e.sha256Hex) !== line) fail('assemble does not return the line')
  console.log('PASS')
} else if (mode === 'digest') {
  const line = 'one two "three" \\ four ~ five '.repeat(80)
  const header = JSON.parse(printed(line, undefined, 1))
  const pages = []
  for (let k = 1; k <= header.pages; k++) pages.push(printed(line, k, 1))
  if (e.frozenListAssemble(pages, header.digest, e.sha256Hex) !== line) fail('untouched pages are refused')
  const changed = pages.slice()
  changed[1] = changed[1].replace('one', 'ona')
  if (e.frozenListAssemble(changed, header.digest, e.sha256Hex) !== null) fail('a changed page is accepted')
  console.log('PASS')
}
JS
runcase() { node "$A/run.js" "$A/engine.js" "$REPO_ROOT" "$A/old-page.txt" "$1" 2>&1; }

OUT="$(runcase roundtrip)"
case "$OUT" in PASS) ok "page encoding: round trip holds for every escape character, each word that follows one included" ;; *) bad "page encoding: round trip ($OUT)" ;; esac
OUT="$(runcase nolettercode)"
case "$OUT" in PASS) ok "page encoding: no escape code is letter or digit, no page holds space, quote or backslash" ;; *) bad "page encoding: no letter code ($OUT)" ;; esac
OUT="$(runcase old)"
case "$OUT" in PASS) ok "page encoding: old-format pages still decode, the real page 2 of issue 1001 included" ;; *) bad "page encoding: old format ($OUT)" ;; esac
OUT="$(runcase copy)"
case "$OUT" in PASS) ok "page encoding: the copy error of the incident cannot happen to the pages printed now" ;; *) bad "page encoding: copy error ($OUT)" ;; esac
OUT="$(runcase digest)"
case "$OUT" in PASS) ok "page encoding: a page copied with one changed character is still refused by the digest" ;; *) bad "page encoding: digest ($OUT)" ;; esac

if [ $# -gt 0 ]; then case_verdict "$@"; exit $?; fi
echo "[test-frozen-list-pages] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
