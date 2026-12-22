#!/usr/bin/env bash
# Helpers of tests/scripts/test-proof-replay.sh (sourced, never executed): a linked pull request of issue 9 on a real bare origin,
# its frozen list, its body, and the real scripts/lead-merge.sh against the fake gh of lead-merge-fixture.sh.

# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
rsetup() { # <name> [branch]: a linked branch carrying t.sh (absent from main), the issue folder; sets D
  export LM_BRANCH="${2:-features/issue-9}"
  D="$(setup "$1")"; mkdir -p "$D/issues"
  rbranch t.sh 'exit 0'
}
rbranch() { # <path> <content>: commit and push <path> on the branch of the pull request
  ( cd "$D/work" && mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" > "$1" && git add -A -f && git commit -qm "branch: $1" \
    && git push -q origin "$LM_BRANCH" ) >/dev/null 2>&1
}
rother() { [ -d "$D/other" ] || git clone -q "$D/origin.git" "$D/other" 2>/dev/null; }
rmain() { # <path> <content> [branch]: commit <path> on origin/<branch> (main) from a second clone
  rother
  ( cd "$D/other" && git config user.email t@t && git config user.name t && git fetch -q origin && git checkout -q -B "${3:-main}" "origin/${3:-main}" \
    && mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" > "$1" && git add -A -f && git commit -qm "main: $1" && git push -q origin "${3:-main}" ) >/dev/null 2>&1
}
rcfg() { rmain .claude/pipeline.config.json "$1"; } # <json>: the configuration of the default branch

# rlist <spec>...: publish the frozen list of issue 9. spec: `change|<expected>|<command>`, `non-regression|<expected>|<command>`,
# `gate|<text>`, `fixture|<text>` (command-less). LIST_EXTRA is a JSON object merged into the list (reasons, diff, expectedBranchName).
rlist() {
  python3 - "$D/issues/9.comments" "${LIST_VERSION:-1}" "${LIST_EXTRA:-}" "$@" <<'PY'
import json, sys
out, version, extra, specs = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4:]
items = []
for number, spec in enumerate(specs, 1):
    kind, rest = spec.split("|", 1)
    if kind == "gate":
        items.append({"id": number, "text": rest, "humanGate": True})
    elif kind == "fixture":
        items.append({"id": number, "text": rest, "humanGate": False, "expectedExit": 0, "type": "change"})
    else:
        expected, command = rest.split("|", 1)
        items.append({"id": number, "text": "box %d" % number, "humanGate": False, "expectedExit": int(expected), "type": kind, "command": command})
data = {"version": version, "items": items, "reasons": [], "diff": {"kept": [], "changed": [], "added": []}}
data.update(json.loads(extra or "{}"))
body = "<!-- pipeline-frozen-list:issue-9 v=%d -->\nAgent note: the list.\n\n```json\n%s\n```\n" % (version, json.dumps(data))
json.dump([{"id": version * 100, "author_association": "OWNER", "created_at": "2025-12-31T00:00:00Z", "updated_at": "2025-12-31T00:00:00Z", "body": body}], open(out, "w"))
json.dump(items, open(out + ".items", "w"))
PY
}
# rbody [gate-mark] [extra-line]: the PR body of the published list: command boxes open, gates carrying <gate-mark> (default x)
rbody() {
  python3 - "$D/issues/9.comments.items" "$D/pr.md" "${1:-x}" "${2:-}" <<'PY'
import json, sys
items, out, mark, extra = json.load(open(sys.argv[1])), sys.argv[2], sys.argv[3], sys.argv[4]
lines = []
for item in items:
    box = "[%s]" % (mark if item["humanGate"] else " ")
    tag = "[human-gate] " if item["humanGate"] else ""
    lines.append("- %s <!-- ac:%d --> **ac:%d** %s%s" % (box, item["id"], item["id"], tag, item["text"]))
if extra:
    lines.append(extra)
open(out, "w").write("Closes #9\n\n## Acceptance checklist\n<!-- acceptance:start -->\n%s\n<!-- acceptance:end -->\n" % "\n".join(lines))
PY
}
rrun() { run "$D" "$D/pr.md"; rc=$?; } # the real merge gesture on the current head; sets rc
box_state() { # <id>: `x`, ` ` or empty, as the served body shows the box
  sed -n "s/^- \[\(.\)\] <!-- ac:$1 -->.*/\1/p" "$D/body.md" | head -n 1
}
has() { grep -qF -- "$1" "$D/out"; }
said() { grep -qF -- "$1" "$D/log.comment" 2>/dev/null; } # a line of the posted replay comment
not_merged() { ! grep -q 'gh pr merge' "$D/log"; }
expect_merge() { # <label>
  [ "$rc" -eq 0 ] && grep -q 'gh pr merge' "$D/log" && ok "$1" || bad "$1 (rc=$rc): $(tail -n 6 "$D/out")"
}
expect_refusal() { # <label> <name> <exit code>: the named refusal, its pointer, no merge call
  [ "$rc" -eq "$3" ] && has "lead-merge: REFUSED $2:" && has "see docs/consumer-reference.md ($2)" && not_merged \
    && ok "$1" || bad "$1 (rc=$rc): $(tail -n 6 "$D/out")"
}
check_that() { # <label> <command>...: ok when the command succeeds
  local label="$1"; shift
  if "$@"; then ok "$label"; else bad "$label: $(tail -n 4 "$D/out" 2>/dev/null)"; fi
}
# direct <settings-json> <command> [sha]: the replay engine alone on the pushed head, one box (DIRECT_TYPE, default non-regression); sets rc, writes $D/direct.out
# Optional knobs: DIRECT_PATH (PATH of the launcher), DIRECT_MORE (more commands, one per line, ids 2..n), DIRECT_SLICE and DIRECT_DEADLINE (a sliced run: folder, epoch seconds)
direct() {
  local sha="${3:-$(head_of "$D")}"
  printf '%s' "$1" | node "$ROOT/scripts/lib/proof-replay.cjs" config > "$D/settings.json" 2>/dev/null
  node -e 'const type = process.env.DIRECT_TYPE || "non-regression"; const commands = [process.argv[1], ...(process.env.DIRECT_MORE || "").split("\n").filter(Boolean)]; console.log(JSON.stringify({ version: 1, items: commands.map((command, index) => ({ id: index + 1, text: "a", humanGate: false, expectedExit: 0, type, command })) }))' "$2" > "$D/list.json"
  ( cd "$D/work" && env -u SANDBOX_RUNTIME ${DIRECT_PATH:+PATH="$DIRECT_PATH"} node "$ROOT/scripts/lib/proof-replay.cjs" run "$D/list.json" "$D/settings.json" main "$sha" "$sha" "$D/results.json" ${DIRECT_SLICE:+--resume "$DIRECT_SLICE" --deadline "$DIRECT_DEADLINE"} ) > "$D/direct.out" 2> "$D/out"
  rc=$?
}
