#!/usr/bin/env bash
# Regression test for scripts/needs-gate.cjs (#910): the aggregate condition of the final `guards` job,
# fed the documented `toJSON(needs)` object shape, plus the wiring of it in .github/workflows/guards.yml.
# No git, nothing written outside the process environment.
# Ends with `[test-needs-gate] status=<ok|fail> passed=<n> failed=<n>`.
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1
PASS_N=0; FAIL_N=0
ok()  { echo "PASS: $1"; PASS_N=$((PASS_N + 1)); }
ko()  { echo "FAIL: $1"; FAIL_N=$((FAIL_N + 1)); }

IDS=(a b c d)
# gate <json> [ids...]: runs the script, sets RC
gate() { local json="$1"; shift; NEEDS_JSON="$json" node scripts/needs-gate.cjs "$@" >/dev/null 2>&1; RC=$?; }
# needs_json <r_a> <r_b> <r_c> <r_d>
needs_json() { printf '{"a":{"result":"%s","outputs":{}},"b":{"result":"%s","outputs":{}},"c":{"result":"%s","outputs":{}},"d":{"result":"%s","outputs":{}}}' "$1" "$2" "$3" "$4"; }

gate "$(needs_json success success success success)" "${IDS[@]}"
if [ "$RC" -eq 0 ]; then ok "all four success -> 0"; else ko "all success (rc=$RC)"; fi

for bad in failure cancelled skipped; do
  for pos in 0 1 2 3; do
    r=(success success success success); r[$pos]="$bad"
    gate "$(needs_json "${r[@]}")" "${IDS[@]}"
    if [ "$RC" -ne 0 ]; then ok "$bad in job ${IDS[$pos]} -> non-zero"; else ko "$bad in job ${IDS[$pos]} passed"; fi
  done
done

expect_fail() { # <label> <json> [ids...]
  local label="$1" json="$2"; shift 2
  gate "$json" "$@"
  if [ "$RC" -ne 0 ]; then ok "$label -> non-zero"; else ko "$label passed"; fi
}
expect_fail "missing key" '{"a":{"result":"success"},"b":{"result":"success"},"c":{"result":"success"}}' "${IDS[@]}"
expect_fail "extra key" '{"a":{"result":"success"},"b":{"result":"success"},"c":{"result":"success"},"d":{"result":"success"},"e":{"result":"success"}}' "${IDS[@]}"
expect_fail "unknown result string" "$(needs_json success weird success success)" "${IDS[@]}"
expect_fail "non-string result" '{"a":{"result":"success"},"b":{"result":1},"c":{"result":"success"},"d":{"result":"success"}}' "${IDS[@]}"
expect_fail "job value not an object" '{"a":{"result":"success"},"b":"success","c":{"result":"success"},"d":{"result":"success"}}' "${IDS[@]}"
expect_fail "job value null" '{"a":{"result":"success"},"b":null,"c":{"result":"success"},"d":{"result":"success"}}' "${IDS[@]}"
expect_fail "empty object" '{}' "${IDS[@]}"
expect_fail "JSON array" '["success"]' "${IDS[@]}"
expect_fail "JSON number" '42' "${IDS[@]}"
expect_fail "invalid JSON" 'not json' "${IDS[@]}"
expect_fail "no expected ids" "$(needs_json success success success success)"

env -u NEEDS_JSON node scripts/needs-gate.cjs "${IDS[@]}" >/dev/null 2>&1; RC=$?
if [ "$RC" -ne 0 ]; then ok "env unset -> non-zero"; else ko "env unset passed"; fi

OUT="$(NEEDS_JSON="$(needs_json success failure success success)" node scripts/needs-gate.cjs "${IDS[@]}" 2>&1)"
if echo "$OUT" | command grep -F -q 'b="failure"' && echo "$OUT" | command grep -F -q 'see .github/workflows/guards.yml, job guards'; then ok "message names the job and ends with the pointer"; else ko "message: $OUT"; fi

YML=.github/workflows/guards.yml
for pat in 'node scripts/needs-gate.cjs guards-core guards-hooks guards-lead-merge guards-replay guards-counter-tests' 'NEEDS_JSON: ${{ toJSON(needs) }}' 'if: ${{ always() }}'; do
  if command grep -F -q -- "$pat" "$YML"; then ok "workflow wires: $pat"; else ko "workflow lacks: $pat"; fi
done

echo "[test-needs-gate] status=$([ "$FAIL_N" -eq 0 ] && echo ok || echo fail) passed=$PASS_N failed=$FAIL_N"
[ "$FAIL_N" -eq 0 ]
