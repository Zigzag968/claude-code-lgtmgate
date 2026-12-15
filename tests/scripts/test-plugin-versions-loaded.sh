#!/usr/bin/env bash
# Regression test for the loaded-root gate of scripts/plugin-versions.sh (#732). Offline: a fake `claude` on PATH prints a canned
# `claude plugin list --json` payload; the script runs from a throwaway git repo with two linked worktrees under $TMPDIR, with
# --target (the real origin/main and the real `claude` are never used).
# Cases: the loaded root decides. A stale record of a linked worktree is informational with --loaded-root (own record, another
# worktree under --check), a stale loaded root, a stale main checkout record and a stale user record still block, and without
# --loaded-root the output is the pre-#732 one.
set -uo pipefail
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/scripts/plugin-versions.sh"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/plugin-versions-loaded-test.XXXXXX")"
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"

mkdir -p "$BASE/bin"
cat > "$BASE/bin/claude" <<'FAKE'
#!/usr/bin/env bash
if [ "$*" = "plugin list --json" ]; then cat "$FAKE_LIST"; exit 0; fi
echo "fake claude: unexpected: $*" >&2
exit 99
FAKE
chmod +x "$BASE/bin/claude"
export CLAUDE_CONFIG_DIR="$BASE/userclaude"; mkdir -p "$CLAUDE_CONFIG_DIR"

REPO="$BASE/repo"; WT="$BASE/wt"; WT2="$BASE/wt2"
mkdir -p "$REPO"
( cd "$REPO" && git init -q -b main && git config user.email t@t && git config user.name t && echo a > a && git add -A && git commit -qm init \
  && git worktree add -q "$WT" -b wtbranch && git worktree add -q "$WT2" -b wtbranch2 ) >/dev/null 2>&1
REPO="$(cd "$REPO" && pwd -P)"; WT="$(cd "$WT" && pwd -P)"; WT2="$(cd "$WT2" && pwd -P)"

entry() {
  local proj=""
  [ -z "${5:-}" ] || proj=",\"projectPath\":\"$5\""
  printf '{"id":"%s","version":"%s","scope":"%s","enabled":%s,"installPath":"/cache/%s/%s"%s}' "$1" "$2" "$3" "$4" "$1" "$2" "$proj"
}
list() { local f="$1" sep=""; shift; printf '[' > "$f"; while [ $# -gt 0 ]; do printf '%s%s' "$sep" "$1" >> "$f"; sep=","; shift; done; printf ']\n' >> "$f"; }

OUT=""
# pv <dir> <list-file> [args...]: run the script from <dir>; OUT = stdout+stderr followed by `exit=<code>`
pv() {
  local d="$1" f="$2"; shift 2
  OUT="$(cd "$d" && PATH="$BASE/bin:$PATH" FAKE_LIST="$f" bash "$SCRIPT" --target "$T" "$@" 2>&1; echo "exit=$?")"
}
has() { case "$OUT" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
line_has() { printf '%s\n' "$OUT" | command grep -F -- "$1" | command grep -qF -- "$2"; }

BETA='lgtmgate@zigzag-plugins-beta'; T='1.0.0-beta.27'; OLD='1.0.0-beta.3'
AT_T="/cache/$BETA/$T"; AT_OLD="/cache/$BETA/$OLD"
INFO="STALE-WORKTREE-RECORD: found $OLD, target $T (informational, not counted: the loaded root decides)"

# 1. own record stale, main record at target and loaded
list "$BASE/l1.json" "$(entry "$BETA" "$T" local true "$REPO")" "$(entry "$BETA" "$OLD" local true "$WT")"
r=1
for mode in "" "--check"; do
  pv "$WT" "$BASE/l1.json" --loaded-root "$AT_T" $mode
  has 'exit=0' && has '0 problem(s)' && line_has "local project=$WT " "$INFO" && ! has ' MISMATCH:' && ! has LOADED- || { r=0; break; }
done
[ "$r" = 1 ] && ok "own stale worktree record, loaded root at target: exit 0, informational" || bad "own stale record ($mode): $OUT"

# 2. loaded root stale (main record stale, worktree record at target)
list "$BASE/l2.json" "$(entry "$BETA" "$OLD" local true "$REPO")" "$(entry "$BETA" "$T" local true "$WT")"
r=1
for mode in "" "--check"; do
  pv "$WT" "$BASE/l2.json" --loaded-root "$AT_OLD" $mode
  has 'exit=1' && line_has "$AT_OLD" ' MISMATCH:' || { r=0; break; }
done
[ "$r" = 1 ] && ok "stale loaded root: exit 1 with a MISMATCH line naming it" || bad "stale loaded root ($mode): $OUT"

# 3. loaded root stale and the project's own install (run from the main checkout)
pv "$REPO" "$BASE/l2.json" --loaded-root "$AT_OLD"
has 'exit=1' && has "LOADED-ROOT: $AT_OLD is the loaded plugin root MISMATCH: found $OLD, target $T; remedy: claude plugin update $BETA --scope local (from $REPO), then restart the session" \
  && ok "stale loaded own install: LOADED-ROOT names it, exit 1" || bad "loaded own install: $OUT"

# 4. main record only, loaded at target
list "$BASE/l4.json" "$(entry "$BETA" "$T" local true "$REPO")"
pv "$WT" "$BASE/l4.json" --loaded-root "$AT_T"
r1=0; has 'exit=0' && has 'REPOSITORY-CHECKOUT: not loaded for this project, not counted' && ! has OTHER-PROJECT && r1=1
pv "$WT" "$BASE/l4.json" --loaded-root "$AT_T" --check
[ "$r1" = 1 ] && has 'exit=0' && has '0 problem(s)' && ok "main record only, loaded root at target: exit 0" || bad "main only (r1=$r1): $OUT"

# 5. another linked worktree stale under --check from the main checkout
list "$BASE/l5.json" "$(entry "$BETA" "$T" local true "$REPO")" "$(entry "$BETA" "$OLD" local true "$WT2")"
pv "$REPO" "$BASE/l5.json" --loaded-root "$AT_T" --check
has 'exit=0' && line_has "local project=$WT2 " " WORKTREE-INSTALL $INFO" && ! has ' MISMATCH:' \
  && ok "another linked worktree stale under --check: informational, exit 0" || bad "other worktree: $OUT"

# 6. stale main record next to a loaded user install at target: the main checkout record still blocks
list "$BASE/l6.json" "$(entry "$BETA" "$T" user true)" "$(entry "$BETA" "$OLD" local true "$REPO")"
pv "$WT" "$BASE/l6.json" --loaded-root "$AT_T" --check
has 'exit=1' && line_has "local project=$REPO " " WORKTREE-INSTALL MISMATCH: found $OLD, target $T" && has '1 problem(s)' \
  && ok "stale main record next to a loaded user install: exit 1" || bad "stale main record: $OUT"

# 7. a stale user-scope record that applies
list "$BASE/l7.json" "$(entry "$BETA" "$OLD" user true)" "$(entry 'lgtmgate@zigzag-plugins' "$T" local true "$REPO")"
pv "$REPO" "$BASE/l7.json" --loaded-root "/cache/lgtmgate@zigzag-plugins/$T"
has 'exit=1' && line_has 'user project=-' " MISMATCH: found $OLD, target $T" \
  && ok "stale user-scope record that applies: exit 1" || bad "stale user record: $OUT"

# 8. the payload of case 1 without --loaded-root: unchanged
pv "$WT" "$BASE/l1.json"
has 'exit=1' && has " MISMATCH: found $OLD, target $T" && ! has STALE-WORKTREE-RECORD && ! has REPOSITORY-CHECKOUT && has 'OTHER-PROJECT' \
  && ok "without --loaded-root: MISMATCH, no new token, exit 1" || bad "no loaded root: $OUT"

echo "[plugin-versions-loaded test] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
