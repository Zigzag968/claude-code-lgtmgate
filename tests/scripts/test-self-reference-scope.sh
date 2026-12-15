#!/usr/bin/env bash
# Scope of the self-reference gate of scripts/lead-merge.sh (#797): it applies only to a repository that holds scripts/lead-merge.sh, on the
# base or on a judged tip. Offline: the fixture of the lead-merge tests (fake gh and claude, throwaway repositories under $TMPDIR).
# Usage: bash tests/scripts/test-self-reference-scope.sh [consumer|engine]   (none = both). Trailer: [self-reference-scope test] passed= failed=
set -uo pipefail
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"
SEL="${1:-}"
case "$SEL" in ''|consumer|engine) ;; *) echo "FAIL: no section named '$SEL'"; exit 1 ;; esac
BASE="$(mktemp -d "${TMPDIR:-/tmp}/self-reference-scope.XXXXXX")"
trap 'rm -rf "$BASE"' EXIT
# shellcheck source=lib/lead-merge-fixture.sh
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"
printf 'Closes #1\n<!-- acceptance:start -->\n- [x] a\n<!-- acceptance:end -->\n' > "$BASE/good.md"
want() { [ -z "$SEL" ] || [ "$SEL" = "$1" ]; }

# lib_pr <name>: a fixture whose pull request changes scripts/lib/foo.sh (printed: its folder)
lib_pr() {
  local d; d="$(setup "$1")"
  ( cd "$d/work" && mkdir -p scripts/lib && echo '# changed' > scripts/lib/foo.sh && git add -A && git commit -qm "feat: lib" && git push -q origin feat/x ) >/dev/null 2>&1
  echo "$d"
}
# script_on_main <dir>: scripts/lead-merge.sh lands on the base after the branch was cut
script_on_main() {
  git clone -q "$1/origin.git" "$1/other" 2>/dev/null
  mkdir -p "$1/other/scripts"
  main_commit "$1" 0 scripts/lead-merge.sh '# the merge script of this repository'
  git --git-dir="$1/origin.git" cat-file -e main:scripts/lead-merge.sh 2>/dev/null || bad "fixture: scripts/lead-merge.sh is not on origin/main"
}
merged() { [ "$1" -eq 0 ] && grep -q 'pr merge' "$2/log" && ! grep -qF 'FAIL: self-reference' "$2/out"; }
refused() { # <rc> <dir> <bumps>: refused naming the file; no push, no merge call, no bump
  [ "$1" -ne 0 ] && grep -qF 'FAIL: self-reference' "$2/out" && grep -qF 'scripts/lib/foo.sh' "$2/out" \
    && [ ! -s "$2/pushes" ] && ! grep -q 'pr merge' "$2/log" && [ "$(git --git-dir="$2/origin.git" log --format=%s feat/x | grep -c '^chore: bump')" = 0 ]
}

if want consumer; then
  D="$(lib_pr consumer)"; run "$D" "$BASE/good.md"; rc=$?
  merged "$rc" "$D" && ok "consumer: no scripts/lead-merge.sh anywhere, a changed scripts/lib/ file merges" || bad "consumer (rc=$rc): $(tail -3 "$D/out")"
fi

if want engine; then
  D="$(lib_pr engine-base)"; script_on_main "$D"; : > "$D/pushes"; run "$D" "$BASE/good.md"; rc=$?
  refused "$rc" "$D" && ok "engine: the script on the base only, a changed scripts/lib/ file is refused, nothing pushed or merged" || bad "engine, base (rc=$rc): $(tail -3 "$D/out")"
  D="$(lib_pr engine-tip)"
  ( cd "$D/work" && echo '# added by the branch' > scripts/lead-merge.sh && git add -A && git commit -qm "feat: add the script" && git push -q origin feat/x ) >/dev/null 2>&1
  run "$D" "$BASE/good.md"; rc=$?
  refused "$rc" "$D" && ok "engine: the script added by the branch only, a changed scripts/lib/ file is refused" || bad "engine, tip (rc=$rc): $(tail -3 "$D/out")"
  # control: the same diff without the script on the base merges (so the refusals above come from the script's presence)
  D="$(lib_pr engine-control)"; run "$D" "$BASE/good.md"; rc=$?
  merged "$rc" "$D" && ok "engine control: the same diff without the script merges" || bad "engine control (rc=$rc): $(tail -3 "$D/out")"
fi

echo "[self-reference-scope test] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
