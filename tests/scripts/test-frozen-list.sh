#!/usr/bin/env bash
# The frozen acceptance list as a published artifact (#753, P-03): the real scripts/runtime/pr-write.sh `issue-comment` posts the
# rendered version through `--body-b64` against a stateful fake `gh`; one comment carries, per box, id, text, human-gate tag, command,
# expected code and type; a second post of the same version is skipped (marker-present); the real templates/frozen-list.cjs reads back
# the HIGHEST version and ignores a lookalike marker (another issue, a mention after the first line, no fenced block). The body comes from
# the engine's own frozenList block (extracted by marker), never rebuilt by hand. Offline, bash 3.2 compatible.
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

# the engine's frozenList block, as a module
awk '/^\/\/ --- frozenList:start/ {grab=1} grab {print} /^\/\/ --- frozenList:end/ {exit}' "$REPO_ROOT/workflows/deliver-pipeline.js" > "$A/engine.js"
[ -s "$A/engine.js" ] || { bad "setup: the frozenList block was not found in workflows/deliver-pipeline.js"; echo "[test-frozen-list] passed=$PASS failed=$FAIL"; exit 1; }
echo 'module.exports = { renderFrozenList, diffFrozenList, frozenListMarker }' >> "$A/engine.js"

# render <version> <items-json-file> <reasons-json> <previous-json|null>: prints the comment body as ONE base64 token
cat > "$A/render.js" <<'JS'
const fs = require('fs')
const { renderFrozenList, diffFrozenList } = require(process.argv[2])
const version = Number(process.argv[3])
const items = JSON.parse(fs.readFileSync(process.argv[4], 'utf8'))
const reasons = JSON.parse(process.argv[5])
const previous = JSON.parse(process.argv[6])
const diff = diffFrozenList(previous, items, reasons)
process.stdout.write(Buffer.from(renderFrozenList({ issue: 753, version, items, reasons, diff }), 'utf8').toString('base64'))
JS

cat > "$A/items1.json" <<'JSON'
[
  { "id": 1, "text": "the tests pass", "humanGate": false, "expectedExit": 0, "type": "change", "command": "bash tests/run.sh" },
  { "id": 2, "text": "the maintainer confirms the wording", "humanGate": true },
  { "id": 3, "text": "the guards pass", "humanGate": false, "expectedExit": 0, "type": "non-regression", "command": "node scripts/guards.cjs" }
]
JSON
node -e 'const i=JSON.parse(require("fs").readFileSync(process.argv[1]));i.pop();i.push({id:3,text:"the guards and the canonical net pass",humanGate:false,expectedExit:0,type:"non-regression",command:"node scripts/guards.cjs"});require("fs").writeFileSync(process.argv[2],JSON.stringify(i))' "$A/items1.json" "$A/items2.json"

post() { # <token>: the pr-write issue-comment result line
  ( cd "$A/wt" && bash "$PW" issue-comment --number 753 --marker "$2" --body-b64 "$1" --worktree "$A/wt" )
}
res() { jq -r '.result + "/" + (.reason // "")'; }

TOKEN1="$(node "$A/render.js" "$A/engine.js" 1 "$A/items1.json" '[]' null)"
MARK1="$(node -e 'const m=require(process.argv[1]);process.stdout.write(m.frozenListMarker(753,1))' "$A/engine.js")"
OUT="$(post "$TOKEN1" "$MARK1")"
[ "$(printf '%s' "$OUT" | res)" = "written/" ] && ok "first post of version 1 is written ($OUT)" || bad "first post of version 1 is written ($OUT)"
[ "$(jq 'length' "$GHSTATE/comments.json")" = 1 ] && ok "one comment on the issue" || bad "one comment on the issue"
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
const want = JSON.parse(fs.readFileSync(process.argv[2], "utf8"))
if (data.version !== 1) bad.push("version")
if (data.items.length !== want.length) bad.push("item count")
want.forEach((w, i) => { if (JSON.stringify(data.items[i]) !== JSON.stringify(w)) bad.push("item " + w.id + " " + JSON.stringify(data.items[i])) })
if (!data.items.every((it) => typeof it.humanGate === "boolean")) bad.push("humanGate")
if (data.items[0].command !== "bash tests/run.sh" || data.items[0].expectedExit !== 0 || data.items[0].type !== "change") bad.push("contract fields of box 1")
if (data.items[1].humanGate !== true || "command" in data.items[1]) bad.push("the human-gate box carries no command")
if (!Array.isArray(data.reasons) || !data.diff || !Array.isArray(data.diff.added)) bad.push("reasons/diff")
if (bad.length) { console.log(bad.join("; ")); process.exit(1) }
' "$A/body1.md" "$A/items1.json" > "$A/shape.out" 2>&1 && ok "the published json carries id, text, humanGate, command, expectedExit and type per box" || bad "the published json shape: $(cat "$A/shape.out")"

OUT="$(post "$TOKEN1" "$MARK1")"
[ "$(printf '%s' "$OUT" | res)" = "skipped/marker-present" ] && ok "a second post of the same version is skipped (marker-present)" || bad "a second post of the same version is skipped ($OUT)"
[ "$(jq 'length' "$GHSTATE/comments.json")" = 1 ] && ok "still one comment after the second post" || bad "still one comment after the second post"

OUT="$(post '!!!' "$MARK1")"
[ "$(printf '%s' "$OUT" | res)" = "failed/bad-args" ] && ok "a token that decodes to nothing is bad-args" || bad "a token that decodes to nothing is bad-args ($OUT)"

# version 2, with a reason for the modified box 3
PREV="$(node -e 'process.stdout.write(JSON.stringify({version:1,items:JSON.parse(require("fs").readFileSync(process.argv[1]))}))' "$A/items1.json")"
TOKEN2="$(node "$A/render.js" "$A/engine.js" 2 "$A/items2.json" '[{"id":3,"reason":"the net is part of the box","to":3}]' "$PREV")"
MARK2="$(node -e 'const m=require(process.argv[1]);process.stdout.write(m.frozenListMarker(753,2))' "$A/engine.js")"
OUT="$(post "$TOKEN2" "$MARK2")"
[ "$(printf '%s' "$OUT" | res)" = "written/" ] && ok "version 2 is a second comment, not a skip of version 1 ($OUT)" || bad "version 2 is written ($OUT)"
[ "$(jq 'length' "$GHSTATE/comments.json")" = 2 ] && ok "two comments: one per version" || bad "two comments: one per version"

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

echo "[test-frozen-list] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
