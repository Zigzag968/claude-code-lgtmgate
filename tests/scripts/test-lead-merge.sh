#!/usr/bin/env bash
# Regression test for scripts/lead-merge.sh (#74). Offline: a fake `gh` on PATH logs every call
# to a file; the git side is a throwaway repo + bare origin under $TMPDIR (the real worktree is
# never touched). Cases: open box, missing markers, happy path order, no auto-merge flag,
# --merge used, CI failure, idempotent re-run, main moved (own bump + unrelated commit) after the
# branch was cut, conflicting main, remote head ahead of local, stale/no-checks polling, base without
# required checks (#156), review freshness (#157: review on the head, commit after the review, no marker, bare marker,
# own commits on a re-run, head moved between the check and the sync),
# prerelease versions (1.0.0-beta.N: next merge bumps the counter, a hand bump above main is kept, non-semver refused),
# audit collision (#526: two sides green alone break a ceiling merged; refused before the push, naming the file and the count).
# self-reference (#455: a PR changing scripts/lead-merge.sh or scripts/lib/ is refused unless the branch's own copy runs; branch copy and unrelated PR merge).
#
# Usage (#991): the suite is the union of named parts, so a proof replay box names one part, never the 8 minute whole.
#   test-lead-merge.sh --parts          print the part names, one per line
#   test-lead-merge.sh --part <name>    run one part (exit 2 on an unknown name); fails over LM_PART_MAX_SECONDS
#                                       (600, two thirds of the 900 s replayTimeout) or under the part's check floor
#   test-lead-merge.sh                  run every part in series (about 8 min: for a human or CP-7, never a replay box)
#   test-lead-merge.sh <case name>...   named cases (#633), judged on the exact `ok` text
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export HARNESS_OK_PREFIX=PASS
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"

LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/lib" && pwd)"
SELF="${BASH_SOURCE[0]}"

# The parts (#991). Floors are the passed counts measured on the final tree; LM_TOTAL_FLOOR is the 360 checks of the single run.
LM_PARTS="gate release rest wiring"
part_floor() {
  case "$1" in gate) echo 115 ;; release) echo 130 ;; rest) echo 115 ;; wiring) echo 8 ;; *) echo 0 ;; esac
}
LM_TOTAL_FLOOR=360
LM_PART_MAX_SECONDS="${LM_PART_MAX_SECONDS:-600}"

# the libraries of a part, in sourcing order (rest: the acceptance lib first, it creates BASE)
part_libs() {
  case "$1" in
    gate) echo "lead-merge-gate-cases.sh" ;;
    release) echo "lead-merge-release-cases.sh lead-merge-r2-replay-cases.sh" ;;
    rest) echo "lead-merge-acceptance-lib.sh lead-merge-cleanup-cases.sh lead-merge-audit-cases.sh lead-merge-selfref-cases.sh" ;;
    wiring) echo "" ;;
    *) return 1 ;;
  esac
}

# part_verdict <part> <passed> <failed> <seconds>: one summary line, 1 on a failed check, a slow part or a short part
part_verdict() {
  local part="$1" passed="$2" failed="$3" secs="$4" floor rc=0
  floor="$(part_floor "$part")"
  echo "[lead-merge test] part=$part passed=$passed failed=$failed seconds=$secs"
  [ "$failed" -eq 0 ] || rc=1
  if [ "$secs" -gt "$LM_PART_MAX_SECONDS" ]; then
    echo "FAIL: part $part ran ${secs}s, over the time bound of ${LM_PART_MAX_SECONDS}s"; rc=1
  fi
  if [ "$passed" -lt "$floor" ]; then
    echo "FAIL: part $part ran $passed checks, fewer checks than its floor of $floor"; rc=1
  fi
  return $rc
}

run_part() {
  local part="$1" lib
  case " $LM_PARTS " in *" $part "*) ;; *) echo "unknown part: $part (parts: $LM_PARTS)" >&2; return 2 ;; esac
  SECONDS=0
  for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
  if [ "$part" = wiring ]; then
    wiring_cases
  else
    # the acceptance lib (first lib of rest) makes its own BASE; the other parts make it here
    case "$(part_libs "$part")" in
      lead-merge-acceptance-lib.sh*) . "$LIB/lead-merge-acceptance-lib.sh" ;;
      *) BASE="$(mktemp -d "${TMPDIR:-/tmp}/lead-merge-test.XXXXXX")" ;;
    esac
    export BASE
    . "$LIB/lead-merge-fixture.sh"
    for lib in $(part_libs "$part"); do
      # shellcheck source=/dev/null
      [ "$lib" = lead-merge-acceptance-lib.sh ] || . "$LIB/$lib"
    done
  fi
  part_verdict "$part" "$PASS" "$FAIL" "$SECONDS"
}

wiring_cases() {
  local p f sum=0 libs all
  # the verdict function fails a slow part and a short part and passes a good one (subshells: the counters stay untouched)
  ( LM_PART_MAX_SECONDS=600; part_verdict gate 115 0 601 ) >/dev/null 2>&1 \
    && bad "wiring: a part over the time bound passed" || ok "wiring: a part over the time bound fails the verdict"
  ( part_verdict gate 114 0 10 ) >/dev/null 2>&1 \
    && bad "wiring: a part under its check floor passed" || ok "wiring: a part under its check floor fails the verdict"
  ( part_verdict gate 115 1 10 ) >/dev/null 2>&1 \
    && bad "wiring: a part with a failed check passed" || ok "wiring: a part with a failed check fails the verdict"
  ( LM_PART_MAX_SECONDS=600; part_verdict gate 115 0 600 ) >/dev/null 2>&1 \
    && ok "wiring: a part at the bound with its floor passes the verdict" || bad "wiring: a good part failed the verdict"
  for p in gate release rest; do sum=$((sum + $(part_floor "$p"))); done
  [ "$sum" -ge "$LM_TOTAL_FLOOR" ] \
    && ok "wiring: the case part floors add up to at least $LM_TOTAL_FLOOR checks" || bad "wiring: floors add up to $sum, under $LM_TOTAL_FLOOR"
  # every part has its own CI step
  f="$ROOT/.github/workflows/guards.yml"; all=1
  for p in $LM_PARTS; do
    command grep -F -q "run: bash tests/scripts/test-lead-merge.sh --part $p" "$f" || { all=0; echo "no CI step for part $p"; }
  done
  [ "$all" = 1 ] && ok "wiring: every part has a run step in guards.yml" || bad "wiring: a part lacks its run step in guards.yml"
  # every case library is sourced by some part
  libs=""; for p in $LM_PARTS; do libs="$libs $(part_libs "$p")"; done; all=1
  for f in "$LIB"/lead-merge-*-cases.sh "$LIB/lead-merge-acceptance-lib.sh"; do
    case " $libs " in *" $(basename "$f") "*) ;; *) all=0; echo "library in no part: $(basename "$f")" ;; esac
  done
  [ "$all" = 1 ] && ok "wiring: every case library is sourced by a part" || bad "wiring: a case library is in no part"
  # --parts lists exactly the parts
  [ "$(bash "$SELF" --parts | tr '\n' ' ')" = "$LM_PARTS " ] \
    && ok "wiring: --parts lists the parts" || bad "wiring: --parts output differs from the part table"
}

case "${1:-}" in
  --parts) for p in $LM_PARTS; do echo "$p"; done; exit 0 ;;
  --part)
    [ $# -eq 2 ] || { echo "usage: $0 --part <name>" >&2; exit 2; }
    run_part "$2"; exit $? ;;
esac

if [ $# -gt 0 ]; then
  # named cases (#633): only the fixture and the cleanup cases run (about 40 s), judged on the names given
  BASE="$(mktemp -d "${TMPDIR:-/tmp}/lead-merge-test.XXXXXX")"; export BASE
  for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
  . "$LIB/lead-merge-fixture.sh"
  . "$LIB/lead-merge-cleanup-cases.sh"
  case_verdict "$@"
  exit $?
fi

# no argument: every part in series, each in its own shell
rc=0
for p in $LM_PARTS; do
  bash "$SELF" --part "$p" || rc=1
done
exit $rc
