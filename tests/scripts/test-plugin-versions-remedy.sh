#!/usr/bin/env bash
# Regression test for the remedies of scripts/plugin-versions.sh (#732, owner decision 2). Offline: a fake `claude` on PATH prints a
# canned `claude plugin list --json` payload; the script runs from a throwaway git repo with one linked worktree under $TMPDIR.
# Cases: no failing shape proposes an uninstall or a command run from a linked worktree, a stale loaded root is updated from the
# main checkout, a disabled loaded record is restarted or enabled, and an informational worktree record comes with no command.
set -uo pipefail
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/scripts/plugin-versions.sh"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/plugin-versions-remedy-test.XXXXXX")"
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

REPO="$BASE/repo"; WT="$BASE/wt"
mkdir -p "$REPO"
( cd "$REPO" && git init -q -b main && git config user.email t@t && git config user.name t && echo a > a && git add -A && git commit -qm init \
  && git worktree add -q "$WT" -b wtbranch ) >/dev/null 2>&1
REPO="$(cd "$REPO" && pwd -P)"; WT="$(cd "$WT" && pwd -P)"

entry() {
  local proj=""
  [ -z "${5:-}" ] || proj=",\"projectPath\":\"$5\""
  printf '{"id":"%s","version":"%s","scope":"%s","enabled":%s,"installPath":"/cache/%s/%s"%s}' "$1" "$2" "$3" "$4" "$1" "$2" "$proj"
}
list() { local f="$1" sep=""; shift; printf '[' > "$f"; while [ $# -gt 0 ]; do printf '%s%s' "$sep" "$1" >> "$f"; sep=","; shift; done; printf ']\n' >> "$f"; }

OUT=""
pv() {
  local d="$1" f="$2"; shift 2
  OUT="$(cd "$d" && PATH="$BASE/bin:$PATH" FAKE_LIST="$f" bash "$SCRIPT" --target "$T" "$@" 2>&1; echo "exit=$?")"
}
has() { case "$OUT" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
# safe: the run failed and nothing in it removes an install or runs a command from the linked worktree
safe() { has 'exit=1' && ! has 'plugin uninstall' && ! has "(from $WT)"; }

BETA='lgtmgate@zigzag-plugins-beta'; STABLE='lgtmgate@zigzag-plugins'; T='1.0.0-beta.27'; OLD='1.0.0-beta.3'
AT_T="/cache/$BETA/$T"; AT_OLD="/cache/$BETA/$OLD"
UPDATE="remedy: claude plugin update $BETA --scope local (from $REPO), then restart the session"

list "$BASE/l1.json" "$(entry "$BETA" "$OLD" local true "$REPO")"
pv "$WT" "$BASE/l1.json" --loaded-root "$AT_OLD"
safe && has "$UPDATE" && ok "stale loaded main record: update from the main checkout, no uninstall" || bad "stale main: $OUT"

list "$BASE/l2.json" "$(entry "$BETA" "$OLD" local true "$WT")"
pv "$WT" "$BASE/l2.json" --loaded-root "$AT_OLD"
safe && has "$UPDATE" && ok "stale loaded worktree-only record: update from the main checkout" || bad "stale worktree only: $OUT"

list "$BASE/l3.json" "$(entry "$BETA" "$OLD" user true)" "$(entry "$BETA" "$T" local true "$REPO")"
pv "$REPO" "$BASE/l3.json" --loaded-root "$AT_OLD"
safe && has 'LOADED-CACHE:' && has "remedy: claude plugin update $BETA --scope user (from $REPO), then restart the session" \
  && ok "shadowed stale user install loaded: update, no uninstall" || bad "shadowed user: $OUT"

list "$BASE/l4.json" "$(entry "$STABLE" "$T" local false "$REPO")" "$(entry "$BETA" "$T" local true "$REPO")"
pv "$REPO" "$BASE/l4.json" --loaded-root "/cache/$STABLE/$T"
safe && has 'remedy: restart the session' && ! has 'claude plugin' \
  && ok "loaded record disabled with another good install: restart only" || bad "disabled with good: $OUT"

list "$BASE/l5.json" "$(entry "$BETA" "$T" local false "$REPO")"
pv "$WT" "$BASE/l5.json" --loaded-root "$AT_T"
safe && has "remedy: claude plugin enable $BETA --scope local (from $REPO), then restart the session" \
  && ok "loaded record disabled with no good install: enable from the main checkout" || bad "disabled alone: $OUT"

list "$BASE/l6.json" "$(entry "$BETA" "$T" user true)" "$(entry "$BETA" "$OLD" local true "$REPO")"
pv "$WT" "$BASE/l6.json" --loaded-root "$AT_T" --check
safe && ok "stale main record under --check from the worktree: no uninstall, nothing from the worktree" || bad "check from worktree: $OUT"

list "$BASE/l7.json" "$(entry "$BETA" "$T" local true "$REPO")" "$(entry "$BETA" "$OLD" local true "$WT")"
pv "$WT" "$BASE/l7.json" --loaded-root "$AT_T" --check
has 'exit=0' && has STALE-WORKTREE-RECORD && ! has 'claude plugin' && ! has 'remedy:' \
  && ok "informational worktree record: no command" || bad "informational: $OUT"

list "$BASE/l8.json" "$(entry "$BETA" "$OLD" local true "$BASE/other")" "$(entry "$BETA" "$OLD" user true)" "$(entry "$BETA" "$T" local true "$REPO")"
pv "$REPO" "$BASE/l8.json" --loaded-root "$AT_OLD"
safe && has 'OTHER-PROJECT' && has 'SHADOWED' && has "remedy: claude plugin update $BETA --scope user (from $REPO), then restart the session" \
  && ok "unrelated project record listed first: the remedy names the scope of the record that applies" || bad "unrelated first: $OUT"

echo "[plugin-versions-remedy test] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
