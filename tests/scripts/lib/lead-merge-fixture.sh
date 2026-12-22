#!/usr/bin/env bash
# fixture shared by the lead-merge tests (sourced, never executed): the fake gh and claude on $BASE/bin, setup/run/review_at/head_of/main_commit.
# Needs $ROOT and $BASE. Split from lead-merge-gate-cases.sh (#731) so tests/scripts/test-lead-merge-install.sh runs a real lead-merge without the gate cases.
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
SCRIPT="$ROOT/scripts/lead-merge.sh"
RUN_FLAGS=""
mkdir -p "$BASE/bin"
cat > "$BASE/bin/gh" <<'FAKE'
#!/usr/bin/env bash
if [ "$1 $2 $3" = "pr checks --help" ]; then
  [ "${FAKE_HAS_REQUIRED:-1}" -eq 1 ] && echo "      --required   Only show checks that are required"
  exit 0
fi
echo "gh $*" >> "$FAKE_LOG"
case "$1 $2" in
  "pr view")
    case "$*" in
      *headRefOid*)
        stale="$(cat "$FAKE_LOG.stale" 2>/dev/null || echo "${FAKE_STALE:-0}")"
        if [ "$stale" -gt 0 ]; then
          echo $((stale - 1)) > "$FAKE_LOG.stale"
          echo '{"headRefOid":"0000000","statusCheckRollup":[]}'
        else
          roll="${FAKE_ROLLUP:-}"; [ -n "$roll" ] || roll='[{"name":"ci"}]' # FAKE_ROLLUP: the statusCheckRollup of the head (#821)
          echo "{\"headRefOid\":\"$(git --git-dir="$FAKE_REMOTE" rev-parse "$FAKE_BRANCH")\",\"statusCheckRollup\":$roll}"
        fi ;;
      *headRefName*) echo "$FAKE_BRANCH" ;;
      *) cat "$FAKE_BODY" ;;
    esac ;;
  "pr ready") # scripts/ready-replay.sh (#822): FAKE_READY_RC fails it, FAKE_READY_NOOP succeeds and leaves the draft; `--undo` (#831) drafts again
    [ "${FAKE_READY_RC:-0}" -eq 0 ] || { echo "gh: HTTP 502" >&2; exit "$FAKE_READY_RC"; }
    if [ -z "${FAKE_READY_NOOP:-}" ]; then
      case "$*" in
        *--undo*) rm -f "$FAKE_LOG.ready"; : > "$FAKE_LOG.undone" ;;
        *) rm -f "$FAKE_LOG.undone"; : > "$FAKE_LOG.ready" ;;
      esac
    fi ;;
  "pr edit") all="$*"; cp "${all##*--body-file }" "$FAKE_BODY" && cp "$FAKE_BODY" "$FAKE_LOG.patch" ;; # the body write of pr-write.sh (#831)
  "issue view") echo '{"comments":[]}' ;; # pr-write.sh op frozen-list (#831): the post is then served back as the issue's comments
  "issue comment") all="$*"; jq -n --rawfile b "${all##*--body-file }" '[{author_association: "OWNER", body: $b}]' > "$FAKE_ISSUES/$3.comments" ;;
  "pr update-branch") echo "fake gh: update-branch must not be called" >&2; exit 98 ;;
  "pr checks")
    if [ -f "$FAKE_LOG.append" ]; then # a line a person adds to the block while CI runs (#756), once
      awk -v line="$(cat "$FAKE_LOG.append")" '$0 == "<!-- acceptance:end -->" { print line } { print }' "$FAKE_BODY" > "$FAKE_BODY.tmp" \
        && mv "$FAKE_BODY.tmp" "$FAKE_BODY" && rm -f "$FAKE_LOG.append"
    fi
    case "$*" in
      *--json*) # no-required-checks mode (#156): the head's checks as JSON; FAKE_PENDING polls report a pending check first
        pend="$(cat "$FAKE_LOG.pending" 2>/dev/null || echo "${FAKE_PENDING:-0}")"
        if [ "$pend" -gt 0 ]; then
          echo $((pend - 1)) > "$FAKE_LOG.pending"
          echo '[{"name":"ci","bucket":"pending"}]'
        else
          json="${FAKE_CHECKS_JSON:-}"; [ -n "$json" ] || json='[{"name":"ci","bucket":"pass"}]' # a `}` inside ${..:-..} ends it early
          echo "$json"
        fi
        exit 0 ;;
    esac
    case "$* ${FAKE_PROTECTION:-classic}" in
      *--required*none404|*--required*none403) # a base without required checks never reports one (#156)
        echo "no required checks reported on the 'feat/x' branch"; exit 1 ;;
    esac
    case "$*" in # FAKE_REQUIRED_ROW: the rows the required-checks registration poll prints (#821), `\t` and `\n` escapes
      *--watch*) ;;
      *--required*) [ -z "${FAKE_REQUIRED_ROW:-}" ] || { printf '%b\n' "$FAKE_REQUIRED_ROW"; exit 0; } ;;
    esac
    noreq="$(cat "$FAKE_LOG.noreq" 2>/dev/null || echo "${FAKE_NOREQ:-0}")"
    if [ "$noreq" -gt 0 ]; then
      echo $((noreq - 1)) > "$FAKE_LOG.noreq"
      echo "no required checks reported on the 'feat/x' branch"; exit 1
    fi
    case "$*" in # a read of the required checks lists `ci`; FAKE_LATE_NAME is listed only after FAKE_LATE_AFTER reads (a check behind needs:)
      *--watch*) ;;
      *--required*)
        printf 'ci\tpass\t1s\tu\n'
        late="$(cat "$FAKE_LOG.late" 2>/dev/null || echo "${FAKE_LATE_AFTER:-0}")"
        if [ "$late" -gt 0 ]; then echo $((late - 1)) > "$FAKE_LOG.late"
        elif [ -n "${FAKE_LATE_NAME:-}" ]; then printf '%s\tpass\t1s\tu\n' "$FAKE_LATE_NAME"; fi ;;
    esac
    [ "${FAKE_CHECKS_RC:-0}" -eq 0 ] || exit "$FAKE_CHECKS_RC" ;;
  "pr merge") [ -z "${FAKE_DIRTY_FILE:-}" ] || : > "$FAKE_DIRTY_FILE"; [ "${FAKE_MERGE_RC:-0}" -eq 0 ] || exit "$FAKE_MERGE_RC" ;; # FAKE_DIRTY_FILE: a file left untracked by the merge (#168)
  "api user") # the account of the replay record (#821): `gh api user --jq .login`; FAKE_LOGIN=unreadable errors
    [ "${FAKE_LOGIN:-lead}" != unreadable ] || { echo "gh: HTTP 502" >&2; exit 1; }
    echo "${FAKE_LOGIN:-lead}" ;;
  "api repos/o/r/branches/"*) # protection probe (#156); FAKE_PROTECTION = classic (default) | none404 | ruleset | none403 | error | ratelimit | replayonly | rulesetreplay | rulespaged (#962: classic = none, the rules on two pages)
    case "$2" in */protection*) ;; *) # the branch read of the no-CI gate (#771), `--jq .protected`: FAKE_BRANCH_READ = true | false | 403 | 404 | 500 | empty; default follows FAKE_PROTECTION (a protection or a ruleset = true)
      case "${2#repos/o/r/branches/}" in */*) # #962: a base name that still holds a slash is another path (only the encoded name is the branch)
        echo '{"message":"Not Found","status":"404"}'; echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;; esac
      br="${FAKE_BRANCH_READ:-}"
      if [ -z "$br" ]; then case "${FAKE_PROTECTION:-classic}" in classic|classic2|replayonly|ruleset|rulesetreplay|rulespaged) br=true ;; *) br=false ;; esac; fi
      case "$br" in
        true|false) echo "$br"; exit 0 ;;
        empty) exit 0 ;;
        404) echo '{"message":"Branch not found","status":"404"}'; echo "gh: Branch not found (HTTP 404)" >&2; exit 1 ;;
        *) echo "gh: HTTP $br" >&2; exit 1 ;;
      esac ;; esac
    case "${FAKE_CLASSIC:-}" in # #962: the classic protection read answers something other than `Branch not protected`: notfound | forbidden | odd | garbage
      notfound) echo '{"message":"Not Found","documentation_url":"https://docs.github.com/rest","status":"404"}'; echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
      forbidden) echo "gh: Resource not accessible by personal access token (HTTP 403)" >&2; exit 1 ;;
      notenabled) echo '{"message":"Required status checks not enabled","status":"404"}'; echo "gh: Required status checks not enabled (HTTP 404)" >&2; exit 1 ;;
      odd) echo '{"message":"Something else","status":"404"}'; echo "gh: Something else (HTTP 404)" >&2; exit 1 ;;
      garbage) echo "<html>not json</html> (HTTP 404)" >&2; exit 1 ;;
    esac
    case "${FAKE_PROTECTION:-classic}" in
      classic) echo '{"strict":true,"contexts":["ci"],"checks":[{"context":"ci","app_id":null}]}' ;;
      classic2) echo '{"strict":true,"contexts":["ci","guards"],"checks":[{"context":"ci","app_id":null},{"context":"guards","app_id":null}]}' ;;
      replayonly) echo '{"strict":true,"contexts":["lgtmgate/proof-replay"],"checks":[{"context":"lgtmgate/proof-replay","app_id":null}]}' ;;
      none403) echo '{"message":"Upgrade to GitHub Pro or make this repository public to enable this feature.","status":"403"}'
               echo "gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)" >&2; exit 1 ;;
      error) echo "gh: Internal Server Error (HTTP 500)" >&2; exit 1 ;;
      ratelimit) echo "gh: API rate limit exceeded for user ID 1. (HTTP 403)" >&2; exit 1 ;;
      *) echo '{"message":"Branch not protected","status":"404"}'; echo "gh: Branch not protected (HTTP 404)" >&2; exit 1 ;;
    esac ;;
  "api repos/o/r/commits/"*"/check-runs"*|"api repos/o/r/commits/"*"/status"*) # no-CI proof reads (#771): FAKE_REVIEWED_CI for FAKE_REVIEWED_SHA, FAKE_HEAD_CI for any other sha = none (default) | run | status | replay | error | truncated
    csha="${2#repos/o/r/commits/}"; csha="${csha%%/*}"
    if [ "$csha" = "${FAKE_PRHEAD_SHA:-x}" ]; then ci="${FAKE_PRHEAD_CI:-none}" # the head of the PR before the script push (#771)
    elif [ "$csha" = "${FAKE_REVIEWED_SHA:-x}" ]; then ci="${FAKE_REVIEWED_CI:-none}" # the reviewed head, when the pushed sha differs (#771)
    else ci="${FAKE_HEAD_CI:-none}"; fi
    case "$ci:$2" in # error: both reads fail; runs-error / status-error: one read alone fails
      error:*|runs-error:*/check-runs*|status-error:*/status*) echo "gh: Internal Server Error (HTTP 500)" >&2; exit 1 ;;
    esac
    [ "$ci" != runs-error ] || ci=none; [ "$ci" != status-error ] || ci=none
    case "$2" in
      */check-runs*) # the lib asks `--jq .total_count`: answer the count
        if [ "$ci" = run ]; then n=11; else n=0; fi
        case "$*" in *--jq*) echo "$n" ;; *) echo "{\"total_count\":$n,\"check_runs\":[]}" ;; esac ;;
      *)
        case "$ci" in
          status) echo '{"state":"success","statuses":[{"context":"ci/external","state":"success"}],"total_count":1}' ;;
          replay) echo '{"state":"success","statuses":[{"context":"lgtmgate/proof-replay","state":"success"}],"total_count":1}' ;;
          truncated) echo '{"state":"success","statuses":[{"context":"lgtmgate/proof-replay","state":"success"}],"total_count":3}' ;;
          *) echo '{"state":"pending","statuses":[],"total_count":0}' ;;
        esac ;;
    esac ;;
  "api repos/o/r/rules/"*) # ruleset probe (#156): payload shape observed on a ruleset-protected branch
    case "${FAKE_RULES:-}" in # #962: the rules answer under a classic read that is not readable: empty | unreadable | nocheck | check
      empty) echo '[]'; exit 0 ;;
      emptytext) exit 0 ;; # gh exits 0 and prints nothing (zero pages)
      halfread) echo '[{"type":"deletion"}]'; echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;; # page 1, then a failure
      unreadable) echo "gh: Resource not accessible by personal access token (HTTP 403)" >&2; exit 1 ;;
      nocheck) FAKE_PROTECTION=rulesetnoci ;;
      check) FAKE_PROTECTION=ruleset ;;
    esac
    case "${FAKE_PROTECTION:-classic}" in
      rulespaged) # #962: page 1 holds a deletion rule, page 2 the required checks; `--paginate` prints the arrays one after the other
        echo '[{"type":"deletion","ruleset_source_type":"Repository","ruleset_source":"o/r","ruleset_id":1}]'
        case "$*" in *--paginate*) echo '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"ci"},{"context":"guards"}]},"ruleset_source_type":"Repository","ruleset_source":"o/r","ruleset_id":1}]' ;; esac ;;
      ruleset) echo '[{"type":"deletion","ruleset_source_type":"Repository","ruleset_source":"o/r","ruleset_id":1},{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true,"do_not_enforce_on_create":false,"required_status_checks":[{"context":"ci"}]},"ruleset_source_type":"Repository","ruleset_source":"o/r","ruleset_id":1}]' ;;
      rulesetnoci) echo '[{"type":"deletion","ruleset_source_type":"Repository","ruleset_source":"o/r","ruleset_id":1},{"type":"non_fast_forward","ruleset_source_type":"Repository","ruleset_source":"o/r","ruleset_id":1},{"type":"pull_request","parameters":{"required_approving_review_count":0},"ruleset_source_type":"Repository","ruleset_source":"o/r","ruleset_id":1}]' ;;
      none403) echo "gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)" >&2; exit 1 ;;
      rulesetreplay) echo '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"lgtmgate/proof-replay"}]}}]' ;;
      *) echo '[]' ;;
    esac ;;
  "api repos/"*"/pulls?state=all"*) echo "${FAKE_PR_STATE:-MERGED}" ;; # post-merge cleanup lookup (#168): the PR state word of the branch
  "api repos/"*"/pulls?state=open"*) # the pull request of a branch (#831, pr-write.sh redraft); FAKE_OPEN_PRS = none | unreadable
    case "${FAKE_OPEN_PRS:-one}" in
      unreadable) echo "gh: HTTP 502" >&2; exit 1 ;;
      none) ;;
      *) draft=false; [ -z "${FAKE_DRAFT:-}" ] || draft=true
         [ ! -e "$FAKE_LOG.undone" ] || draft=true; [ ! -e "$FAKE_LOG.ready" ] || draft=false
         printf '[{"number":7,"draft":%s}]' "$draft" | jq -r "${!#}" ;;
    esac ;;
  "api repos/o/r") # the default branch of the repository (#756), or its HTTPS URL (#885)
    case "$*" in
      *clone_url*) echo "${FAKE_CLONE_URL:-}" ;;
      *) echo "${FAKE_DEFAULT:-main}" ;;
    esac ;;
  "api repos/o/r/pulls/7/commits") # the commits of a dependency update (#787): $FAKE_ISSUES/commits.tsv, already projected like the real --jq (sha, author login, parents, verified, committer login)
    cat "$FAKE_ISSUES/commits.tsv" 2>/dev/null || exit 1 ;;
  "api repos/o/r/pulls/7")
    case "$*" in
      *user.login*) printf '%s\t%s\n' "${FAKE_AUTHOR:-dev}" "${FAKE_AUTHOR_TYPE:-User}" ;; # the author of the pull request (#787)
      *base.ref*) echo "${FAKE_BASE:-main}" ;; # the base branch of the pull request (#756)
      *head.ref*) echo "${FAKE_BRANCH:-feat/x}" ;; # the head branch (#755 list gate)
      *head.sha*) echo "${FAKE_HEAD_SHA:-$(git --git-dir="$FAKE_REMOTE" rev-parse "$FAKE_BRANCH")}" ;; # the real remote head; FAKE_HEAD_SHA = a lagging REST read (#157)
      *"--jq .state"*) echo "${FAKE_OPEN_STATE:-open}" ;; # the state and draft flag of the ready replay (#822)
      *"--jq .draft"*) # false unless a case asks for a draft (FAKE_DRAFT, FAKE_READY_NOOP) or ran `pr ready --undo` (#831)
        [ "${FAKE_DRAFT:-}" != unreadable ] || { echo "gh: HTTP 502" >&2; exit 1; }
        draft=false; [ -z "${FAKE_DRAFT:-}${FAKE_READY_NOOP:-}" ] || draft=true
        [ ! -e "$FAKE_LOG.undone" ] || draft=true; [ ! -e "$FAKE_LOG.ready" ] || draft=false
        echo "$draft" ;;
      *merged_at*) [ "${FAKE_MERGED:-true}" = true ] && echo "2026-10-01T00:00:00Z" || echo null ;;
      *) echo "${FAKE_MERGED:-true}" ;;
    esac ;;
  "api repos/o/r/issues/"*)
    case "$2" in
      */sub_issues) # the parent-close gate (#656): <n>.children = the sub-issues payload, filtered by the --jq expression (last argument)
        pnum="$(printf '%s' "$2" | sed -E 's#^repos/o/r/issues/0*([0-9]+)/.*#\1#')"
        [ -e "$FAKE_ISSUES/$pnum.children.fail" ] && { echo "gh: HTTP 502" >&2; exit 1; }
        [ -e "$FAKE_ISSUES/$pnum.children.404" ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
        if [ -f "$FAKE_ISSUES/$pnum.children" ]; then jq -r "${!#}" "$FAKE_ISSUES/$pnum.children"; fi
        exit 0 ;;
    esac
    inum="$(printf '%s' "${2##*/}" | sed -E 's/^0+([0-9])/\1/')" # the real API serves issue 30 for /issues/030
    [ -e "$FAKE_ISSUES/$inum.fail" ] && { echo "gh: HTTP 502" >&2; exit 1; } # <n>.fail: the REST read of issue <n> errors (#174)
    case "$*" in
      *comments*) # the review verdicts (#157); #755: an issue with its own file $FAKE_ISSUES/<n>.comments (its frozen list), else the same comments
        cnum="$(printf '%s' "$2" | sed -E 's#^repos/o/r/issues/0*([0-9]+)/.*#\1#')"
        if [ -e "$FAKE_ISSUES/$cnum.404" ]; then # <n>.404: no issue <n> (the observed answer: body on stdout, status on stderr)
          echo '{"message":"Not Found","documentation_url":"https://docs.github.com/rest/issues/comments#list-issue-comments","status":"404"}'
          echo "gh: Not Found (HTTP 404)" >&2; exit 1
        fi
        [ -e "$FAKE_ISSUES/$cnum.comments.fail" ] && { echo "gh: HTTP 502" >&2; exit 1; } # <n>.comments.fail: the comments read of <n> errors
        served="$FAKE_ISSUES/$cnum.comments"; [ -f "$served" ] || served="${FAKE_COMMENTS:-}"
        case "$*" in
          *@json*) [ ! -f "$served" ] || jq -r "${!#}" "$served" ;; # templates/frozen-list.cjs reads one body per line (#831)
          *) cat "$served" 2>/dev/null || echo '[]' ;;
        esac ;;
      *labels*) n="$inum"; cat "$FAKE_ISSUES/$n.labels" 2>/dev/null || echo "closed" ;; # declared-exception lookup (#122)
      *) n="$inum"; cat "$FAKE_ISSUES/$n" 2>/dev/null || echo open ;;
    esac ;;
  "api -X") case "$*" in
      *"PATCH repos/o/r/pulls/7"*) # the proof replay (#756): record the PATCH, update the served body
        [ -z "${FAKE_PATCH_FAIL:-}" ] || { echo "gh: HTTP 403" >&2; exit 1; }
        all="$*"; f="${all##*body=@}"; cp "$f" "$FAKE_BODY" && cp "$f" "$FAKE_LOG.patch" ;;
      *"POST repos/o/r/issues/7/comments"*) # the replay comment (#756): every posted body is kept
        [ -z "${FAKE_COMMENT_FAIL:-}" ] || { echo "gh: HTTP 403" >&2; exit 1; }
        all="$*"; f="${all##*body=@}"; cat "$f" >> "$FAKE_LOG.comment"
        [ -z "${FAKE_BASE_MOVES:-}" ] || git --git-dir="$FAKE_REMOTE" update-ref refs/heads/main "$FAKE_BASE_MOVES" ;; # a merge lands on the base during the replay
      *"POST repos/o/r/statuses/"*) # the commit status (#822), the call is in the log; FAKE_STATUS_FAIL errors
        [ -z "${FAKE_STATUS_FAIL:-}" ] || { echo "gh: HTTP 403" >&2; exit 1; } ;;
      *"issues/"*) ;; *) echo "fake gh: unexpected: $*" >&2; exit 99 ;; esac ;;
  *) echo "fake gh: unexpected: $*" >&2; exit 99 ;;
esac
exit 0
FAKE
chmod +x "$BASE/bin/gh"
# fake claude (#731): lead-merge now updates the local install after a bump, so no run may reach the real CLI. `plugin list --json` prints
# $FAKE_CLAUDE_LIST (default: no install), `plugin update ...` is logged to $FAKE_CLAUDE_LOG and exits $FAKE_UPDATE_RC (default 0).
cat > "$BASE/bin/claude" <<'FAKE'
#!/usr/bin/env bash
[ -z "${FAKE_CLAUDE_LOG:-}" ] || echo "$PWD :: $*" >> "$FAKE_CLAUDE_LOG"
case "$*" in
  "plugin list --json") if [ -n "${FAKE_CLAUDE_LIST:-}" ]; then cat "$FAKE_CLAUDE_LIST"; else echo '[]'; fi ;;
  "plugin update "*) exit "${FAKE_UPDATE_RC:-0}" ;;
  *) echo "fake claude: unexpected: $*" >&2; exit 99 ;;
esac
FAKE
chmod +x "$BASE/bin/claude"

# fixture: bare origin + working clone on feat/x one commit ahead of main
setup() {
  local d="$BASE/$1"
  mkdir -p "$d"
  git init -q --bare -b main "$d/origin.git"
  git clone -q "$d/origin.git" "$d/work" 2>/dev/null
  ( cd "$d/work" && git config user.email t@t && git config user.name t \
    && mkdir -p .claude-plugin workflows \
    && printf '{\n  "name": "lgtmgate",\n  "version": "0.8.80",\n  "x": 1\n}\n' > .claude-plugin/plugin.json \
    && printf "const BUILD = { plugin: 'lgtmgate', version: '0.8.80', cutFrom: 'abc1234' }\n" > workflows/deliver-pipeline.js \
    && git add -A && git commit -qm init && git push -q origin HEAD:main \
    && git checkout -q -b "${LM_BRANCH:-feat/x}" && echo change > f.txt && git add -A && git commit -qm feat \
    && git push -q origin "${LM_BRANCH:-feat/x}" ) >/dev/null 2>&1
  echo "$d"
}

review_at() { # <dir> <sha>: $d/comments.json = one multi-line verdict whose marker carries <sha> (pages concatenated like gh --paginate)
  printf '[{"id":1,"created_at":"2026-01-01T00:00:00Z","author_association":"OWNER","body":"<!-- pipeline-review-round pr=7 sha=%s -->\\nLGTM\\nevery box proven"}]\n' "$2" > "$1/comments.json"
}
head_of() { git --git-dir="$1/origin.git" rev-parse "${LM_BRANCH:-feat/x}"; }
run() { # <dir> <body-file> [checks-rc]; serves a review on the CURRENT head unless $d/comments.keep pins the fixture (#157)
  local d="$1"
  [ -e "$d/comments.keep" ] || review_at "$d" "$(head_of "$d")"
  : > "$d/log"; : > "$d/pushes"; rm -f "$d/log.stale" "$d/log.patch" "$d/log.comment" "$d/log.noreq" "$d/log.late" "$d/log.pending" "$d/log.ready" "$d/log.undone"; mkdir -p "$d/issues"
  cp "$2" "$d/body.md" # the served body is a copy: a PATCH rewrites it, never the case's own file
  [ -n "${FAKE_STALE:-}" ] && echo "$FAKE_STALE" > "$d/log.stale"
  printf '#!/bin/sh\necho "$1" >> "%s/pushes"\n' "$d" > "$d/origin.git/hooks/update"; chmod +x "$d/origin.git/hooks/update"
  # env -u SANDBOX_RUNTIME (#756): the fixture runs the replay even when the suite itself runs inside a harness sandbox
  ( cd "${RUN_CWD:-$d/work}" && PATH="$BASE/bin:$PATH" FAKE_LOG="$d/log" FAKE_BODY="$d/body.md" FAKE_BRANCH="${LM_BRANCH:-feat/x}" \
      FAKE_REMOTE="$d/origin.git" FAKE_CHECKS_RC="${3:-0}" FAKE_ISSUES="$d/issues" FAKE_COMMENTS="$d/comments.json" LEAD_MERGE_POLL_SLEEP=0 env -u SANDBOX_RUNTIME ${RUN_ENV:-} bash "$SCRIPT" 7 -R o/r $RUN_FLAGS ) > "$d/out" 2>&1
}
# push a commit to origin/main from a second clone: main_commit <dir> <bump 0|1> <file> <content>
main_commit() {
  local d="$1" bump="$2"
  [ -d "$d/other" ] || git clone -q "$d/origin.git" "$d/other" 2>/dev/null
  ( cd "$d/other" && git config user.email t@t && git config user.name t && git checkout -q main \
    && if [ "$bump" = 1 ]; then
         sed -i.bak 's/"version": "0.8.80"/"version": "0.8.81"/' .claude-plugin/plugin.json
         sed -i.bak "s/version: '0.8.80'/version: '0.8.81'/" workflows/deliver-pipeline.js; rm -f ./*.bak .claude-plugin/*.bak workflows/*.bak
       fi \
    && printf '%s\n' "$4" > "$3" && git add -A && git commit -qm "main: $3" && git push -q origin main ) >/dev/null 2>&1
}

# body files shared by the parts of tests/scripts/test-lead-merge.sh (each part can run alone, so none may rely on another part to write them)
printf 'Closes #1\n<!-- acceptance:start -->\n- [x] a\n- [ ] b\n<!-- acceptance:end -->\n' > "$BASE/open.md"
printf 'Closes #1\n- [x] a\n' > "$BASE/nomark.md"
printf 'Closes #1\n<!-- acceptance:start -->\n- [x] a\n- [x] b\n<!-- acceptance:end -->\n- [ ] outside\n' > "$BASE/good.md"
printf 'Closes #5\nfixes: #6, Resolved #8 and closes #5 again; Refs #9; Fixes o/other#77\n<!-- acceptance:start -->\n- [x] a\n<!-- acceptance:end -->\n' > "$BASE/close.md"
# the acceptance lib path the gate cases source (the acceptance lib sets it too, ACC_LIB_UNDER_TEST aside)
ACC_LIB="${ACC_LIB:-$ROOT/scripts/lib/acceptance-check.sh}"
