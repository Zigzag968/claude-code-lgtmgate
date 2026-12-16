#!/usr/bin/env bash
# Adoption gate of hooks/block-merge-unchecked.sh (#768): the acceptance and review-freshness refusals of an unlinked pull request apply
# only to a repository with a .claude/pipeline.config.json on the base or default branch. Usage: test-block-merge-adoption.sh <case-id>
# (no run-all default); runs one case through the real hook with a fake `gh`, prints PASS/FAIL, exits 0 only when the case held.
# Cases: no-config-open-box, no-config-no-review, config-502, config-on-base, config-default-only.
set -uo pipefail
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="$ROOT/hooks/block-merge-unchecked.sh"
CASE="${1:-}"
case "$CASE" in
  no-config-open-box|no-config-no-review|config-502|config-on-base|config-default-only) ;;
  *) echo "usage: $0 <no-config-open-box|no-config-no-review|config-502|config-on-base|config-default-only>" >&2; exit 2 ;;
esac
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq missing"; exit 0; }
T="$(mktemp -d "${TMPDIR:-/tmp}/bmu-adopt.XXXXXX")"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
# fake gh, REST only. The config read text of a 404 and of a 500 is the observed real `gh api` output (stdout json, then stderr line).
cat > "$T/bin/gh" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  "api repos/"*"/contents/.claude/pipeline.config.json"*)
    if [ "${FAKE_CONFIG_FAIL:-}" = 1 ]; then
      echo '{"message":"Internal Server Error","documentation_url":"https://docs.github.com/rest","status":"500"}'
      echo 'gh: Internal Server Error (HTTP 500)' >&2; exit 1
    fi
    if [ "${FAKE_CONFIG_NONE:-}" = 1 ] || { [ "${FAKE_CONFIG_NOT_ON_BASE:-}" = 1 ] && case "$*" in *"?ref="*) true ;; *) false ;; esac; }; then
      echo '{"message":"Not Found","documentation_url":"https://docs.github.com/rest/repos/contents#get-repository-content","status":"404"}'
      echo 'gh: Not Found (HTTP 404)' >&2; exit 1
    fi
    echo '{}' ;;
  "api repos/"*"/issues/"*"/comments"*) cat "$FAKE_COMMENTS" ;;
  "api repos/"*"/pulls/5") python3 -c '
import json, sys
body = open(sys.argv[1], encoding="utf-8").read()
print(json.dumps({"body": body, "head": {"ref": "feat/x", "sha": "1" * 40}, "base": {"ref": "main"}}))' "$FAKE_BODY" ;;
  *) echo "fake gh: unexpected: $*" >&2; exit 99 ;;
esac
FAKE
chmod +x "$T/bin/gh"
printf 'x\n<!-- acceptance:start -->\n- [x] a\n- [ ] b\n<!-- acceptance:end -->\n' > "$T/open.md"
printf 'x\n<!-- acceptance:start -->\n- [x] a\n<!-- acceptance:end -->\n' > "$T/ok.md"
printf '[]\n' > "$T/c-none.json"
export FAKE_COMMENTS="$T/c-none.json"
want_rc=0; want_msg=""
case "$CASE" in
  no-config-open-box)    export FAKE_BODY="$T/open.md" FAKE_CONFIG_NONE=1; want_rc=0 ;;
  no-config-no-review)   export FAKE_BODY="$T/ok.md" FAKE_CONFIG_NONE=1; want_rc=0 ;;
  config-502)            export FAKE_BODY="$T/open.md" FAKE_CONFIG_FAIL=1; want_rc=2; want_msg="BLOCKED by merge-read gate" ;;
  config-on-base)        export FAKE_BODY="$T/open.md"; want_rc=2; want_msg="BLOCKED by pr-acceptance gate" ;;
  config-default-only)   export FAKE_BODY="$T/ok.md" FAKE_CONFIG_NOT_ON_BASE=1; want_rc=2; want_msg="BLOCKED by review-stale gate" ;;
esac
input='{"tool_name":"Bash","tool_input":{"command":"gh pr merge 5 --merge"}}'
out="$(printf '%s' "$input" | PATH="$T/bin:$PATH" bash "$HOOK" 2>&1)"; rc=$?
if [ "$rc" = "$want_rc" ] && { [ -z "$want_msg" ] || printf '%s' "$out" | grep -qF "$want_msg"; }; then
  echo "PASS: $CASE"; exit 0
fi
echo "FAIL: $CASE (rc=$rc, want $want_rc $want_msg): $out"; exit 1
