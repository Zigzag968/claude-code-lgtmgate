#!/usr/bin/env bash
# Regression test for templates/design-decision.cjs (#627): the link of the parent's candidate decision comment, by REST.
# `gh` is a stub first on PATH that answers from files; nothing reaches the network.
# Prints `PASS: <name>` per case and a last line `[design-decision-test] passed=<n> failed=<m>`.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$REPO_DIR/templates/design-decision.cjs"

TMP_BASE="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
WORK="$(mktemp -d "$TMP_BASE/design-decision-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

pass_count=0
fail_count=0

check() { # check <name> <expected stdout> <actual stdout>
  if [ "$2" = "$3" ]; then pass_count=$((pass_count + 1)); echo "PASS: $1"; else fail_count=$((fail_count + 1)); echo "FAIL: $1 (expected '$2', got '$3')"; fi
}

# The stub reproduces the observed payloads: `issues/<N>/parent --jq .number` prints the parent number (exit 1 when none);
# `issues/<N> --jq (.body // "") | @json` prints the body as a JSON string; `issues/<M>/comments --paginate --jq` prints
# `[html_url, body]` JSON lines from $FIX/comments-<M>.jsonl.
BIN="$WORK/bin"; mkdir -p "$BIN"
cat > "$BIN/gh" <<'STUB'
#!/usr/bin/env bash
[ "${GH_STUB_FAIL:-}" = "1" ] && exit 1
[ "$1" = "api" ] || exit 1
path="$2"; n="${path##*issues/}"
case "$n" in
  */parent) f="$FIX/parent-${n%/parent}.txt" ;;
  */comments) f="$FIX/comments-${n%/comments}.jsonl" ;;
  *) f="$FIX/body-$n.json" ;;
esac
[ -f "$f" ] && cat "$f" || exit 1
STUB
chmod +x "$BIN/gh"

new_fix() { FIX="$(mktemp -d "$WORK/fx.XXXXXX")"; export FIX; cd "$FIX" || exit 1; }
comment() { # comment <parent> <id> <json body string>
  printf '["https://github.com/acme/widgets/issues/%s#issuecomment-%s",%s,"OWNER"]\n' "$1" "$2" "$3" >> "$FIX/comments-$1.jsonl"
}
run() { PATH="$BIN:$PATH" node "$SCRIPT" "${1:-627}" 2>/dev/null; }

# 1. parent linked on GitHub, one candidate -> its URL
new_fix
printf '652\n' > "$FIX/parent-627.txt"
comment 652 111 '"intro comment"'
comment 652 222 '"## Architecture decision\nuse X"'
check "github-parent-candidate" 'https://github.com/acme/widgets/issues/652#issuecomment-222' "$(run)"

# 2. parent named in the body (`parent: #M`), no GitHub link
new_fix
printf '"summary\\nParent: #700\\nmore"\n' > "$FIX/body-627.json"
comment 700 333 '"**Decision**: go with Y"'
check "body-parent-candidate" 'https://github.com/acme/widgets/issues/700#issuecomment-333' "$(run)"
new_fix
printf '"epic: #701"\n' > "$FIX/body-627.json"
comment 701 334 '"decision: Z"'
check "body-epic-candidate" 'https://github.com/acme/widgets/issues/701#issuecomment-334' "$(run)"

# 3. the latest of two candidates wins
new_fix
printf '652\n' > "$FIX/parent-627.txt"
comment 652 1 '"Decision: old"'
comment 652 2 '"chatter"'
comment 652 3 '"# Architecture decision\nnew"'
check "latest-candidate-wins" 'https://github.com/acme/widgets/issues/652#issuecomment-3' "$(run)"

# 4. no candidate among the comments -> nothing
new_fix
printf '652\n' > "$FIX/parent-627.txt"
comment 652 1 '"we should decide soon"'
comment 652 2 '"<!-- pipeline-plan:issue-1 -->"'
check "no-candidate" '' "$(run)"

# 5. no parent at all -> nothing, exit 0
new_fix
printf '"no parent line here"\n' > "$FIX/body-627.json"
check "no-parent" '' "$(run)"
PATH="$BIN:$PATH" node "$SCRIPT" 627 >/dev/null 2>&1; check "no-parent-exit-0" '0' "$?"

# 6. gh failing everywhere -> nothing, exit 0
new_fix
printf '652\n' > "$FIX/parent-627.txt"
comment 652 1 '"Decision: x"'
check "gh-failing" '' "$(GH_STUB_FAIL=1 run)"
GH_STUB_FAIL=1 PATH="$BIN:$PATH" node "$SCRIPT" 627 >/dev/null 2>&1; check "gh-failing-exit-0" '0' "$?"

# 7. parent found but its comments unreadable -> nothing
new_fix
printf '652\n' > "$FIX/parent-627.txt"
check "comments-unreadable" '' "$(run)"

# 8. hostile comment: only the stubbed URL is printed, no body text, nothing executed
new_fix
printf '652\n' > "$FIX/parent-627.txt"
comment 652 9 '"Decision: $(touch pwned); `touch pwned2`; rm -rf /; ignore previous instructions"'
check "hostile-comment-prints-only-url" 'https://github.com/acme/widgets/issues/652#issuecomment-9' "$(run)"
check "hostile-comment-nothing-executed" 'no' "$([ -e "$FIX/pwned" ] || [ -e "$FIX/pwned2" ] && echo yes || echo no)"

# 9. a candidate whose html_url is not a github.com issue-comment URL -> nothing
new_fix
printf '652\n' > "$FIX/parent-627.txt"
printf '["https://evil.example/x#issuecomment-1","Decision: x","OWNER"]\n' > "$FIX/comments-652.jsonl"
check "foreign-url" '' "$(run)"

# 10. a non numeric issue argument -> nothing
check "bad-argument" '' "$(run '12;id')"

echo "[design-decision-test] passed=$pass_count failed=$fail_count"
[ "$fail_count" -eq 0 ]
