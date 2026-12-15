# shellcheck shell=bash
# guard-steps with needs (#910), sourced by tests/scripts/test-guards.sh (keeps it under the max-lines audit): the protected steps may live in a job the guards job needs
gsneeds() { # <dir> <guards-needs-line> <core-job-steps> [extra job block]
  mkdir -p "$1/.github/workflows"
  printf 'jobs:\n  core:\n    steps:\n%s\n%s  guards:\n%s    steps:\n      - run: echo gate\n  smoke-install:\n    steps:\n      - run: echo smoke\n' "$3" "${4:-}" "$2" > "$1/.github/workflows/guards.yml"
}
gsneeds "$T/gn2" "" "$GS_ALL"
run_gs "$T/gn2"
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q '^FAIL: guard-steps:.*no longer runs.*scripts/run-offline.cjs'; then ok "guard-steps: protected steps outside the needed jobs -> FAIL naming the steps"; else ko "guard-steps no needs (rc=$RC) $OUT"; fi
gsneeds "$T/gn3" "    needs: [core]
" "$GS_ALL" "  extra:
    steps:
      - run: echo extra
"
run_gs "$T/gn3"
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q '^FAIL: guard-steps:.*extra.*not needed by the guards job'; then ok "guard-steps: a job not needed by guards -> FAIL naming it"; else ko "guard-steps extra job (rc=$RC) $OUT"; fi
gsneeds "$T/gn4" "    needs:
      - core
" "$GS_ALL"
run_gs "$T/gn4"
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q '^PASS: guard-steps: 3 protected'; then ok "guard-steps: block-list needs -> PASS"; else ko "guard-steps block needs (rc=$RC) $OUT"; fi
