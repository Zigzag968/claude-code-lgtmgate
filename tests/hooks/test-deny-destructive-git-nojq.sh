#!/usr/bin/env bash
# Regression test for the without-jq path of hooks/deny-destructive-git.sh (#800): with no `jq` on
# PATH, a command whose raw input names none of git, gh or rm (and no sandbox bypass) passes
# (exit 0); one that names them is refused (exit 2, message names jq).
# Usage: test-deny-destructive-git-nojq.sh [pass|deny|all]. Synthetic JSON on stdin, no real git/gh.
set -uo pipefail

group="${1:-all}"
case "$group" in pass|deny|all) ;; *) echo "usage: $0 [pass|deny|all]" >&2; exit 2 ;; esac

HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../hooks" && pwd)/deny-destructive-git.sh"

pass_count=0
fail_count=0
total=0

MSG_FILE="$(mktemp "${TMPDIR:-/tmp}/deny-nojq-msg.XXXXXX")"
MARKER_DIR="$(mktemp -d "${TMPDIR:-/tmp}/deny-nojq-marker.XXXXXX")"
EMPTY_DIR="$(mktemp -d "${TMPDIR:-/tmp}/deny-nojq-empty.XXXXXX")"
BIN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/deny-nojq-bin.XXXXXX")"
mkdir -p "$MARKER_DIR/.claude"
printf '{}' > "$MARKER_DIR/.claude/pipeline.config.json"
trap 'rm -f "$MSG_FILE"; rm -rf "$MARKER_DIR" "$EMPTY_DIR" "$BIN_DIR"' EXIT

# PATH dir of symlinks to the tools the hook needs, jq left out.
for tool in bash cat sed grep git head awk dirname perl mktemp uname tr basename readlink cut sort; do
  src="$(command -v "$tool" 2>/dev/null || true)"
  [ -n "$src" ] && ln -s "$src" "$BIN_DIR/$tool"
done
if PATH="$BIN_DIR" command -v jq >/dev/null 2>&1; then
  echo "FAIL - setup: jq is still reachable on the restricted PATH"
  exit 1
fi

# run_payload <dir> <json>: hook runs without jq, cwd = <dir>, prints the exit code
run_payload() {
  local dir="$1" json="$2"
  (
    cd "$dir" || exit 99
    printf '%s' "$json" | PATH="$BIN_DIR" "$BIN_DIR/bash" "$HOOK" >/dev/null 2>"$MSG_FILE"
  )
  echo "$?"
}

# cmd_payload <json-escaped command>
cmd_payload() { printf '{"tool_input":{"command":"%s"}}' "$1"; }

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

if [ "$group" = "pass" ] || [ "$group" = "all" ]; then
  assert_exit "pass: ls" 0 "$(run_payload "$MARKER_DIR" "$(cmd_payload 'ls')")"
  assert_exit "pass: ghost/form words are not git/gh/rm" 0 "$(run_payload "$MARKER_DIR" "$(cmd_payload 'echo ghost; grep -r form .')")"
  assert_exit "pass: multi-line pwd then ls" 0 "$(run_payload "$MARKER_DIR" "$(cmd_payload 'pwd\nls')")"
  assert_exit "pass: git clean -fd with no pipeline config (hook is a no-op)" 0 "$(run_payload "$EMPTY_DIR" "$(cmd_payload 'git clean -fd')")"
fi

if [ "$group" = "deny" ] || [ "$group" = "all" ]; then
  assert_exit "deny: git clean -fd" 2 "$(run_payload "$MARKER_DIR" "$(cmd_payload 'git clean -fd')")" "jq is required"
  assert_exit "deny: git reset --hard" 2 "$(run_payload "$MARKER_DIR" "$(cmd_payload 'git reset --hard')")" "jq is required"
  assert_exit "deny: git hidden behind a JSON newline" 2 "$(run_payload "$MARKER_DIR" "$(cmd_payload 'ls\ngit clean -fd')")" "jq is required"
  assert_exit "deny: git push --force" 2 "$(run_payload "$MARKER_DIR" "$(cmd_payload 'git push --force')")" "jq is required"
  assert_exit "deny: gh api ref delete" 2 "$(run_payload "$MARKER_DIR" "$(cmd_payload 'gh api -X DELETE repos/o/r/git/refs/heads/x')")" "jq is required"
  assert_exit "deny: rm -rf of a worktree path" 2 "$(run_payload "$MARKER_DIR" "$(cmd_payload 'rm -rf /Volumes/SSD/Dev/Worktrees/repo/issue-1')")" "jq is required"
  assert_exit "deny: sandbox bypass flag true" 2 "$(run_payload "$MARKER_DIR" '{"tool_input":{"command":"ps aux","dangerouslyDisableSandbox":true}}')" "jq is required"
fi

echo "$pass_count/$total PASS"
echo "[test-deny-destructive-git-nojq] status=$([ "$fail_count" -eq 0 ] && echo ok || echo fail) passed=$pass_count failed=$fail_count"
[ "$fail_count" -eq 0 ] || exit 1
