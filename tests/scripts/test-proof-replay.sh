#!/usr/bin/env bash
# The proof replay of scripts/lead-merge.sh (#756): the real script on a real bare origin, the fake gh of lib/lead-merge-fixture.sh.
# Usage: bash tests/scripts/test-proof-replay.sh [case]. With no argument every case runs except `no-text-search`, which judges the
# committed diff against origin/main and runs only when named. An unknown case fails. Offline, bash 3.2 compatible.
# Trailer: [test-proof-replay] passed=<n> failed=<n>
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/proof-replay.XXXXXX")"
BASE="$(cd "$BASE" && pwd -P)"
trap 'rm -rf "$BASE"' EXIT
export ROOT
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"
# shellcheck source=lib/lead-merge-fixture.sh
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"
# shellcheck source=lib/proof-replay-fixture.sh
. "$ROOT/tests/scripts/lib/proof-replay-fixture.sh"
# shellcheck source=lib/proof-replay-cases-run.sh
. "$ROOT/tests/scripts/lib/proof-replay-cases-run.sh"
# shellcheck source=lib/proof-replay-cases-merge.sh
. "$ROOT/tests/scripts/lib/proof-replay-cases-merge.sh"

ALL="frozen base base-moved config config-base hollow hollow-only hollow-only-sandbox testpaths retry env path path-slices path-old-version path-shell sandbox pipefail timeout prepare-timeout clone comment fixture review-stage tick human-gate flags body linked reference refusals comment-codes"
SELECTED="${1:-$ALL}"
for name in $SELECTED; do
  case " $ALL no-text-search " in
    *" $name "*) "case_$(printf '%s' "$name" | tr '-' '_')" ;;
    *) bad "no case named '$name'" ;;
  esac
done

echo "[test-proof-replay] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
