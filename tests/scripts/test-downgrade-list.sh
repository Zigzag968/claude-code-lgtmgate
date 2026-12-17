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
cat > "$A/check.js" <<'JS'
// check.js <page> <repo root>: prints one problem per line, nothing when the page is conforming
const fs = require('fs')
const path = require('path')
const [, , page, root] = process.argv
const wanted = ['711', '591', '714', '609', '686', '703']
const rows = fs.readFileSync(page, 'utf8').split('\n').filter((l) => l.startsWith('| #'))
const found = []
for (const row of rows) {
  const cells = row.split('|').slice(1, -1).map((c) => c.trim())
  const number = cells[0].slice(1)
  found.push(number)
  if (cells.length !== 4) { console.log(`#${number}: ${cells.length} cells, 4 wanted`); continue }
  if (cells[1] === '') console.log(`#${number}: no original wording`)
  const ref = cells[3]
  const isIssue = ref.startsWith('#') && ref.length > 1 && [...ref.slice(1)].every((c) => '0123456789'.includes(c))
  const file = ref.startsWith('`') && ref.endsWith('`') ? ref.slice(1, -1) : null
  if (isIssue) continue
  if (file === null || !fs.existsSync(path.join(root, file))) console.log(`#${number}: reference "${ref}" is neither an existing path in backticks nor #<number>`)
}
for (const n of wanted) if (!found.includes(n)) console.log(`#${n}: missing`)
if (found.length !== wanted.length) console.log(`${found.length} rows, ${wanted.length} wanted`)
JS
PAGE="$REPO_ROOT/docs/acceptance-downgrades.md"
OUT="$(node "$A/check.js" "$PAGE" "$REPO_ROOT")"
[ -z "$OUT" ] && ok "the page lists the six cases, each with a wording and a valid reference" || bad "the page: $OUT"

# the check itself fails on a bad path and on a missing case (scratch copies only)
sed 's#`tests/scripts/lib/publish-fixture-setup.sh`#`tests/scripts/lib/no-such-file.sh`#' "$PAGE" > "$A/bad-path.md"
case "$(node "$A/check.js" "$A/bad-path.md" "$REPO_ROOT")" in *'#686'*'neither an existing path'*) ok "a reference to a path that does not exist is refused" ;; *) bad "bad path not refused" ;; esac
command grep -v '^| #609 ' "$PAGE" > "$A/missing.md"
case "$(node "$A/check.js" "$A/missing.md" "$REPO_ROOT")" in *'#609: missing'*) ok "a missing case is refused" ;; *) bad "missing case not refused" ;; esac

echo "[test-downgrade-list] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
