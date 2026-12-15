#!/usr/bin/env bash
# pr-write.sh body-splice write guard (#842): the reference length is `wc -c` (bytes), so the guard must measure the new
# body in bytes too. A multi-byte body written faithfully is written; a truncated write is restored and reported.
# Offline: a fake `gh` on PATH keeps the body in $GHSTATE/body.md.
set -u
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PW="$ROOT/scripts/runtime/pr-write.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq missing"; exit 0; }
pass=0; fail=0
check() { if [ "$2" = 1 ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: $1"; fi; }

AREA="$(mktemp -d "${TMPDIR:-/tmp}/pr-write-mb.XXXXXX")"
mkdir -p "$AREA/bin"
export GHSTATE="$AREA/ghstate"; mkdir -p "$GHSTATE"
cat > "$AREA/bin/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$GHSTATE/calls.log"
case "$1 $2" in
  "pr view")
    case "$*" in
      *"--json body"*) cat "$GHSTATE/body.md" ;;
    esac ;;
  "pr edit")
    f=""; while [ $# -gt 0 ]; do [ "$1" = "--body-file" ] && f="$2"; shift; done
    if [ -f "$GHSTATE/truncate-first" ] && [ ! -f "$GHSTATE/truncated" ]; then
      : > "$GHSTATE/truncated"; head -c 40 "$f" > "$GHSTATE/body.md"
    else
      cp "$f" "$GHSTATE/body.md"
    fi ;;
esac
exit 0
FAKE
chmod +x "$AREA/bin/gh"
export PATH="$AREA/bin:$PATH"

REPO="$(cd "$AREA" && mkdir repo && cd repo && pwd -P)"
git -C "$REPO" init -q 2>/dev/null
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init 2>/dev/null
res() { jq -r '.result + "/" + (.reason // "")'; }

mkbody() { # <filler>
  : > "$GHSTATE/calls.log"; rm -f "$GHSTATE/truncate-first" "$GHSTATE/truncated"
  { printf '<!-- acceptance:start -->\n- [ ] <!-- ac:1 --> a\n%s\n<!-- acceptance:end -->\n<!-- decision-log:start -->\n<!-- decision-log:end -->\n' "$1"; } > "$GHSTATE/body.md"
}

CJK="$(printf '語%.0s' $(seq 1 200))"

# A: multi-byte body written, not restored
mkbody "$CJK"
out="$(bash "$PW" body-splice --pr 3 --mode decision-log --text 'note' --worktree "$REPO")"
[ "$(printf '%s' "$out" | res)" = "written/" ] && ok=1 || ok=0; check "multi-byte body written ($out)" "$ok"
grep -q 'note' "$GHSTATE/body.md" && grep -q "$CJK" "$GHSTATE/body.md" && ok=1 || ok=0; check "multi-byte body holds the note and the text" "$ok"

# B: truncated write restored and reported
mkbody "$CJK"; cp "$GHSTATE/body.md" "$AREA/orig.md"; : > "$GHSTATE/truncate-first"
out="$(bash "$PW" body-splice --pr 3 --mode decision-log --text 'note' --worktree "$REPO")"
[ "$(printf '%s' "$out" | res)" = "failed/guard-failed-restored" ] && ok=1 || ok=0; check "truncated write reported ($out)" "$ok"
cmp -s "$GHSTATE/body.md" "$AREA/orig.md" && ok=1 || ok=0; check "truncated write restored to the original body" "$ok"

# C: ASCII body still written
mkbody "$(printf "plain ascii filler line %s of a body long enough for the guard\n" 1 2 3 4 5 6 7 8)"
out="$(bash "$PW" body-splice --pr 3 --mode decision-log --text 'note' --worktree "$REPO")"
[ "$(printf '%s' "$out" | res)" = "written/" ] && ok=1 || ok=0; check "ascii body written ($out)" "$ok"

if [ "$fail" -eq 0 ]; then echo "[test-pr-write-multibyte] status=ok passed=$pass failed=$fail"; exit 0; fi
echo "[test-pr-write-multibyte] status=fail passed=$pass failed=$fail"; exit 1
