#!/usr/bin/env bash
# The changed paths of a pull request as a paged read (#990): the real templates/pr-files.cjs against a fake `gh pr view`. A short list
# is printed as ONE compact JSON array line; a long list of similar paths as a pages header `{"pages":P,"digest":...}` then the encoded
# pages (3000 characters, 1000 at round 1), and the decoded pages joined hash to the header digest; 100 entries or more (gh's cap)
# print PR-FILES-UNKNOWN, a failing gh PR-FILES-ERROR; the repository is passed to gh as -R. The frozen list read prints the same bytes
# as before the shared paging helper. Offline, bash 3.2 compatible.
# Trailer: [test-pr-files] passed=<n> failed=<n>
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT="$REPO_ROOT"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/tests/scripts/lib/harness.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq missing"; exit 0; }
PF="$REPO_ROOT/templates/pr-files.cjs"
FL="$REPO_ROOT/templates/frozen-list.cjs"
A="$(mktemp -d "${TMPDIR:-/tmp}/pr-files.XXXXXX")"
trap 'rm -rf "$A"' EXIT
mkdir -p "$A/bin"
export GHSTATE="$A/ghstate"; mkdir -p "$GHSTATE"

# a fake gh: `pr view <n> [-R repo] --json files --jq EXPR` answers EXPR over {files:[{path}]} built from $GHSTATE/paths.json
cat > "$A/bin/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$GHSTATE/calls.log"
[ -f "$GHSTATE/fail" ] && exit 1
if [ "$1 $2" = "pr view" ]; then
  expr=""; while [ $# -gt 0 ]; do [ "$1" = "--jq" ] && expr="$2"; shift; done
  jq -c '{files: map({path: .})}' "$GHSTATE/paths.json" | jq -c "$expr"
  exit 0
fi
exit 1
FAKE
chmod +x "$A/bin/gh"
export PATH="$A/bin:$PATH"

# the engine's page helpers, as the engine computes them
for name in sha256Hex frozenList; do
  awk -v n="$name" '$0 ~ "^// --- " n ":start" {grab=1} grab {print} grab && $0 ~ "^// --- " n ":end" {exit}' "$REPO_ROOT/workflows/deliver-pipeline.js"
done > "$A/engine.js"
echo 'module.exports = { sha256Hex, frozenListAssemble, frozenListPagesHeader }' >> "$A/engine.js"

# assemble.js <engine> <header-file> <page-file>...: the line the pages stand for (empty when the digest does not match)
cat > "$A/assemble.js" <<'JS'
const fs = require('fs')
const [, , engineFile, headerFile, ...pageFiles] = process.argv
const e = require(engineFile)
const header = e.frozenListPagesHeader([fs.readFileSync(headerFile, 'utf8')])
const chunks = pageFiles.map((f) => fs.readFileSync(f, 'utf8').trim())
const line = header ? e.frozenListAssemble(chunks, header.digest, e.sha256Hex) : null
process.stdout.write(line === null ? '' : line + '\n')
JS

# 12 similar short paths: one page, printed as the compact array
node -e 'process.stdout.write(JSON.stringify(Array.from({length: 12}, (_, i) => `tests/scripts/lib/case-${i}.sh`)))' > "$GHSTATE/paths.json"
OUT="$(cd "$A" && node "$PF" read 7 - 0)"
[ "$OUT" = "$(jq -c '.' "$GHSTATE/paths.json")" ] && ok "12 short paths: one compact array line, in order" || bad "short list ($OUT)"
OUT="$(cd "$A" && node "$PF" read 7 - 0 acme/widgets)"
command grep -F -q -- '-R acme/widgets' "$GHSTATE/calls.log" && ok "the repository is passed to gh as -R" || bad "repository not passed"

# 40 similar long paths (about 3500 characters): 2 pages at round 0, 4 at round 1; the decoded pages hash to the header digest
node -e 'process.stdout.write(JSON.stringify(Array.from({length: 40}, (_, i) => `tests/scripts/lib/a-rather-long-directory-name-for-similar-paths/case-number-${String(i).padStart(3, "0")}.sh`)))' > "$GHSTATE/paths.json"
for round in 0 1; do
  (cd "$A" && node "$PF" read 7 - "$round") > "$A/header-$round"
  PAGES="$(jq -r '.pages' "$A/header-$round")"
  want=2; [ "$round" = 1 ] && want=4
  [ "$PAGES" -ge "$want" ] && ok "round $round: a long list prints a pages header (pages=$PAGES)" || bad "round $round header ($(cat "$A/header-$round"))"
  files=()
  k=1
  while [ "$k" -le "$PAGES" ]; do
    (cd "$A" && node "$PF" read 7 "$k" "$round") > "$A/page-$round-$k"
    files+=("$A/page-$round-$k")
    k=$((k+1))
  done
  GOT="$(node "$A/assemble.js" "$A/engine.js" "$A/header-$round" "${files[@]}")"
  [ "$GOT" = "$(jq -c '.' "$GHSTATE/paths.json")" ] && ok "round $round: the encoded pages assemble to the whole list, whole checked by the digest" || bad "round $round assemble"
  # a copy that drops one path inside a page is refused, never read as a shorter list
  node -e 'const fs=require("fs");const f=process.argv[1];const t=fs.readFileSync(f,"utf8");const i=t.indexOf("case-number-");fs.writeFileSync(f,t.slice(0,i)+t.slice(i+1))' "$A/page-$round-1"
  GOT="$(node "$A/assemble.js" "$A/engine.js" "$A/header-$round" "${files[@]}")"
  [ -z "$GOT" ] && ok "round $round: a page with one character dropped does not match the digest, refused" || bad "round $round tampered page accepted"
done

# 100 entries or more (gh's cap): unknown
node -e 'process.stdout.write(JSON.stringify(Array.from({length: 100}, (_, i) => `f${i}.md`)))' > "$GHSTATE/paths.json"
[ "$(cd "$A" && node "$PF" read 7 - 0)" = "PR-FILES-UNKNOWN" ] && ok "100 entries: PR-FILES-UNKNOWN" || bad "100 entries"

# a failing gh, a bad argument: PR-FILES-ERROR, exit 0
touch "$GHSTATE/fail"
OUT="$(cd "$A" && node "$PF" read 7 - 0)"; RC=$?
{ [ "$OUT" = "PR-FILES-ERROR" ] && [ "$RC" = 0 ]; } && ok "failing gh: PR-FILES-ERROR, exit 0" || bad "failing gh ($OUT, $RC)"
rm -f "$GHSTATE/fail"
[ "$(cd "$A" && node "$PF" read x - 0)" = "PR-FILES-ERROR" ] && ok "a non-numeric pr: PR-FILES-ERROR" || bad "bad pr"
[ "$(cd "$A" && node "$PF" read 7 - 2)" = "PR-FILES-ERROR" ] && ok "an unknown round: PR-FILES-ERROR" || bad "bad round"

# the shared paging helper still prints the frozen list's own bytes: header, page, a page out of range
node -e 'const {printPaged}=require(process.argv[1]); printPaged("x".repeat(3500), undefined, 0); printPaged("x".repeat(3500), 2, 0); printPaged("short", undefined, 0)' "$FL" > "$A/shared.out"
[ "$(sed -n 1p "$A/shared.out" | jq -r '.pages')" = 2 ] && [ "$(sed -n 2p "$A/shared.out")" = "$(node -e 'process.stdout.write("x".repeat(500))')" ] && [ "$(sed -n 3p "$A/shared.out")" = "short" ] && ok "printPaged: header, page 2 and a one-page line print as before" || bad "printPaged"

echo "[test-pr-files] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
