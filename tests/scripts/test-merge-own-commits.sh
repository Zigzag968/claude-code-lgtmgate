#!/usr/bin/env bash
# Regression test for #931: the merge script judges the commits it did not review by their tree, not by their subject or parents, and
# no python3 of the ready-replay or plugin-versions scripts imports a json.py of the current directory. Offline.
# Usage: test-merge-own-commits.sh [<case>]   (local-ahead, merge-extra, bump-subject, pyshadow; exit 2 on another name)
# Cases: local-ahead  a local commit above origin/<head> that is not the script's own refuses the merge before any push, an own bump
#                     commit stays accepted and is pushed;
#        merge-extra  review_own_commits_only accepts a plain merge of the base and a merge whose version conflict is resolved, and
#                     refuses a merge of the base that also adds a file;
#        bump-subject a commit with the bump subject touching another file is refused on the normal and the dependency-update path;
#        pyshadow     a json.py in the current directory is not run by plugin-versions.sh nor ready-replay.sh.
set -uo pipefail
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ONLY="${1:-}"
case "$ONLY" in
  ''|local-ahead|merge-extra|bump-subject|pyshadow) ;;
  *) echo "unknown case: $ONLY (local-ahead, merge-extra, bump-subject, pyshadow)" >&2; exit 2 ;;
esac
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/merge-own-commits-test.XXXXXX")"
# shellcheck source=lib/lead-merge-fixture.sh
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"   # fake gh and claude on $BASE/bin, setup/run (defines SCRIPT)
export CLAUDE_CONFIG_DIR="$BASE/userclaude"; mkdir -p "$CLAUDE_CONFIG_DIR"
# shellcheck source=../../scripts/lib/review-check.sh
. "$ROOT/scripts/lib/review-check.sh"
# shellcheck source=../../scripts/lib/dependency-update.sh
. "$ROOT/scripts/lib/dependency-update.sh"

want() { [ -z "$ONLY" ] || [ "$ONLY" = "$1" ]; }
printf 'Reviewed.\n\n<!-- acceptance:start -->\n- [x] done\n<!-- acceptance:end -->\n' > "$BASE/ord.md"
merged() { grep -q 'pr merge 7 -R o/r --merge' "$D/log"; }

# scratch <name>: a repo on main with the two version files, then a branch `feat` from it; sets R
scratch() {
  R="$BASE/$1"; mkdir -p "$R"
  ( cd "$R" && git init -q -b main && git config user.email t@t && git config user.name t && mkdir -p .claude-plugin workflows \
    && printf '{\n  "version": "0.8.80",\n  "x": 1\n}\n' > .claude-plugin/plugin.json \
    && printf "const BUILD = { version: '0.8.80' }\n" > workflows/deliver-pipeline.js && echo a > p \
    && git add -A && git commit -qm init && git checkout -q -b feat && echo f > f.txt && git add -A && git commit -qm feat \
    && git checkout -q main && echo m > m.txt && git add -A && git commit -qm main && git checkout -q feat ) >/dev/null 2>&1
}
# bump_files <dir>: the version line of plugin.json moves to 9.9.9
bump_files() { ( cd "$1" && sed -i.bak 's/0.8.80/9.9.9/' .claude-plugin/plugin.json && rm -f .claude-plugin/*.bak ); }

if want local-ahead; then
  D="$(setup local-ahead)"; : > "$D/comments.keep"
  ( cd "$D/work" && echo more > g.txt && git add -A && git commit -qm 'feat: local only' ) >/dev/null 2>&1
  review_at "$D" "$(head_of "$D")"
  run "$D" "$BASE/ord.md"; rc=$?
  [ "$rc" -ne 0 ] && grep -qF 'FAIL: review-stale' "$D/out" && [ ! -s "$D/pushes" ] && ! merged \
    && ok "local-ahead: an unreviewed local commit refuses the merge before any push" || bad "local-ahead (rc=$rc): $(tail -6 "$D/out")"
  D="$(setup local-own)"; : > "$D/comments.keep"
  ( cd "$D/work" && sed -i.bak 's/"version": "0.8.80"/"version": "0.8.81"/' .claude-plugin/plugin.json && rm -f .claude-plugin/*.bak \
      && git add -A && git commit -qm 'chore: bump 0.8.81 (lead-merge)' ) >/dev/null 2>&1
  review_at "$D" "$(head_of "$D")"
  run "$D" "$BASE/ord.md"; rc=$?
  [ "$rc" -eq 0 ] && [ -s "$D/pushes" ] && merged \
    && ok "local-ahead: a local-only own bump commit is still accepted and pushed" || bad "local-own (rc=$rc): $(tail -6 "$D/out")"
fi

if want merge-extra; then
  scratch plain; ( cd "$R" && git merge -q --no-edit main ) >/dev/null 2>&1
  ( cd "$R" && review_own_commits_only "$(git rev-parse HEAD^1)" HEAD main ) \
    && ok "merge-extra: a plain merge of the base is accepted" || bad "merge-extra plain: refused"
  scratch evil; ( cd "$R" && git merge -q --no-commit --no-ff main && echo x > evil && git add -A && git commit -qm 'Merge main' ) >/dev/null 2>&1
  ( cd "$R" && review_own_commits_only "$(git rev-parse HEAD^1)" HEAD main ) \
    && bad "merge-extra evil: a merge of the base adding a file was accepted" || ok "merge-extra: a merge of the base that also adds a file is refused"
  scratch conflict
  ( cd "$R" && sed -i.bak 's/0.8.80/0.8.81/' .claude-plugin/plugin.json && rm -f .claude-plugin/*.bak && git commit -qam 'bump on branch' \
    && git checkout -q main && sed -i.bak 's/0.8.80/0.8.82/' .claude-plugin/plugin.json && rm -f .claude-plugin/*.bak && git commit -qam 'bump on main' \
    && git checkout -q feat && { git merge --no-edit main || true; } \
    && sed -i.bak '/^<<<<<<<\|^=======\|^>>>>>>>\|0.8.81/d' .claude-plugin/plugin.json && rm -f .claude-plugin/*.bak && git add -A && git commit -qm 'Merge main' ) >/dev/null 2>&1
  [ "$(git -C "$R" rev-list --parents -n 1 HEAD | wc -w | tr -d ' ')" -eq 3 ] || bad "merge-extra conflict: fixture did not produce a merge commit"
  ( cd "$R" && review_own_commits_only "$(git rev-parse HEAD^1)" HEAD main ) \
    && ok "merge-extra: a merge whose conflicting version file is resolved is accepted" || bad "merge-extra conflict: refused"
fi

if want bump-subject; then
  dep() { # <reviewed>: lm_dep_before_push with die stubbed, HEAD = the checkout
    ( cd "$R" && die() { echo "$*" >&2; exit 1; } && PR=7 && LM_DEP_HEAD="$1" && LM_BASE_SHA="$(git rev-parse main)" && export PR LM_DEP_HEAD LM_BASE_SHA && lm_dep_before_push ) >/dev/null 2>&1
  }
  scratch bump
  echo changed > "$R/p"; bump_files "$R"
  ( cd "$R" && git add -A && git commit -qm 'chore: bump 9.9.9 (lead-merge)' ) >/dev/null 2>&1
  rev="$(git -C "$R" rev-parse HEAD^)"
  ( cd "$R" && review_own_commits_only "$rev" HEAD main ) && bad "bump-subject: normal path accepted a bump subject touching p" \
    || ok "bump-subject: the normal path refuses a bump subject touching another file"
  dep "$rev" && bad "bump-subject: dependency path accepted a bump subject touching p" || ok "bump-subject: the dependency path refuses a bump subject touching another file"
  scratch bump-ok
  bump_files "$R"; ( cd "$R" && git add -A && git commit -qm 'chore: bump 9.9.9 (lead-merge)' ) >/dev/null 2>&1
  rev="$(git -C "$R" rev-parse HEAD^)"
  ( cd "$R" && review_own_commits_only "$rev" HEAD main ) && dep "$rev" \
    && ok "bump-subject: a bump commit touching only the version file passes both paths" || bad "bump-subject: a genuine bump commit was refused"
fi

if want pyshadow; then
  # #931: a json.py in the current directory must not run under plugin-versions.sh nor ready-replay.sh
  W="$BASE/shadow"; mkdir -p "$W/bin" "$W/.claude"; WIT="$BASE/witness"; export WIT
  printf 'import os\nopen(os.environ["WIT"], "w").close()\n' > "$W/json.py"
  printf '{"repo":"o/r"}\n' > "$W/.claude/pipeline.config.json"
  printf '#!/bin/sh\nexit 1\n' > "$W/bin/gh"; printf '#!/bin/sh\necho "[]"\n' > "$W/bin/claude"; chmod +x "$W/bin/gh" "$W/bin/claude"
  rm -f "$WIT"; ( cd "$W" && python3 -c 'import json' ) >/dev/null 2>&1
  if [ ! -e "$WIT" ]; then bad "pyshadow: the witness is not written by a plain python3 (vacuous test)"; else
    rm -f "$WIT"
    ( cd "$W" && PATH="$W/bin:$PATH" bash "$ROOT/scripts/ready-replay.sh" 7 ) >/dev/null 2>&1
    [ ! -e "$WIT" ] && ok "pyshadow: ready-replay.sh did not run the json.py of the current directory" || bad "pyshadow: ready-replay.sh ran the foreign json.py"
    rm -f "$WIT"
    ( cd "$W" && PATH="$W/bin:$PATH" bash "$ROOT/scripts/plugin-versions.sh" ) >/dev/null 2>&1
    ( cd "$W" && PATH="$W/bin:$PATH" bash "$ROOT/scripts/plugin-versions.sh" --target 1.0.0 ) >/dev/null 2>&1
    [ ! -e "$WIT" ] && ok "pyshadow: plugin-versions.sh did not run the json.py of the current directory" || bad "pyshadow: plugin-versions.sh ran the foreign json.py"
  fi
fi

echo "[merge-own-commits test] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
