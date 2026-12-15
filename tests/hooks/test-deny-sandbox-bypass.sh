#!/usr/bin/env bash
# Regression test for the sandbox-bypass rule of hooks/deny-destructive-git.sh (#868):
# a Bash call with dangerouslyDisableSandbox true from an agent whose agent_type starts with
# `lgtmgate:` (case-sensitive) is refused (exit 2); everything else passes (exit 0).
# Usage: test-deny-sandbox-bypass.sh [deny|allow|all]. Synthetic JSON on stdin, no real git/gh.
set -uo pipefail

group="${1:-all}"
case "$group" in deny|allow|all) ;; *) echo "usage: $0 [deny|allow|all]" >&2; exit 2 ;; esac

HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../hooks" && pwd)/deny-destructive-git.sh"

pass_count=0
fail_count=0
total=0

MSG_FILE="$(mktemp "${TMPDIR:-/tmp}/deny-sandbox-msg.XXXXXX")"
MARKER_DIR="$(mktemp -d "${TMPDIR:-/tmp}/deny-sandbox-marker.XXXXXX")"
EMPTY_DIR="$(mktemp -d "${TMPDIR:-/tmp}/deny-sandbox-empty.XXXXXX")"
mkdir -p "$MARKER_DIR/.claude"
printf '{}' > "$MARKER_DIR/.claude/pipeline.config.json"
trap 'rm -f "$MSG_FILE"; rm -rf "$MARKER_DIR" "$EMPTY_DIR"' EXIT

# run_payload <dir> <json>: hook runs with cwd = <dir>, prints the exit code
run_payload() {
  local dir="$1" json="$2"
  (
    cd "$dir" || exit 99
    printf '%s' "$json" | bash "$HOOK" >/dev/null 2>"$MSG_FILE"
  )
  echo "$?"
}

# payload <agent_type|-> <flag true|false|none>
payload() {
  local atype="$1" flag="$2"
  jq -n --arg t "$atype" --arg f "$flag" '
    {tool_input: {command: "ps aux"}}
    | (if $t != "-" then . + {agent_type: $t} else . end)
    | (if $f == "true" then .tool_input.dangerouslyDisableSandbox = true
       elif $f == "false" then .tool_input.dangerouslyDisableSandbox = false
       else . end)'
}

assert_exit() {
  local case_name="$1" expected="$2" actual="$3" needle="${4:-}"
  total=$((total + 1))
  if [ -n "$needle" ] && ! grep -qF -- "$needle" "$MSG_FILE"; then
    echo "FAIL - $case_name (message lacks: $needle)"
    fail_count=$((fail_count + 1))
  elif [ "$actual" -eq "$expected" ]; then
    echo "PASS - $case_name (exit $actual)"
    pass_count=$((pass_count + 1))
  else
    echo "FAIL - $case_name (expected exit $expected, got $actual)"
    fail_count=$((fail_count + 1))
  fi
}

if [ "$group" = "deny" ] || [ "$group" = "all" ]; then
  for t in lgtmgate:sam lgtmgate:Morgan lgtmgate:probe; do
    assert_exit "deny: $t with the flag true" 2 "$(run_payload "$MARKER_DIR" "$(payload "$t" true)")" "docs/consumer-reference.md"
  done
fi

if [ "$group" = "allow" ] || [ "$group" = "all" ]; then
  assert_exit "allow: Lead (no agent_type), flag true" 0 "$(run_payload "$MARKER_DIR" "$(payload - true)")"
  assert_exit "allow: general-purpose agent, flag true" 0 "$(run_payload "$MARKER_DIR" "$(payload general-purpose true)")"
  assert_exit "allow: LGTMGATE:sam (case differs), flag true" 0 "$(run_payload "$MARKER_DIR" "$(payload LGTMGATE:sam true)")"
  assert_exit "allow: lgtmgate-sam (no colon), flag true" 0 "$(run_payload "$MARKER_DIR" "$(payload lgtmgate-sam true)")"
  assert_exit "allow: xlgtmgate:sam (not a prefix), flag true" 0 "$(run_payload "$MARKER_DIR" "$(payload xlgtmgate:sam true)")"
  assert_exit "allow: lgtmgate:sam with the flag false" 0 "$(run_payload "$MARKER_DIR" "$(payload lgtmgate:sam false)")"
  assert_exit "allow: lgtmgate:sam with no flag" 0 "$(run_payload "$MARKER_DIR" "$(payload lgtmgate:sam none)")"
  assert_exit "allow: lgtmgate:sam flag true, no pipeline config (hook is a no-op)" 0 "$(run_payload "$EMPTY_DIR" "$(payload lgtmgate:sam true)")"
fi

echo "$pass_count/$total PASS"
echo "[test-deny-sandbox-bypass] status=$([ "$fail_count" -eq 0 ] && echo ok || echo fail) passed=$pass_count failed=$fail_count"
[ "$fail_count" -eq 0 ] || exit 1
