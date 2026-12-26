#!/usr/bin/env bash
# Offline regression test for templates/provision-worktree.sh (claude-agent-pipeline#53 + #72),
# exercising the REAL script (not a stub) against throwaway git worktrees under $TMPDIR — the
# only level at which the containment-reorder (#53) and the PROVISION_ENV_SYMLINK seam (#72)
# can be proven, since templates/test-deliver-pipeline.js only asserts the composed COMMAND
# STRING (provisionCmdPreview), never runs the shell logic itself.
#
# Covers: #53 hostile-symlink rejection (a pre-existing symlinked intermediate directory in the
# worktree must not let a link escape it, and must leave no residual directory behind — the bug
# this fix closes: mkdir -p ran BEFORE the containment check) + #53 happy-path non-regression
# (an ordinary link still succeeds); #72 forbidden skips the implicit .env link + #72 default
# (unset) non-regression (implicit .env link still created); #313 `--soft` marker: soft pair
# linked / warned, hard pair still fails, dash-leading path rejected.
#
# Fixtures are created fresh per case under mktemp -d and intentionally left in place afterwards
# — nothing in this file deletes them (.claude/rules/pr-acceptance.md: scratch vs in-place
# deletion), style modeled on tests/templates/test-blocked-by-check.sh.
set -uo pipefail
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../templates" && pwd)"
PROVISION="$SCRIPT_DIR/provision-worktree.sh"
FIXTURE_ROOT="${FIXTURE_ROOT:-${TMPDIR:-/tmp}}"

pass_count=0
fail_count=0
total=0

# --- helpers -----------------------------------------------------------

# new_git_pair -> prints "<main_dir> <wt_dir>" — a real MAIN repo + a real linked worktree,
# both fresh under mktemp, so dir_contained's `cd`/`pwd -P` machinery has real git-worktree
# state to resolve (git -C <worktree> rev-parse --git-common-dir must succeed).
new_git_pair() {
  local root main worktree
  root="$(mktemp -d -p "$FIXTURE_ROOT" "provision-test.XXXXXX")"
  main="$root/main"
  worktree="$root/wt"
  mkdir -p "$main"
  git -C "$main" init -q
  git -C "$main" config user.email "test@example.com"
  git -C "$main" config user.name "Test"
  git -C "$main" commit -q --allow-empty -m "init"
  git -C "$main" worktree add -q "$worktree" -b "wt-branch-$(basename "$root")" >/dev/null
  printf '%s %s\n' "$main" "$worktree"
}

# assert_case <name> <0-or-1: condition already evaluated true/false> <detail>
# `ok` must be the LITERAL string "true" or "false" (never a compound string) — every
# comparison feeding into it is done by the caller BEFORE calling this, so this function
# never itself evaluates a `[ ... ]` against caller-composed text (that indirection is what
# caused a silent false-PASS bug during development: a non-numeric string fed into `-eq`/`-ne`
# makes `[` itself error out, which bash treats as a false `if` condition — masking a real
# failure as a pass).
assert_case() {
  local case_name="$1" ok="$2" detail="$3"
  total=$((total + 1))
  if [ "$ok" = "true" ]; then
    echo "PASS - $case_name ($detail)"
    pass_count=$((pass_count + 1))
  else
    echo "FAIL - $case_name ($detail)"
    fail_count=$((fail_count + 1))
  fi
}

bool() { if "$@"; then echo true; else echo false; fi; }

# --- case 1: #53 hostile-symlink rejection — no residual dir created outside WORKTREE ------------
#
# dst "escaped/newdir/target" where "escaped" is a symlink OUT of the worktree (pointing at a
# sibling directory) and "newdir" does NOT yet exist under it. This is the shape that actually
# exercises the #53 ordering bug: `dirname(abs_dst)` = "$wt1/escaped/newdir" does not exist, so
# `mkdir -p "$(dirname "$abs_dst")"` — when it ran BEFORE the containment check (pre-fix) —
# actually created "newdir" INSIDE the escaped (outside-WORKTREE) location before the check ever ran.
# Post-fix, existing_ancestor() walks up to the nearest existing ancestor ("$wt1/escaped", which
# resolves outside WORKTREE via the symlink) and dir_contained() rejects it BEFORE any mkdir happens,
# so no "newdir" is ever created outside the worktree. Verified this session: reverting the #53
# fix makes this case observe residual=yes (a real regression-detection, not just a green light).

pair1="$(new_git_pair)"
main1="${pair1% *}"; wt1="${pair1#* }"
outside1="$(dirname "$wt1")/outside-$(basename "$wt1")"
mkdir -p "$outside1"
ln -s "$outside1" "$wt1/escaped"
echo "hostile-src-content" > "$main1/hostile.txt"

out1="$(bash "$PROVISION" "$wt1" "hostile.txt" "escaped/newdir/target" 2>&1)"
exit1=$?
rejected1="$(bool test "$exit1" -eq 2)"
reported1="$(bool bash -c 'printf "%s" "$1" | grep -q "destination escapes WT"' _ "$out1")"
no_residual1="$(bool test ! -e "$outside1/newdir")"
ok1="false"
[ "$rejected1" = "true" ] && [ "$reported1" = "true" ] && [ "$no_residual1" = "true" ] && ok1="true"
assert_case "#53 hostile symlinked dst rejected, no residual dir created outside WORKTREE" "$ok1" \
  "exit=$exit1 (want 2), reported=$reported1, no_residual=$no_residual1"

# --- case 2: #53 happy-path non-regression — an ordinary nested link still works ------------

pair2="$(new_git_pair)"
main2="${pair2% *}"; wt2="${pair2#* }"
mkdir -p "$main2/nested/dir"
echo "real-content" > "$main2/nested/dir/file.txt"

out2="$(bash "$PROVISION" "$wt2" "nested/dir" "linked/dir" 2>&1)"
exit2=$?
linked2="$(bool bash -c 'printf "%s" "$1" | grep -q "^LINKED "' _ "$out2")"
resolves2="$(bool test -e "$wt2/linked/dir/file.txt")"
ok2="false"
[ "$exit2" -eq 0 ] && [ "$linked2" = "true" ] && [ "$resolves2" = "true" ] && ok2="true"
assert_case "#53 ordinary nested link non-regression" "$ok2" \
  "exit=$exit2 (want 0), linked_line=$linked2, resolves_to_real_content=$resolves2"

# --- case 3: #72 forbidden skips the implicit .env link ---------------------

pair3="$(new_git_pair)"
main3="${pair3% *}"; wt3="${pair3#* }"
echo "SECRET=1" > "$main3/.env"

PROVISION_ENV_SYMLINK=forbidden bash "$PROVISION" "$wt3" >/dev/null 2>&1
exit3=$?
no_env3="$(bool test ! -e "$wt3/.env")"
ok3="false"
[ "$exit3" -eq 0 ] && [ "$no_env3" = "true" ] && ok3="true"
assert_case "#72 PROVISION_ENV_SYMLINK=forbidden skips implicit .env link" "$ok3" \
  "exit=$exit3 (want 0), .env_absent=$no_env3"

# --- case 4: #72 default (unset) non-regression — implicit .env link still made ------------

pair4="$(new_git_pair)"
main4="${pair4% *}"; wt4="${pair4#* }"
echo "SECRET=1" > "$main4/.env"

bash "$PROVISION" "$wt4" >/dev/null 2>&1
exit4=$?
env_linked4="$(bool test -L "$wt4/.env")"
ok4="false"
[ "$exit4" -eq 0 ] && [ "$env_linked4" = "true" ] && ok4="true"
assert_case "#72 default (unset PROVISION_ENV_SYMLINK) implicit .env link non-regression" "$ok4" \
  "exit=$exit4 (want 0), .env_linked=$env_linked4"

# --- case 5: #82 PROVISION-VERSION:2 is the first stdout line (also on a usage-error path) ----

pair5="$(new_git_pair)"
wt5="${pair5#* }"
first5="$(bash "$PROVISION" "$wt5" 2>/dev/null | head -n 1)"
first5b="$(bash "$PROVISION" 2>/dev/null | head -n 1)"
ok5="false"
[ "$first5" = "PROVISION-VERSION:2" ] && [ "$first5b" = "PROVISION-VERSION:2" ] && ok5="true"
assert_case "#82 PROVISION-VERSION:2 is the first stdout line on every path" "$ok5" \
  "normal='$first5', usage-error='$first5b'"

# --- case 6: #313 soft pair with an existing source is linked ---------------

pair6="$(new_git_pair)"
main6="${pair6% *}"; wt6="${pair6#* }"
mkdir -p "$main6/cache"
echo "c" > "$main6/cache/f.txt"
out6="$(bash "$PROVISION" "$wt6" --soft "cache" "cache" 2>&1)"
exit6=$?
linked6="$(bool bash -c 'printf "%s" "$1" | grep -q "^LINKED cache"' _ "$out6")"
resolves6="$(bool test -e "$wt6/cache/f.txt")"
ok6="false"
[ "$exit6" -eq 0 ] && [ "$linked6" = "true" ] && [ "$resolves6" = "true" ] && ok6="true"
assert_case "#313 soft pair with an existing source is linked" "$ok6" \
  "exit=$exit6 (want 0), linked_line=$linked6, resolves=$resolves6"

# --- case 7: #313 soft pair with an absent source warns and exits 0 ---------

pair7="$(new_git_pair)"
wt7="${pair7#* }"
out7="$(bash "$PROVISION" "$wt7" --soft "absent-dir" "absent-dir" 2>&1)"
exit7=$?
warned7="$(bool bash -c 'printf "%s" "$1" | grep -q "WARN optional src missing:"' _ "$out7")"
ok7="false"
[ "$exit7" -eq 0 ] && [ "$warned7" = "true" ] && ok7="true"
assert_case "#313 soft pair with an absent source warns and exits 0" "$ok7" \
  "exit=$exit7 (want 0), warned=$warned7"

# --- case 8: #313 the same absent source as a HARD pair still fails ----------

pair8="$(new_git_pair)"
wt8="${pair8#* }"
out8="$(bash "$PROVISION" "$wt8" "absent-dir" "absent-dir" --soft "other-absent" "other-absent" 2>&1)"
exit8=$?
missing8="$(bool bash -c 'printf "%s" "$1" | grep -q "MISSING-SRC .*absent-dir"' _ "$out8")"
ok8="false"
[ "$exit8" -eq 2 ] && [ "$missing8" = "true" ] && ok8="true"
assert_case "#313 hard pair with an absent source still exits 2 MISSING-SRC" "$ok8" \
  "exit=$exit8 (want 2), missing_src=$missing8"

# --- case 9: #313 a path starting with a dash is rejected --------------------

pair9="$(new_git_pair)"
wt9="${pair9#* }"
out9a="$(bash "$PROVISION" "$wt9" --soft "-x" "ok" 2>&1)"
exit9a=$?
out9b="$(bash "$PROVISION" "$wt9" "ok" "-x" 2>&1)"
exit9b=$?
rej9a="$(bool bash -c 'printf "%s" "$1" | grep -q "(path segment rejected)"' _ "$out9a")"
rej9b="$(bool bash -c 'printf "%s" "$1" | grep -q "(path segment rejected)"' _ "$out9b")"
ok9="false"
[ "$exit9a" -eq 2 ] && [ "$exit9b" -eq 2 ] && [ "$rej9a" = "true" ] && [ "$rej9b" = "true" ] && ok9="true"
assert_case "#313 a path starting with a dash is rejected" "$ok9" \
  "src exit=$exit9a rejected=$rej9a, dst exit=$exit9b rejected=$rej9b (want 2, true)"

# --- #814 a provisioned link leaves the worktree clean for the real lead-merge and cleanup --------
#
# The user's own git ignore files are switched off: a global `.venv` rule would hide the defect.

ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BASE="$(mktemp -d -p "$FIXTURE_ROOT" "provision-merge.XXXXXX")"
# shellcheck source=tests/scripts/lib/lead-merge-fixture.sh
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"
mkdir -p "$BASE/xdg"
export GIT_CONFIG_GLOBAL=/dev/null XDG_CONFIG_HOME="$BASE/xdg"
printf 'Closes #1\n<!-- acceptance:start -->\n- [x] a\n<!-- acceptance:end -->\n' > "$BASE/good.md"

# link_setup <name>: lead-merge fixture whose feat/x ignores `.venv/` only and lives in a linked worktree
# $d/wtroot/wt, with the main tree's .venv provisioned into it; prints the fixture dir
link_setup() {
  local d
  d="$(setup "$1")"
  ( cd "$d/work" && printf '.venv/\n' > .gitignore && git add .gitignore && git commit -qm ignore \
    && git push -q origin feat/x && git checkout -q main ) >/dev/null 2>&1
  mkdir -p "$d/wtroot" "$d/work/.venv"
  : > "$d/work/.venv/keep"
  git -C "$d/work" worktree add -q "$d/wtroot/wt" feat/x
  PROVISION_ENV_SYMLINK=forbidden bash "$PROVISION" "$d/wtroot/wt" .venv .venv >/dev/null 2>&1
  echo "$d"
}
link_merge() { RUN_CWD="$1/wtroot/wt" LGTMGATE_WORKTREE_ROOT="$1/wtroot" run "$1" "$BASE/good.md"; }

d10="$(link_setup merge)"
link_merge "$d10"
exit10=$?
link10="$(bool test -L "$d10/wtroot/wt/.venv")"
merged10="$(bool grep -q '^gh pr merge ' "$d10/log")"
ok10="false"
[ "$exit10" -eq 0 ] && [ "$link10" = "true" ] && [ "$merged10" = "true" ] && ok10="true"
assert_case "#814 lead-merge merges a worktree whose only untracked entry is the provisioned link" "$ok10" \
  "exit=$exit10 (want 0), link=$link10, merge_call=$merged10"

d11="$(link_setup cleanup)"
RUN_FLAGS="--cleanup"
# launched from the main checkout: a launch from inside the worktree refuses the removal (#633)
RUN_CWD="$d11/work" LGTMGATE_WORKTREE_ROOT="$d11/wtroot" run "$d11" "$BASE/good.md"
exit11=$?
RUN_FLAGS=""
gone11="$(bool test ! -e "$d11/wtroot/wt")"
removed11="$(bool grep -q 'lead-merge: REMOVED ' "$d11/out")"
kept11="$(bool test -f "$d11/work/.venv/keep")"
ok11="false"
[ "$exit11" -eq 0 ] && [ "$gone11" = "true" ] && [ "$removed11" = "true" ] && [ "$kept11" = "true" ] && ok11="true"
assert_case "#814 cleanup removes a worktree holding the provisioned link, main tree content kept" "$ok11" \
  "exit=$exit11 (want 0), gone=$gone11, removed_line=$removed11, main_venv_kept=$kept11"

d12="$(link_setup other)"
: > "$d12/wtroot/wt/other.txt"
link_merge "$d12"
exit12=$?
unclean12="$(bool grep -q 'working tree not clean' "$d12/out")"
out12c="$(PATH="$BASE/bin:$PATH" FAKE_LOG="$d12/log" LGTMGATE_WORKTREE_ROOT="$d12/wtroot" \
  bash "$ROOT/scripts/cleanup-worktree.sh" "$d12/wtroot/wt" 2>&1)"
exit12c=$?
dirty12="$(bool bash -c 'printf "%s" "$1" | grep -q "class dirty"' _ "$out12c")"
pair12="$(new_git_pair)"
main12="${pair12% *}"; wt12="${pair12#* }"
mkdir -p "$main12/nested/dir"
bash "$PROVISION" "$wt12" "nested/dir" "linked/dir" >/dev/null 2>&1
: > "$wt12/linked/real"
sibling12="$(bool test -n "$(git -C "$wt12" status --porcelain)")"
ok12="false"
[ "$exit12" -ne 0 ] && [ "$unclean12" = "true" ] && [ "$exit12c" -eq 1 ] && [ "$dirty12" = "true" ] \
  && [ "$sibling12" = "true" ] && ok12="true"
assert_case "#814 another untracked file still blocks the merge and the cleanup" "$ok12" \
  "merge exit=$exit12 not_clean=$unclean12, cleanup exit=$exit12c dirty=$dirty12, file beside a nested link seen=$sibling12"

# twice on the same worktree: one line
d13="$(link_setup once)"
PROVISION_ENV_SYMLINK=forbidden bash "$PROVISION" "$d13/wtroot/wt" .venv .venv >/dev/null 2>&1
count13="$(command grep -cxF '/.venv' "$d13/work/.git/info/exclude")"
# an ignore rule that already matches the link: no line
pair13a="$(new_git_pair)"
main13a="${pair13a% *}"; wt13a="${pair13a#* }"
mkdir -p "$main13a/.venv"
printf '.venv\n' > "$wt13a/.gitignore"
bash "$PROVISION" "$wt13a" ".venv" ".venv" >/dev/null 2>&1
ignored13="$(bool bash -c '! grep -qxF "/.venv" "$1"' _ "$main13a/.git/info/exclude")"
# a nested dst and the implicit .env link: clean tree, also with an exclude file lacking its final newline
pair13b="$(new_git_pair)"
main13b="${pair13b% *}"; wt13b="${pair13b#* }"
mkdir -p "$main13b/nested/dir" "$main13b/.git/info"
echo "SECRET=1" > "$main13b/.env"
printf 'keep-me' > "$main13b/.git/info/exclude"
bash "$PROVISION" "$wt13b" "nested/dir" "linked/dir" >/dev/null 2>&1
clean13="$(bool test -z "$(git -C "$wt13b" status --porcelain 2>&1)")"
newline13="$(bool command grep -qxF 'keep-me' "$main13b/.git/info/exclude")"
# a dst outside the allowed alphabet: warned, never written
out13c="$(bash "$PROVISION" "$wt13b" "nested/dir" "a*" 2>&1)"
warned13="$(bool bash -c 'printf "%s" "$1" | grep -qF "WARN link not excluded from git: a*"' _ "$out13c")"
noglob13="$(bool bash -c '! grep -qF "a*" "$1"' _ "$main13b/.git/info/exclude")"
ok13="false"
[ "$count13" = "1" ] && [ "$ignored13" = "true" ] && [ "$clean13" = "true" ] && [ "$newline13" = "true" ] \
  && [ "$warned13" = "true" ] && [ "$noglob13" = "true" ] && ok13="true"
assert_case "#814 one exclude entry per unmatched link, none for an ignored or disallowed dst" "$ok13" \
  "lines=$count13 (want 1), ignored_adds_none=$ignored13, nested_and_env_clean=$clean13, prior_line_kept=$newline13, warned=$warned13, glob_not_written=$noglob13"

# --- #1011 a failed .env link fails provisioning unless preflight.envSymlink=ignore --------
#
# `ln` is stubbed on PATH: exit 1 (refused), or exit 0 creating nothing (unverified).

stub_fail="$(mktemp -d -p "$FIXTURE_ROOT" "provision-ln-fail.XXXXXX")"
stub_noop="$(mktemp -d -p "$FIXTURE_ROOT" "provision-ln-noop.XXXXXX")"
printf '#!/bin/sh\nexit 1\n' > "$stub_fail/ln"
printf '#!/bin/sh\nexit 0\n' > "$stub_noop/ln"
chmod +x "$stub_fail/ln" "$stub_noop/ln"

pair14="$(new_git_pair)"
main14="${pair14% *}"; wt14="${pair14#* }"
echo "FAKE=1" > "$main14/.env"
out14a="$(PATH="$stub_fail:$PATH" bash "$PROVISION" "$wt14" 2>&1)"
exit14a=$?
PATH="$stub_noop:$PATH" bash "$PROVISION" "$wt14" >/dev/null 2>&1
exit14b=$?
out14c="$(PATH="$stub_fail:$PATH" bash "$PROVISION" "$wt14" --soft .env .env 2>&1)"
exit14c=$?
missing14="$(bool bash -c 'printf "%s" "$1" | grep -q "^MISSING-SRC "' _ "$out14a")"
code14a="$(bool bash -c 'printf "%s" "$1" | grep -q "^ENV-LINK-FAILED:"' _ "$out14a")"
code14c="$(bool bash -c 'printf "%s" "$1" | grep -q "^ENV-LINK-FAILED:"' _ "$out14c")"
nolink14="$(bool test ! -L "$wt14/.env")"
ok14="false"
[ "$exit14a" -eq 2 ] && [ "$exit14b" -eq 2 ] && [ "$exit14c" -eq 2 ] && [ "$missing14" = "true" ] \
  && [ "$code14a" = "true" ] && [ "$code14c" = "true" ] && [ "$nolink14" = "true" ] && ok14="true"
assert_case "#1011 failed .env link exits 2" "$ok14" \
  "failing=$exit14a no-op=$exit14b soft=$exit14c (want 2), missing_src=$missing14, code=$code14a/$code14c, no_link=$nolink14"

pair15="$(new_git_pair)"
main15="${pair15% *}"; wt15="${pair15#* }"
echo "FAKE=1" > "$main15/.env"
mkdir -p "$main15/cache"
PATH="$stub_fail:$PATH" PROVISION_ENV_SYMLINK=ignore bash "$PROVISION" "$wt15" >/dev/null 2>&1
exit15a=$?
PATH="$stub_fail:$PATH" PROVISION_ENV_SYMLINK=forbidden bash "$PROVISION" "$wt15" --soft cache cache >/dev/null 2>&1
exit15b=$?
bash "$PROVISION" "$wt15" >/dev/null 2>&1
out15c="$(PATH="$stub_fail:$PATH" bash "$PROVISION" "$wt15" 2>&1)"
exit15c=$?
linked15="$(bool bash -c 'printf "%s" "$1" | grep -q "^LINKED \.env "' _ "$out15c")"
ok15="false"
[ "$exit15a" -eq 0 ] && [ "$exit15b" -eq 0 ] && [ "$exit15c" -eq 0 ] && [ "$linked15" = "true" ] && ok15="true"
assert_case "#1011 failed link tolerated" "$ok15" \
  "ignore=$exit15a soft non-.env=$exit15b existing link=$exit15c (want 0), linked_line=$linked15"

# --- summary -------------------------------------------------------------

status="ok"
[ "$fail_count" -eq 0 ] || status="fail"
echo "[test-provision-worktree] status=${status} passed=${pass_count} failed=${fail_count}"
[ "$fail_count" -eq 0 ] || exit 1
exit 0
