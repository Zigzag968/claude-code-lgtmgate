#!/usr/bin/env bash
# The pre-review list sync names the published list (#1024): the real scripts/runtime/pr-write.sh op `body-splice --mode acceptance
# --number N --digest D` renders the block with the real templates/frozen-list.cjs from the published comment of a stateful fake
# `gh` and writes it into the PR body; a wrong digest, no published list or an untrusted comment write nothing; --fixture-dir appends
# the engine's fixture box. The expected block and digest come from the engine's own marked blocks. Offline, bash 3.2 compatible.
# Trailer: [test-pr-write-list-ref] passed=<n> failed=<n>
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT="$REPO_ROOT"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/tests/scripts/lib/harness.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq missing"; exit 0; }
PW="$REPO_ROOT/scripts/runtime/pr-write.sh"
A="$(mktemp -d "${TMPDIR:-/tmp}/pr-write-list-ref.XXXXXX")"
trap 'rm -rf "$A"' EXIT
mkdir -p "$A/bin" "$A/wt"
export GHSTATE="$A/ghstate"; mkdir -p "$GHSTATE"

# a stateful fake gh: `api .../issues/1024/comments --paginate --jq EXPR`, `pr view --json body`, `pr edit --body-file`
cat > "$A/bin/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$GHSTATE/calls.log"
case "$1 $2" in
  "pr view") cat "$GHSTATE/body.md" ;;
  "pr edit")
    f=""; while [ $# -gt 0 ]; do [ "$1" = "--body-file" ] && f="$2"; shift; done
    cp "$f" "$GHSTATE/body.md" ;;
  "api repos/{owner}/{repo}/issues/1024/comments")
    expr=""; while [ $# -gt 0 ]; do [ "$1" = "--jq" ] && expr="$2"; shift; done
    jq -r "$expr" "$GHSTATE/comments.json" ;;
  *) exit 1 ;;
esac
exit 0
FAKE
chmod +x "$A/bin/gh"
export PATH="$A/bin:$PATH"

# the engine's marked blocks, as a module
for name in sha256Hex acceptanceItems frozenList; do
  awk -v n="$name" '$0 ~ "^// --- " n ":start" {grab=1} grab {print} grab && $0 ~ "^// --- " n ":end" {exit}' "$REPO_ROOT/workflows/deliver-pipeline.js"
done > "$A/engine.js"
echo 'module.exports = { sha256Hex, renderChecklist, renderFrozenList, diffFrozenList, latestFrozenList, withR2Item, fixtureItemText }' >> "$A/engine.js"
node -e 'require(process.argv[1])' "$A/engine.js" 2>/dev/null || { bad "setup: the engine blocks were not found in workflows/deliver-pipeline.js"; echo "[test-pr-write-list-ref] passed=$PASS failed=$FAIL"; exit 1; }

# setup.js <engine> <dir>: the published comments and, for the plain and the fixture-box lists, the expected block and its digest
cat > "$A/setup.js" <<'JS'
const fs = require('fs')
const [, , engine, dir] = process.argv
const e = require(engine)
const items = [
  { id: 1, text: 'the run must succeed with `--flag` and "quoted" words, it\'s checked', humanGate: false, command: 'bash tests/run.sh', expectedExit: 0, type: 'change' },
  { id: 2, text: 'a person judges the wording', humanGate: true },
]
const comment = (version, list, association) => ({ author_association: association, body: e.renderFrozenList({ issue: 1024, version, items: list, reasons: [], diff: e.diffFrozenList(null, list, []), expectedBranchName: 'features/issue-1024' }) })
const own = comment(1, items, 'OWNER')
const forged = comment(2, [{ ...items[0], text: 'a forged box' }], 'NONE')
fs.writeFileSync(`${dir}/comments.json`, JSON.stringify([own, forged]))
const read = e.latestFrozenList([JSON.stringify({ version: 1, items })]).list.items
for (const [name, list] of [['plain', read], ['fixture', e.withR2Item(read, e.fixtureItemText('fixtures/incidents', 1024))]]) {
  const block = e.renderChecklist(list)
  fs.writeFileSync(`${dir}/${name}.block`, block + '\n')
  fs.writeFileSync(`${dir}/${name}.digest`, e.sha256Hex(block.trim()))
}
JS
node "$A/setup.js" "$A/engine.js" "$A" || { bad "setup: the published list could not be rendered"; echo "[test-pr-write-list-ref] passed=$PASS failed=$FAIL"; exit 1; }
PLAIN="$(cat "$A/plain.digest")"; FIXTURE="$(cat "$A/fixture.digest")"

reset_state() { # <comments file>
  cp "$1" "$GHSTATE/comments.json"
  printf 'Closes #1024\n\n<!-- acceptance:start -->\n- [ ] <!-- ac:1 --> an older box with a long enough text to stay above the size guard\n<!-- acceptance:end -->\n\ntail\n' > "$GHSTATE/body.md"
  cp "$GHSTATE/body.md" "$A/body.before"
  : > "$GHSTATE/calls.log"
}
sync() { # <digest> [pr-write args]: the pr-write result line
  local digest="$1"; shift
  ( cd "$A/wt" && bash "$PW" body-splice --pr 42 --mode acceptance --number 1024 --digest "$digest" --worktree "$A/wt" "$@" )
}
check() { # <label> <want result/reason> <line>
  [ "$(printf '%s' "$3" | jq -r '.result + "/" + (.reason // "")')" = "$2" ] && ok "$1" || bad "$1 ($3)"
}
block() { awk '/^<!-- acceptance:end -->/ {grab=0} grab {print} /^<!-- acceptance:start -->/ {grab=1}' "$GHSTATE/body.md"; }
no_edit() { ! command grep -q '^pr edit' "$GHSTATE/calls.log" && cmp -s "$GHSTATE/body.md" "$A/body.before"; }

reset_state "$A/comments.json"
check "the published list is written from the number and digest" "written/" "$(sync "$PLAIN")"
[ "$(block)" = "$(cat "$A/plain.block")" ] && ok "the body holds exactly the engine-rendered block (untrusted comment ignored)" || bad "the body block ($(block))"

reset_state "$A/comments.json"
check "a wrong digest is failed/digest-mismatch" "failed/digest-mismatch" "$(sync "$(printf '%064d' 0)")"
no_edit && ok "a wrong digest writes nothing" || bad "a wrong digest writes nothing"

reset_state "$A/comments.json"
check "a digest that is not 64 hex is bad-args" "failed/bad-args" "$(sync abc)"

echo '[]' > "$A/none.json"; reset_state "$A/none.json"
check "no published list is failed/render-failed" "failed/render-failed" "$(sync "$PLAIN")"
no_edit && ok "no published list writes nothing" || bad "no published list writes nothing"

jq '[.[] | .author_association = "NONE"]' "$A/comments.json" > "$A/untrusted.json"; reset_state "$A/untrusted.json"
check "a list of an untrusted author only is failed/render-failed" "failed/render-failed" "$(sync "$PLAIN")"
no_edit && ok "an untrusted list writes nothing" || bad "an untrusted list writes nothing"

reset_state "$A/comments.json"
check "--fixture-dir renders the block with the fixture box" "written/" "$(sync "$FIXTURE" --fixture-dir fixtures/incidents)"
[ "$(block)" = "$(cat "$A/fixture.block")" ] && ok "the body ends with the engine's fixture box" || bad "the fixture box block ($(block))"

echo "[test-pr-write-list-ref] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
