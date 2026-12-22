#!/usr/bin/env bash
# The frozen acceptance list as a published artifact (#753, P-03; #798): the real scripts/runtime/pr-write.sh op `frozen-list` renders
# the version from Sam's items file with the real templates/frozen-list.cjs, posts it against a stateful fake `gh` and reads it back by
# digest; one comment carries, per box, id, text, human-gate tag, command, expected code and type; a wrong digest writes nothing, an
# altered stored body is a readback mismatch, a body above 28000 bytes is posted once; a second post of the same version is skipped
# (marker-present); the same script reads back the HIGHEST version and ignores a lookalike marker (another issue, a mention after the
# first line, no fenced block). The expected digest comes from the engine's own marked blocks, as the engine computes it. Offline,
# bash 3.2 compatible.
# Trailer: [test-frozen-list] passed=<n> failed=<n>
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT="$REPO_ROOT"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/tests/scripts/lib/harness.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq missing"; exit 0; }
PW="$REPO_ROOT/scripts/runtime/pr-write.sh"
FL="$REPO_ROOT/templates/frozen-list.cjs"
A="$(mktemp -d "${TMPDIR:-/tmp}/frozen-list.XXXXXX")"
trap 'rm -rf "$A"' EXIT
mkdir -p "$A/bin" "$A/wt"
export GHSTATE="$A/ghstate"; mkdir -p "$GHSTATE"

# a stateful fake gh: `issue view --json comments`, `issue comment --body-file`, and `api .../comments --paginate --jq EXPR`
cat > "$A/bin/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$GHSTATE/calls.log"
[ -f "$GHSTATE/fail" ] && exit 1
# #806: a call that names acme/widgets uses its own comments file; with widgets-only, every call for another repository fails
CF="$GHSTATE/comments.json"
case "$*" in *acme/widgets*) CF="$GHSTATE/widgets.json" ;; *) [ -f "$GHSTATE/widgets-only" ] && exit 1 ;; esac
# fail-readback: the comment listing fails once a comment exists (the render, before the post, still reads)
[ -f "$GHSTATE/fail-readback" ] && [ "$1" = api ] && [ "$(jq 'length' "$GHSTATE/comments.json")" != 0 ] && exit 1
case "$1 $2" in
  "issue view") jq -c '{comments: .}' "$CF" ;;
  "issue comment")
    f=""; while [ $# -gt 0 ]; do [ "$1" = "--body-file" ] && f="$2"; shift; done
    jq --rawfile b "$f" '. + [{author_association: "OWNER", authorAssociation: "OWNER", body: $b}]' "$CF" > "$GHSTATE/comments.next" && mv "$GHSTATE/comments.next" "$CF" ;;
  "api repos/{owner}/{repo}/issues/753/comments"|"api repos/acme/widgets/issues/753/comments")
    expr=""; while [ $# -gt 0 ]; do [ "$1" = "--jq" ] && expr="$2"; shift; done
    jq -r "$expr" "$CF" ;;
esac
exit 0
FAKE
chmod +x "$A/bin/gh"
export PATH="$A/bin:$PATH"
echo '[]' > "$GHSTATE/comments.json"

# the engine's marked blocks, as a module
for name in sha256Hex acceptanceItems frozenList; do
  awk -v n="$name" '$0 ~ "^// --- " n ":start" {grab=1} grab {print} grab && $0 ~ "^// --- " n ":end" {exit}' "$REPO_ROOT/workflows/deliver-pipeline.js"
done > "$A/engine.js"
echo 'module.exports = { sha256Hex, numberItems, withContract, bindCommands, withR2Item, fixtureItemText, renderFrozenList, diffFrozenList, frozenListAssemble, frozenListPageChars, frozenListPageDecode, frozenListPagesHeader, frozenFileFingerprint, frozenItemsFileIssues, unescapedItemsData }' >> "$A/engine.js"
node -e 'require(process.argv[1])' "$A/engine.js" 2>/dev/null || { bad "setup: the engine blocks were not found in workflows/deliver-pipeline.js"; echo "[test-frozen-list] passed=$PASS failed=$FAIL"; exit 1; }

# expect.js <engine> <version> <items-file> <sam-file> <previous-items-file|->: the digest the engine sends, then the body size
cat > "$A/expect.js" <<'JS'
const fs = require('fs')
const [, , engine, version, itemsFile, samFile, previousFile] = process.argv
const e = require(engine)
const load = (file) => JSON.parse(fs.readFileSync(file, 'utf8'))
const build = (data) => e.bindCommands(e.withContract(e.numberItems(data.acceptanceItems), data.acceptanceItems), data.acceptanceItems, fs.readFileSync(samFile, 'utf8'))
const data = load(itemsFile)
const items = build(data)
const previous = previousFile === '-' ? null : { version: Number(version) - 1, items: build(load(previousFile)) }
const body = e.renderFrozenList({ issue: 753, version: Number(version), items, reasons: data.listChangeReasons, diff: e.diffFrozenList(previous, items, data.listChangeReasons), expectedBranchName: 'features/issue-753' })
process.stdout.write(`${e.sha256Hex(body.trimEnd())} ${Buffer.byteLength(body)}`)
JS

cat > "$A/items1.json" <<'JSON'
{ "acceptanceItems": [
  { "text": "the tests pass", "humanGate": false, "expectedExit": 0, "type": "change", "command": "bash tests/run.sh" },
  { "text": "the maintainer confirms the wording", "humanGate": true },
  { "text": "the guards pass", "humanGate": false, "expectedExit": 0, "type": "non-regression", "command": "node scripts/guards.cjs" }
], "listChangeReasons": [] }
JSON
node -e '
const fs = require("fs")
const d = JSON.parse(fs.readFileSync(process.argv[1]))
d.acceptanceItems[2].text = "the guards and the canonical net pass"
d.listChangeReasons = [{ id: 3, reason: "the net is part of the box", to: 3 }]
fs.writeFileSync(process.argv[2], JSON.stringify(d))
' "$A/items1.json" "$A/items2.json"
printf 'proof-command ac:1: bash tests/run.sh\nproof-command ac:3: node scripts/guards.cjs\n' > "$A/sam.md"

plans="$A/wt/.pipeline/plans"; mkdir -p "$plans"
use() { cp "$1" "$plans/issue-753-items.json"; cp "$A/sam.md" "$plans/issue-753-sam.md"; }
publish() { # <version> <digest> [pr-write args]: the pr-write result line
  local version="$1" digest="$2"; shift 2
  ( cd "$A/wt" && bash "$PW" frozen-list --number 753 --version "$version" --digest "$digest" --branch features/issue-753 --worktree "$A/wt" "$@" )
}
res() { jq -r '.result + "/" + (.reason // "")'; }
count() { jq 'length' "$GHSTATE/comments.json"; }
check() { # <label> <want result/reason> <line>
  [ "$(printf '%s' "$3" | res)" = "$2" ] && ok "$1" || bad "$1 ($3)"
}

use "$A/items1.json"
read -r DIGEST1 _ <<<"$(node "$A/expect.js" "$A/engine.js" 1 "$A/items1.json" "$A/sam.md" -)"
OTHER="$(printf '%064d' 0)"
check "a wrong digest is failed/digest-mismatch" "failed/digest-mismatch" "$(publish 1 "$OTHER")"
[ "$(count)" = 0 ] && ok "a wrong digest writes nothing" || bad "a wrong digest writes nothing"
check "a digest that is not 64 hex is bad-args" "failed/bad-args" "$(publish 1 abc)"
mv "$plans/issue-753-items.json" "$A/aside.json"
check "no items file is failed/render-failed" "failed/render-failed" "$(publish 1 "$DIGEST1")"
mv "$A/aside.json" "$plans/issue-753-items.json"

OUT="$(publish 1 "$DIGEST1")"
check "first post of version 1 is written and read back ($OUT)" "written/" "$OUT"
[ "$(count)" = 1 ] && ok "one comment on the issue" || bad "one comment on the issue"
MARK1="<!-- pipeline-frozen-list:issue-753 v=1 -->"
FIRST="$(jq -r '.[0].body' "$GHSTATE/comments.json" | head -n 1)"
[ "$FIRST" = "$MARK1" ] && ok "the comment starts with the version marker line" || bad "the comment starts with the version marker line ($FIRST)"

# the fenced json of the comment carries, per box, id, text, human-gate tag, command, expected code and type
jq -r '.[0].body' "$GHSTATE/comments.json" > "$A/body1.md"
node -e '
const fs = require("fs")
const body = fs.readFileSync(process.argv[1], "utf8").split("\n")
const open = body.indexOf("```json"); const close = body.indexOf("```", open + 1)
const data = JSON.parse(body.slice(open + 1, close).join("\n"))
const bad = []
const want = JSON.parse(fs.readFileSync(process.argv[2], "utf8")).acceptanceItems
if (data.version !== 1) bad.push("version")
if (data.expectedBranchName !== "features/issue-753") bad.push("expectedBranchName")
if (data.items.length !== want.length) bad.push("item count")
want.forEach((w, i) => {
  const got = data.items[i] || {}
  for (const key of ["text", "humanGate", "command", "expectedExit", "type"]) if (got[key] !== w[key]) bad.push("item " + (i + 1) + " " + key)
  if (got.id !== i + 1) bad.push("id " + (i + 1))
})
if (!Array.isArray(data.reasons) || !data.diff || !Array.isArray(data.diff.added)) bad.push("reasons/diff")
if (bad.length) { console.log(bad.join("; ")); process.exit(1) }
' "$A/body1.md" "$A/items1.json" > "$A/shape.out" 2>&1 && ok "the published json carries id, text, humanGate, command, expectedExit and type per box" || bad "the published json shape: $(cat "$A/shape.out")"

check "a second post of the same version is skipped (marker-present)" "skipped/marker-present" "$(publish 1 "$DIGEST1")"
[ "$(count)" = 1 ] && ok "still one comment after the second post" || bad "still one comment after the second post"

cp "$GHSTATE/comments.json" "$A/good.json"
jq '.[0].body |= gsub("\n"; "\r\n")' "$A/good.json" > "$GHSTATE/comments.json"
check "a stored body with CRLF line ends reads back by digest" "skipped/marker-present" "$(publish 1 "$DIGEST1")"
jq '.[0].body |= sub("the tests pass"; "the tests passed")' "$A/good.json" > "$GHSTATE/comments.json"
check "an altered stored body is failed/readback-mismatch" "failed/readback-mismatch" "$(publish 1 "$DIGEST1")"
cp "$A/good.json" "$GHSTATE/comments.json"

# version 2, with a reason for the modified box 3
use "$A/items2.json"
read -r DIGEST2 _ <<<"$(node "$A/expect.js" "$A/engine.js" 2 "$A/items2.json" "$A/sam.md" "$A/items1.json")"
OUT="$(publish 2 "$DIGEST2")"
check "version 2 is a second comment, compared with version 1, not a skip of it ($OUT)" "written/" "$OUT"
[ "$(count)" = 2 ] && ok "two comments: one per version" || bad "two comments: one per version"

# lookalikes the read must ignore: another issue's marker, the marker mentioned after the first line, a version 3 without a fenced block
LOOK1="$(printf '<!-- pipeline-frozen-list:issue-75 v=9 -->\nnot ours\n```json\n{"version":9,"items":[]}\n```\n')"
LOOK2="$(printf 'a note\n<!-- pipeline-frozen-list:issue-753 v=8 -->\n```json\n{"version":8,"items":[]}\n```\n')"
LOOK3="$(printf '<!-- pipeline-frozen-list:issue-753 v=3 -->\nno block here\n')"
for body in "$LOOK1" "$LOOK2" "$LOOK3"; do
  jq --arg b "$body" '. + [{author_association: "OWNER", authorAssociation: "OWNER", body: $b}]' "$GHSTATE/comments.json" > "$GHSTATE/comments.next" && mv "$GHSTATE/comments.next" "$GHSTATE/comments.json"
done
( cd "$A/wt" && node "$FL" read 753 ) > "$A/read.out" 2>&1
[ "$(wc -l < "$A/read.out" | tr -d ' ')" = 1 ] && ok "the read prints one line" || bad "the read prints one line ($(cat "$A/read.out"))"
[ "$(jq -r '.version' "$A/read.out")" = 2 ] && ok "the highest version comes back (2), lookalikes ignored" || bad "the highest version comes back ($(cat "$A/read.out"))"
[ "$(jq -c '[.items[].id]' "$A/read.out")" = "[1,2,3]" ] && [ "$(jq -r '.items[2].text' "$A/read.out")" = "the guards and the canonical net pass" ] && ok "the version 2 boxes come back, the modified box 3 included" || bad "the version 2 boxes come back ($(cat "$A/read.out"))"

# nothing published: no output, exit 0; a failing gh: the single error line
echo '[]' > "$GHSTATE/comments.json"
( cd "$A/wt" && node "$FL" read 753 ) > "$A/read-none.out" 2>&1; CODE=$?
[ "$CODE" = 0 ] && [ ! -s "$A/read-none.out" ] && ok "no version published: nothing printed, exit 0" || bad "no version published ($CODE, $(cat "$A/read-none.out"))"
: > "$GHSTATE/fail"
( cd "$A/wt" && node "$FL" read 753 ) > "$A/read-err.out" 2>&1
[ "$(cat "$A/read-err.out")" = "FROZEN-LIST-ERROR" ] && ok "a failing gh prints the single error line" || bad "a failing gh prints the single error line ($(cat "$A/read-err.out"))"
( cd "$A/wt" && node "$FL" read '../753' ) > "$A/read-arg.out" 2>&1
[ "$(cat "$A/read-arg.out")" = "FROZEN-LIST-ERROR" ] && ok "a non-numeric issue is refused with the error line" || bad "a non-numeric issue is refused ($(cat "$A/read-arg.out"))"

# a list whose body is above 28000 bytes: posted once from the rendered file, read back by digest
rm -f "$GHSTATE/fail"
echo '[]' > "$GHSTATE/comments.json"
node -e '
const filler = "the rendered output keeps every documented column in order, whatever the locale of the reader; "
const acceptanceItems = Array.from({ length: 30 }, (_, i) => ({ text: ("case " + (i + 1) + ": " + filler.repeat(10)).trim(), humanGate: false, expectedExit: 0, type: "change", command: "node check.cjs " + (i + 1) }))
require("fs").writeFileSync(process.argv[1], JSON.stringify({ acceptanceItems, listChangeReasons: [] }))
' "$A/large.json"
use "$A/large.json"
read -r DIGEST3 SIZE3 <<<"$(node "$A/expect.js" "$A/engine.js" 1 "$A/large.json" "$A/sam.md" -)"
OUT="$(publish 1 "$DIGEST3")"
check "a body of $SIZE3 bytes is written and read back" "written/" "$OUT"
[ "$SIZE3" -gt 28000 ] && [ "$(count)" = 1 ] && [ "$(jq -r '.[0].body' "$GHSTATE/comments.json" | wc -c | tr -d ' ')" -gt 28000 ] && ok "one comment above 28000 bytes" || bad "one comment above 28000 bytes (size $SIZE3, $(count) comment(s))"

# the post succeeds and the read back fails: never reported as written
echo '[]' > "$GHSTATE/comments.json"; : > "$GHSTATE/fail-readback"
use "$A/items1.json"
check "an unreadable comment after the post is failed/read-failed" "failed/read-failed" "$(publish 1 "$DIGEST1")"
rm -f "$GHSTATE/fail-readback"

# #809: --fixture-dir reaches the renderer: the published list ends with the engine's command-less fixture box
echo '[]' > "$GHSTATE/comments.json"
FXDIGEST="$(node -e '
const fs = require("fs")
const [engine, itemsFile, samFile] = process.argv.slice(1)
const e = require(engine)
const data = JSON.parse(fs.readFileSync(itemsFile, "utf8"))
const own = e.bindCommands(e.withContract(e.numberItems(data.acceptanceItems), data.acceptanceItems), data.acceptanceItems, fs.readFileSync(samFile, "utf8"))
const items = e.withR2Item(own, e.fixtureItemText("fixtures/incidents", 753))
const body = e.renderFrozenList({ issue: 753, version: 1, items, reasons: data.listChangeReasons, diff: e.diffFrozenList(null, items, data.listChangeReasons), expectedBranchName: "features/issue-753" })
process.stdout.write(e.sha256Hex(body.trimEnd()))
' "$A/engine.js" "$A/items1.json" "$A/sam.md")"
OUT="$(publish 1 "$FXDIGEST" --fixture-dir fixtures/incidents)"
check "with --fixture-dir the list of the matching digest is written ($OUT)" "written/" "$OUT"
LAST="$(jq -r '.[0].body' "$GHSTATE/comments.json" | awk '/^```json$/ {grab=1; next} /^```$/ {grab=0} grab' | jq -c '.items[-1]')"
[ "$(printf '%s' "$LAST" | jq -r '.id == 4 and (has("command") | not) and (.text | startswith("fixture `fixtures/incidents/753-*.json` present"))')" = true ] \
  && ok "the stored comment ends with the command-less fixture item" || bad "the stored comment ends with the command-less fixture item ($LAST)"

# #881: Sam wrote the items file with the backslash of each non-ASCII escape doubled; the engine holds the characters
published() { jq -r '.[0].body' "$GHSTATE/comments.json" | awk '/^```json$/ {grab=1; next} /^```$/ {grab=0} grab' | jq -c '[.items[].command]'; }
cat > "$A/uni-source.json" <<'JSON'
{ "acceptanceItems": [
  { "text": "the café folder is listed", "humanGate": false, "expectedExit": 0, "type": "change", "command": "ls café" },
  { "text": "the kelvin folder is listed", "humanGate": false, "expectedExit": 0, "type": "change", "command": "ls éàK" }
], "listChangeReasons": [] }
JSON
node -e '
const fs = require("fs")
const [source, literal, doubled, sam] = process.argv.slice(1)
const data = JSON.parse(fs.readFileSync(source, "utf8"))
const text = JSON.stringify(data)
fs.writeFileSync(literal, text)
fs.writeFileSync(doubled, text.replace(/[^\x00-\x7f]/g, (c) => "\\\\u" + c.charCodeAt(0).toString(16).padStart(4, "0")))
fs.writeFileSync(sam, data.acceptanceItems.map((x, i) => "proof-command ac:" + (i + 1) + ": " + x.command + "\n").join(""))
' "$A/uni-source.json" "$A/uni.json" "$A/uni-doubled.json" "$A/uni-sam.md"
read -r DIGESTU _ <<<"$(node "$A/expect.js" "$A/engine.js" 1 "$A/uni.json" "$A/uni-sam.md" -)"
echo '[]' > "$GHSTATE/comments.json"
cp "$A/uni-doubled.json" "$plans/issue-753-items.json"; cp "$A/uni-sam.md" "$plans/issue-753-sam.md"
OUT="$(publish 1 "$DIGESTU")"
WANTU="$(jq -c '[.acceptanceItems[].command]' "$A/uni.json")"
[ "$(printf '%s' "$OUT" | res)" = "written/" ] && [ "$(published)" = "$WANTU" ] \
  && ok "#881 doubled escapes publish and read back" || bad "#881 doubled escapes publish and read back ($OUT)"
echo '[]' > "$GHSTATE/comments.json"
check "#881 doubled escapes with another digest are still failed/digest-mismatch" "failed/digest-mismatch" "$(publish 1 "$OTHER")"
[ "$(count)" = 0 ] && ok "#881 nothing written on that mismatch" || bad "#881 nothing written on that mismatch"

# a command that really holds the six characters is published as written
cat > "$A/real.json" <<'JSON'
{ "acceptanceItems": [
  { "text": "the escape is in the notes", "humanGate": false, "expectedExit": 0, "type": "change", "command": "command grep -F '\\u00e9' notes.md" }
], "listChangeReasons": [] }
JSON
printf '%s\n' "proof-command ac:1: command grep -F 'é' notes.md" > "$A/real-sam.md"
read -r DIGESTR _ <<<"$(node "$A/expect.js" "$A/engine.js" 1 "$A/real.json" "$A/real-sam.md" -)"
cp "$A/real.json" "$plans/issue-753-items.json"; cp "$A/real-sam.md" "$plans/issue-753-sam.md"
OUT="$(publish 1 "$DIGESTR")"
[ "$(printf '%s' "$OUT" | res)" = "written/" ] && [ "$(published)" = "$(jq -c '[.acceptanceItems[].command]' "$A/real.json")" ] \
  && ok "#881 a literal escape sequence in a command is kept" || bad "#881 a literal escape sequence in a command is kept ($OUT)"

# #806: --repo reaches every read and write of the op (the fake gh answers only for acme/widgets, every other repository fails)
echo '[]' > "$GHSTATE/comments.json"; cp "$A/good.json" "$GHSTATE/widgets.json"; : > "$GHSTATE/widgets-only"
use "$A/items2.json"
OUT="$(publish 2 "$DIGEST2" --repo acme/widgets)"
check "--repo acme/widgets: version 2 is written there ($OUT)" "written/" "$OUT"
[ "$(jq 'length' "$GHSTATE/widgets.json")" = 2 ] && [ "$(count)" = 0 ] && ok "--repo acme/widgets: one comment appended there, none in the default repository" || bad "--repo acme/widgets: one comment appended there, none in the default repository ($(jq 'length' "$GHSTATE/widgets.json") / $(count))"
OUT="$(publish 2 "$DIGEST2")"
[ "$(printf '%s' "$OUT" | jq -r .result)" = failed ] && ok "--repo acme/widgets: without it the default repository is used and fails" || bad "--repo acme/widgets: without it the default repository is used and fails ($OUT)"
[ "$(jq 'length' "$GHSTATE/widgets.json")" = 2 ] && ok "--repo acme/widgets: nothing more written there" || bad "--repo acme/widgets: nothing more written there"
rm -f "$GHSTATE/widgets-only"

# #804: a list above 3000 code points is read in pages
cat > "$A/paged-make.js" <<'JS'
const fs = require('fs')
const filler = 'quotes " and backslashes \\ and a tilde ~ and café — and spaces; '
const items = Array.from({ length: 12 }, (_, i) => ({ id: i + 1, text: ('case ' + (i + 1) + ': ' + filler.repeat(3)).trim(), humanGate: false, expectedExit: 0, type: 'change', command: 'command grep -F "é — x" f' + (i + 1) }))
const body = '<!-- pipeline-frozen-list:issue-753 v=1 -->\nAgent note\n\n```json\n' + JSON.stringify({ version: 1, items }) + '\n```\n'
fs.writeFileSync(process.argv[2], JSON.stringify([{ author_association: 'OWNER', body }]))
fs.writeFileSync(process.argv[3], JSON.stringify(items))
JS
node "$A/paged-make.js" "$A/paged-comments.json" "$A/paged-items.json"
cp "$A/paged-comments.json" "$GHSTATE/comments.json"
( cd "$A/wt" && node "$FL" read 753 ) > "$A/paged-header.out" 2>&1
cat > "$A/paged-check.js" <<'JS'
const fs = require('fs'), cp = require('child_process')
const [, , fl, wt, header, expected, engineFile] = process.argv
const e = require(engineFile)
const head = JSON.parse(fs.readFileSync(header, 'utf8'))
const fail = (why) => { console.log(why); process.exit(1) }
if (!(head.pages >= 2) || Object.keys(head).length !== 2) fail('header ' + JSON.stringify(head))
const chunks = []
for (let k = 1; k <= head.pages; k++) {
  const page = cp.execFileSync('node', [fl, 'read', '753', String(k)], { cwd: wt, encoding: 'utf8' }).trim()
  if (page === '' || page.includes(' ') || page.includes('"') || page.includes('\\')) fail('page ' + k + ' is not plain')
  chunks.push(page)
}
const line = e.frozenListAssemble(chunks, head.digest, e.sha256Hex)
if (line === null) fail('the pages do not join to the digest')
if (JSON.stringify(JSON.parse(line).items) !== fs.readFileSync(expected, 'utf8')) fail('items differ')
if (e.frozenListAssemble(chunks.map((c, i) => (i === 1 ? 'x' + c.slice(1) : c)), head.digest, e.sha256Hex) !== null) fail('an altered page was accepted')
if (e.frozenListPageDecode('a~z') !== null || e.frozenListPageDecode('a~') !== null) fail('a bad escape was decoded')
if (e.frozenListPagesHeader([JSON.stringify(head)]) === null || e.frozenListPagesHeader([line]) !== null) fail('header detection')
JS
node "$A/paged-check.js" "$FL" "$A/wt" "$A/paged-header.out" "$A/paged-items.json" "$A/engine.js" > "$A/paged.out" 2>&1 \
  && ok "paged read reassembles: header, plain pages decoded and joined to the digest, an altered page refused" || bad "paged read reassembles ($(cat "$A/paged.out"))"
( cd "$A/wt" && node "$FL" read 753 99 ) > "$A/paged-range.out" 2>&1
[ "$(cat "$A/paged-range.out")" = "FROZEN-LIST-ERROR" ] && ok "paged read reassembles: a page out of range prints the error line" || bad "paged read reassembles: out of range ($(cat "$A/paged-range.out"))"
( cd "$A/wt" && node "$FL" read 753 0 ) > "$A/paged-zero.out" 2>&1
[ "$(cat "$A/paged-zero.out")" = "FROZEN-LIST-ERROR" ] && ok "paged read reassembles: page 0 prints the error line" || bad "paged read reassembles: page 0 ($(cat "$A/paged-zero.out"))"
# #976: an altered page is refused at every round
( cd "$A/wt" && node "$FL" read 753 - 1 ) > "$A/paged-header1.out" 2>&1
cat > "$A/paged-check1.js" <<'JS'
const fs = require('fs'), cp = require('child_process')
const [, , fl, wt, header0, header1, expected, engineFile] = process.argv
const e = require(engineFile)
const h0 = JSON.parse(fs.readFileSync(header0, 'utf8')), h1 = JSON.parse(fs.readFileSync(header1, 'utf8'))
const fail = (why) => { console.log(why); process.exit(1) }
if (!(h1.pages > h0.pages)) fail('round 1 has no more pages than round 0: ' + h1.pages + ' / ' + h0.pages)
if (h1.digest !== h0.digest) fail('the digest moved between rounds')
if (e.frozenListPageChars() !== 3000 || e.frozenListPageChars(0) !== 3000 || e.frozenListPageChars(1) !== 1000) fail('page sizes')
const read = (round, header) => {
  const chunks = []
  for (let k = 1; k <= header.pages; k++) {
    const page = cp.execFileSync('node', [fl, 'read', '753', String(k), String(round)], { cwd: wt, encoding: 'utf8' }).trim()
    if (page === '' || page.includes(' ') || page.includes('"') || page.includes('\\')) fail('page ' + k + ' is not plain at round ' + round)
    if (Array.from(e.frozenListPageDecode(page)).length > e.frozenListPageChars(round)) fail('page ' + k + ' too long at round ' + round)
    chunks.push(page)
  }
  return chunks
}
for (const [round, header] of [[0, h0], [1, h1]]) {
  const chunks = read(round, header)
  const line = e.frozenListAssemble(chunks, header.digest, e.sha256Hex)
  if (line === null) fail('round ' + round + ': the pages do not join to the digest')
  if (JSON.stringify(JSON.parse(line).items) !== fs.readFileSync(expected, 'utf8')) fail('round ' + round + ': items differ')
  chunks.forEach((c, i) => { if (e.frozenListAssemble(chunks.map((x, j) => (j === i ? 'x' + x.slice(1) : x)), header.digest, e.sha256Hex) !== null) fail('round ' + round + ': an altered page ' + (i + 1) + ' was accepted') })
}
JS
node "$A/paged-check1.js" "$FL" "$A/wt" "$A/paged-header.out" "$A/paged-header1.out" "$A/paged-items.json" "$A/engine.js" > "$A/paged1.out" 2>&1 \
  && ok "round 1: shorter pages join to the same digest, an altered page is refused at round 0 and round 1" || bad "round 1 pages ($(cat "$A/paged1.out"))"
( cd "$A/wt" && node "$FL" read 753 - 2 ) > "$A/round-bad.out" 2>&1
[ "$(cat "$A/round-bad.out")" = "FROZEN-LIST-ERROR" ] && ok "round 1: a round other than 0 or 1 prints the error line" || bad "round 1: bad round ($(cat "$A/round-bad.out"))"
( cd "$A/wt" && node "$FL" read 753 1 x ) > "$A/round-bad2.out" 2>&1
[ "$(cat "$A/round-bad2.out")" = "FROZEN-LIST-ERROR" ] && ok "round 1: a non-digit round prints the error line" || bad "round 1: non-digit round ($(cat "$A/round-bad2.out"))"
# a list within one page keeps printing its one line, whatever page is asked for is an error
cp "$A/good.json" "$GHSTATE/comments.json"
( cd "$A/wt" && node "$FL" read 753 ) > "$A/small.out" 2>&1
[ "$(jq -r '.version' "$A/small.out")" = 1 ] && [ "$(jq 'has("pages")' "$A/small.out")" = false ] && ok "paged read reassembles: a list within one page prints the unchanged single line" || bad "paged read reassembles: small list ($(cat "$A/small.out"))"

# #749: a raw em dash and ellipsis in a command and a text publish with the engine's digest and read back with the same commands
cat > "$A/dash.json" <<'JSON'
{ "acceptanceItems": [
  { "text": "the verdict reads PASS — T749…", "humanGate": false, "expectedExit": 0, "type": "change", "command": "command grep -F 'PASS — T749…' out.md" },
  { "text": "the guards pass", "humanGate": false, "expectedExit": 0, "type": "non-regression", "command": "node scripts/guards.cjs" }
], "listChangeReasons": [] }
JSON
printf '%s\n' "proof-command ac:1: command grep -F 'PASS — T749…' out.md" "proof-command ac:2: node scripts/guards.cjs" > "$A/dash-sam.md"
read -r DIGESTD _ <<<"$(node "$A/expect.js" "$A/engine.js" 1 "$A/dash.json" "$A/dash-sam.md" -)"
echo '[]' > "$GHSTATE/comments.json"
cp "$A/dash.json" "$plans/issue-753-items.json"; cp "$A/dash-sam.md" "$plans/issue-753-sam.md"
OUT="$(publish 1 "$DIGESTD")"
( cd "$A/wt" && node "$FL" read 753 ) > "$A/dash-read.out" 2>&1
[ "$(printf '%s' "$OUT" | res)" = "written/" ] && [ "$(jq -c '[.items[].command]' "$A/dash-read.out")" = "$(jq -c '[.acceptanceItems[].command]' "$A/dash.json")" ] \
  && [ "$(cd "$A/wt" && node "$FL" verify 753 1 "$DIGESTD")" = ok ] \
  && ok "em dash publishes and reads back with the same commands and digest" || bad "em dash publishes and reads back ($OUT / $(cat "$A/dash-read.out"))"

# #804: the FILE-ITEMS line of plan-digest.cjs, the fingerprint of the items data file
PD="$REPO_ROOT/templates/plan-digest.cjs"
cat > "$A/fp.js" <<'JS'
const fs = require('fs')
const [, , engineFile, file] = process.argv
const e = require(engineFile)
const data = JSON.parse(fs.readFileSync(file, 'utf8'))
const fp = e.frozenFileFingerprint(data, e.sha256Hex)
process.stdout.write(`FILE-ITEMS ${fp.digest} ${fp.digest} ${fp.boxes.join(',')} ${fp.reasons}`)
JS
fileitems() { ( cd "$A/wt" && node "$PD" 753 ) | sed -n 3p; }
cp "$A/dash.json" "$plans/issue-753-items.json"
[ "$(cd "$A/wt" && node "$PD" 753 | wc -l | tr -d ' ')" = 3 ] && ok "FILE-ITEMS: plan-digest prints a third line after the two digests" || bad "FILE-ITEMS: plan-digest prints a third line"
[ "$(fileitems)" = "$(node "$A/fp.js" "$A/engine.js" "$A/dash.json")" ] && ok "FILE-ITEMS: equal to the engine's fingerprint for a matching file" || bad "FILE-ITEMS: matching file ($(fileitems))"
sed 's/PASS — T749…/PASS - T749.../' "$A/dash.json" > "$A/dash-hyphen.json"
cp "$A/dash-hyphen.json" "$plans/issue-753-items.json"
WANTD="$(node "$A/fp.js" "$A/engine.js" "$A/dash.json")"
GOTD="$(fileitems)"
read -r _ WD _ WB _ <<<"$WANTD"
read -r _ GD _ GB _ <<<"$GOTD"
[ "$GD" != "$WD" ] && [ "${GB%%,*}" != "${WB%%,*}" ] && [ "${GB#*,}" = "${WB#*,}" ] && ok "FILE-ITEMS: a file with the em dash replaced by a hyphen differs by its digest and by box 1 only" || bad "FILE-ITEMS: hyphen file ($GOTD vs $WANTD)"
cp "$A/uni-doubled.json" "$plans/issue-753-items.json"
read -r _ GD GE _ <<<"$(fileitems)"
read -r _ UD _ <<<"$(node "$A/fp.js" "$A/engine.js" "$A/uni.json")"
[ "$GD" != "$UD" ] && [ "$GE" = "$UD" ] && ok "FILE-ITEMS: a doubled-escape file is equal through the second digest" || bad "FILE-ITEMS: doubled-escape file"
rm -f "$plans/issue-753-items.json"
[ "$(fileitems)" = "FILE-ITEMS -" ] && ok "FILE-ITEMS: a missing file prints FILE-ITEMS -" || bad "FILE-ITEMS: missing file ($(fileitems))"
# the engine's refusal names the box and the character, and stays silent on a match and on an absent line
cat > "$A/issues.js" <<'JS'
const fs = require('fs')
const [, , engineFile, returnedFile, line] = process.argv
const e = require(engineFile)
const data = JSON.parse(fs.readFileSync(returnedFile, 'utf8'))
const out = e.frozenItemsFileIssues({ issue: 753, entries: data.acceptanceItems, reasons: data.listChangeReasons, line, hash: e.sha256Hex })
process.stdout.write(JSON.stringify(out))
JS
OUT="$(node "$A/issues.js" "$A/engine.js" "$A/dash.json" "$GOTD")"
case "$OUT" in *'ac:1 '*'U+2014'*'U+2026'*'plan-not-conforming'*) ok "FILE-ITEMS: the refusal names ac:1, U+2014 and U+2026 and points to plan-not-conforming" ;; *) bad "FILE-ITEMS: refusal ($OUT)" ;; esac
[ "$(node "$A/issues.js" "$A/engine.js" "$A/dash.json" "$WANTD")" = "[]" ] && [ "$(node "$A/issues.js" "$A/engine.js" "$A/dash.json" "FILE-ITEMS -")" = "[]" ] && [ "$(node "$A/issues.js" "$A/engine.js" "$A/dash.json" "")" = "[]" ] && ok "FILE-ITEMS: a match, a dash line and an absent line are not refused" || bad "FILE-ITEMS: silent cases"

echo "[test-frozen-list] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
