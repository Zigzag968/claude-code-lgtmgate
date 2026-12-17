#!/usr/bin/env bash
# The engine can mark the issue's native status "In progress" and one stop label when a run starts and stops (#840, opt-in
# `issueStatus`): the optional --native-status / --stop-label arguments of the pr-write ops run-state and phase
# (REST only, gh stub on PATH, no network), and the pure helpers of workflows/deliver-pipeline.js (extracted from the source).
# Usage: bash tests/scripts/test-issue-status.sh [script|phase|engine]   (no argument = all)
set -u
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PW="$ROOT/scripts/runtime/pr-write.sh"
ENGINE="$ROOT/workflows/deliver-pipeline.js"
SEL="${1:-all}"
pass=0; fail=0
named() { if [ "$2" = 1 ]; then pass=$((pass+1)); echo "PASS - $1"; else fail=$((fail+1)); echo "FAIL: $1"; fi; }
want() { [ "$SEL" = all ] || [ "$SEL" = "$1" ]; }

AREA="$(mktemp -d "${TMPDIR:-/tmp}/issue-status.XXXXXX")"
STUB="$AREA/stub"; mkdir -p "$STUB"
WT="$AREA/wt"; mkdir -p "$WT"; git -C "$WT" init -q 2>/dev/null
export GH_DIR="$AREA/gh"; mkdir -p "$GH_DIR"
export GH_STUB_LOG="$GH_DIR/log"

# gh stub. `gh api <issue path> [--jq F]` serves $GH_DIR/issue.json; `-X PATCH ... -f status=NAME` sets .status.name (unless mode
# mismatch); `-X POST|DELETE` are logged only. $GH_DIR/mode: ok | readfail | patchfail | mismatch | labelfail | projfail.
cat > "$STUB/gh" <<'STUBEOF'
#!/bin/bash
echo "$*" >> "$GH_STUB_LOG"
mode="$(cat "$GH_DIR/mode" 2>/dev/null || echo ok)"
if [ "$1 $2" = "api graphql" ]; then
  [ "$mode" = projfail ] && { echo "HTTP 401" >&2; exit 1; }
  echo '{"data":{"repository":{"issue":{"projectItems":{"nodes":[{"id":"ITEM1","project":{"number":3},"fieldValues":{"nodes":[{"optionId":"OLD","field":{"id":"F1"}}]}}]}}}}}'
  exit 0
fi
if [ "$1 $2" = "project item-edit" ]; then exit 0; fi
if [ "$1" = api ] && [ "$2" = "-X" ]; then
  case "$3" in
    PATCH)
      [ "$mode" = patchfail ] && exit 1
      [ "$mode" = mismatch ] && exit 0
      jq '.status = {name:"In progress"}' "$GH_DIR/issue.json" > "$GH_DIR/issue.tmp" && mv "$GH_DIR/issue.tmp" "$GH_DIR/issue.json" ;;
    *) [ "$mode" = labelfail ] && exit 1 ;;
  esac
  exit 0
fi
if [ "$1" = api ]; then
  [ "$mode" = readfail ] && { echo "HTTP 500" >&2; exit 1; }
  filter=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && filter="$a"; prev="$a"; done
  if [ -n "$filter" ]; then jq -r "$filter" "$GH_DIR/issue.json"; else cat "$GH_DIR/issue.json"; fi
  exit 0
fi
exit 0
STUBEOF
chmod +x "$STUB/gh"

# set_issue <state> <status name or ""> <label...>: the issue as the stub serves it; resets mode and log
set_issue() {
  local state="$1" st="$2"; shift 2
  local labels; labels="$(printf '%s\n' "$@" | jq -R . | jq -sc 'map(select(. != ""))')"
  jq -n --arg s "$state" --arg st "$st" --argjson l "$labels" \
    '{state:$s, status:(if $st == "" then null else {name:$st} end), labels:($l | map({name:.}))}' > "$GH_DIR/issue.json"
  echo ok > "$GH_DIR/mode"; : > "$GH_STUB_LOG"
  rm -f "$WT/.pipeline/issue-7.json" 2>/dev/null
}
run() { PATH="$STUB:$PATH" bash "$PW" run-state --issue 7 --status "$1" --repo o/r --worktree "$WT" "${@:2}"; }
res() { printf '%s' "$1" | jq -r '.op + "/" + .result + "/" + (.reason // "")'; }
count() { grep -c -F -- "$1" "$GH_STUB_LOG"; }
writes() { grep -c -E -- '-X (PATCH|POST|DELETE)' "$GH_STUB_LOG"; }
P='-X PATCH repos/o/r/issues/7 -f status=In progress'
D='-X DELETE repos/o/r/issues/7/labels/status%3A'
A='-X POST repos/o/r/issues/7/labels -f labels[]=status:'

if want script; then
  set_issue open Backlog type:feature status:needs-decision status:run-failed
  out="$(run plan --native-status in-progress --stop-label clear)"
  named "start: Backlog + both stop labels -> written" "$([ "$(res "$out")" = run-state/written/ ] && echo 1 || echo 0)"
  named "start: one PATCH with the exact argv" "$([ "$(count "$P")" = 1 ] && [ "$(count '-X PATCH')" = 1 ] && echo 1 || echo 0)"
  named "start: both stop labels deleted with the exact argv, no POST" "$([ "$(count "${D}needs-decision")" = 1 ] && [ "$(count "${D}run-failed")" = 1 ] && [ "$(count '-X POST')" = 0 ] && echo 1 || echo 0)"
  named "start: the local run-state file is written" "$([ "$(jq -r .status "$WT/.pipeline/issue-7.json" 2>/dev/null)" = plan ] && echo 1 || echo 0)"

  set_issue open "In review" status:needs-decision
  out="$(run plan --native-status in-progress --stop-label clear)"
  named "In review is never moved back (no PATCH), the stop label is still cleared" "$([ "$(count '-X PATCH')" = 0 ] && [ "$(count "${D}needs-decision")" = 1 ] && [ "$(res "$out")" = run-state/written/ ] && echo 1 || echo 0)"

  set_issue open "In review" type:feature
  out="$(run plan --native-status in-progress --stop-label clear)"
  named "In review and nothing to clear -> no write" "$([ "$(res "$out")" = run-state/written/ ] && [ "$(writes)" = 0 ] && echo 1 || echo 0)"

  set_issue closed Backlog status:run-failed
  out="$(run plan --native-status in-progress --stop-label clear)"
  named "closed issue -> nothing written (labels included)" "$([ "$(res "$out")" = run-state/written/ ] && [ "$(writes)" = 0 ] && echo 1 || echo 0)"

  set_issue open "In progress" type:feature
  out="$(run dev --native-status in-progress --stop-label clear)"
  named "already In progress -> no PATCH" "$([ "$(res "$out")" = run-state/written/ ] && [ "$(writes)" = 0 ] && echo 1 || echo 0)"

  set_issue open Todo type:feature; echo readfail > "$GH_DIR/mode"
  out="$(run plan --native-status in-progress --stop-label clear)"
  named "issue read fails -> failed/read-failed, ZERO write call" "$([ "$(res "$out")" = run-state/failed/read-failed ] && [ "$(writes)" = 0 ] && echo 1 || echo 0)"
  named "issue read fails -> the local run-state file is still written" "$([ "$(jq -r .status "$WT/.pipeline/issue-7.json" 2>/dev/null)" = plan ] && echo 1 || echo 0)"

  set_issue open Todo type:feature; echo patchfail > "$GH_DIR/mode"
  out="$(run plan --native-status in-progress --stop-label clear)"
  named "PATCH fails -> failed/write-failed" "$([ "$(res "$out")" = run-state/failed/write-failed ] && echo 1 || echo 0)"

  set_issue open Todo type:feature; echo mismatch > "$GH_DIR/mode"
  out="$(run plan --native-status in-progress --stop-label clear)"
  named "read-back shows another name -> failed/readback-mismatch" "$([ "$(res "$out")" = run-state/failed/readback-mismatch ] && echo 1 || echo 0)"

  set_issue open "In progress" status:run-failed
  out="$(run escalate --native-status in-progress --stop-label needs-decision)"
  named "end needs-decision with run-failed present -> run-failed deleted, needs-decision added" "$([ "$(count "${D}run-failed")" = 1 ] && [ "$(count "${A}needs-decision")" = 1 ] && [ "$(writes)" = 2 ] && [ "$(res "$out")" = run-state/written/ ] && echo 1 || echo 0)"

  set_issue open "In progress" status:needs-decision
  out="$(run escalate --native-status in-progress --stop-label needs-decision)"
  named "end needs-decision already present -> no call" "$([ "$(writes)" = 0 ] && [ "$(res "$out")" = run-state/written/ ] && echo 1 || echo 0)"

  set_issue open "In progress" type:feature
  out="$(run escalate --native-status in-progress --stop-label run-failed)"
  named "end run-failed -> one POST with the exact argv" "$([ "$(count "${A}run-failed")" = 1 ] && [ "$(writes)" = 1 ] && echo 1 || echo 0)"

  set_issue open "In progress" status:run-failed
  out="$(run ready --native-status in-progress)"
  named "end with no stop label -> no label call" "$([ "$(writes)" = 0 ] && echo 1 || echo 0)"

  set_issue open "In progress" type:feature; echo labelfail > "$GH_DIR/mode"
  out="$(run escalate --native-status in-progress --stop-label run-failed)"
  named "label write fails -> failed/write-failed" "$([ "$(res "$out")" = run-state/failed/write-failed ] && echo 1 || echo 0)"

  for args in "--native-status done" "--native-status in-progress --stop-label bogus" "--stop-label clear"; do
    set_issue open Backlog type:feature
    out="$(run plan $args)"
    named "bad flag '$args' -> failed/bad-args, no gh call" "$([ "$(res "$out")" = run-state/failed/bad-args ] && [ ! -s "$GH_STUB_LOG" ] && echo 1 || echo 0)"
  done

  set_issue open Backlog type:feature
  out="$(run plan)"
  named "no --native-status: the line is the plain run-state line and gh is never called" "$([ "$(printf '%s' "$out" | jq -c 'del(.bytes)')" = '{"op":"run-state","result":"written","reason":null}' ] && [ ! -s "$GH_STUB_LOG" ] && echo 1 || echo 0)"
fi

if want phase; then
  PHA="--issue 7 --status dev --project-number 3 --project-id PID --field-id F1 --option-id NEW --repo o/r --worktree $WT"
  set_issue open Backlog status:run-failed
  out="$(PATH="$STUB:$PATH" bash "$PW" phase $PHA --native-status in-progress --stop-label clear)"
  named "phase: one item-edit, one PATCH, ONE output line (op phase)" "$([ "$(count 'project item-edit')" = 1 ] && [ "$(count "$P")" = 1 ] && [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ] && [ "$(printf '%s' "$out" | jq -r .op)" = phase ] && [ "$(printf '%s' "$out" | jq -r .result)" = written ] && echo 1 || echo 0)"
  named "phase: the stop label is cleared and the run-state file written" "$([ "$(count "${D}run-failed")" = 1 ] && [ "$(jq -r .status "$WT/.pipeline/issue-7.json")" = dev ] && echo 1 || echo 0)"

  set_issue open Backlog type:feature; echo projfail > "$GH_DIR/mode"
  out="$(PATH="$STUB:$PATH" bash "$PW" phase $PHA --native-status in-progress --stop-label clear)"
  named "phase: Project read fails -> zero item-edit, the native write is still done, result failed/read-failed" "$([ "$(count 'project item-edit')" = 0 ] && [ "$(count "$P")" = 1 ] && [ "$(res "$out")" = phase/failed/read-failed ] && echo 1 || echo 0)"

  set_issue open Backlog status:run-failed; echo readfail > "$GH_DIR/mode"
  out="$(PATH="$STUB:$PATH" bash "$PW" phase $PHA --native-status in-progress --stop-label clear)"
  named "phase: native read fails -> zero PATCH, zero label call, result failed/read-failed" "$([ "$(writes)" = 0 ] && [ "$(res "$out")" = phase/failed/read-failed ] && echo 1 || echo 0)"
  named "phase: native read fails -> the run-state file is still written" "$([ "$(jq -r .status "$WT/.pipeline/issue-7.json" 2>/dev/null)" = dev ] && echo 1 || echo 0)"

  set_issue open Backlog type:feature
  out="$(PATH="$STUB:$PATH" bash "$PW" phase $PHA)"
  named "phase without the native flags: no REST call at all" "$([ "$(count 'api repos')" = 0 ] && [ "$(count 'project item-edit')" = 1 ] && echo 1 || echo 0)"
fi

if want engine; then
  cat > "$AREA/helper.cjs" <<'JSEOF'
const fs = require('fs')
const src = fs.readFileSync(process.argv[2], 'utf8')
const from = src.indexOf('// --- issueStatus:start ---')
const to = src.indexOf('// --- issueStatus:end ---')
if (from < 0 || to < 0) { console.log('FAIL: helper block not found'); process.exit(1) }
const body = src.slice(from, to)
const { stop, args } = new Function(body + '; return { stop: issueStopLabel, args: issueStatusArguments }')()
const checks = []
const table = {
  'no-go': 'needs-decision', 'diagnosis-refuted': 'needs-decision', 'design-step-required': 'needs-decision',
  'preflight-stuck': 'run-failed', 'delivered-no-pr': 'run-failed',
}
const nulls = ['ready', 'ready-pending-human', 'needs-revision', 'plan-ready', 'dev-done', 'already-done', 'dry-run-ok']
const registry = [...src.slice(src.indexOf('const STATUS = Object.freeze({'), src.indexOf('})', src.indexOf('const STATUS = Object.freeze({'))).matchAll(/^\s+'([a-z-]+)': \{/gm)].map((m) => m[1])
checks.push(['the STATUS registry was read (21 keys)', registry.length === 21])
for (const k of registry) {
  let want = null
  if (table[k]) want = table[k]
  else if (k.endsWith('-died')) want = null
  else if (k === 'escalate') continue
  else if (!nulls.includes(k)) want = 'UNKNOWN'
  checks.push([`${k} -> ${want}`, stop(k, undefined) === want])
}
checks.push(['escalate plan-not-sound -> needs-decision', stop('escalate', 'plan-not-sound') === 'needs-decision'])
checks.push(['escalate plan-defect-persists -> needs-decision', stop('escalate', 'plan-defect-persists') === 'needs-decision'])
checks.push(['escalate no-progress -> needs-decision', stop('escalate', 'no-progress') === 'needs-decision'])
checks.push(['escalate provision-failed -> run-failed', stop('escalate', 'provision-failed') === 'run-failed'])
checks.push(['escalate unknown or absent reason -> run-failed', stop('escalate', 'x') === 'run-failed' && stop('escalate', undefined) === 'run-failed'])
const j = JSON.stringify
checks.push(['key absent -> []', j(args({}, 'start')) === '[]' && j(args(undefined, 'end', 'no-go')) === '[]'])
checks.push(['false -> []', j(args({ issueStatus: false }, 'start')) === '[]'])
checks.push(["'true' string -> []", j(args({ issueStatus: 'true' }, 'end', 'no-go')) === '[]'])
checks.push(['start -> in-progress and clear', j(args({ issueStatus: true }, 'start')) === j(['--native-status', 'in-progress', '--stop-label', 'clear'])])
checks.push(['end with a label', j(args({ issueStatus: true }, 'end', 'no-go')) === j(['--native-status', 'in-progress', '--stop-label', 'needs-decision'])])
checks.push(['end without a label', j(args({ issueStatus: true }, 'end', 'ready')) === j(['--native-status', 'in-progress'])])
checks.push(['unknown point -> []', j(args({ issueStatus: true }, '', 'ready')) === '[]'])
// source wiring
const fin = src.slice(src.indexOf('const finish = async'), src.indexOf('let planReferenceCarry'))
checks.push(['finish holds issueStatusWritable', fin.includes('issueStatusWritable')])
const assigns = src.split('issueStatusWritable = true').length - 1
const at = src.indexOf('issueStatusWritable = true')
checks.push(['issueStatusWritable = true assigned once, after the plugin-version block and before the session-root block',
  assigns === 1 && at > src.indexOf('Plugin version: pluginRoot holds') && at < src.indexOf('if (!simulate && sessionRoot)')])
const rs = src.slice(src.indexOf('async function runState('), src.indexOf('// --- issueStatus:start'))
const pt = src.slice(src.indexOf('async function phaseTransition('), src.indexOf('// #581: a Setup answer'))
checks.push(['runState and phaseTransition call issueStatusArguments', rs.includes('issueStatusArguments(') && pt.includes('issueStatusArguments(')])
checks.push(['no ghProject in the issueStatus block', !body.includes('ghProject')])
let bad = 0
for (const [name, ok] of checks) { console.log((ok ? 'PASS - ' : 'FAIL: ') + name); if (!ok) bad += 1 }
process.exit(bad === 0 ? 0 : 1)
JSEOF
  hout="$(node "$AREA/helper.cjs" "$ENGINE")"; hrc=$?
  echo "$hout"
  pass=$((pass + $(printf '%s\n' "$hout" | grep -c '^PASS')))
  fail=$((fail + $(printf '%s\n' "$hout" | grep -c '^FAIL')))
  [ "$hrc" = 0 ] || [ "$(printf '%s\n' "$hout" | grep -c '^FAIL')" -gt 0 ] || { fail=$((fail+1)); echo "FAIL: helper check exited $hrc"; }
  # the recorded run with no issueStatus key (config {}): the exact call labels pin "no extra call", the excludes pin the run-state argv
  node -e '
const fs = require("fs")
const [src, dst] = process.argv.slice(1)
const f = JSON.parse(fs.readFileSync(src, "utf8"))
f.expect.promptExcludes = f.expect.callLabels.filter((l) => /^probe-123-pr-write-run-state-.*-r0$/.test(l)).map((label) => ({ label, nth: 0, excludes: ["--native-status", "--stop-label"] }))
fs.writeFileSync(dst, JSON.stringify(f))
' "$ROOT/fixtures/incidents/502-run-state-sequence.json" "$AREA/no-key.json"
  rout="$(node "$ROOT/scripts/run-offline.cjs" "$AREA/no-key.json" 2>&1)"; rrc=$?
  named "key absent -> the recorded run replays with its exact call labels and no native flag in any run-state call" "$([ "$rrc" = 0 ] && printf '%s' "$rout" | grep -q 'passed=1 failed=0' && echo 1 || echo 0)"
fi

echo "[test-issue-status] status=$([ "$fail" = 0 ] && echo ok || echo fail) passed=$pass failed=$fail"
[ "$fail" = 0 ]
