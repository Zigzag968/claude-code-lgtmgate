#!/usr/bin/env bash
# The ready replay, scripts/ready-replay.sh (#822): the real script on a real bare origin, the fake gh of lib/lead-merge-fixture.sh.
# Usage: bash tests/scripts/test-ready-replay.sh [case]. With no argument every case runs. An unknown case fails.
# Offline, bash 3.2 compatible. Trailer: [test-ready-replay] passed=<n> failed=<n>
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/ready-replay-test.XXXXXX")"
BASE="$(cd "$BASE" && pwd -P)"
trap 'rm -rf "$BASE"' EXIT
export ROOT
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"
# shellcheck source=lib/lead-merge-fixture.sh
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"
# shellcheck source=lib/proof-replay-fixture.sh
. "$ROOT/tests/scripts/lib/proof-replay-fixture.sh"
# shellcheck source=lib/proof-replay-cases-merge.sh
. "$ROOT/tests/scripts/lib/proof-replay-cases-merge.sh"
# shellcheck source=lib/replay-record-cases.sh
. "$ROOT/tests/scripts/lib/replay-record-cases.sh"
# shellcheck source=lib/ready-replay-cases.sh
. "$ROOT/tests/scripts/lib/ready-replay-cases.sh"
# shellcheck source=lib/ready-replay-session-cases.sh
. "$ROOT/tests/scripts/lib/ready-replay-session-cases.sh"
# shellcheck source=lib/ready-replay-workflow-cases.sh
. "$ROOT/tests/scripts/lib/ready-replay-workflow-cases.sh"

ALL="green write-failure all-reds prechecks status slices sandbox probe-rule resume-sandbox resume-prepare empty-prepare"
SELECTED="${1:-$ALL}"
for name in $SELECTED; do
  case " $ALL " in
    *" $name "*) "case_ready_$(printf '%s' "$name" | tr '-' '_')" ;;
    *) bad "no case named '$name'" ;;
  esac
done

echo "[test-ready-replay] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
