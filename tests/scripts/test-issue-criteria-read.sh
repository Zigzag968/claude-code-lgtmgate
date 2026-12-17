#!/usr/bin/env bash
# #725: the read of the frozen acceptance list also prints the criteria of the issue body when NO list is published
# (templates/frozen-list.cjs read <issue>), nothing for a body without a criterion, nothing extra when a list is published, and
# stays silent when the issue body cannot be read; and the engine's latestFrozenList does not take the criteria row for a list.
# The issue bodies below are RECONSTRUCTIONS modelled on the captured body of #725 (two `## Acceptance` sections, one `[x]` line,
# one `<!-- ac:3 -->` line, one human-gate line), not captures. Fake `gh`, offline, bash 3.2 compatible.
# Trailer: [test-issue-criteria-read] passed=<n> failed=<n>
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT="$REPO_ROOT"
# shellcheck source=lib/harness.sh
. "$REPO_ROOT/tests/scripts/lib/harness.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq missing"; exit 0; }
FL="$REPO_ROOT/templates/frozen-list.cjs"
A="$(mktemp -d "${TMPDIR:-/tmp}/issue-criteria.XXXXXX")"
trap 'rm -rf "$A"' EXIT
mkdir -p "$A/bin"
export GHSTATE="$A/ghstate"; mkdir -p "$GHSTATE"

# a fake gh: the comments route answers from comments.json, the issue route from issue.json (`failissue` makes it fail)
cat > "$A/bin/gh" <<'FAKE'
#!/usr/bin/env bash
expr=""; a=("$@"); i=0
while [ $i -lt $# ]; do [ "${a[$i]}" = "--jq" ] && expr="${a[$((i+1))]}"; i=$((i+1)); done
case "$1 $2" in
  "api repos/{owner}/{repo}/issues/725/comments") jq -r "$expr" "$GHSTATE/comments.json" ;;
  "api repos/{owner}/{repo}/issues/725")
    [ -f "$GHSTATE/failissue" ] && exit 1
    jq -r "$expr" "$GHSTATE/issue.json" ;;
  *) exit 1 ;;
esac
FAKE
chmod +x "$A/bin/gh"
export PATH="$A/bin:$PATH"
echo '[]' > "$GHSTATE/comments.json"

# issue bodies: heading form (like #725), marker-pair form, prose only
cat > "$A/body-heading.md" <<'MD'
Agent note (not decided by the owner)

## Problem
Some text.

## Acceptance
- [ ] Each downgraded criterion is listed with its original wording and either gets a recorded-run fixture or a tracked follow-up issue.
- [x] A check fails when the first frozen list drops a criterion of the linked issue.

## Acceptance

Added by an agent from the text above.

- [ ] <!-- ac:3 --> **ac:3** The refusal has an entry with its remedy in `docs/consumer-reference.md`
- [ ] [human-gate] The maintainer reads the page and confirms the wording is as wanted by the project and its readers today

## Notes
- [ ] not a criterion: it sits under another heading
MD
cat > "$A/body-pair.md" <<'MD'
## Acceptance
- [ ] under the heading, ignored because the body has the marker pair

<!-- acceptance:start -->
- [ ] First criterion of the pair
- [ ] Second criterion of the pair
<!-- acceptance:end -->
MD
printf '## Acceptance\nThe plan check must refuse a first list that drops a criterion, in prose only.\n' > "$A/body-prose.md"

set_body() { jq -Rs '{body: .}' "$1" > "$GHSTATE/issue.json"; }
read_out() { node "$FL" read 725 2>&1; }

set_body "$A/body-heading.md"
OUT="$(read_out)"
[ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = 1 ] && ok "no list: ONE line is printed" || bad "no list: one line ($OUT)"
EXPECT='{"criteria":["each downgraded criterion is listed with its original wordin","a check fails when the first frozen list drops a criterion o","the refusal has an entry with its remedy in docs/consumer-re","the maintainer reads the page and confirms the wording is as"]}'
[ "$OUT" = "$EXPECT" ] && ok "no list: the heads are in body order, lower-case, at most 60 characters, no comment, bold id, human-gate tag or backtick" || bad "no list: heads ($OUT)"

set_body "$A/body-pair.md"
[ "$(read_out)" = '{"criteria":["first criterion of the pair","second criterion of the pair"]}' ] && ok "the marker pair wins over a heading section" || bad "marker pair ($(read_out))"

set_body "$A/body-prose.md"
[ -z "$(read_out)" ] && ok "a body with no checkbox line prints nothing" || bad "prose body ($(read_out))"

# a published list: the list line only, no criteria row, even though the body has criteria
set_body "$A/body-heading.md"
node -e '
const body = "<!-- pipeline-frozen-list:issue-725 v=1 -->\nAgent note\n\n```json\n" + JSON.stringify({ version: 1, items: [{ id: 1, text: "one box", humanGate: false }], reasons: [], diff: {} }) + "\n```\n"
process.stdout.write(JSON.stringify([{ body }]))' > "$GHSTATE/comments.json"
OUT="$(read_out)"
[ "$OUT" = '{"version":1,"items":[{"id":1,"text":"one box","humanGate":false}]}' ] && ok "a published list prints the list line only (no criteria row)" || bad "published list ($OUT)"
echo '[]' > "$GHSTATE/comments.json"

# an unreadable issue body: nothing printed, exit 0, while the comments route still answers
touch "$GHSTATE/failissue"
OUT="$(read_out)"; RC=$?
[ -z "$OUT" ] && [ "$RC" -eq 0 ] && ok "an issue body that cannot be read prints nothing and exits 0" || bad "unreadable body ($OUT rc=$RC)"
rm -f "$GHSTATE/failissue"

# the engine's latestFrozenList: a criteria row alone is no list and not unread; with list rows the list still wins
for name in frozenList; do
  awk -v n="$name" '$0 ~ "^// --- " n ":start" {grab=1} grab {print} grab && $0 ~ "^// --- " n ":end" {exit}' "$REPO_ROOT/workflows/deliver-pipeline.js"
done > "$A/engine.js"
echo 'module.exports = { latestFrozenList, criteriaRowOf }' >> "$A/engine.js"
cat > "$A/latest.js" <<'JS'
const e = require(process.argv[2])
const row = '{"criteria":["a","b"]}'
const list = JSON.stringify({ version: 2, items: [{ id: 1, text: 'one box', humanGate: false }] })
process.stdout.write(JSON.stringify([e.latestFrozenList([row]), e.latestFrozenList([row, list]).list.version, e.latestFrozenList([row, 'FROZEN-LIST-ERROR']).unread, e.criteriaRowOf([list, row]), e.criteriaRowOf([list])]))
JS
[ "$(node "$A/latest.js" "$A/engine.js")" = '[{"list":null,"unread":false},2,true,["a","b"],null]' ] && ok "latestFrozenList: a criteria row alone is { list: null, unread: false }; with list rows the list wins; an error row still means unread" || bad "latestFrozenList ($(node "$A/latest.js" "$A/engine.js"))"

echo "[test-issue-criteria-read] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
