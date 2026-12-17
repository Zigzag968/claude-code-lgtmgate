#!/usr/bin/env bash
# #725: docs/acceptance-downgrades.md lists the six downgraded criteria (#711, #591, #714, #609, #686, #703), each with an original
# wording and a reference that is a path existing in the repository or a tracked issue number (#<digits>). A scratch copy with a bad
# path or a missing case must fail. Offline: no network, scratch files under $TMPDIR only.
# Trailer: [test-downgrade-list] passed=<n> failed=<n>
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT="$REPO_ROOT"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/tests/scripts/lib/harness.sh"
A="$(mktemp -d "${TMPDIR:-/tmp}/downgrade-list.XXXXXX")"
trap 'rm -rf "$A"' EXIT
CHECK="$REPO_ROOT/tests/scripts/lib/downgrade-check.cjs"
PAGE="$REPO_ROOT/docs/acceptance-downgrades.md"
OUT="$(node "$CHECK" "$PAGE" "$REPO_ROOT" 2>&1)" && RC=0 || RC=$?
[ -z "$OUT" ] && [ "$RC" -eq 0 ] && ok "the page lists the six cases, each with a wording and a valid reference" || bad "the page: $OUT"

# the check itself fails on a bad path and on a missing case (scratch copies only)
sed 's#`tests/scripts/lib/publish-fixture-setup.sh`#`tests/scripts/lib/no-such-file.sh`#' "$PAGE" > "$A/bad-path.md"
case "$(node "$CHECK" "$A/bad-path.md" "$REPO_ROOT")" in *'#686'*'neither an existing path'*) ok "a reference to a path that does not exist is refused" ;; *) bad "bad path not refused" ;; esac
command grep -v '^| #609 ' "$PAGE" > "$A/missing.md"
case "$(node "$CHECK" "$A/missing.md" "$REPO_ROOT")" in *'#609: missing'*) ok "a missing case is refused" ;; *) bad "missing case not refused" ;; esac

echo "[test-downgrade-list] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
