#!/usr/bin/env bash
# The merge hook on linked pull requests (#755, P-20/P-27): hooks/block-merge-unchecked.sh with the REAL scripts/lib/list-check.cjs, a fake
# REST-only gh with a call log. Usage: bash tests/hooks/test-block-merge-linked.sh [section]
#   sections: prefix-set no-config refusals unreadable-pr tick-flags rest-only unreadable-body-comments bounded script-path human-gate non-literal-method
#   chained repo-flag-position number-after-flag graphql non-literal-number obfuscated-merge directory-change
#   redirection no-jq no-node hook-input x-equals-put script-after-cd candidate-404 candidate-bound directory-forms incident-861 target-prefix
# With a section name only that section runs, and the run FAILS when the name matches no section. Offline, bash 3.2 compatible.
# Trailer: [test-block-merge-linked] passed=<n> failed=<n>
set -uo pipefail
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="$ROOT/hooks/block-merge-unchecked.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq missing"; exit 0; }
SEL="${1:-}"; RAN=0
sect() { [ -z "$SEL" ] || [ "$SEL" = "$1" ] || return 1; RAN=1; return 0; }
T="$(mktemp -d "${TMPDIR:-/tmp}/bml-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/cwd"
# the fake gh: REST only, every call logged in $FAKE_CALLS; `pr view` and GraphQL fail (a hook that used them would be refused here)
cat > "$T/bin/gh" <<'FAKE'
#!/usr/bin/env bash
# FAKE_RESOLVE: `{owner}/{repo}` is filled as `gh` fills it, from the origin of its own working directory (no origin: it fails)
if [ -n "${FAKE_RESOLVE:-}" ]; then
  slug="$(git remote get-url origin 2>/dev/null | sed -E 's#^https://github.com/##; s#\.git$##')"
  placeholder='{owner}/{repo}'; args=()
  for a in "$@"; do
    case "$a" in *"$placeholder"*) [ -n "$slug" ] || exit 1; a="${a//"$placeholder"/$slug}" ;; esac
    args+=("$a")
  done
  set -- "${args[@]}"
  case "$*" in "api repos/o/other/"*) FAKE_BODY="${FAKE_OTHER_BODY:-$FAKE_BODY}" ;; esac
fi
echo "$*" >> "$FAKE_CALLS"
sleep "${FAKE_SLEEP:-0}"
# a candidate that does not exist (the observed 404 answer) or that cannot be read
case "$*" in
  "api repos/"*"/issues/${FAKE_C404:-none}/comments"*)
    echo '{"message":"Not Found","documentation_url":"https://docs.github.com/rest/issues/comments#list-issue-comments","status":"404"}'
    echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
  "api repos/"*"/issues/${FAKE_C502:-none}/comments"*) echo 'gh: HTTP 502' >&2; exit 1 ;;
esac
if [ -n "${FAKE_ONLY_REPO:-}" ]; then case "$*" in "api repos/$FAKE_ONLY_REPO/"*) ;; "api repos/"*) exit 1 ;; esac; fi
# the pipeline config of the target repository: FAKE_CONFIG (a file, `{}` by default), on neither ref (FAKE_CONFIG_NONE) or not on the base
case "$*" in
  "api repos/"*"/contents/.claude/pipeline.config.json"*)
    [ -z "${FAKE_CONFIG_FAIL:-}" ] || { echo 'gh: HTTP 502' >&2; exit 1; }
    missing="${FAKE_CONFIG_NONE:-}"
    case "$*" in *"?ref="*) missing="$missing${FAKE_CONFIG_NOT_ON_BASE:-}" ;; esac
    case "$*" in *"?ref="*) ;; *) missing="$missing${FAKE_CONFIG_NO_DEFAULT:-}" ;; esac # no file on the default branch only (#862)
    [ -z "$missing" ] || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
    cfg="${FAKE_CONFIG:-}"
    case "$*" in *"?ref="*) [ -z "${FAKE_CONFIG_BASE:-}" ] || cfg="$FAKE_CONFIG_BASE" ;; esac # a different config on the base branch (#862)
    if [ -n "$cfg" ]; then cat "$cfg"; else echo '{}'; fi
    exit 0 ;;
esac
case "$*" in
  "pr view"*|"api graphql"*) echo "fake gh: $* must not be called" >&2; exit 97 ;;
  "api repos/"*"/pulls?state=open"*) [ -z "${FAKE_LOOKUP_EMPTY:-}" ] && echo 5; exit 0 ;;
  "api repos/"*"/issues/6/comments"*) cat "$FAKE_COMMENTS6" ;;
  "api repos/"*"/issues/9/comments"*) [ -z "${FAKE_C9_FAIL:-}" ] || exit 1; if [ -f "$FAKE_C9" ]; then cat "$FAKE_C9"; else echo '[]'; fi ;;
  "api repos/"*"/issues/"*"/comments"*)
    [ -z "${FAKE_COMMENTS_FAIL:-}" ] || exit 1
    [ -z "${FAKE_COMMENTS_EMPTY:-}" ] || exit 0
    cat "$FAKE_COMMENTS" ;;
  "api repos/"*"/pulls/6")
    python3 -c '
import json, sys
print(json.dumps({"body": open(sys.argv[1], encoding="utf-8").read(), "head": {"ref": "feat/x", "sha": open(sys.argv[2]).read().strip()}, "base": {"ref": "main"}}))' "$FAKE_OK_BODY" "$FAKE_HEAD" ;;
  "api repos/"*"/pulls/5")
    [ -z "${FAKE_PULL_FAIL:-}" ] || exit 1
    python3 -c '
import json, sys
body = open(sys.argv[1], encoding="utf-8").read()
print(json.dumps({"body": body, "head": {"ref": sys.argv[2], "sha": open(sys.argv[3]).read().strip()}, "base": {"ref": "main"}}))' "$FAKE_BODY" "$FAKE_REF" "$FAKE_HEAD" ;;
  *) echo "fake gh: unexpected: $*" >&2; exit 99 ;;
esac
FAKE
chmod +x "$T/bin/gh"
H1=1111111111111111111111111111111111111111
printf '%s\n' "$H1" > "$T/head"
printf '[{"id":1,"author_association":"OWNER","body":"<!-- pipeline-review-round pr=5 sha=%s -->\\nLGTM\\nproven"}]\n' "$H1" > "$T/c-fresh.json"
# bodies
AS='<!-- acceptance:start -->'; AE='<!-- acceptance:end -->'
GATE_OK='- [x] <!-- ac:2 --> **ac:2** [human-gate] Alex confirms the wording'
GATE_OPEN='- [ ] <!-- ac:2 --> **ac:2** [human-gate] Alex confirms the wording'
mkb() { local f="$1"; shift; printf '%s\n' "$@" > "$T/$f"; }
mkb ok.md          x "$AS" '- [x] <!-- ac:1 --> **ac:1** the tests pass' "$AE"
mkb open.md        x "$AS" '- [ ] <!-- ac:1 --> **ac:1** the tests pass' "$AE"
mkb linked-ok.md   'Closes #9' '' "$AS" '- [x] <!-- ac:1 --> **ac:1** the tests pass' "$GATE_OK" "$AE"
mkb linked-cmd.md  'Closes #9' '' "$AS" '- [ ] <!-- ac:1 --> **ac:1** the tests pass' "$GATE_OK" "$AE"
mkb linked-gate.md 'Closes #9' '' "$AS" '- [x] <!-- ac:1 --> **ac:1** the tests pass' "$GATE_OPEN" "$AE"
mkb linked-noblock.md 'Closes #9' '' 'the block is gone'
mkb linked-refs.md 'Refs #9' '' "$AS" '- [x] <!-- ac:1 --> **ac:1** the tests pass' "$GATE_OK" "$AE"
mkb linked-see.md  '(see #9)' '' "$AS" '- [x] <!-- ac:1 --> **ac:1** the tests pass' "$GATE_OK" "$AE"
mkb noclose.md     x "$AS" '- [x] a' "$AE"
: > "$T/empty.md"
# the frozen list of issue 9 recording the branch custom/x (a forced branch), as the engine publishes it
python3 - "$T/c9-custom.json" <<'PY'
import json, sys
items = [{"id": 1, "text": "the tests pass", "humanGate": False, "expectedExit": 0, "type": "change", "command": "bash t.sh"}]
body = "<!-- pipeline-frozen-list:issue-9 v=1 -->\nAgent note: the list.\n\n```json\n" + json.dumps({"version": 1, "expectedBranchName": "custom/x", "items": items}) + "\n```\n"
json.dump([{"id": 1, "created_at": "2025-12-31T00:00:00Z", "updated_at": "2025-12-31T00:00:00Z", "author_association": "OWNER", "body": body}], open(sys.argv[1], "w"))
PY
printf '[{"id":1,"author_association":"OWNER","body":"<!-- pipeline-review-round pr=5 sha=0000000000000000000000000000000000000000 -->\\nLGTM\\nproven"}]\n' > "$T/c-old.json"
printf '[]\n' > "$T/c-none.json"
printf '[{"id":1,"author_association":"OWNER","body":"<!-- pipeline-review-round pr=6 sha=%s -->\\nLGTM\\nproven"}]\n' "$H1" > "$T/c6.json"
PASS=0; FAIL=0
reset() { REF=features/issue-9; CMTS=c-fresh.json; XENV=""; C9="$T/none"; WD="$T/cwd"; HPATH="$T/bin:$PATH"; HK="$HOOK"; RAW=""; }
reset
t() { # name expected-rc body cmd [expected-output-substring...]; REF CMTS XENV C9 WD HPATH (the hook's PATH) HK (the hook) RAW (raw
  # stdin sent instead of the input built from cmd) set before the call, reset after
  local out rc name="$1" want="$2" body="$3" cmd="$4" sub input="$RAW"
  : > "$T/calls"
  [ -n "$input" ] || input="$(jq -n --arg c "$cmd" '{tool_input:{command:$c}}')"
  out="$(printf '%s\n' "$input" | ( cd "$WD" && env $XENV PATH="$HPATH" FAKE_CALLS="$T/calls" FAKE_BODY="$T/$body" FAKE_COMMENTS="$T/$CMTS" FAKE_HEAD="$T/head" FAKE_REF="$REF" FAKE_C9="$C9" FAKE_COMMENTS6="$T/c6.json" FAKE_OK_BODY="$T/ok.md" bash "$HK" ) 2>&1)"; rc=$?
  for sub in "${@:5}"; do case "$out" in *"$sub"*) ;; *) rc="missing '$sub'" ;; esac; done
  if [ "$rc" = "$want" ]; then echo "PASS: $name"; PASS=$((PASS+1)); else echo "FAIL: $name (rc=$rc want $want): $out"; FAIL=$((FAIL+1)); fi
  reset
}
reads() { grep -c '^api' "$T/calls"; }
expect_eq() { # name got want
  if [ "$2" = "$3" ]; then echo "PASS: $1"; PASS=$((PASS+1)); else echo "FAIL: $1 (got '$2', want '$3')"; FAIL=$((FAIL+1)); fi
}
expect_lt() { # name got limit
  if [ "$2" -lt "$3" ]; then echo "PASS: $1"; PASS=$((PASS+1)); else echo "FAIL: $1 (got '$2', limit '$3')"; FAIL=$((FAIL+1)); fi
}

if sect refusals; then
  MP="BLOCKED by merge-path gate"
  t "linked: gh pr merge is refused, the message names the script" 2 linked-ok.md "gh pr merge 5 --merge" "$MP" "scripts/lead-merge.sh 5"
  t "linked: gh api -X PUT on pulls/5/merge is refused" 2 linked-ok.md "gh api -X PUT repos/o/r/pulls/5/merge" "$MP"
  t "linked: gh api -XPUT is refused" 2 linked-ok.md "gh api -XPUT repos/o/r/pulls/5/merge -f merge_method=merge" "$MP"
  t "linked: gh api --method PUT is refused" 2 linked-ok.md "gh api --method PUT repos/o/r/pulls/5/merge" "$MP"
  t "linked: gh api --method=PUT is refused" 2 linked-ok.md "gh api --method=PUT repos/o/r/pulls/5/merge" "$MP"
  t "linked: a lowercase put is refused too" 2 linked-ok.md "gh api -X put repos/o/r/pulls/5/merge" "$MP"
  t "linked: a GET on pulls/5/merge is a read and passes" 0 linked-ok.md "gh api repos/o/r/pulls/5/merge"
  t "linked: an explicit GET on pulls/5/merge passes" 0 linked-ok.md "gh api -X GET repos/o/r/pulls/5/merge"
  t "linked: a PUT on another path passes" 0 linked-ok.md "gh api -X PUT repos/o/r/pulls/5/labels"
  git init -q -b features/issue-9 "$T/gitcwd" >/dev/null 2>&1
  WD="$T/gitcwd" t "linked: a bare gh pr merge resolves the pull request and is refused" 2 linked-ok.md "gh pr merge --merge" "$MP"
  t "linked: gh pr merge with -R is refused" 2 linked-ok.md "gh pr merge 5 -R o/r --merge" "$MP"
  REF=custom/x C9="$T/c9-custom.json" t "linked: a forced branch naming its issue with Refs #9 is refused" 2 linked-refs.md "gh pr merge 5" "$MP"
  REF=custom/x C9="$T/c9-custom.json" t "linked: a forced branch naming its issue with (see #9) is refused" 2 linked-see.md "gh pr merge 5" "$MP"
  printf '{"branchPrefix":"feat/"}\n' > "$T/cfg-feat.json"
  REF=feat/issue-9 XENV="FAKE_CONFIG=$T/cfg-feat.json" t "the branch prefix is read from the target repository's config: feat/issue-9 is linked" 2 ok.md "gh pr merge 5" "BLOCKED by merge-path gate"
  REF=features/issue-9 XENV="FAKE_CONFIG=$T/cfg-feat.json" t "the branch prefix is read from the target repository's config: features/issue-9 is not linked" 0 ok.md "gh pr merge 5"
  REF=feat/x; t "unlinked branch: gh api PUT on pulls/5/merge, ticked, review on the head -> pass" 0 ok.md "gh api -X PUT repos/o/r/pulls/5/merge"
  REF=feat/x; t "unlinked branch: gh api PUT with an open box -> block" 2 open.md "gh api -X PUT repos/o/r/pulls/5/merge" "BLOCKED by pr-acceptance gate"
fi

if sect unreadable-pr; then
  XENV="FAKE_PULL_FAIL=1" t "the pull request read fails -> refuse" 2 linked-ok.md "gh pr merge 5" "BLOCKED by merge-read gate" "pull request #5"
  XENV="FAKE_PULL_FAIL=1" t "the pull request read fails on the script path -> refuse" 2 linked-ok.md "bash scripts/lead-merge.sh 5" "BLOCKED by merge-read gate"
  XENV="FAKE_PULL_FAIL=1" t "the pull request read fails on a PUT -> refuse" 2 linked-ok.md "gh api -X PUT repos/o/r/pulls/5/merge" "BLOCKED by merge-read gate"
  git init -q -b features/issue-9 "$T/gitcwd" >/dev/null 2>&1
  XENV="FAKE_LOOKUP_EMPTY=1" WD="$T/gitcwd" t "a bare gh pr merge whose pull request cannot be resolved -> refuse" 2 linked-ok.md "gh pr merge --merge" "BLOCKED by merge-read gate"
  t "a bare gh pr merge outside a git branch cannot be resolved -> refuse" 2 linked-ok.md "gh pr merge --merge" "BLOCKED by merge-read gate"
  mkb cand0.md 'Closes #9' '' "$AS" '- [x] <!-- ac:1 --> **ac:1** the tests pass' "$AE"
  REF=custom/x XENV="FAKE_C9_FAIL=1" t "a forced branch whose candidate issue comments cannot be read -> refuse" 2 cand0.md "gh pr merge 5" "BLOCKED by merge-read gate" "candidate issue #9"
fi

if sect tick-flags; then
  REF=feat/x t "--tick-ids on an unlinked PR with an open box -> block, no exemption" 2 open.md "bash scripts/lead-merge.sh 5 -R o/r --tick-ids 1" "BLOCKED by pr-acceptance gate"
  REF=feat/x t "--tick-from-review on an unlinked PR with an open box -> block, no exemption" 2 open.md "bash scripts/lead-merge.sh 5 -R o/r --tick-from-review" "BLOCKED by pr-acceptance gate"
  REF=feat/x t "--tick-ids on an unlinked PR, every box ticked -> pass, same as any merge" 0 ok.md "bash scripts/lead-merge.sh 5 --tick-ids 1"
  t "--tick-ids on a linked PR with command boxes open -> pass (the script path)" 0 linked-cmd.md "bash scripts/lead-merge.sh 5 -R o/r --tick-ids 1"
  t "--tick-from-review on a linked PR with command boxes open -> pass (the script path)" 0 linked-cmd.md "bash scripts/lead-merge.sh 5 -R o/r --tick-from-review"
  t "a tick flag on the script does not unblock a chained direct merge" 2 linked-cmd.md "bash scripts/lead-merge.sh 5 --tick-from-review; gh pr merge 5" "BLOCKED by merge-path gate"
fi

if sect rest-only; then
  REF=feat/x t "unlinked, ticked -> decided from REST reads" 0 ok.md "gh pr merge 5 --merge"
  expect_eq "pr view and GraphQL were never called (ticked case)" "$(grep -cE '^(pr view|api graphql)' "$T/calls" || true)" 0
  REF=feat/x t "unlinked, open box -> block from REST reads" 2 open.md "gh pr merge 5 --merge" "BLOCKED by pr-acceptance gate"
  t "linked -> block from REST reads" 2 linked-ok.md "gh pr merge 5 --merge" "BLOCKED by merge-path gate"
  expect_eq "pr view and GraphQL were never called (linked case)" "$(grep -cE '^(pr view|api graphql)' "$T/calls" || true)" 0
  t "script path, linked -> decided from REST reads" 0 linked-ok.md "bash scripts/lead-merge.sh 5"
  expect_eq "pr view and GraphQL were never called (script path)" "$(grep -cE '^(pr view|api graphql)' "$T/calls" || true)" 0
fi

if sect unreadable-body-comments; then
  t "an empty pull request body -> refuse" 2 empty.md "gh pr merge 5" "BLOCKED by merge-read gate" "body of pull request #5"
  t "an empty body on the script path -> refuse" 2 empty.md "bash scripts/lead-merge.sh 5" "BLOCKED by merge-read gate"
  REF=feat/x XENV="FAKE_COMMENTS_FAIL=1" t "the review comments read fails -> refuse" 2 ok.md "gh pr merge 5" "BLOCKED by merge-read gate" "review comments"
  REF=feat/x XENV="FAKE_COMMENTS_EMPTY=1" t "the review comments read returns nothing -> refuse" 2 ok.md "gh pr merge 5" "BLOCKED by merge-read gate" "review comments"
  REF=feat/x t "control: the same merge with readable comments passes" 0 ok.md "gh pr merge 5"
fi

if sect bounded; then
  REF=feat/x t "no candidate: the merge passes" 0 ok.md "gh pr merge 5"
  expect_eq "no candidate, one pull request read and one comments read: 2 reads" "$(reads)" 2
  REF=custom/x t "a forced branch with a candidate that records nothing: passes" 0 noclose.md "gh pr merge 5"
  mkb cand.md 'Closes #9' '' "$AS" '- [x] <!-- ac:1 --> **ac:1** the tests pass' "$AE"
  REF=custom/x t "a forced branch with a candidate that records nothing: unlinked, review checks pass" 0 cand.md "gh pr merge 5"
  expect_eq "a forced candidate: pull request, candidate comments, review comments: 3 reads" "$(reads)" 3
  REF=custom/x C9="$T/c9-custom.json" t "a forced branch recorded in the candidate's list: linked, refused" 2 cand.md "gh pr merge 5" "BLOCKED by merge-path gate"
  expect_eq "a forced candidate that links: 2 reads (the refusal needs no review read)" "$(reads)" 2
  t "the script path of a linked PR reads the pull request and the target config (base, then default)" 0 linked-ok.md "bash scripts/lead-merge.sh 5"
  expect_eq "linked script path: 3 reads" "$(reads)" 3
  TIMEOUT="$(jq -r '[.. | objects | select((.command // "") | contains("block-merge-unchecked.sh")) | .timeout][0]' "$ROOT/hooks/plugin-hooks.json")"
  expect_eq "the hook timeout in hooks/plugin-hooks.json is 30 (is '$TIMEOUT')" "$TIMEOUT" 30
  START=$SECONDS
  REF=custom/x XENV="FAKE_SLEEP=2" t "slow stub: a forced candidate still decides" 0 cand.md "gh pr merge 5"
  expect_lt "three reads at 2 s each end within the hook timeout ($((SECONDS - START)) s of ${TIMEOUT:-30})" "$((SECONDS - START))" "${TIMEOUT:-30}"
fi

if sect script-path; then
  REF=feat/x t "unlinked direct merge, ticked, review on the head -> pass" 0 ok.md "gh pr merge 5 --merge"
  CMTS=c-old.json REF=feat/x t "unlinked direct merge with a stale review still blocks" 2 ok.md "gh pr merge 5 --merge" "BLOCKED by review-stale gate"
  CMTS=c-none.json REF=feat/x t "unlinked direct merge with no review marker blocks" 2 ok.md "gh pr merge 5 --merge" "BLOCKED by review-stale gate"
  t "the script path of a linked PR passes with command boxes still open" 0 linked-cmd.md "bash scripts/lead-merge.sh 5 -R o/r"
  t "the script path of a linked PR passes when everything is ticked" 0 linked-ok.md "bash scripts/lead-merge.sh 5"
  t "the script path of a linked PR without an acceptance block is refused" 2 linked-noblock.md "bash scripts/lead-merge.sh 5" "BLOCKED by pr-acceptance gate"
  t "a command only naming lead-merge.sh is not a merge" 0 linked-cmd.md "cat scripts/lead-merge.sh"
fi

if sect human-gate; then
  t "script path, linked, human gate unticked -> refuse" 2 linked-gate.md "bash scripts/lead-merge.sh 5" "BLOCKED by pr-acceptance gate" "ac:2"
  t "script path, linked, command box open, human gate unticked -> refuse" 2 linked-gate.md "bash scripts/lead-merge.sh 5 -R o/r --tick-ids 1" "BLOCKED by pr-acceptance gate"
  t "script path, linked, command box open, human gate ticked -> pass" 0 linked-cmd.md "bash scripts/lead-merge.sh 5"
  t "script path, linked, everything ticked -> pass" 0 linked-ok.md "bash scripts/lead-merge.sh 5"
fi

if sect non-literal-method; then
  NL="is not a literal word"
  t "non-literal method: a double-quoted PUT is refused" 2 linked-ok.md 'gh api -X "PUT" repos/o/r/pulls/5/merge' "$NL"
  t "non-literal method: a single-quoted PUT is refused" 2 linked-ok.md "gh api -X 'PUT' repos/o/r/pulls/5/merge" "$NL"
  t "non-literal method: a variable after -X is refused" 2 linked-ok.md 'gh api -X $M repos/o/r/pulls/5/merge' "$NL"
  t "non-literal method: a variable after --method is refused" 2 linked-ok.md 'gh api --method "$M" repos/o/r/pulls/5/merge' "$NL"
  t "non-literal method: a quoted GET is refused too (not a literal word)" 2 linked-ok.md 'gh api -X "GET" repos/o/r/pulls/5/merge' "$NL"
  t "non-literal method: control, a literal GET passes" 0 linked-ok.md "gh api -X GET repos/o/r/pulls/5/merge"
  t "non-literal method: control, no method passes" 0 linked-ok.md "gh api repos/o/r/pulls/5/merge"
  t "non-literal method: a literal PUT on a linked PR is still refused by the merge-path gate" 2 linked-ok.md "gh api -X PUT repos/o/r/pulls/5/merge" "BLOCKED by merge-path gate"
fi

if sect chained; then
  MP="BLOCKED by merge-path gate"
  t "chained: a clean script merge then a direct merge of the linked PR is refused" 2 linked-ok.md "bash scripts/lead-merge.sh 6; gh pr merge 5" "$MP" "#5"
  t "chained: the first of two merges is judged, not only the last" 2 linked-ok.md "gh pr merge 6; gh pr merge 5" "$MP" "#5"
  t "chained: a linked merge followed by an unlinked one is refused (the first is not hidden by the last)" 2 linked-ok.md "gh pr merge 5; gh pr merge 6" "$MP" "#5"
  t "chained: a merge after && and before a pipe is refused" 2 linked-ok.md "echo x && gh pr merge 5 | cat" "$MP" "#5"
  t "chained: a merge in a subshell is refused" 2 linked-ok.md "(gh pr merge 5)" "$MP" "#5"
  t "chained: a merge followed by || true is refused" 2 linked-ok.md "gh pr merge 5 || true" "$MP" "#5"
  t "chained: an unlinked ticked merge followed by echo passes" 0 linked-ok.md "gh pr merge 6 && echo ok"
  t "chained: a merge named in a commit message is not a merge" 0 linked-ok.md 'git commit -m "docs: gh pr merge 5"'
  t "chained: a merge named inside single quotes is not a merge" 0 linked-ok.md "echo 'gh pr merge 5'"
  HD="git commit -m \"\$(cat <<'EOF'
it's done, gh pr merge 5 later
EOF
)\""
  t "chained: a heredoc commit message with an apostrophe and a merge text is not a merge" 0 linked-ok.md "$HD"
  t "chained: a command that cannot be lexed is refused" 2 linked-ok.md "echo 'unterminated" "BLOCKED by merge-read gate" "the merge command"
  t "chained: a merge inside \$(...) is judged" 2 linked-ok.md 'echo $(gh pr merge 5)' "BLOCKED by merge-path gate"
fi

if sect repo-flag-position; then
  MP="BLOCKED by merge-path gate"
  t "repo flag: -R before merge is refused" 2 linked-ok.md "gh pr -R o/r merge 5" "$MP"
  expect_eq "repo flag: every read targets repos/o/r/" "$(grep -c '^api repos/o/r/' "$T/calls")" "$(reads)"
  t "repo flag: --repo before merge is refused" 2 linked-ok.md "gh pr --repo o/r merge 5" "$MP"
  t "repo flag: --repo=value before merge is refused" 2 linked-ok.md "gh pr --repo=o/r merge 5" "$MP"
  t "repo flag: -R after the number is still refused" 2 linked-ok.md "gh pr merge 5 -R o/r" "$MP"
  expect_eq "repo flag: -R after the number, every read targets repos/o/r/" "$(grep -c '^api repos/o/r/' "$T/calls")" "$(reads)"
  XENV="FAKE_ONLY_REPO=o/r" t "repo flag: -R after the number, the repository is the one of the flag (a read elsewhere fails)" 2 linked-ok.md "gh pr merge 5 --squash -R o/r" "$MP"
  XENV="FAKE_ONLY_REPO=o/r" t "repo flag: --repo=value after the number" 2 linked-ok.md "gh pr merge 5 --repo=o/r" "$MP"
  XENV="FAKE_ONLY_REPO=o/r" t "repo flag: -R after the number on the script path" 0 linked-ok.md "bash scripts/lead-merge.sh 5 -R o/r"
  expect_eq "repo flag: script path, every read targets repos/o/r/" "$(grep -c '^api repos/o/r/' "$T/calls")" "$(reads)"
fi

if sect directory-change; then
  MP="BLOCKED by merge-path gate"; MR="BLOCKED by merge-read gate"
  t "directory change: cd then a merge with no -R is refused" 2 linked-ok.md "cd /elsewhere && gh pr merge 5" "$MR" "must name its repository"
  t "directory change: pushd then a merge is refused" 2 linked-ok.md "pushd /elsewhere; gh pr merge 5" "$MR" "must name its repository"
  for form in "command cd" "builtin cd" "command pushd" "command -p cd" "builtin -- cd" "command builtin cd"; do
    t "directory change: $form then a merge is refused" 2 linked-ok.md "$form /elsewhere && gh pr merge 5" "$MR" "must name its repository"
  done
  t "directory change: command -v cd only looks the name up" 2 linked-ok.md "command -v cd && gh pr merge 5" "$MP"
  t "directory change: git -C then a merge is refused" 2 linked-ok.md "git -C /elsewhere fetch && gh pr merge 5" "$MR" "must name its repository"
  t "directory change: a bare merge after cd is refused" 2 linked-ok.md "cd /elsewhere && gh pr merge --merge" "$MR"
  XENV="FAKE_ONLY_REPO=o/r" t "directory change: cd then a merge naming -R is judged on that repository" 2 linked-ok.md "cd /elsewhere && gh pr merge 5 -R o/r" "$MP"
  XENV="FAKE_ONLY_REPO=o/r" t "directory change: cd then a PUT on repos/o/r/pulls/5/merge is judged on that repository" 2 linked-ok.md "cd /elsewhere && gh api -X PUT repos/o/r/pulls/5/merge" "$MP"
  t "directory change: the Lead gesture (cd then lead-merge.sh) still passes" 0 linked-ok.md "cd $T/cwd && bash scripts/lead-merge.sh 5"
  t "directory change: a merge BEFORE the cd is judged as before" 2 linked-ok.md "gh pr merge 5 && cd /elsewhere" "$MP"
  t "directory change: a cd and no merge passes" 0 linked-ok.md "cd /elsewhere && gh pr view 5"
  t "directory change: cd then a PUT on the {owner}/{repo} placeholder path is refused" 2 linked-ok.md "cd /elsewhere && gh api -X PUT repos/{owner}/{repo}/pulls/5/merge" "$MR" "must name its repository"
  t "directory change: cd then a PUT on a path with no repos/ part is refused" 2 linked-ok.md "cd /elsewhere && gh api -X PUT pulls/5/merge" "$MR" "must name its repository"
  t "directory change: cd then -R {owner}/{repo} is refused" 2 linked-ok.md "cd /elsewhere && gh pr merge 5 -R {owner}/{repo}" "$MR" "must name its repository"
  t "directory change: without a cd the placeholder path is judged on the working directory" 2 linked-ok.md "gh api -X PUT repos/{owner}/{repo}/pulls/5/merge" "$MP"
fi

if sect redirection; then
  MP="BLOCKED by merge-path gate"
  git init -q -b features/issue-9 "$T/gitcwd" >/dev/null 2>&1
  WD="$T/gitcwd" t "redirection: a bare merge with 2>&1 resolves the current branch" 2 linked-ok.md "gh pr merge --merge 2>&1" "$MP"
  expect_eq "redirection: bare merge, 2>&1 was not the head selector" "$(grep -c '[<>]' "$T/calls" || true)" 0
  WD="$T/gitcwd" t "redirection: >file after a bare merge" 2 linked-ok.md "gh pr merge --merge >out.log" "$MP"
  expect_eq "redirection: bare merge, >out.log was not the head selector" "$(grep -c '[<>]' "$T/calls" || true)" 0
  WD="$T/gitcwd" t "redirection: > file with a space" 2 linked-ok.md "gh pr merge --merge > out.log" "$MP"
  expect_eq "redirection: bare merge, the file after > was not the head selector" "$(grep -c '[<>]' "$T/calls" || true)" 0
  WD="$T/gitcwd" t "redirection: a pipe ends the merge command" 2 linked-ok.md "gh pr merge --merge | cat" "$MP"
  expect_eq "redirection: bare merge, cat was not the head selector" "$(grep -cF ':cat' "$T/calls" || true)" 0
  WD="$T/gitcwd" t "redirection: 2>/dev/null and <in" 2 linked-ok.md "gh pr merge --merge 2>/dev/null <in.txt" "$MP"
  t "redirection: a redirection before the number" 2 linked-ok.md "gh pr merge >out.log 5" "$MP" "#5"
  t "redirection: a redirection target that is a variable is not a number" 2 linked-ok.md 'gh pr merge 5 >"$F"' "$MP" "#5"
  t "redirection: a quoted > is a word, not a redirection" 2 linked-ok.md "gh pr merge '>' 5" "BLOCKED by merge-read gate" "is not a literal word"
fi

if sect number-after-flag; then
  MP="BLOCKED by merge-path gate"
  t "number after a flag: --squash 5" 2 linked-ok.md "gh pr merge --squash 5" "$MP" "#5"
  expect_eq "number after a flag: no branch lookup was made" "$(grep -c 'pulls?state=open' "$T/calls" || true)" 0
  t "number after flags with values: --subject 'x y' --body z 5" 2 linked-ok.md "gh pr merge --subject 'x y' --body z 5" "$MP" "#5"
  t "number after boolean short flags: -d -s 5" 2 linked-ok.md "gh pr merge -d -s 5" "$MP" "#5"
  t "number after --match-head-commit abc" 2 linked-ok.md "gh pr merge --match-head-commit abc 5" "$MP" "#5"
  t "a pull request URL names its number" 2 linked-ok.md "gh pr merge https://github.com/o/r/pull/5" "$MP" "#5"
  expect_eq "a pull request URL: no branch lookup was made" "$(grep -c 'pulls?state=open' "$T/calls" || true)" 0
fi

if sect graphql; then
  t "graphql: mergePullRequest is refused" 2 linked-ok.md "gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }'" "BLOCKED by merge-read gate" "GraphQL"
  t "graphql: enablePullRequestAutoMerge is refused" 2 linked-ok.md "gh api graphql -f query='mutation { enablePullRequestAutoMerge(input: {pullRequestId: \"x\"}) { clientMutationId } }'" "BLOCKED by merge-read gate" "GraphQL"
  t "graphql: control, a read-only query passes" 0 linked-ok.md "gh api graphql -f query='{ viewer { login } }'"
fi

if sect non-literal-number; then
  NL="is not a literal word"
  t "non-literal number: a quoted variable" 2 linked-ok.md 'gh pr merge "$N"' "$NL"
  t "non-literal number: a bare variable" 2 linked-ok.md 'gh pr merge $N' "$NL"
  t "non-literal number: a command substitution" 2 linked-ok.md 'gh pr merge $(cat n)' "$NL"
  t "non-literal number: a variable in the API path" 2 linked-ok.md 'gh api -X PUT repos/o/r/pulls/$N/merge' "$NL"
  t "non-literal number: a quoted variable on the script path" 2 linked-ok.md 'bash scripts/lead-merge.sh "$N"' "$NL"
fi

if sect obfuscated-merge; then
  MP="BLOCKED by merge-path gate"
  t "obfuscated: gh pr mer''ge 5 is a merge" 2 linked-ok.md "gh pr mer''ge 5" "$MP"
  t "obfuscated: gh pr m\\erge 5 is a merge" 2 linked-ok.md 'gh pr m\erge 5' "$MP"
  t "obfuscated: gh \"pr\" merge 5 is a merge" 2 linked-ok.md 'gh "pr" merge 5' "$MP"
  t "obfuscated: control, gh pr view 5 passes" 0 linked-ok.md "gh pr view 5"
fi

# shim <folder> <tool>...: a PATH folder holding only these tools, by symlink (the system folders ship jq beside everything else)
shim() {
  local folder="$T/$1" tool real; shift
  mkdir -p "$folder"
  for tool in "$@"; do
    real="$(command -v "$tool")"
    [ "$tool" != node ] || real="$(node -p process.execPath)"
    ln -sf "$real" "$folder/$tool"
  done
}
absent() { # <folder> <tool>: the shim really hides the tool
  if env PATH="$T/$1" "$T/$1/bash" -c "command -v $2" >/dev/null 2>&1; then echo "FAIL: the shim $1 still finds $2"; FAIL=$((FAIL+1)); else echo "PASS: the shim $1 hides $2"; PASS=$((PASS+1)); fi
}
MR="BLOCKED by merge-read gate"; MP="BLOCKED by merge-path gate"

if sect no-jq; then
  shim nojq bash env cat dirname node
  absent nojq jq
  HPATH="$T/bin:$T/nojq" t "no jq: ls passes" 0 linked-ok.md "ls"
  HPATH="$T/bin:$T/nojq" t "no jq: git merge passes" 0 linked-ok.md "git merge main"
  HPATH="$T/bin:$T/nojq" t "no jq: gh pr merge is refused" 2 linked-ok.md "gh pr merge 5" "jq is required"
  HPATH="$T/bin:$T/nojq" t "no jq: a lead-merge.sh call is refused" 2 linked-ok.md "bash scripts/lead-merge.sh 5" "jq is required"
  RAW='this is not JSON' HPATH="$T/bin:$T/nojq" t "no jq: an input that is not JSON is refused" 2 linked-ok.md "" "$MR" "the merge command"
  mkdir -p "$T/lonely/hooks" "$T/lonely/scripts/lib"
  cp "$HOOK" "$T/lonely/hooks/"; cp "$ROOT/scripts/lib/merge-command.cjs" "$T/lonely/scripts/lib/"
  HK="$T/lonely/hooks/block-merge-unchecked.sh" XENV="CLAUDE_PLUGIN_ROOT=" t "a hook without its libraries: ls passes" 0 linked-ok.md "ls"
  HK="$T/lonely/hooks/block-merge-unchecked.sh" XENV="CLAUDE_PLUGIN_ROOT=" t "a hook without its libraries: a merge is refused" 2 linked-ok.md "gh pr merge 5" "cannot source"
fi

if sect no-node; then
  shim nonode bash env cat dirname jq
  absent nonode node
  NN="$T/bin:$T/nonode"
  HPATH="$NN" t "no node: ls passes" 0 linked-ok.md "ls"
  HPATH="$NN" t "no node: git merge passes" 0 linked-ok.md "git merge main"
  RAW='{"cwd":"/x/github/repo","tool_input":{"command":"git merge main"}}' HPATH="$NN" t "no node: another field holding github does not make git merge a gh merge" 0 linked-ok.md ""
  HPATH="$NN" t "no node: gh pr merge is refused" 2 linked-ok.md "gh pr merge 5" "$MR" "node is missing"
  HPATH="$NN" t "no node: a lead-merge.sh call is refused" 2 linked-ok.md "bash scripts/lead-merge.sh 5" "$MR" "node is missing"
  HPATH="$NN" t "no node: a gh api call on a merge path is refused" 2 linked-ok.md "gh api -X PUT repos/o/r/pulls/5/merge" "$MR" "node is missing"
  HPATH="$NN" t "no node: escaped quotes before git merge do not cut the command short" 0 linked-ok.md 'echo "a \" b" && git merge main'
  HPATH="$NN" t "no node: a merge after escaped quotes is still seen" 2 linked-ok.md 'echo "a" && gh pr merge 5' "node is missing"
  RAW='{"tool_input":{}}' HPATH="$NN" t "no node: an input with no command passes" 0 linked-ok.md ""
fi

if sect hook-input; then
  # literal inputs whose only content is tool_input.command
  RAW='{"tool_input":{"command":"ls"}}' t "hook input: ls passes" 0 linked-ok.md ""
  RAW='{"tool_input":{"command":"gh pr merge 5"}}' t "hook input: the command of the field is judged" 2 linked-ok.md "" "$MP"
  RAW='{"tool_input":{"command":"gh api -X=PUT repos/o/r/pulls/5/merge"}}' t "hook input: a -X=PUT in the field is judged" 2 linked-ok.md "" "$MP"
  RAW='{"tool_input":{}}' t "hook input: no command string passes" 0 linked-ok.md ""
  RAW='{"tool_input":{"command":["gh pr merge 5"]}}' t "hook input: a command that is not a string passes" 0 linked-ok.md ""
  RAW='null' t "hook input: a JSON null passes" 0 linked-ok.md ""
  RAW='this is not JSON' t "hook input: text that is not JSON is refused" 2 linked-ok.md "" "$MR"
fi

if sect x-equals-put; then
  t "-X=PUT: a linked pull request is refused" 2 linked-ok.md "gh api -X=PUT repos/o/r/pulls/5/merge" "$MP"
  REF=feat/x t "-X=PUT: an unlinked pull request with an open box is refused" 2 open.md "gh api -X=PUT repos/o/r/pulls/5/merge" "BLOCKED by pr-acceptance gate"
  t "-iXPUT is refused" 2 linked-ok.md "gh api -iXPUT repos/o/r/pulls/5/merge" "$MP"
  t "-iX PUT is refused" 2 linked-ok.md "gh api -iX PUT repos/o/r/pulls/5/merge" "$MP"
  t "-X=GET is a read and passes" 0 linked-ok.md "gh api -X=GET repos/o/r/pulls/5/merge"
  t "-X=\$M is not a literal word" 2 linked-ok.md 'gh api -X=$M repos/o/r/pulls/5/merge' "is not a literal word"
fi

# clone <folder> <slug>: a repository whose origin names <slug>
clone() { git init -q -b main "$1" >/dev/null 2>&1; git -C "$1" remote add origin "https://github.com/$2.git"; }
on_repo() { # name slug: every logged read targets that repository, and there is at least one
  local n; n="$(reads)"
  if [ "$n" -gt 0 ] && [ "$(grep -c "^api repos/$2/" "$T/calls")" = "$n" ]; then echo "PASS: $1"; PASS=$((PASS+1)); else echo "FAIL: $1 (reads: $(cat "$T/calls"))"; FAIL=$((FAIL+1)); fi
}

if sect script-after-cd; then
  TG="$T/o/target"; OT="$T/o/other"; SP="$T/o/tar get"; CF="$T/o/configured"; PL="$T/plain"
  mkdir -p "$T/o" "$PL"
  clone "$TG" o/target; clone "$OT" o/other; clone "$SP" o/target; clone "$CF" o/target
  mkdir -p "$CF/.claude"; printf '{"repo":"o/conf"}\n' > "$CF/.claude/pipeline.config.json"
  LMS="bash scripts/lead-merge.sh 5"; PA="BLOCKED by pr-acceptance gate"; CD="cannot be determined"
  RES="FAKE_RESOLVE=1"; OTHER_OK="$RES FAKE_OTHER_BODY=$T/linked-ok.md"; OTHER_BAD="$RES FAKE_OTHER_BODY=$T/linked-noblock.md"
  for from in "$T/cwd" "$OT"; do
    WD="$from" XENV="$OTHER_OK" t "cd target from ${from##*/}: judged on target (refused there)" 2 linked-noblock.md "cd $TG && $LMS" "$PA"
    on_repo "cd target from ${from##*/}: every read names o/target" o/target
    WD="$from" XENV="$OTHER_BAD" t "cd target from ${from##*/}: judged on target (passes there)" 0 linked-ok.md "cd $TG && $LMS"
    on_repo "cd target from ${from##*/}: the passing call read o/target only" o/target
  done
  RECORDED="cd $TG && PATH=\"\$PWD/.venv/bin:\$PATH\" $LMS > $T/run.log 2>&1; rc=\$?; echo \"rc=\$rc\"; tail -25 $T/run.log; exit \$rc"
  WD="$OT" XENV="$OTHER_OK" t "the recorded call shape is judged on the cd target" 2 linked-noblock.md "$RECORDED" "$PA"
  on_repo "the recorded call shape reads o/target" o/target
  WD="$OT" XENV="$OTHER_OK" t "a single-quoted target with a space" 2 linked-noblock.md "cd '$SP' && $LMS" "$PA"
  WD="$OT" XENV="$OTHER_OK" t "a double-quoted target with a space" 2 linked-noblock.md "cd \"$SP\" && $LMS" "$PA"
  WD="$OT" XENV="$OTHER_OK" t "the ; form" 2 linked-noblock.md "cd $TG; $LMS" "$PA"
  WD="$OT" XENV="$OTHER_OK" t "the newline form" 2 linked-noblock.md "cd $TG
$LMS" "$PA"
  WD="$OT" XENV="$OTHER_OK" t "two absolute cd in a row: the last wins" 2 linked-noblock.md "cd $OT && cd $TG && $LMS" "$PA"
  on_repo "two absolute cd: every read names o/target" o/target
  WD="$OT" XENV="$RES" t "the config repo of the target wins" 0 linked-ok.md "cd $CF && $LMS"
  on_repo "the config repo of the target: every read names o/conf" o/conf
  for form in "cd wt && $LMS" "cd \"\$D\" && $LMS" "cd ~/x && $LMS" "cd - && $LMS" "pushd $TG && $LMS" "cd $TG || true; $LMS" "(cd $TG) && $LMS" "git status && cd $TG && $LMS" "echo \$(cd $TG) && $LMS" "cd $TG | cat; $LMS" "cd $TG & $LMS" "cd && $LMS" "cd $TG && popd && $LMS" "command cd $TG && $LMS" "builtin cd $TG && $LMS" "command pushd $TG && $LMS" "cd $T/cwd && command cd $TG && $LMS" "cd $T/cwd && builtin cd $TG && $LMS" "cd $T/cwd && command -p cd $TG && $LMS"; do
    WD="$OT" XENV="$OTHER_OK" t "unknown directory is refused: ${form%%bash scripts*}" 2 linked-ok.md "$form" "$MR" "$CD"
  done
  WD="$OT" XENV="$OTHER_OK" t "command -v cd moves nothing: judged on the working directory" 0 linked-noblock.md "command -v cd && $LMS"
  on_repo "command -v cd: every read names o/other" o/other
  WD="$OT" XENV="$OTHER_OK" t "a missing directory is refused" 2 linked-ok.md "cd $T/nowhere && $LMS" "$MR" "$T/nowhere" "$CD" "not a directory"
  WD="$OT" XENV="$OTHER_OK" t "a target that is no repository is refused, naming the directory" 2 linked-ok.md "cd $PL && $LMS" "$MR" "repository of $PL" "could not be read"
  WD="$OT" XENV="$RES" t "-R with an unknown directory is judged on that repository" 2 linked-noblock.md "cd wt && $LMS -R o/r" "$PA"
  on_repo "-R with an unknown directory: every read names o/r" o/r
fi

if sect candidate-404; then
  mkb refs999.md 'Refs #999' '' "$AS" '- [x] <!-- ac:1 --> **ac:1** the tests pass' "$AE"
  mkb see999.md  '(see #999)' '' "$AS" '- [x] <!-- ac:1 --> **ac:1** the tests pass' "$AE"
  mkb both.md    'Closes #999' 'Refs #9' '' "$AS" '- [x] <!-- ac:1 --> **ac:1** the tests pass' "$GATE_OK" "$AE"
  REF=custom/x XENV="FAKE_C404=999" t "a 404 Refs candidate is skipped: the direct merge passes" 0 refs999.md "gh pr merge 5"
  REF=custom/x XENV="FAKE_C404=999" t "a 404 see candidate is skipped on the script path" 0 see999.md "bash scripts/lead-merge.sh 5"
  REF=custom/x C9="$T/c9-custom.json" XENV="FAKE_C404=999" t "a 404 candidate beside the linking one still refuses" 2 both.md "gh pr merge 5" "$MP"
  REF=custom/x XENV="FAKE_C502=999" t "any other candidate read failure refuses" 2 refs999.md "gh pr merge 5" "$MR" "candidate issue #999"
fi

if sect candidate-bound; then
  mkb refs8.md 'Refs #101, #102, #103, #104, #105, #106, #107, #108' '' "$AS" '- [x] <!-- ac:1 --> **ac:1** the tests pass' "$AE"
  mkb refs9.md 'Refs #101, #102, #103, #104, #105, #106, #107, #108, #109' '' "$AS" '- [x] <!-- ac:1 --> **ac:1** the tests pass' "$AE"
  REF=custom/x t "8 candidate issues in the header pass" 0 refs8.md "gh pr merge 5"
  REF=custom/x t "more than 8 candidate issues are refused" 2 refs9.md "gh pr merge 5" "$MR" "more than 8 candidate issues"
  if grep -q '/issues/10[0-9]/comments' "$T/calls"; then echo "FAIL: the 9 candidates were refused after a candidate read"; FAIL=$((FAIL+1)); else echo "PASS: the 9 candidates were refused before any candidate read"; PASS=$((PASS+1)); fi
fi

if sect directory-forms; then
  TG="$T/o/target"; OT="$T/o/other"; TR="$T/o/trail"; TR2="$T/o/trail  "
  mkdir -p "$T/o"
  clone "$TG" o/target; clone "$OT" o/other; clone "$TR" o/other; clone "$TR2" o/target
  LMS="bash scripts/lead-merge.sh 5"; CD="cannot be determined"; PA="BLOCKED by pr-acceptance gate"
  RES="FAKE_RESOLVE=1"; OTHER_OK="$RES FAKE_OTHER_BODY=$T/linked-ok.md"
  for form in "cd $OT && chdir $TG && $LMS" "noglob cd $TG && $LMS" "nocorrect cd $TG && $LMS" "time -p cd $TG && $LMS" "cd $OT && noglob chdir $TG && $LMS"; do
    WD="$OT" XENV="$OTHER_OK" t "directory form refused: ${form%%bash scripts*}" 2 linked-ok.md "$form" "$CD"
  done
  WD="$OT" XENV="$OTHER_OK" t "a direct merge after chdir must name -R" 2 linked-ok.md "chdir $TG && gh pr merge 5" "must name its repository"
  WD="$OT" XENV="$OTHER_OK" t "control: a plain cd is judged on the target" 2 linked-noblock.md "cd $TG && $LMS" "$PA"
  WD="$OT" XENV="$OTHER_OK" t "a quoted cd target keeps its trailing blanks" 2 linked-noblock.md "cd \"$TR2\" && $LMS" "$PA"
  on_repo "the trailing-blank directory reads o/target only" o/target
fi

# the incident of #861: the prefix of the working directory decided the link, so a linked pull request with nothing in its body merged
if sect incident-861; then
  MP="BLOCKED by merge-path gate"
  mkb i861.md 'a change'
  printf '{"branchPrefix":"feat/"}\n' > "$T/i861-feat.json"
  git init -q -b main "$T/i861-other" >/dev/null 2>&1; mkdir -p "$T/i861-other/.claude"
  printf '{"branchPrefix":"features/"}\n' > "$T/i861-other/.claude/pipeline.config.json"
  git init -q -b main "$T/i861-broken" >/dev/null 2>&1; mkdir -p "$T/i861-broken/.claude"
  printf '{"branchPrefix":\n' > "$T/i861-broken/.claude/pipeline.config.json"
  I861="FAKE_CONFIG=$T/i861-feat.json"; MERGE="gh pr merge 5 -R o/r --merge"
  REF=feat/issue-9 XENV="$I861" t "incident-861: from outside any repository, an empty-handed linked pull request is refused" 2 i861.md "$MERGE" "$MP"
  REF=feat/issue-9 XENV="$I861" WD="$T/i861-other" t "incident-861: from a checkout whose own prefix differs" 2 i861.md "$MERGE" "$MP"
  REF=feat/issue-9 XENV="$I861" WD="$T/i861-broken" t "incident-861: from a checkout whose config is malformed" 2 i861.md "$MERGE" "$MP"
  REF=feat/issue-9 XENV="$I861" t "incident-861: the gh api PUT form from outside any repository" 2 i861.md "gh api -X PUT repos/o/r/pulls/5/merge" "$MP"
fi

if sect target-prefix; then
  MP="BLOCKED by merge-path gate"; MR="BLOCKED by merge-read gate"
  mkb tp.md 'a change'
  printf '{"branchPrefix":"feat/"}\n' > "$T/tp-feat.json"
  printf '{"branchPrefix":\n' > "$T/tp-malformed.json"
  printf '[]\n' > "$T/tp-array.json"
  : > "$T/tp-empty.json"
  FEAT="FAKE_CONFIG=$T/tp-feat.json"; MERGE="gh pr merge 5 -R o/r --merge"
  XENV="FAKE_CONFIG_FAIL=1" t "target-prefix: a failed config read refuses a direct merge" 2 tp.md "$MERGE" "$MR" "branch prefix"
  XENV="FAKE_CONFIG_FAIL=1" t "target-prefix: a failed config read refuses on the script path" 2 linked-ok.md "bash scripts/lead-merge.sh 5" "$MR" "branch prefix"
  for kind in malformed array empty; do
    XENV="FAKE_CONFIG=$T/tp-$kind.json" t "target-prefix: a config that is not one JSON object refuses ($kind)" 2 tp.md "$MERGE" "$MR" "branch prefix"
  done
  t "target-prefix: a config with no branchPrefix links features/issue-9" 2 tp.md "$MERGE" "$MP"
  REF=feat/issue-9 XENV="$FEAT" t "target-prefix: a config on the base branch links" 2 tp.md "$MERGE" "$MP"
  expect_eq "target-prefix: config on the base: 3 reads (the default branch is read too)" "$(reads)" 3
  expect_eq "target-prefix: the config is read on the base branch" "$(grep -cF 'contents/.claude/pipeline.config.json?ref=main' "$T/calls")" 1
  REF=feat/x XENV="FAKE_CONFIG_FAIL=1" t "target-prefix: a head with no issue number needs no config" 0 ok.md "$MERGE"
  expect_eq "target-prefix: no config read for such a head" "$(grep -cF 'contents/' "$T/calls" || true)" 0
  git init -q -b main "$T/tp-clone" >/dev/null 2>&1; git -C "$T/tp-clone" remote add origin https://github.com/o/r.git
  mkdir -p "$T/tp-clone/.claude"; cp "$T/tp-feat.json" "$T/tp-clone/.claude/pipeline.config.json"
  REF=feat/issue-9 XENV="$FEAT" WD="$T/tp-clone" t "target-prefix: from a checkout of the target, a linked merge is refused" 2 tp.md "gh pr merge 5 --merge" "$MP"
  REF=feat/x XENV="$FEAT" WD="$T/tp-clone" t "target-prefix: from a checkout of the target, an unlinked ticked merge passes" 0 ok.md "gh pr merge 5 --merge"
fi

if sect no-config; then
  mkb tp.md 'a change'
  MERGE="gh pr merge 5 -R o/r --merge"
  XENV="FAKE_CONFIG_NONE=1" t "no-config: features/issue-9 is not linked, nothing refused" 0 tp.md "$MERGE"
  REF=issue-9 XENV="FAKE_CONFIG_NONE=1" t "no-config: issue-9 passes" 0 tp.md "$MERGE"
  REF=x/issue-9 XENV="FAKE_CONFIG_NONE=1" t "no-config: x/issue-9 passes" 0 tp.md "$MERGE"
  expect_eq "no-config: both configs are read (3 reads in all)" "$(reads)" 3
fi

if sect prefix-set; then
  MP="BLOCKED by merge-path gate"
  mkb tp.md 'a change'
  printf '{"branchPrefix":"feat/"}\n' > "$T/tp-feat.json"
  FEAT="FAKE_CONFIG=$T/tp-feat.json"; MERGE="gh pr merge 5 -R o/r --merge"
  REF=feat/issue-9 XENV="$FEAT FAKE_CONFIG_NOT_ON_BASE=1" t "prefix-set: a config on the default branch only still links" 2 tp.md "$MERGE" "$MP"
  expect_eq "prefix-set: default branch fallback: 3 reads" "$(reads)" 3
  printf '{"branchPrefix":"x/"}\n' > "$T/tp-x.json"
  REF=x/issue-9 XENV="FAKE_CONFIG=$T/tp-x.json FAKE_CONFIG_NOT_ON_BASE=1" t "prefix-set: a config on the default branch only: x/issue-9 links" 2 tp.md "$MERGE" "$MP"
  REF=x/issue-9 XENV="FAKE_CONFIG_BASE=$T/tp-x.json FAKE_CONFIG=$T/tp-feat.json" t "prefix-set: config on both refs: the base prefix links" 2 tp.md "$MERGE" "$MP"
  REF=feat/issue-9 XENV="FAKE_CONFIG_BASE=$T/tp-x.json FAKE_CONFIG=$T/tp-feat.json" t "prefix-set: config on both refs: the default prefix links" 2 tp.md "$MERGE" "$MP"
  REF=other/issue-9 XENV="FAKE_CONFIG_BASE=$T/tp-x.json FAKE_CONFIG=$T/tp-feat.json" t "prefix-set: config on both refs: another prefix passes" 0 tp.md "$MERGE"
  REF=x/issue-9 XENV="FAKE_CONFIG_BASE=$T/tp-x.json FAKE_CONFIG_NO_DEFAULT=1" t "prefix-set: config only on the base: x/issue-9 links" 2 tp.md "$MERGE" "$MP"
  REF=features/issue-9 XENV="FAKE_CONFIG_BASE=$T/tp-x.json FAKE_CONFIG_NO_DEFAULT=1" t "prefix-set: config only on the base: features/issue-9 still links" 2 tp.md "$MERGE" "$MP"
fi


if [ -n "$SEL" ] && [ "$RAN" -eq 0 ]; then echo "FAIL: no section named '$SEL'"; FAIL=$((FAIL+1)); fi
echo "[test-block-merge-linked] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
