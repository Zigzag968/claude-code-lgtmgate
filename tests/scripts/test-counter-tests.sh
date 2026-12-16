#!/usr/bin/env bash
# Regression test of scripts/lib/counter-tests.cjs (#899): the registry check (a launcher without a row, a row with a
# missing launcher or subject, a duplicate, a `-` row without DEBT) and the counter-test run (a launcher that runs its
# subject and fails when it is broken passes; one that never runs its subject, or that exits 0 on a stubbed subject, fails).
# Cases run on a tiny scratch repository, through the library API (the CLI always targets the real repository).
# Trailer: [test-counter-tests] status=<ok|fail> passed=<n> failed=<n>
set -uo pipefail
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$ROOT/scripts/lib/counter-tests.cjs"
T="$(mktemp -d "${TMPDIR:-/tmp}/counter-tests-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "ok: $1"; }
ko() { fail=$((fail + 1)); echo "FAIL: $1"; }

S="$T/repo"
mkdir -p "$S/tests" "$S/hooks"
printf '#!/usr/bin/env bash\nexit 0\n' > "$S/hooks/live.sh"
# runs its subject and fails when it is broken
printf '#!/usr/bin/env bash\nbash "$(dirname "$0")/../hooks/live.sh" || exit 1\n' > "$S/tests/test-live.sh"
# never runs its subject
printf '#!/usr/bin/env bash\nexit 1\n' > "$S/tests/test-deaf.sh"
# runs its subject but ignores the result
printf '#!/usr/bin/env bash\nbash "$(dirname "$0")/../hooks/live.sh"\nexit 0\n' > "$S/tests/test-blind.sh"
git -C "$S" init -q
git -C "$S" add -A
git -C "$S" -c user.name=t -c user.email=t@t commit -q -m seed

reg() { printf '%b' "$1" > "$T/reg.tsv"; }
call() { node -e "const l=require('$LIB'); const f=l[process.argv[1]](process.argv[2], console.log, process.argv[1]==='check'?process.argv[3]:{registry:process.argv[3]}); process.exit(f>0?3:0)" "$1" "$S" "$T/reg.tsv"; }

reg 'tests/test-live.sh\thooks/live.sh\ntests/test-deaf.sh\thooks/live.sh\ntests/test-blind.sh\thooks/live.sh\n'
out="$(call check 2>&1)"; [ $? -eq 0 ] && ok "check passes with a row per launcher" || ko "check passes with a row per launcher: $out"

reg 'tests/test-live.sh\thooks/live.sh\ntests/test-deaf.sh\thooks/live.sh\n'
out="$(call check 2>&1)"; rc=$?
{ [ $rc -eq 3 ] && echo "$out" | command grep -F -q 'tests/test-blind.sh has no row'; } && ok "check fails on a launcher without a row" || ko "launcher without row (rc=$rc): $out"

reg 'tests/test-live.sh\thooks/missing.sh\ntests/test-deaf.sh\thooks/live.sh\ntests/test-blind.sh\thooks/live.sh\n'
out="$(call check 2>&1)"; rc=$?
{ [ $rc -eq 3 ] && echo "$out" | command grep -F -q 'hooks/missing.sh is missing'; } && ok "check fails on a missing subject" || ko "missing subject (rc=$rc): $out"

reg 'tests/test-live.sh\thooks/live.sh\ntests/test-live.sh\thooks/live.sh\ntests/test-deaf.sh\thooks/live.sh\ntests/test-blind.sh\thooks/live.sh\ntests/test-gone.sh\thooks/live.sh\n'
out="$(call check 2>&1)"; rc=$?
{ [ $rc -eq 3 ] && echo "$out" | command grep -F -q 'duplicate row' && echo "$out" | command grep -F -q 'missing launcher tests/test-gone.sh'; } && ok "check fails on a duplicate row and a missing launcher" || ko "duplicate/missing launcher (rc=$rc): $out"

reg 'tests/test-live.sh\t-\ntests/test-deaf.sh\thooks/live.sh\ntests/test-blind.sh\thooks/live.sh\n'
out="$(call check 2>&1)"; rc=$?
{ [ $rc -eq 3 ] && echo "$out" | command grep -F -q 'needs a third column'; } && ok "a - subject without DEBT is refused" || ko "dash without DEBT (rc=$rc): $out"

reg 'tests/test-live.sh\t-\tDEBT(#1): no single subject\ntests/test-deaf.sh\thooks/live.sh\ntests/test-blind.sh\thooks/live.sh\n'
out="$(call check 2>&1)"; [ $? -eq 0 ] && ok "a - subject with DEBT is accepted" || ko "dash with DEBT: $out"

reg 'tests/test-live.sh\thooks/live.sh\n'
out="$(call run 2>&1)"; rc=$?
{ [ $rc -eq 0 ] && echo "$out" | command grep -F -q 'PASS: counter-test: tests/test-live.sh'; } && ok "run passes a launcher that runs its subject and fails when it is broken" || ko "live launcher (rc=$rc): $out"

reg 'tests/test-deaf.sh\thooks/live.sh\n'
out="$(call run 2>&1)"; rc=$?
{ [ $rc -eq 3 ] && echo "$out" | command grep -F -q 'never ran its subject'; } && ok "run fails a launcher that never runs its subject" || ko "deaf launcher (rc=$rc): $out"

reg 'tests/test-blind.sh\thooks/live.sh\n'
out="$(call run 2>&1)"; rc=$?
{ [ $rc -eq 3 ] && echo "$out" | command grep -F -q 'exited 0 with its subject broken'; } && ok "run fails a launcher that exits 0 with its subject broken" || ko "blind launcher (rc=$rc): $out"

[ -f "$S/.counter-hit" ] && ko "the scratch run left a hit file in the source tree" || ok "the source tree is left untouched by a run"

status=ok; [ "$fail" -eq 0 ] || status=fail
echo "[test-counter-tests] status=$status passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
