#!/usr/bin/env bash
# Tick-equivalence test: the acceptance-box tick exists twice, as tickAcceptanceBlock in workflows/deliver-pipeline.js and as the
# `tick` mode of scripts/runtime/pr-body-splice.cjs (the one scripts/lead-merge.sh runs, #756). The same body and the same boxes to
# tick go through both; the outputs must be byte-equal. The files are read, never edited. A block holding other lines than boxes is
# also checked against a literal expected body (run_literal): both move those lines after the boxes.
# PARITY_ROOT points the test at another copy of the two files (negative runs); the harness always comes from the repo.
# bash 3.2 compatible. Trailer: [test-tick-equivalence] passed=<n> failed=<n>
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT="$REPO_ROOT"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/tests/scripts/lib/harness.sh"
SRC="${PARITY_ROOT:-$REPO_ROOT}"
T="$(mktemp -d "${TMPDIR:-/tmp}/tick-equivalence.XXXXXX")"
trap 'rm -rf "$T"' EXIT
SM='<!-- acceptance:start -->'; EM='<!-- acceptance:end -->'
BOXES=( '- [ ] <!-- ac:1 --> alpha' '- [ ] <!-- ac:2 --> beta' '- [ ] <!-- ac:3 --> [human-gate] gamma' )

# setup: the engine function, extracted from the file under test
setup() {
  awk '/^\/\/ --- prBodySplice:start/ {grab=1} grab {print} /^\/\/ --- prBodySplice:end/ {exit}' \
    "$SRC/workflows/deliver-pipeline.js" > "$T/engine.js"
  [ -s "$T/engine.js" ] || { bad "setup: the prBodySplice block was not found in workflows/deliver-pipeline.js"; return 1; }
  echo 'module.exports = { tickAcceptanceBlock }' >> "$T/engine.js"
  cat > "$T/run-engine.js" <<'JS'
const fs = require('fs')
const { tickAcceptanceBlock } = require(process.argv[2])
const ids = (csv) => (csv ? csv.split(',').map(Number) : [])
let rendered = fs.readFileSync(process.argv[4], 'utf8')
if (rendered.endsWith('\n')) rendered = rendered.slice(0, -1)
const out = tickAcceptanceBlock(fs.readFileSync(process.argv[3], 'utf8'), rendered, ids(process.argv[5]), ids(process.argv[6]))
if (out === null) process.exit(3)
fs.writeFileSync(process.argv[7], out)
JS
  printf '%s\n' "${BOXES[@]}" > "$T/rendered.txt"
}

CR=$(printf '\r')
# run_case <name> <tick csv> <keep csv>   (the body is in $T/body.txt)
run_case() {
  local name="$1" tick="$2" keep="$3" d
  node "$T/run-engine.js" "$T/engine.js" "$T/body.txt" "$T/rendered.txt" "$tick" "$keep" "$T/eng.out" || { bad "tick-equivalence $name: the engine tick failed"; return; }
  node "$SRC/scripts/runtime/pr-body-splice.cjs" tick "$T/body.txt" "$T/rendered.txt" "$T/cli.out" "$tick" "$keep" || { bad "tick-equivalence $name: the template CLI tick failed"; return; }
  if [ "$name" = crlf ]; then
    [ "$(grep -c "$CR" "$T/eng.out")" -gt 0 ] || { bad "tick-equivalence $name: the engine lost the CR"; return; }
  fi
  d=$(diff "$T/eng.out" "$T/cli.out") || { bad "tick-equivalence $name: engine vs template CLI differ: $d"; return; }
  ok "tick-equivalence $name: engine and template CLI agree"
}

# run_literal <name> <tick csv> <keep csv> <expected file>: the engine output equals the literal body, the CLI agrees
run_literal() {
  local name="$1" tick="$2" keep="$3" want="$4" d
  node "$T/run-engine.js" "$T/engine.js" "$T/body.txt" "$T/rendered.txt" "$tick" "$keep" "$T/eng.out" || { bad "tick-equivalence $name: the engine tick failed"; return; }
  node "$SRC/scripts/runtime/pr-body-splice.cjs" tick "$T/body.txt" "$T/rendered.txt" "$T/cli.out" "$tick" "$keep" || { bad "tick-equivalence $name: the template CLI tick failed"; return; }
  d=$(diff "$want" "$T/eng.out") || { bad "tick-equivalence $name: the engine differs from the expected body: $d"; return; }
  d=$(diff "$T/eng.out" "$T/cli.out") || { bad "tick-equivalence $name: engine vs template CLI differ: $d"; return; }
  ok "tick-equivalence $name: the engine matches the literal body, the template CLI agrees"
}

block() { # <eol> <box1> <box2> <box3>: the acceptance block
  printf '%s%s' "$SM" "$1"; shift 1
  local b; for b in "$@"; do printf '%s%s' "$b" "$EOL"; done
  printf '%s%s' "$EM" "$EOL"
}
fenced() { # a fenced example holding a marker pair and a box
  printf '%s%s%s%s%s%s%s%s%s%s%s' '```' "$EOL" "$SM" "$EOL" '- [ ] <!-- ac:1 --> example one' "$EOL" "$EM" "$EOL" '```' "$EOL" ""
}

if setup; then
  EOL=$'\n'
  { printf 'intro%s' "$EOL"; block "$EOL" "${BOXES[@]}"; printf 'tail%s' "$EOL"; } > "$T/body.txt"
  run_case plain 1,2 3
  run_case ids 1 3
  { printf 'intro%s' "$EOL"; fenced; block "$EOL" "${BOXES[@]}"; printf 'tail%s' "$EOL"; } > "$T/body.txt"
  run_case fence-before 1,2 3
  { printf 'intro%s' "$EOL"; block "$EOL" "${BOXES[@]}"; fenced; printf 'tail%s' "$EOL"; } > "$T/body.txt"
  run_case fence-after 1,2 3
  { printf 'intro%s' "$EOL"; printf '```%s%s%s- [ ] <!-- ac:9 --> example nine%s```%s' "$EOL" "$EM" "$EOL" "$EOL" "$EOL"
    block "$EOL" "${BOXES[@]}"; printf 'tail%s' "$EOL"; } > "$T/body.txt"
  run_case lookalike-marker 1,2 3
  { printf 'intro%s' "$EOL"; block "$EOL" "${BOXES[0]}" "${BOXES[1]}" '- [x] <!-- ac:3 --> [human-gate] gamma'; printf 'tail%s' "$EOL"; } > "$T/body.txt"
  run_case human-gate 1 3
  { printf 'intro%s' "$EOL"; block "$EOL" "${BOXES[@]}"; printf 'tail%s' "$EOL"; } > "$T/body.txt"
  run_case nothing-to-tick "" 3
  { printf 'intro%s' "$EOL"; fenced; block "$EOL" "${BOXES[@]}"; printf 'tail%s' "$EOL"; } > "$T/body.txt"
  run_case fence-equal-before 1,2 3
  { printf 'intro%s' "$EOL"; block "$EOL" "${BOXES[@]}"; fenced; printf 'tail%s' "$EOL"; } > "$T/body.txt"
  run_case fence-equal-after 1,2 3
  { printf 'intro%s' "$EOL"; block "$EOL" "${BOXES[@]}"; printf 'tail'; } > "$T/body.txt"
  run_case no-final-newline 1,2 3
  { printf 'intro%s%s%s' "$EOL" "$SM" "$EOL"; printf '```%s%s%s```%s' "$EOL" "$EM" "$EOL" "$EOL"
    printf '%s%s%s%s%s%s%s' "${BOXES[0]}" "$EOL" "${BOXES[1]}" "$EOL" "${BOXES[2]}" "$EOL" "$EM"; printf '%stail%s' "$EOL" "$EOL"; } > "$T/body.txt"
  { printf 'intro%s%s%s' "$EOL" "$SM" "$EOL"
    printf '%s%s%s%s%s%s' '- [x] <!-- ac:1 --> alpha' "$EOL" '- [x] <!-- ac:2 --> beta' "$EOL" "${BOXES[2]}" "$EOL"
    printf '```%s%s%s```%s%s%stail%s' "$EOL" "$EM" "$EOL" "$EOL" "$EM" "$EOL" "$EOL"; } > "$T/expected.txt"
  run_literal lookalike-in-block 1,2 3 "$T/expected.txt"
  EOL=$'\r\n'
  { printf 'intro%s' "$EOL"; block "$EOL" "${BOXES[@]}"; printf 'tail%s' "$EOL"; } > "$T/body.txt"
  run_case crlf 1,2 3
  # #727: a box that only mentions the tag mid-line is not a gate (#626): it ticks like a plain box in both.
  EOL=$'\n'
  BOXES=( '- [ ] <!-- ac:1 --> alpha' '- [ ] <!-- ac:2 --> beta' '- [ ] <!-- ac:3 --> [human-gate] gamma' '- [ ] <!-- ac:4 --> **ac:4** delta mentions the [human-gate] tag mid-line' )
  printf '%s\n' "${BOXES[@]}" > "$T/rendered.txt"
  { printf 'intro%s' "$EOL"; block "$EOL" "${BOXES[@]}"; printf 'tail%s' "$EOL"; } > "$T/body.txt"
  run_case midline-tag 1,4 3
fi

echo "[test-tick-equivalence] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
