#!/usr/bin/env bash
# Cases of tests/scripts/test-guards.sh, sourced: guards `slice-trial` (#898) and `counter-tests` (#899, static). Uses REPO_ROOT, T, ok, ko.
mkdir -p "$T/st-ok/agents" "$T/st-none/agents"
cp agents/sam.md "$T/st-ok/agents/sam.md"
command grep -v -F 'real-environment trial' agents/sam.md > "$T/st-none/agents/sam.md"
OUT="$(GUARDS_ROOT="$T/st-ok" GUARDS_ONLY=slice-trial node "$REPO_ROOT/scripts/guards.cjs" 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q '^PASS: slice-trial:'; then ok "slice-trial: the real persona -> PASS"; else ko "slice-trial real (rc=$RC) $OUT"; fi
OUT="$(GUARDS_ROOT="$T/st-none" GUARDS_ONLY=slice-trial node "$REPO_ROOT/scripts/guards.cjs" 2>&1)"; RC=$?
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q '^FAIL: slice-trial:.*real-environment trial'; then ok "slice-trial: the trial rule removed -> FAIL naming the phrase"; else ko "slice-trial removed (rc=$RC) $OUT"; fi
mkdir -p "$T/ct-bad/tests"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/ct-bad/tests/test-x.sh"
printf 'tests/test-y.sh\ttests/test-x.sh\n' > "$T/ct-bad/tests/counter-tests.tsv"
OUT="$(GUARDS_ROOT="$T/ct-bad" GUARDS_ONLY=counter-tests node "$REPO_ROOT/scripts/guards.cjs" 2>&1)"; RC=$?
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q '^FAIL: counter-tests:.*tests/test-x.sh has no row'; then ok "counter-tests: a launcher without a row -> FAIL naming it"; else ko "counter-tests no row (rc=$RC) $OUT"; fi

