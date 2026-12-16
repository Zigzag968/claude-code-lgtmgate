#!/usr/bin/env bash
# Cases of tests/scripts/test-guards.sh, sourced: guards `slice-trial` (#898) and `counter-tests` (#899, static). Uses REPO_ROOT, T, ok, ko.
mkdir -p "$T/st-ok/agents" "$T/st-ok/.claude/rules"
cp agents/sam.md "$T/st-ok/agents/sam.md"
cp .claude/rules/slice-trial.md "$T/st-ok/.claude/rules/slice-trial.md"
cp .claude/pipeline.config.json "$T/st-ok/.claude/pipeline.config.json"
st_run() { OUT="$(GUARDS_ROOT="$1" GUARDS_ONLY=slice-trial node "$REPO_ROOT/scripts/guards.cjs" 2>&1)"; RC=$?; }
st_run "$T/st-ok"
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q '^PASS: slice-trial:'; then ok "slice-trial: the real repo -> PASS"; else ko "slice-trial real (rc=$RC) $OUT"; fi
# rule phrase removed
cp -R "$T/st-ok" "$T/st-none"
command grep -v -F 'real-environment trial' .claude/rules/slice-trial.md > "$T/st-none/.claude/rules/slice-trial.md"
st_run "$T/st-none"
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q '^FAIL: slice-trial:.*real-environment trial'; then ok "slice-trial: the trial rule removed -> FAIL naming the phrase"; else ko "slice-trial removed (rc=$RC) $OUT"; fi
# persona carrying the rule
cp -R "$T/st-ok" "$T/st-sam"
printf 'REAL TRIAL RULE: touches replay or a hook\n' >> "$T/st-sam/agents/sam.md"
st_run "$T/st-sam"
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q '^FAIL: slice-trial:.*agents/sam.md carries'; then ok "slice-trial: the shipped persona carrying the rule -> FAIL"; else ko "slice-trial sam (rc=$RC) $OUT"; fi
# delivery entry dropped
cp -R "$T/st-ok" "$T/st-cfg"
printf '{ "repo": "o/r" }\n' > "$T/st-cfg/.claude/pipeline.config.json"
st_run "$T/st-cfg"
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q '^FAIL: slice-trial:.*agentContext.Sam'; then ok "slice-trial: no agentContext.Sam entry -> FAIL"; else ko "slice-trial config (rc=$RC) $OUT"; fi
mkdir -p "$T/ct-bad/tests"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/ct-bad/tests/test-x.sh"
printf 'tests/test-y.sh\ttests/test-x.sh\n' > "$T/ct-bad/tests/counter-tests.tsv"
OUT="$(GUARDS_ROOT="$T/ct-bad" GUARDS_ONLY=counter-tests node "$REPO_ROOT/scripts/guards.cjs" 2>&1)"; RC=$?
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q '^FAIL: counter-tests:.*tests/test-x.sh has no row'; then ok "counter-tests: a launcher without a row -> FAIL naming it"; else ko "counter-tests no row (rc=$RC) $OUT"; fi

