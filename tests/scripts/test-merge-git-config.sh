#!/usr/bin/env bash
# Regression test for #946: the merge script recognises the commits it makes under a local git config, and every refusal on these paths
# names its cause. Offline.
# Usage: test-merge-git-config.sh [<case>]   (bump-forms, merge-checked, git-old, bump-hook; exit 2 on another name)
# Cases: bump-forms    a bump written with core.abbrev=5 and one whose BUILD line ends with `;` are the script's own (real lead-merge.sh run,
#                      a re-run, and the replay), while a 3-hex or non-hex cutFrom, code after the BUILD object and a hand edit are refused
#                      on both paths (review_own_commits_only and the dependency-update path);
#                      A signed bump under log.showSignature=true is the script's own; a signed hand edit is refused.
#        merge-checked lm_merge_base_in under diff.algorithm=patience, on a file where a plain merge really differs from the replay, gives a
#                      merge the replay recognises; a merge the replay does not recognise is undone (HEAD as before, clean tree) and refused by
#                      FAIL: base-merge-differs (HEAD is NOT restored, with the command, when the reset fails); a fast-forward and a hand merge
#                      already on the branch ("Already up to date") are not judged, and the real script merges after that remedy;
#        git-old       a git without merge-tree --write-tree refuses by FAIL: git-too-old, naming 2.38 and the consumer-reference entry, once,
#                      before the merge (no base-merge-differs behind it);
#        bump-hook     a pre-commit hook that rewrites the manifest during the bump commit is refused by FAIL: bump-hook-changed, HEAD restored,
#                      nothing pushed; a hook that leaves a change in the tree is refused with HEAD NOT restored and the command.
set -uo pipefail
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ONLY="${1:-}"
case "$ONLY" in
  ''|bump-forms|merge-checked|git-old|bump-hook) ;;
  *) echo "unknown case: $ONLY (bump-forms, merge-checked, git-old, bump-hook)" >&2; exit 2 ;;
esac
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/merge-git-config-test.XXXXXX")"
# shellcheck source=lib/lead-merge-fixture.sh
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"
export CLAUDE_CONFIG_DIR="$BASE/userclaude"; mkdir -p "$CLAUDE_CONFIG_DIR"
# shellcheck source=../../scripts/lib/review-check.sh
. "$ROOT/scripts/lib/review-check.sh"
# shellcheck source=../../scripts/lib/shared-gates.sh
. "$ROOT/scripts/lib/shared-gates.sh"
# shellcheck source=../../scripts/lib/dependency-update.sh
. "$ROOT/scripts/lib/dependency-update.sh"

want() { [ -z "$ONLY" ] || [ "$ONLY" = "$1" ]; }
printf 'Reviewed.\n\n<!-- acceptance:start -->\n- [x] done\n<!-- acceptance:end -->\n' > "$BASE/ord.md"
merged() { grep -q 'pr merge 7 -R o/r --merge' "$D/log"; }

lines() { printf '%s' "$1" | tr '|' '\n'; } # a file as one `|`-separated string (a fixture in a line)
signcfg() { # <repo>: ssh commit signing on, log.showSignature=true (the signature check is then printed by `git log`)
  [ -f "$BASE/sk" ] || ssh-keygen -q -t ed25519 -N '' -f "$BASE/sk" >/dev/null 2>&1
  echo "t@t $(cat "$BASE/sk.pub")" > "$BASE/as"
  git -C "$1" config gpg.format ssh; git -C "$1" config user.signingkey "$BASE/sk"; git -C "$1" config commit.gpgsign true
  git -C "$1" config gpg.ssh.allowedSignersFile "$BASE/as"; git -C "$1" config log.showSignature true
}
scratch() { # <name>: a repo on main with the two version files, then a branch `feat`; sets R
  R="$BASE/$1"; mkdir -p "$R"
  ( cd "$R" && git init -q -b main && git config user.email t@t && git config user.name t && mkdir -p .claude-plugin workflows \
    && printf '{\n  "version": "0.8.80",\n  "x": 1\n}\n' > .claude-plugin/plugin.json \
    && printf "const BUILD = { version: '0.8.80' };\n" > workflows/deliver-pipeline.js && echo a > p \
    && git add -A && git commit -qm init && git checkout -q -b feat && echo f > f.txt && git add -A && git commit -qm feat ) >/dev/null 2>&1
}
dep() { # <reviewed>: lm_dep_before_push with die stubbed, HEAD = the checkout
  ( cd "$R" && die() { echo "$*" >&2; exit 1; } && PR=7 && LM_DEP_HEAD="$1" && LM_BASE_SHA="$(git rev-parse main)" && export PR LM_DEP_HEAD LM_BASE_SHA && lm_dep_before_push ) >/dev/null 2>&1
}
both() { ( cd "$R" && review_own_commits_only "$1" HEAD main ) >/dev/null 2>&1 && dep "$1"; }
# forms <label> <cutFrom> <semi 0|1> <edit>: a bump commit written by the script's writer, then <edit> applied to the working tree
bump_with() { # <name> <cutFrom> <semi 0|1> <sed on the workflow line, or empty>
  scratch "$1"
  if [ "$3" = 0 ]; then ( cd "$R" && printf "const BUILD = { version: '0.8.80' }\n" > workflows/deliver-pipeline.js && git add -A && git commit -qm nosemi ) >/dev/null 2>&1; fi
  ( cd "$R" && review_bump_write 9.9.9 "$2" 1 .claude-plugin/plugin.json workflows/deliver-pipeline.js ) >/dev/null 2>&1
  [ -z "$4" ] || ( cd "$R" && sed -i.bak "$4" workflows/deliver-pipeline.js && rm -f workflows/*.bak )
  ( cd "$R" && git add -A && git commit -qm 'chore: bump 9.9.9 (lead-merge)' ) >/dev/null 2>&1
}
verdict() { # <expect ok|refused> <label>
  local rev; rev="$(git -C "$R" rev-parse HEAD^)"
  if both "$rev"; then [ "$1" = ok ] && ok "bump-forms: $2" || bad "bump-forms: $2 (accepted)"
  else [ "$1" = refused ] && ok "bump-forms: $2" || bad "bump-forms: $2 (refused)"; fi
}

if want bump-forms; then
  bump_with bf-abbrev5 abcde 0 ""; verdict ok "a 5-hex cutFrom (core.abbrev=5) is accepted on both paths"
  bump_with bf-semi abcdef0 1 ""; verdict ok "a BUILD line ending with ; is accepted on both paths"
  bump_with bf-3hex abc 0 ""; verdict refused "a 3-hex cutFrom is refused on both paths"
  bump_with bf-nonhex xyz1234 0 ""; verdict refused "a non-hex cutFrom is refused on both paths"
  bump_with bf-evil abcdef0 0 's/$/; evil()/'; verdict refused "code after the BUILD object is refused on both paths"
  bump_with bf-semis abcdef0 0 's/$/;;/'; verdict refused "a double ; after the BUILD object is refused on both paths"
  bump_with bf-hand abcdef0 0 ""; ( cd "$R" && git reset -q --soft HEAD^ && sed -i.bak 's/"x": 1/"x": 2/' .claude-plugin/plugin.json && rm -f .claude-plugin/*.bak \
    && git add -A && git commit -qm 'chore: bump 9.9.9 (lead-merge)' ) >/dev/null 2>&1
  verdict refused "a hand edit under the bump subject is refused on both paths"

  # the real script, core.abbrev=5 and a BUILD line ending with ;
  D="$(setup bf-real)"; : > "$D/comments.keep"
  ( cd "$D/work" && git config core.abbrev 5 && sed -i.bak 's/$/;/' workflows/deliver-pipeline.js && rm -f workflows/*.bak \
      && git add -A && git commit -qm 'feat: semi' && git push -q origin feat/x ) >/dev/null 2>&1
  reviewed="$(head_of "$D")"; review_at "$D" "$reviewed"
  main_commit "$D" 0 m.txt main
  run "$D" "$BASE/ord.md"; rc=$?
  build="$(git -C "$D/origin.git" show feat/x:workflows/deliver-pipeline.js)"
  [ "$rc" -eq 0 ] && [ -s "$D/pushes" ] && merged && printf '%s' "$build" | grep -qE "cutFrom: '[0-9a-f]{5}' \};$" \
    && ok "bump-forms: the real script merges with core.abbrev=5 and a BUILD line ending with ;" || bad "bump-forms real run (rc=$rc): $(tail -6 "$D/out")"
  ( cd "$D/work" && git fetch -q origin && git merge -q --ff-only origin/feat/x && review_own_commits_only "$reviewed" HEAD origin/main ) >/dev/null 2>&1 \
    && ok "bump-forms: a re-run recognises the script's own merge and bump commits" || bad "bump-forms: a re-run refused the script's own commits"

  # signed commits with log.showSignature=true: the signature check must not hide the bump subject; a signed hand edit is still refused
  D="$(setup bf-sign)"; : > "$D/comments.keep"; signcfg "$D/work"
  ( cd "$D/work" && echo more > g.txt && git add -A && git commit -qm 'feat: signed' && git push -q origin feat/x ) >/dev/null 2>&1
  reviewed="$(head_of "$D")"; review_at "$D" "$reviewed"
  main_commit "$D" 0 m.txt main
  run "$D" "$BASE/ord.md"; rc=$?
  [ "$rc" -eq 0 ] && [ -s "$D/pushes" ] && merged && git -C "$D/work" fetch -q origin && [ "$(git -C "$D/work" log --no-show-signature -1 --format=%G? origin/feat/x)" = G ] \
    && ok "bump-forms: the real script merges signed commits under log.showSignature=true" || bad "bump-forms signed run (rc=$rc): $(tail -6 "$D/out")"
  ( cd "$D/work" && git fetch -q origin && git merge -q --ff-only origin/feat/x && review_own_commits_only "$reviewed" HEAD origin/main ) >/dev/null 2>&1 \
    && ok "bump-forms: a re-run recognises the signed merge and bump under log.showSignature=true" || bad "bump-forms: a re-run refused the signed commits"
  bump_with bf-signhand abcdef0 0 ""; signcfg "$R"
  ( cd "$R" && git reset -q --soft HEAD^ && sed -i.bak 's/"x": 1/"x": 2/' .claude-plugin/plugin.json && rm -f .claude-plugin/*.bak \
    && git add -A && git commit -qm 'chore: bump 9.9.9 (lead-merge)' ) >/dev/null 2>&1
  verdict refused "a signed hand edit under the bump subject is refused (log.showSignature=true)"
fi

if want merge-checked; then
  # a file that REALLY diverges: a plain `git merge` under diff.algorithm=patience gives another tree than `git merge-tree --write-tree`
  P_BASE='}|b|x|{|{||{|a||{||}|{|{|b|b|{|}|{||b|{||{|}|'
  P_OURS='}|}|b|}|}|b|x|{|{|}|b|x|{|{||n4||{|a||{||}|{|{|b|b|{|{||b|{||{|}|'
  P_THEIRS='}|b|x|}|b|x|{|{||{|a||{||}|{|{|b||}|{|{|b|b|{|}|{||b|{||{|}|'
  D="$(setup mc)"; w="$D/work"
  ( cd "$w" && git checkout -q main && lines "$P_BASE" > f && git add -A && git commit -qm base && git push -q origin main \
      && git checkout -q -b mc && lines "$P_OURS" > f && git add -A && git commit -qm ours ) >/dev/null 2>&1
  main_commit "$D" 0 f "$(lines "$P_THEIRS")"
  ( cd "$w" && git fetch -q origin && git config diff.algorithm patience ) >/dev/null 2>&1
  pre="$(git -C "$w" rev-parse HEAD)"
  ( cd "$w" && git merge -q --no-edit origin/main ) >/dev/null 2>&1
  if ( cd "$w" && review_is_base_merge HEAD origin/main ) >/dev/null 2>&1; then bad "merge-checked: control: a plain merge under patience must differ from the replay (fixture too weak)"
  else ok "merge-checked: control: a plain git merge under diff.algorithm=patience is not the merge the replay rebuilds"; fi
  git -C "$w" reset -q --keep "$pre"
  ( cd "$w" && die() { echo "$*" >&2; exit 1; } && lm_merge_base_in main ) > "$D/o1" 2>&1; rc=$?
  ( cd "$w" && review_is_base_merge HEAD origin/main ) >/dev/null 2>&1 && [ "$rc" -eq 0 ] && [ "$(git -C "$w" rev-list --parents -n 1 HEAD | wc -w)" -eq 3 ] \
    && ok "merge-checked: under diff.algorithm=patience the script's merge is made and the replay recognises it" || bad "merge-checked patience (rc=$rc): $(tail -3 "$D/o1")"

  git -C "$w" reset -q --keep "$pre"
  ( cd "$w" && die() { echo "$*" >&2; exit 1; } && review_is_base_merge() { return 1; } && lm_merge_base_in main ) > "$D/o2" 2>&1; rc=$?
  [ "$rc" -ne 0 ] && grep -qF 'FAIL: base-merge-differs' "$D/o2" && grep -qF 'HEAD restored' "$D/o2" && grep -qF 'docs/consumer-reference.md (base-merge-differs)' "$D/o2" \
    && [ "$(git -C "$w" rev-parse HEAD)" = "$pre" ] && [ -z "$(git -C "$w" status --porcelain)" ] \
    && [ ! -s "$D/pushes" ] \
    && ok "merge-checked: a merge the replay does not recognise is undone and refused by name, nothing pushed" || bad "merge-checked refusal (rc=$rc): $(tail -3 "$D/o2")"

  # the reset cannot run (a hook left a change in the tree): the refusal says HEAD is NOT restored and gives the command
  printf '#!/bin/sh\necho dirty >> f\n' > "$w/.git/hooks/post-merge"; chmod +x "$w/.git/hooks/post-merge"
  git -C "$w" reset -q --keep "$pre"
  ( cd "$w" && die() { echo "$*" >&2; exit 1; } && review_is_base_merge() { return 1; } && lm_merge_base_in main ) > "$D/o4" 2>&1; rc=$?
  [ "$rc" -ne 0 ] && grep -qF 'FAIL: base-merge-differs' "$D/o4" && grep -qF 'HEAD is NOT restored' "$D/o4" && grep -qF "git reset --keep $pre" "$D/o4" && ! grep -qF 'HEAD restored' "$D/o4" \
    && [ "$(git -C "$w" rev-parse HEAD)" != "$pre" ] \
    && ok "merge-checked: when git reset --keep fails the refusal says HEAD is NOT restored and gives the command" || bad "merge-checked reset failure (rc=$rc): $(tail -3 "$D/o4")"
  git -C "$w" checkout -q -- . ; git -C "$w" reset -q --keep "$pre"; rm -f "$w/.git/hooks/post-merge"

  ( cd "$w" && git checkout -q -b ffb origin/main ) >/dev/null 2>&1
  main_commit "$D" 0 m2.txt more
  ( cd "$w" && git fetch -q origin ) >/dev/null 2>&1
  ( cd "$w" && die() { echo "$*" >&2; exit 1; } && review_is_base_merge() { return 1; } && lm_merge_base_in main ) > "$D/o3" 2>&1; rc=$?
  [ "$rc" -eq 0 ] && [ "$(git -C "$w" rev-parse HEAD)" = "$(git -C "$w" rev-parse origin/main)" ] \
    && ok "merge-checked: a fast-forward (one parent) is not checked" || bad "merge-checked fast-forward (rc=$rc): $(tail -3 "$D/o3")"

  # a head that already holds the base through a merge of a person (a resolved conflict): nothing is merged, so nothing is judged (#946)
  D="$(setup mh)"; main_commit "$D" 0 f.txt theirs; w="$D/work"
  ( cd "$w" && git fetch -q origin && { git merge --no-edit origin/main; true; } && echo resolved > f.txt && git add -A && git commit -qm 'Merge main by hand' && git push -q origin feat/x ) >/dev/null 2>&1
  pre="$(git -C "$w" rev-parse HEAD)"
  ( cd "$w" && die() { echo "$*" >&2; exit 1; } && lm_merge_base_in main ) > "$D/o5" 2>&1; rc=$?
  [ "$rc" -eq 0 ] && [ "$(git -C "$w" rev-parse HEAD)" = "$pre" ] && [ "$(git -C "$w" rev-list --parents -n 1 HEAD | wc -w)" -eq 3 ] \
    && ok "merge-checked: a hand merge with a resolved conflict, already on the branch, is not judged (Already up to date)" || bad "merge-checked hand merge (rc=$rc): $(tail -3 "$D/o5")"
  run "$D" "$BASE/ord.md"; rc=$?
  [ "$rc" -eq 0 ] && [ -s "$D/pushes" ] && merged \
    && ok "merge-checked: the real script merges after the documented remedy (a hand merge pushed, then a re-run)" || bad "merge-checked remedy re-run (rc=$rc): $(tail -6 "$D/out")"
fi

if want git-old; then
  D="$(setup go)"; main_commit "$D" 0 m.txt main
  ( cd "$D/work" && git fetch -q origin && git merge -q --no-edit origin/main ) >/dev/null 2>&1
  REALGIT="$(command -v git)"; mkdir -p "$BASE/shim"
  printf '#!/bin/sh\ncase "$1" in\n  --version) echo "git version 2.37.1"; exit 0 ;;\n  merge-tree) exit 129 ;;\nesac\nexec "%s" "$@"\n' "$REALGIT" > "$BASE/shim/git"; chmod +x "$BASE/shim/git"
  ( cd "$D/work" && PATH="$BASE/shim:$PATH" review_is_base_merge HEAD origin/main ) > "$D/o" 2>&1; rc=$?
  [ "$rc" -ne 0 ] && grep -qF 'FAIL: git-too-old' "$D/o" && grep -qF '2.38' "$D/o" && grep -qF 'docs/consumer-reference.md (git-too-old)' "$D/o" \
    && ok "git-old: a git without merge-tree --write-tree is refused by name with the version needed" || bad "git-old (rc=$rc): $(cat "$D/o")"
  ( cd "$D/work" && PATH="$BASE/shim:$PATH" review_own_commits_only "$(git rev-parse HEAD^1)" HEAD origin/main ) > "$D/o" 2>&1; rc=$?
  [ "$rc" -ne 0 ] && grep -qF 'FAIL: git-too-old' "$D/o" \
    && ok "git-old: the re-run path names the cause as well" || bad "git-old re-run (rc=$rc): $(cat "$D/o")"
  ( cd "$D/work" && review_is_base_merge HEAD origin/main ) >/dev/null 2>&1 \
    && ok "git-old: the real git of this machine is supported" || bad "git-old: the real git was refused"

  # before the merge, one refusal: nothing merged, no base-merge-differs behind it
  D="$(setup go2)"; main_commit "$D" 0 m.txt main
  ( cd "$D/work" && git fetch -q origin ) >/dev/null 2>&1; pre="$(git -C "$D/work" rev-parse HEAD)"
  ( cd "$D/work" && die() { echo "$*" >&2; exit 1; } && PATH="$BASE/shim:$PATH" lm_merge_base_in main ) > "$D/o" 2>&1; rc=$?
  [ "$rc" -ne 0 ] && [ "$(grep -cF 'FAIL: git-too-old' "$D/o")" -eq 1 ] && ! grep -qF 'base-merge-differs' "$D/o" && grep -qF '2.38' "$D/o" \
    && [ "$(git -C "$D/work" rev-parse HEAD)" = "$pre" ] && [ -z "$(git -C "$D/work" status --porcelain)" ] \
    && ok "git-old: lm_merge_base_in refuses once, by name, before the merge" || bad "git-old before the merge (rc=$rc): $(cat "$D/o")"

  # the base did not move (already an ancestor of HEAD): nothing to replay, an old git is accepted (#946)
  D="$(setup go3)"; ( cd "$D/work" && git fetch -q origin ) >/dev/null 2>&1; pre="$(git -C "$D/work" rev-parse HEAD)"
  ( cd "$D/work" && die() { echo "$*" >&2; exit 1; } && PATH="$BASE/shim:$PATH" lm_merge_base_in main ) > "$D/o" 2>&1; rc=$?
  [ "$rc" -eq 0 ] && ! grep -qF 'git-too-old' "$D/o" && [ "$(git -C "$D/work" rev-parse HEAD)" = "$pre" ] \
    && ok "git-old: an old git with the base not moved is accepted (nothing to replay)" || bad "git-old base not moved (rc=$rc): $(cat "$D/o")"
fi

if want bump-hook; then
  D="$(setup bh)"; : > "$D/comments.keep"
  printf '#!/bin/sh\nsed -i.bak "s/\\"x\\": 1/\\"x\\": 2/" .claude-plugin/plugin.json\nrm -f .claude-plugin/plugin.json.bak\ngit add .claude-plugin/plugin.json\n' > "$D/work/.git/hooks/pre-commit"
  chmod +x "$D/work/.git/hooks/pre-commit"
  review_at "$D" "$(head_of "$D")"
  main_commit "$D" 0 m.txt main
  run "$D" "$BASE/ord.md"; rc=$?
  w="$D/work"
  [ "$rc" -ne 0 ] && grep -qF 'FAIL: bump-hook-changed' "$D/out" && [ ! -s "$D/pushes" ] && ! merged \
    && [ -z "$(git -C "$w" status --porcelain)" ] && ! git -C "$w" log -1 --format=%s | grep -qF 'chore: bump' \
    && ! git -C "$w" show HEAD:.claude-plugin/plugin.json | grep -qF '"x": 2' \
    && ok "bump-hook: a hook that rewrites the manifest during the bump commit is refused by name, HEAD restored, nothing pushed" || bad "bump-hook (rc=$rc): $(tail -6 "$D/out")"

  # a hook that also leaves a change in the tree: the reset cannot run, the refusal says so and gives the command
  D="$(setup bh2)"; : > "$D/comments.keep"
  printf '#!/bin/sh\nsed -i.bak "s/\\"x\\": 1/\\"x\\": 2/" .claude-plugin/plugin.json\nrm -f .claude-plugin/plugin.json.bak\ngit add .claude-plugin/plugin.json\necho >> .claude-plugin/plugin.json\n' > "$D/work/.git/hooks/pre-commit"
  chmod +x "$D/work/.git/hooks/pre-commit"
  review_at "$D" "$(head_of "$D")"
  main_commit "$D" 0 m.txt main
  run "$D" "$BASE/ord.md"; rc=$?
  [ "$rc" -ne 0 ] && grep -qF 'FAIL: bump-hook-changed' "$D/out" && grep -qF 'HEAD is NOT restored' "$D/out" && grep -qE 'git reset --keep [0-9a-f]{40}' "$D/out" \
    && ! grep -qF 'HEAD restored' "$D/out" && [ ! -s "$D/pushes" ] && ! merged \
    && ok "bump-hook: a hook that leaves a change in the tree is refused with HEAD NOT restored and the command to run" || bad "bump-hook dirty (rc=$rc): $(tail -6 "$D/out")"
fi

echo "[merge-git-config test] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
