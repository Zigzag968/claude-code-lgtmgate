#!/usr/bin/env bash
# The engine can write Sam's acceptance list into the ISSUE body at plan-ready (#900, opt-in `issueBodyList`):
# op issue-body of scripts/runtime/pr-write.sh (REST only, gh stub on PATH, no network) and the engine helper
# issueBodyListArguments of workflows/deliver-pipeline.js (extracted from the source).
# Usage: bash tests/scripts/test-issue-body-list.sh [replace|key-absent|closed-and-failed]   (no argument = all)
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PW="$ROOT/scripts/runtime/pr-write.sh"
ENGINE="$ROOT/workflows/deliver-pipeline.js"
SEL="${1:-all}"
pass=0; fail=0
named() { if [ "$2" = 1 ]; then pass=$((pass+1)); echo "PASS - $1"; else fail=$((fail+1)); echo "FAIL: $1"; fi; }
want() { [ "$SEL" = all ] || [ "$SEL" = "$1" ]; }

AREA="$(mktemp -d "${TMPDIR:-/tmp}/issue-body.XXXXXX")"
STUB="$AREA/stub"; mkdir -p "$STUB"
WT="$AREA/wt"; mkdir -p "$WT"
export GH_DIR="$AREA/gh"; mkdir -p "$GH_DIR"
export GH_STUB_LOG="$GH_DIR/log"

# gh stub: `gh api repos/o/r/issues/7` serves $GH_DIR/issue.json; `gh api -X PATCH <path> -F body=@file` stores the file as the body.
# $GH_DIR/mode: ok | readfail | writefail | truncate (the first PATCH stores 5 bytes only, the next one stores the file).
cat > "$STUB/gh" <<'STUBEOF'
#!/bin/bash
echo "$*" >> "$GH_STUB_LOG"
mode="$(cat "$GH_DIR/mode" 2>/dev/null || echo ok)"
if [ "$1" = api ] && [ "$2" = "-X" ] && [ "$3" = PATCH ]; then
  [ "$mode" = writefail ] && exit 1
  f=""; for a in "$@"; do case "$a" in body=@*) f="${a#body=@}" ;; esac; done
  n=$(( $(cat "$GH_DIR/patches" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$GH_DIR/patches"
  if [ "$mode" = truncate ] && [ "$n" = 1 ]; then head -c 5 "$f" > "$GH_DIR/new.body"; else cp "$f" "$GH_DIR/new.body"; fi
  jq --rawfile b "$GH_DIR/new.body" '.body = $b' "$GH_DIR/issue.json" > "$GH_DIR/issue.tmp" && mv "$GH_DIR/issue.tmp" "$GH_DIR/issue.json"
  exit 0
fi
if [ "$1" = api ]; then
  [ "$mode" = readfail ] && { echo "HTTP 500" >&2; exit 1; }
  cat "$GH_DIR/issue.json"; exit 0
fi
exit 0
STUBEOF
chmod +x "$STUB/gh"

START='<!-- acceptance:start -->'
END='<!-- acceptance:end -->'
LIST='- [ ] <!-- ac:1 --> **ac:1** First box.
- [ ] <!-- ac:2 --> **ac:2** Second box.'

# set_issue <state> <body-file>: the issue as the stub serves it; resets mode and counters
set_issue() {
  jq -n --arg s "$1" --rawfile b "$2" '{state:$s, body:$b}' > "$GH_DIR/issue.json"
  echo ok > "$GH_DIR/mode"; echo 0 > "$GH_DIR/patches"; : > "$GH_STUB_LOG"
}
run_op() { PATH="$STUB:$PATH" bash "$PW" issue-body --number 7 --text "$LIST" --repo o/r --worktree "$WT"; }
res() { printf '%s' "$1" | jq -r '.result + "/" + (.reason // "")'; }
body_now() { jq -j '.body' "$GH_DIR/issue.json"; }
patches() { grep -c -- '-X PATCH' "$GH_STUB_LOG"; }

if want replace; then
  printf 'Intro prose\n\n%s\n- [ ] old box without id\n%s\n\nTail prose\nlast line\n' "$START" "$END" > "$AREA/b1"
  set_issue open "$AREA/b1"
  out="$(run_op)"
  expected="$(printf 'Intro prose\n\n%s\n%s\n%s\n\nTail prose\nlast line\n' "$START" "$LIST" "$END"; echo x)"; expected="${expected%x}"
  named "replace: an existing block is replaced, written" "$([ "$(res "$out")" = written/ ] && echo 1 || echo 0)"
  named "replace: text before and after the block is byte-equal, the block is the list lines" "$([ "$(body_now; echo x)" = "${expected}x" ] && echo 1 || echo 0)"
  named "replace: exactly one marker pair" "$([ "$(body_now | grep -c -F "$START")" = 1 ] && [ "$(body_now | grep -c -F "$END")" = 1 ] && echo 1 || echo 0)"
  named "replace: the list lines carry <!-- ac:N --> ids" "$([ "$(body_now | grep -c -F '<!-- ac:')" = 2 ] && echo 1 || echo 0)"

  : > "$GH_STUB_LOG"
  out="$(run_op)"; n=$(patches)
  named "replace: same list twice -> skipped/unchanged and no new PATCH" "$([ "$(res "$out")" = skipped/unchanged ] && [ "$n" = 0 ] && echo 1 || echo 0)"

  printf 'Only prose\nsecond line\n' > "$AREA/b2"; set_issue open "$AREA/b2"
  out="$(run_op)"
  named "append: a body with no markers gets a block, prior bytes unchanged" "$([ "$(res "$out")" = written/ ] && [ "$(body_now | head -c 24; echo x)" = "$(printf 'Only prose\nsecond line\n\n'; echo x)" ] && [ "$(body_now | grep -c -F "$START")" = 1 ] && echo 1 || echo 0)"

  printf 'Notes\n\n```\n%s\n- [ ] example\n%s\n```\n' "$START" "$END" > "$AREA/b3"; set_issue open "$AREA/b3"
  out="$(run_op)"
  named "append: a fenced example pair with no real block -> block appended, fence kept" "$([ "$(res "$out")" = written/ ] && [ "$(body_now | grep -c -F "$START")" = 2 ] && [ "$(body_now | head -c 60)" = "$(head -c 60 "$AREA/b3")" ] && echo 1 || echo 0)"

  printf 'Intro\n%s\nno end marker\n' "$START" > "$AREA/b4"; set_issue open "$AREA/b4"
  out="$(run_op)"; n=$(patches)
  named "unbalanced markers -> failed/no-markers, no PATCH" "$([ "$(res "$out")" = failed/no-markers ] && [ "$n" = 0 ] && echo 1 || echo 0)"

  set_issue open "$AREA/b1"
  out="$(PATH="$STUB:$PATH" bash "$PW" issue-body --number x --text "$LIST" --worktree "$WT")"
  named "bad number -> failed/bad-args" "$([ "$(res "$out")" = failed/bad-args ] && echo 1 || echo 0)"
fi

if want key-absent; then
  cat > "$AREA/helper.cjs" <<'JSEOF'
const fs = require('fs')
const src = fs.readFileSync(process.argv[2], 'utf8')
const from = src.indexOf('function issueBodyListArguments(')
const to = src.indexOf('\n}\n', from)
if (from < 0 || to < 0) { console.log('FAIL: helper not found'); process.exit(1) }
const body = src.slice(from, to + 3)
const make = (config) => new Function('config', 'issue', body + '; return issueBodyListArguments')(config, 900)
const checks = [
  ['key absent -> null', make({})('- [ ] x') === null],
  ['false -> null', make({ issueBodyList: false })('- [ ] x') === null],
  ["'true' string -> null", make({ issueBodyList: 'true' })('- [ ] x') === null],
  ['true + list -> argv with the list', JSON.stringify(make({ issueBodyList: true })('- [ ] x')) === JSON.stringify(['--number', 900, '--text', '- [ ] x'])],
  ['true + empty list -> null', make({ issueBodyList: true })('') === null && make({ issueBodyList: true })(null) === null],
]
const gate = src.indexOf("if (gate('plan')) {")
const done = src.indexOf("finish(STATUS['plan-ready']", gate)
const calls = src.split('await writeIssueBodyList()').length - 1
const at = src.indexOf('await writeIssueBodyList()')
checks.push(['one call of writeIssueBodyList, inside the plan-ready exit', calls === 1 && gate > 0 && at > gate && at < done])
let bad = 0
for (const [name, ok] of checks) { console.log((ok ? 'PASS - ' : 'FAIL: ') + name); if (!ok) bad += 1 }
process.exit(bad === 0 ? 0 : 1)
JSEOF
  hout="$(node "$AREA/helper.cjs" "$ENGINE")"; hrc=$?
  echo "$hout"
  pass=$((pass + $(printf '%s\n' "$hout" | grep -c '^PASS')))
  fail=$((fail + $(printf '%s\n' "$hout" | grep -c '^FAIL')))
  [ "$hrc" = 0 ] || [ "$(printf '%s\n' "$hout" | grep -c '^FAIL')" -gt 0 ] || { fail=$((fail+1)); echo "FAIL: helper check exited $hrc"; }
fi

if want closed-and-failed; then
  printf 'Intro\n\n%s\n- [ ] old\n%s\n' "$START" "$END" > "$AREA/c1"

  set_issue closed "$AREA/c1"
  out="$(run_op)"
  named "closed issue -> skipped/issue-closed, no PATCH" "$([ "$(res "$out")" = skipped/issue-closed ] && [ "$(patches)" = 0 ] && echo 1 || echo 0)"

  set_issue open "$AREA/c1"; echo readfail > "$GH_DIR/mode"
  out="$(run_op)"
  named "read failure -> failed/read-failed, no PATCH" "$([ "$(res "$out")" = failed/read-failed ] && [ "$(patches)" = 0 ] && echo 1 || echo 0)"

  set_issue open "$AREA/c1"; echo writefail > "$GH_DIR/mode"
  out="$(run_op)"
  named "PATCH failure -> failed/write-failed" "$([ "$(res "$out")" = failed/write-failed ] && echo 1 || echo 0)"

  set_issue open "$AREA/c1"; echo truncate > "$GH_DIR/mode"
  out="$(run_op)"
  named "a PATCH that truncates the body -> failed/guard-failed-restored" "$([ "$(res "$out")" = failed/guard-failed-restored ] && echo 1 || echo 0)"
  named "the last PATCH restores the pre body" "$([ "$(patches)" = 2 ] && [ "$(body_now; echo x)" = "$(cat "$AREA/c1"; echo x)" ] && echo 1 || echo 0)"

  fn="$(awk '/^async function writeIssueBodyList\(/{p=1} p{print} p&&/^}/{exit}' "$ENGINE")"
  named "writeIssueBodyList found in the engine" "$([ -n "$fn" ] && echo 1 || echo 0)"
  named "writeIssueBodyList never finishes, updates the status or escalates, and sets no label" "$(printf '%s' "$fn" | grep -q -E 'finish\(|updateStatus\(|escalate|status:ready|--add-label' && echo 0 || echo 1)"
fi

echo "[test-issue-body-list] status=$([ "$fail" = 0 ] && echo ok || echo fail) passed=$pass failed=$fail"
[ "$fail" = 0 ]
