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
# fail-readback: the comment listing fails once a comment exists (the render, before the post, still reads)
[ -f "$GHSTATE/fail-readback" ] && [ "$1" = api ] && [ "$(jq 'length' "$GHSTATE/comments.json")" != 0 ] && exit 1
case "$1 $2" in
  "issue view") jq -c '{comments: .}' "$GHSTATE/comments.json" ;;
  "issue comment")
    f=""; while [ $# -gt 0 ]; do [ "$1" = "--body-file" ] && f="$2"; shift; done
    jq --rawfile b "$f" '. + [{body: $b}]' "$GHSTATE/comments.json" > "$GHSTATE/comments.next" && mv "$GHSTATE/comments.next" "$GHSTATE/comments.json" ;;
  "api repos/{owner}/{repo}/issues/753/comments")
    expr=""; while [ $# -gt 0 ]; do [ "$1" = "--jq" ] && expr="$2"; shift; done
    jq -r "$expr" "$GHSTATE/comments.json" ;;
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
echo 'module.exports = { sha256Hex, numberItems, withContract, bindCommands, withR2Item, fixtureItemText, renderFrozenList, diffFrozenList }' >> "$A/engine.js"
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
  jq --arg b "$body" '. + [{body: $b}]' "$GHSTATE/comments.json" > "$GHSTATE/comments.next" && mv "$GHSTATE/comments.next" "$GHSTATE/comments.json"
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

echo "[test-frozen-list] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
