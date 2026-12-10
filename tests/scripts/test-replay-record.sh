#!/usr/bin/env bash
# The replay record of scripts/lead-merge.sh (#821): the real script on a real bare origin, the fake gh of lib/lead-merge-fixture.sh.
# Usage: bash tests/scripts/test-replay-record.sh [case]. With no argument every case runs. An unknown case fails.
# Offline, bash 3.2 compatible. Trailer: [test-replay-record] passed=<n> failed=<n>
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/replay-record.XXXXXX")"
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

ALL="format valid-merge invalidated untrusted sandbox-negative ci-status"
SELECTED="${1:-$ALL}"
for name in $SELECTED; do
  case " $ALL " in
    *" $name "*) "case_$(printf '%s' "$name" | tr '-' '_')" ;;
    *) bad "no case named '$name'" ;;
  esac
done

echo "[test-replay-record] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
