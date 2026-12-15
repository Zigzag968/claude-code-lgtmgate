#!/usr/bin/env bash
# lm_merge_base_in (scripts/lib/shared-gates.sh, #909): bringing the base into a branch must never drop an engine change when the base
# changed the same file. The real scripts/lead-merge.sh and scripts/ready-replay.sh on a real bare origin, the fake gh of
# lib/lead-merge-fixture.sh. The engine file is multi-line: line 2 and line 9 are code, line 11 is the BUILD line.
# Usage: bash tests/scripts/test-merge-base-in.sh [case]. With no argument every case runs. An unknown case fails.
# Offline, bash 3.2 compatible. Trailer: [test-merge-base-in] passed=<n> failed=<n>
set -u
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/merge-base-in-test.XXXXXX")"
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

ENGINE=workflows/deliver-pipeline.js
printf 'Closes #1\n<!-- acceptance:start -->\n- [x] a\n- [x] b\n<!-- acceptance:end -->\n' > "$BASE/good.md"

write_engine() { # <line 2> <line 9> <version>: the multi-line engine file, the BUILD line last
  printf 'L1\n%s\nL3\nL4\nL5\nL6\nL7\nL8\n%s\nL10\nconst BUILD = { plugin: '"'"'lgtmgate'"'"', version: '"'"'%s'"'"', cutFrom: '"'"'abc1234'"'"' }\n' "$1" "$2" "$3" > "$ENGINE"
}
write_manifest() { # <version>; NESTED_VERSION=1 adds a nested "version" key after the top-level one
  if [ -n "${NESTED_VERSION:-}" ]; then
    printf '{\n  "name": "lgtmgate",\n  "version": "%s",\n  "deps": {\n    "version": "1.0"\n  }\n}\n' "$1" > .claude-plugin/plugin.json
  else
    printf '{\n  "name": "lgtmgate",\n  "version": "%s",\n  "x": 1\n}\n' "$1" > .claude-plugin/plugin.json
  fi
}

# eng_scenario <engine-conflict|version-only>: $D holds the multi-line engine on main and on the branch; then the pull request edits
# line 2 and bumps to 0.8.81, the base bumps to 0.8.82 and edits line 2 (engine-conflict) or line 9 (version-only)
eng_scenario() {
  local shape="$1" base2=L2 base9=L9
  [ "$shape" != engine-conflict ] || base2=BASE_ENGINE
  [ "$shape" != version-only ] || base9=BASE_ENGINE
  [ -d "$D/other" ] || git clone -q "$D/origin.git" "$D/other" 2>/dev/null
  ( cd "$D/other" && git config user.email t@t && git config user.name t && git checkout -q main \
    && write_engine L2 L9 0.8.80 && git add -A && git commit -qm "main: multi-line engine" && git push -q origin main ) >/dev/null 2>&1
  ( cd "$D/work" && git fetch -q origin && git merge -q --no-edit origin/main \
    && write_engine PR_ENGINE L9 0.8.81 && write_manifest 0.8.81 && git add -A && git commit -qm "branch: engine edit and bump" \
    && git push -q origin "$LM_BRANCH" ) >/dev/null 2>&1
  ( cd "$D/other" && write_engine "${base2}" "$base9" 0.8.82 && write_manifest 0.8.82 \
    && git add -A && git commit -qm "main: engine edit and bump" && git push -q origin main ) >/dev/null 2>&1
}
in_head() { git --git-dir="$D/origin.git" show "$(head_of "$D")":"$1"; } # <path>: the file as the pushed head holds it
no_bump_commit() { ! git -C "$D/work" log --format=%s | grep -q 'chore: bump'; }
no_pr_merge() { ! grep -q 'pr merge' "$D/log"; }

case_merge_lead_merge_engine_conflict() {
  export LM_BRANCH=feat/x
  D="$(setup lm-engine)"; eng_scenario engine-conflict
  SCRIPT="$ROOT/scripts/lead-merge.sh" run "$D" "$BASE/good.md"; rc=$?
  check_that "lead-merge engine conflict: refused (rc=$rc)" test "$rc" -ne 0
  check_that "lead-merge engine conflict: the engine file is named" grep -qF "$ENGINE" "$D/out"
  check_that "lead-merge engine conflict: nothing pushed" test ! -s "$D/pushes"
  check_that "lead-merge engine conflict: no merge call" no_pr_merge
  check_that "lead-merge engine conflict: the worktree is clean" test -z "$(git -C "$D/work" status --porcelain)"
  check_that "lead-merge engine conflict: no bump commit" no_bump_commit
  check_that "lead-merge engine conflict: the worktree file holds the PR's engine line" grep -qx PR_ENGINE "$D/work/$ENGINE"
}

case_merge_lead_merge_version_only() {
  export LM_BRANCH=feat/x
  D="$(setup lm-vonly)"; eng_scenario version-only
  SCRIPT="$ROOT/scripts/lead-merge.sh" run "$D" "$BASE/good.md"; rc=$?
  check_that "lead-merge version-only: merged (rc=$rc)" test "$rc" -eq 0
  check_that "lead-merge version-only: one push" test "$(wc -l < "$D/pushes" | tr -d ' ')" = 1
  check_that "lead-merge version-only: the pushed head keeps the PR's engine line" sh -c "git --git-dir='$D/origin.git' show '$(head_of "$D"):$ENGINE' | grep -qx PR_ENGINE"
  check_that "lead-merge version-only: the pushed head keeps the base's engine line" sh -c "git --git-dir='$D/origin.git' show '$(head_of "$D"):$ENGINE' | grep -qx BASE_ENGINE"
  check_that "lead-merge version-only: BUILD at max+1" sh -c "git --git-dir='$D/origin.git' show '$(head_of "$D"):$ENGINE' | grep -qF \"version: '0.8.83'\""
  check_that "lead-merge version-only: manifest at max+1" sh -c "git --git-dir='$D/origin.git' show '$(head_of "$D"):.claude-plugin/plugin.json' | grep -qF '\"version\": \"0.8.83\"'"
  check_that "lead-merge version-only: the merge commit is in the history" test "$(git -C "$D/work" log --merges --format=%s | grep -c 'Merge')" -ge 1
  check_that "lead-merge version-only: the merge call was made" grep -q 'pr merge' "$D/log"
}

case_merge_lead_merge_nested_version() {
  export LM_BRANCH=feat/x
  D="$(setup lm-nested)"; NESTED_VERSION=1 eng_scenario version-only
  SCRIPT="$ROOT/scripts/lead-merge.sh" run "$D" "$BASE/good.md"; rc=$?
  check_that "lead-merge nested version: merged (rc=$rc)" test "$rc" -eq 0
  check_that "lead-merge nested version: the nested key is untouched" sh -c "git --git-dir='$D/origin.git' show '$(head_of "$D"):.claude-plugin/plugin.json' | grep -qF '\"version\": \"1.0\"'"
  check_that "lead-merge nested version: the manifest is valid JSON" sh -c "git --git-dir='$D/origin.git' show '$(head_of "$D"):.claude-plugin/plugin.json' | node -e 'JSON.parse(require(\"fs\").readFileSync(0,\"utf8\"))'"
}

case_merge_ready_replay() {
  qsetup bi-engine; eng_scenario engine-conflict; qrun
  expect_refused_before "ready-replay engine conflict: refused" 'ready-replay: REFUSED mergeable-conflicting:' 1
  check_that "ready-replay engine conflict: the engine file is named" has "$ENGINE"

  qsetup bi-vonly 'non-regression|0|grep -qx PR_ENGINE workflows/deliver-pipeline.js && grep -qx BASE_ENGINE workflows/deliver-pipeline.js'
  eng_scenario version-only; qrun
  expect_ready "ready-replay version-only: ready, so the replayed tree holds both engine lines"
}

ALL="lead-merge-engine-conflict lead-merge-version-only lead-merge-nested-version ready-replay"
SELECTED="${1:-$ALL}"
for name in $SELECTED; do
  case " $ALL " in
    *" $name "*) "case_merge_$(printf '%s' "$name" | tr '-' '_')" ;;
    *) bad "no case named '$name'" ;;
  esac
done

echo "[test-merge-base-in] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
