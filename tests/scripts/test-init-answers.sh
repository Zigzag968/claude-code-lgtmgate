#!/usr/bin/env bash
# Self-test of the --answers mode of scripts/runtime/init-specifics.cjs (#669): a file of answers writes the owner's
# answers into the pristine stubs, all validation happens before any write, a non-pristine file is never touched.
# Everything runs in $TMPDIR trees; nothing is written in the repository.
# Declared limit: the model-driven asking of the interactive path is not tested here; equality is between answers-file runs.
# bash 3.2 compatible. Trailer: [test-init-answers] status=<ok|fail> passed=<n> failed=<n>
set -u
cd "$(dirname "$0")/../.." || exit 1
ROOT=$(pwd)
IS="$ROOT/scripts/runtime/init-specifics.cjs"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/init-answers-selftest.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

tree() { mktemp -d "$TMP/t.XXXXXX"; }
jx() {
  node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.stdout.write(String(new Function("j","return ("+process.argv[2]+")")(j)))' "$1" "$2"
}
# edit <in> <out> <js statement over j>: rewrites an answers file
edit() {
  node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));new Function("j",process.argv[3])(j);require("fs").writeFileSync(process.argv[2],JSON.stringify(j))' "$1" "$2" "$3"
}
sums() { (cd "$1/.claude/lgtmgate" && shasum -a 256 *.md); }

# full answers, keys in QUESTIONS order
FULL="$TMP/full.json"
cat > "$FULL" <<'JSON'
{"docs/issues language":"English","test policy":"unit tests for every change","forbidden actions":"no force push",
 "tools/CLI allowed":{"nick":"node, gh","theo":"gh read-only"},
 "rules to target":{"sam":"rules A","nick":"rules B","morgan":"rules C","theo":"rules D","mia":"rules E"},
 "branch protection":"main protected, CI required"}
JSON
# the same values, other key order
SHUF="$TMP/shuffled.json"
cat > "$SHUF" <<'JSON'
{"branch protection":"main protected, CI required",
 "rules to target":{"mia":"rules E","theo":"rules D","morgan":"rules C","nick":"rules B","sam":"rules A"},
 "tools/CLI allowed":{"theo":"gh read-only","nick":"node, gh"},
 "forbidden actions":"no force push","test policy":"unit tests for every change","docs/issues language":"English"}
JSON

# answers-full-written
A=$(tree)
node "$IS" --root "$A" --answers "$FULL" > "$TMP/out" 2>"$TMP/err"; rc=$?
L="$A/.claude/lgtmgate"
if [ "$rc" -eq 0 ] && [ "$(jx "$TMP/out" 'j.written.length')" = "6" ] \
  && [ "$(tail -n 3 "$L/shared.md" | head -n 1)" = "docs/issues language: English" ] \
  && [ "$(tail -n 2 "$L/shared.md" | head -n 1)" = "test policy: unit tests for every change" ] \
  && [ "$(tail -n 1 "$L/shared.md")" = "forbidden actions: no force push" ] \
  && [ "$(tail -n 2 "$L/nick.md" | head -n 1)" = "tools/CLI allowed: node, gh" ] \
  && [ "$(tail -n 1 "$L/nick.md")" = "rules to target: rules B" ] \
  && [ "$(tail -n 2 "$L/morgan.md" | head -n 1)" = "rules to target: rules C" ] \
  && [ "$(tail -n 1 "$L/morgan.md")" = "branch protection: main protected, CI required" ] \
  && [ "$(tail -n 1 "$L/mia.md")" = "rules to target: rules E" ]; then ok "answers-full-written"; else bad "answers-full-written (rc=$rc) $(cat "$TMP/out" "$TMP/err")"; fi

# answers-equals-sequential
B=$(tree)
node "$IS" --root "$B" --answers "$SHUF" > "$TMP/out" 2>"$TMP/err"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(sums "$A")" = "$(sums "$B")" ]; then ok "answers-equals-sequential"; else bad "answers-equals-sequential (rc=$rc)"; fi

# answers-relaunch-0-writes
BEFORE=$(sums "$A")
node "$IS" --root "$A" --answers "$FULL" > "$TMP/out" 2>"$TMP/err"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(jx "$TMP/out" 'j.written.length')" = "0" ] && [ "$(jx "$TMP/out" 'j.kept.length')" = "6" ] && [ "$BEFORE" = "$(sums "$A")" ]; then ok "answers-relaunch-0-writes"; else bad "answers-relaunch-0-writes (rc=$rc) $(cat "$TMP/out")"; fi

# answers-missing-refused
C=$(tree)
edit "$FULL" "$TMP/miss.json" 'delete j["test policy"]'
node "$IS" --root "$C" --answers "$TMP/miss.json" > "$TMP/out" 2>"$TMP/err"; rc=$?
if [ "$rc" -eq 2 ] && grep -qF '"test policy"' "$TMP/err" && grep -qF 'entry "Init answers file"' "$TMP/err" && [ ! -e "$C/.claude" ]; then ok "answers-missing-refused"; else bad "answers-missing-refused (rc=$rc) $(cat "$TMP/err")"; fi

# answers-unknown-refused
edit "$FULL" "$TMP/unk.json" 'j["test polcy"]="x"'
node "$IS" --root "$C" --answers "$TMP/unk.json" > "$TMP/out" 2>"$TMP/err"; rc=$?
edit "$FULL" "$TMP/role.json" 'j["tools/CLI allowed"].sam="x"'
node "$IS" --root "$C" --answers "$TMP/role.json" > "$TMP/out" 2>"$TMP/err2"; rc2=$?
if [ "$rc" -eq 2 ] && grep -qF 'unknown question "test polcy"' "$TMP/err" && [ "$rc2" -eq 2 ] && grep -qF 'has no role "sam"' "$TMP/err2" && [ ! -e "$C/.claude" ]; then ok "answers-unknown-refused"; else bad "answers-unknown-refused (rc=$rc/$rc2)"; fi

# answers-bad-value-refused
edit "$FULL" "$TMP/empty.json" 'j["docs/issues language"]=""'
node "$IS" --root "$C" --answers "$TMP/empty.json" > "$TMP/out" 2>"$TMP/err"; rc=$?
printf '[1]' > "$TMP/arr.json"
node "$IS" --root "$C" --answers "$TMP/arr.json" > "$TMP/out" 2>"$TMP/err2"; rc2=$?
node "$IS" --root "$C" --answers "$TMP/absent.json" > "$TMP/out" 2>"$TMP/err3"; rc3=$?
if [ "$rc" -eq 2 ] && grep -qF 'non-empty one-line string' "$TMP/err" && [ "$rc2" -eq 2 ] && grep -qF 'must hold a JSON object' "$TMP/err2" && [ "$rc3" -eq 2 ] && [ ! -e "$C/.claude" ]; then ok "answers-bad-value-refused"; else bad "answers-bad-value-refused (rc=$rc/$rc2/$rc3)"; fi

# answers-default-untouched
D=$(tree)
edit "$FULL" "$TMP/def.json" 'j["test policy"]="default";j["rules to target"].sam="default"'
node "$IS" --root "$D" --answers "$TMP/def.json" > "$TMP/out" 2>"$TMP/err"; rc=$?
STUB_SAM=$(node -e 'process.stdout.write(require(process.argv[1]).STUBS.sam)' "$IS")
if [ "$rc" -eq 0 ] && ! grep -qF 'test policy: unit' "$D/.claude/lgtmgate/shared.md" && [ "$(cat "$D/.claude/lgtmgate/sam.md")" = "$(printf '%s' "$STUB_SAM")" ] && [ "$(jx "$TMP/out" 'j.default.length')" = "2" ] && [ "$(jx "$TMP/out" 'j.written.length')" = "5" ]; then ok "answers-default-untouched"; else bad "answers-default-untouched (rc=$rc) $(cat "$TMP/out" "$TMP/err")"; fi

# answers-nonpristine-kept
E=$(tree)
mkdir -p "$E/.claude/lgtmgate"
printf 'rules of the owner\n' > "$E/.claude/lgtmgate/nick.md"
ln -s "$TMP/elsewhere.md" "$E/.claude/lgtmgate/morgan.md"
node "$IS" --root "$E" --answers "$FULL" > "$TMP/out" 2>"$TMP/err"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$E/.claude/lgtmgate/nick.md")" = "rules of the owner" ] && [ ! -e "$TMP/elsewhere.md" ] && [ -L "$E/.claude/lgtmgate/morgan.md" ] \
  && [ "$(jx "$TMP/out" 'j.kept.join()')" = ".claude/lgtmgate/nick.md,.claude/lgtmgate/morgan.md" ] && [ "$(jx "$TMP/out" 'j.written.length')" = "4" ]; then ok "answers-nonpristine-kept"; else bad "answers-nonpristine-kept (rc=$rc) $(cat "$TMP/out" "$TMP/err")"; fi

# answers-ask-names-covered : every [ask] name of STUBS (bar the lane persona) is a QUESTIONS name
MISSING=$(node -e '
const { STUBS, QUESTIONS } = require(process.argv[1])
const names = new Set(QUESTIONS.map((q) => q.name))
const bad = []
for (const body of Object.values(STUBS)) for (const m of body.matchAll(/^\[ask\] ([^:(]+?)(?: \([^)]*\))?:/gm)) if (!names.has(m[1]) && m[1] !== "persona") bad.push(m[1])
process.stdout.write(bad.join(","))' "$IS")
COUNT=$(node -e 'process.stdout.write(String(require(process.argv[1]).QUESTIONS.length))' "$IS")
if [ -z "$MISSING" ] && [ "$COUNT" = "6" ]; then ok "answers-ask-names-covered"; else bad "answers-ask-names-covered [$MISSING] count=$COUNT"; fi

# no-file-unchanged
F=$(tree)
node "$IS" --root "$F" > "$TMP/out" 2>"$TMP/err"; rc=$?
SAME=$(node -e '
const fs=require("fs"); const { STUBS, ROLE_FILES } = require(process.argv[1])
process.stdout.write(ROLE_FILES.every((r) => fs.readFileSync(process.argv[2] + "/.claude/lgtmgate/" + r + ".md", "utf8") === STUBS[r]) ? "yes" : "no")' "$IS" "$F")
if [ "$rc" -eq 0 ] && [ "$(jx "$TMP/out" 'j.created.length')" = "6" ] && [ "$SAME" = "yes" ]; then ok "no-file-unchanged"; else bad "no-file-unchanged (rc=$rc)"; fi

STATUS=ok; [ "$FAIL" -eq 0 ] || STATUS=fail
echo "[test-init-answers] status=$STATUS passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
