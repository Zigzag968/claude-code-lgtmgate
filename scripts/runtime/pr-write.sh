#!/usr/bin/env bash
# pr-write.sh — the review-phase PR/issue/project WRITES of the engine, as ONE script (E2.6a, #85).
#
# Run through probe-run.cjs (--parser pr-write, --no-reuse: a write is never replayed from a stored
# record): the script EXECUTES the read and the write, an LLM only copies the PROBE line, a hook attests
# it. Every op READS FIRST and writes nothing when the read failed (no blind write, no duplicate write).
# Always exits 0 and prints exactly ONE compact JSON line on stdout (nothing else on stdout, stderr
# never printed):
#   {"op":"<op>","result":"written|skipped|failed","reason":<string|null>,"bytes":<int|null>[,"detail":"<class>"]}
# `detail` (#239) only rides a `failed/read-failed` whose `gh` stderr was readable: the CAUSE as one word of a closed set
# (tls|auth|rate-limit|not-found|other, scripts/runtime/gh-read-class.sh). The stderr of every READ goes to a file under
# .pipeline/, is classified, and only the class leaves the script, never the text (it can hold URLs and tokens). A silent
# failure (empty stderr) and every other line keep the shape above, with no `detail` key.
# The PR body never transits a model reply: it moves through files under .pipeline/ only (#87).
#
# Usage:
#   bash pr-write.sh <op> [--worktree DIR] [--repo OWNER/REPO] <op args>
#
# Ops:
#   issue-comment --number N --marker M --body B
#       read the issue's comments; one starting with M -> skipped/marker-present; else gh issue comment.
#   frozen-list --number N --version K --digest D --branch B [--fixture-dir F]
#       (#798) publish one version of the frozen acceptance list. No list body on the command line: templates/frozen-list.cjs
#       renders it to .pipeline/frozen-list-N-vK.md (else failed/render-failed), reading doubled `\uXXXX` escapes of the items
#       file as their characters when only that gives D (#881); its digest must equal D (64 lowercase hex, the
#       engine's) else failed/digest-mismatch, nothing written; posted as issue-comment does (version marker, same skip); the
#       published comment is then read back by digest, after a skipped/marker-present too: failed/readback-mismatch or
#       failed/read-failed, else the line of the post. --fixture-dir F (#809): the renderer appends the engine's fixture box of F.
#       (#831) after the digest check and before the post, the `redraft` op runs on --branch; its failure -> failed/redraft-failed,
#       nothing posted.
#   redraft --branch B
#       (#831) the open pull request of the branch (REST) goes back to draft (`gh pr ready --undo`, read back) and its id boxes
#       other than human gates are unticked through body-splice (mode untick: same stale-read check and restore guard, pii-guard
#       on the new body). No open pull request -> skipped/no-pr; a draft with nothing ticked -> skipped/unchanged; a body with
#       no acceptance markers is not a failure.
#   pr-comment --pr N --marker M --body B
#       same, on the PR.
#   minimize --id ID
#       read isMinimized; true -> skipped/already-minimized; else the minimizeComment mutation (OUTDATED).
#   status --issue N --project-number P --project-id ID --field-id F --option-id O
#       read the issue's project item and its current single-select option; not on the project ->
#       skipped/not-on-project (never an edit with an empty id); option already set -> skipped/already-set;
#       else gh project item-edit.
#   body-splice --pr N --mode decision-log|acceptance --text T|--text-b64 B [--expect-digest D]
#       read the body, splice (scripts/runtime/pr-body-splice.cjs), unchanged -> skipped/unchanged; acceptance
#       markers absent -> failed/no-markers (never appends); write; re-read; guard (>= 90 % of the pre
#       length, or of the spliced length in acceptance mode where a new list may be shorter (#808), and both
#       acceptance markers) else restore the pre body -> failed/guard-failed-restored.
#       --text-b64 B (#212): the same text as ONE base64 token (UTF-8 bytes, decoded with node), so a long multi-line
#       block travels on a command line without a newline, quote or backtick for a copier to reflow. Wins over --text.
#       Acceptance mode with no text (#1024): --number N --digest D [--fixture-dir F]: the block is rendered from the latest
#       published list of issue N (templates/frozen-list.cjs block) and written only if its sha256 is D, else
#       failed/digest-mismatch; no published list or an unreadable one -> failed/render-failed. No list text on the command line.
#       --expect-digest D (optional): the body digest (12 hex, as pr-state.sh) the caller last saw; a different
#       first read -> failed/stale-read. The body is also re-read right before the edit: changed since the
#       first read -> failed/stale-read, no edit (#151).
#   run-state --issue N --status S
#       (#502) write the per-run state file <main checkout>/.pipeline/issue-N.json, {issue,status,lastTouchedAt}, that the Stop
#       watchdog and the SessionStart stub read. S is lowercase letters and hyphens. The main checkout is the parent of the git
#       common dir; when that is not writable (a worktree session's sandbox, #663) the file goes to the worktree's own .pipeline,
#       which is what a session started there scans; outside git it is the directory itself. Atomic: temp file then mv.
#       (#840) optional --native-status in-progress [--stop-label clear|needs-decision|run-failed]: after the file write, the issue's
#       native status "In progress" and one stop label, REST only, read before write (see native_status_op). A closed issue ->
#       skipped/issue-closed, nothing written; a status already "In review" or "In progress" is never rewritten; a stop label
#       replaces the other one (clear removes both). The file is always written first, so a failed native read never suppresses it.
#       The printed line is the first failed of (file, native), else the file line. Any other flag value -> failed/bad-args.
#   phase --issue N --status S --project-number P --project-id ID --field-id F --option-id O
#       (#614) one phase transition in ONE call: the `status` write (the project args) then the `run-state` write (--status S is the
#       run-state value). Both always run, results independent (a failed status read never suppresses the local run-state file).
#       Prints ONE line, op `phase`: the first failed of (status, run-state), else the status line (skipped/written).
#   issue-body --number N --text T|--text-b64 B
#       (#900) write the acceptance list lines T between `<!-- acceptance:start -->` and `<!-- acceptance:end -->` of the ISSUE body
#       (REST only): the block is replaced, or appended when the body has no marker; the rest of the body is kept byte for byte.
#       A closed issue -> skipped/issue-closed; same body -> skipped/unchanged; unbalanced markers -> failed/no-markers; same
#       stale-read recheck and read-back (restore) as body-splice. It sets no label and no status.
#   comment ops: on a thread of >= 100 comments the marker lookup re-reads ALL comments through REST.
# pii-guard (#167): issue-comment, frozen-list, pr-comment and body-splice (decision-log|acceptance) pipe their text to pii-guard.sh; a match of a
#   pattern of the repository's .pii-patterns file -> failed/pii-refused:<name>, nothing read from or written to GitHub. No file = no effect.
# reasons on failed: redraft-failed, bad-args,read-failed, write-failed, splice-failed, no-markers, stale-read, guard-failed-restored, render-failed, digest-mismatch, readback-mismatch, pii-refused:<name>.
# Requires jq, gh and node (body-splice). bash 3.2 compatible. Never uses rm (the stderr file is overwritten each call).

OP="${1:-}"
[ $# -ge 1 ] && shift

WORKTREE=""; REPO=""; PR=""; NUMBER=""; MARKER=""; BODY=""; VERSION=""; DIGEST=""; BRANCH=""; ID=""; ISSUE=""; PROJECT_NUMBER=""; PID=""; FID=""; OID=""; MODE=""; TEXT=""; TEXT_B64=""; EXPECT=""; RSTATUS=""; FIXTURE_DIR=""; NATIVE=""; STOPLABEL=""
while [ $# -gt 0 ]; do
  case "$1" in
    --worktree) WORKTREE="${2:-}" ;;
    --repo) REPO="${2:-}" ;;
    --pr) PR="${2:-}" ;;
    --number) NUMBER="${2:-}" ;;
    --marker) MARKER="${2:-}" ;;
    --body) BODY="${2:-}" ;;
    --version) VERSION="${2:-}" ;;
    --digest) DIGEST="${2:-}" ;;
    --branch) BRANCH="${2:-}" ;;
    --fixture-dir) FIXTURE_DIR="${2:-}" ;;
    --id) ID="${2:-}" ;;
    --issue) ISSUE="${2:-}" ;;
    --project-number) PROJECT_NUMBER="${2:-}" ;;
    --project-id) PID="${2:-}" ;;
    --field-id) FID="${2:-}" ;;
    --option-id) OID="${2:-}" ;;
    --mode) MODE="${2:-}" ;;
    --text) TEXT="${2:-}" ;;
    --text-b64) TEXT_B64="${2:-}" ;;
    --status) RSTATUS="${2:-}" ;;
    --expect-digest) EXPECT="${2:-}" ;;
    --native-status) NATIVE="${2:-}" ;;
    --stop-label) STOPLABEL="${2:-}" ;;
    *) ;;
  esac
  [ $# -ge 2 ] && shift 2 || shift
done

SD="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"

# The cause classifier (#239). A missing sibling means "no class", never a broken probe.
if [ -f "$SD/gh-read-class.sh" ]; then . "$SD/gh-read-class.sh"; else gh_read_class() { return 0; }; fi
ERRF=".pipeline/pr-write.err"

# --text-b64 (#212): the UTF-8 decode of the token replaces --text (a token that decodes to nothing leaves TEXT empty: bad-args).
if [ -n "$TEXT_B64" ]; then
  TEXT="$(node -e 'process.stdout.write(Buffer.from(process.argv[1], "base64").toString("utf8"))' "$TEXT_B64" 2>/dev/null)" || TEXT=""
fi

emit() {
  jq -nc --arg op "$OP" --arg r "$1" --arg why "${2:-}" --arg b "${3:-}" --arg d "${4:-}" \
    '{op:$op, result:$r, reason:(if $why == "" then null else $why end), bytes:(if $b == "" then null else ($b | tonumber) end)} + (if $d == "" then {} else {detail:$d} end)'
}

# read_failed: a `gh` READ failed; its stderr (in $ERRF) is classified, only the class is emitted (#239).
read_failed() { emit failed read-failed "" "$(gh_read_class "$(head -c 4000 "$ERRF" 2>/dev/null)")"; }

is_hex64() { [ ${#1} -eq 64 ] && case "$1" in *[!0-9a-f]*) return 1 ;; *) return 0 ;; esac; }
is_num() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }

# pii_check <text>: 0 = clean (or no .pii-patterns), 1 = refused (the result line is already emitted; the pattern NAME only).
pii_check() {
  local out
  [ -f "$SD/pii-guard.sh" ] || return 0
  out="$(printf '%s\n' "$1" | bash "$SD/pii-guard.sh" check 2>/dev/null)" && return 0
  case "$out" in pii-refused:*) emit failed "$out" ;; *) emit failed "pii-refused:unknown" ;; esac
  return 1
}

# comment_op <issue|pr> <number>: shared by issue-comment and pr-comment.
comment_op() {
  local kind="$1" num="$2" view n file total path all
  if ! is_num "$num" || [ -z "$MARKER" ] || [ -z "$BODY" ]; then emit failed bad-args; return; fi
  pii_check "$BODY" || return
  view="$(gh "$kind" view "$num" ${REPO:+-R "$REPO"} --json comments 2>"$ERRF")" || { read_failed; return; }
  # only a comment of an account tied to the repository holds a marker (same set as templates/frozen-list.cjs)
  n="$(printf '%s' "$view" | jq -e --arg m "$MARKER" '.comments | map(select((.authorAssociation | IN("OWNER","MEMBER","COLLABORATOR")) and ((.body // "") | startswith($m)))) | length' 2>/dev/null)" || { emit failed read-failed; return; }
  total="$(printf '%s' "$view" | jq -e '.comments | length' 2>/dev/null)" || { emit failed read-failed; return; }
  if [ "$total" -ge 100 ]; then
    path="repos/{owner}/{repo}/issues/$num/comments"
    [ -n "$REPO" ] && path="repos/$REPO/issues/$num/comments"
    all="$(gh api "$path" --paginate --jq '.[] | select(.author_association | IN("OWNER","MEMBER","COLLABORATOR")) | {body: (.body // "")}' 2>"$ERRF")" || { read_failed; return; }
    n="$(printf '%s\n' "$all" | jq -s --arg m "$MARKER" 'map(select(.body | startswith($m))) | length' 2>/dev/null)" || { emit failed read-failed; return; }
  fi
  if [ "$n" -gt 0 ]; then emit skipped marker-present; return; fi
  mkdir -p .pipeline
  file=".pipeline/pr-write-${kind}-comment-${num}.md"
  printf '%s\n' "$BODY" > "$file" || { emit failed write-failed; return; }
  if gh "$kind" comment "$num" ${REPO:+-R "$REPO"} --body-file "$file" >/dev/null 2>&1; then
    emit written "" "$(wc -c < "$file" | tr -d ' ')"
  else
    emit failed write-failed
  fi
}

# frozen-list (#798): render by script, check against the engine's digest, post once, read back.
frozen_list_op() {
  local fl file out
  fl="$SD/../../templates/frozen-list.cjs"
  if ! is_num "$NUMBER" || ! is_num "$VERSION" || ! is_hex64 "$DIGEST" || [ -z "$BRANCH" ]; then emit failed bad-args; return; fi
  file=".pipeline/frozen-list-$NUMBER-v$VERSION.md"
  node "$fl" render "$NUMBER" "$VERSION" "$file" "$BRANCH" "$REPO" "$FIXTURE_DIR" "$DIGEST" >/dev/null 2>&1 || { emit failed render-failed; return; }
  [ "$(node "$fl" digest "$file" 2>/dev/null)" = "$DIGEST" ] || { emit failed digest-mismatch; return; }
  # #831: the proofs of the pull request were replayed against the list this one replaces
  # only an answer that says the pull request is a draft, or that there is none, lets the list out (#824)
  case "$(redraft_op | jq -r .result 2>/dev/null)" in
    written|skipped) ;;
    *) emit failed redraft-failed; return ;;
  esac
  MARKER="<!-- pipeline-frozen-list:issue-$NUMBER v=$VERSION -->"
  BODY="$(cat "$file")"
  out="$(comment_op issue "$NUMBER")"
  if [ "$(printf '%s' "$out" | jq -r .result 2>/dev/null)" = failed ]; then printf '%s\n' "$out"; return; fi
  case "$(node "$fl" verify "$NUMBER" "$VERSION" "$DIGEST" ${REPO:+"$REPO"} 2>/dev/null)" in
    ok) printf '%s\n' "$out" ;;
    mismatch) emit failed readback-mismatch ;;
    *) emit failed read-failed ;;
  esac
}

# redraft (#831): reads first and writes only what differs, so a second call changes nothing.
redraft_op() {
  local repo_path owner found number draft ready="" spliced
  if [ -z "$BRANCH" ]; then emit failed bad-args; return; fi
  repo_path="repos/{owner}/{repo}"; owner="{owner}"
  if [ -n "$REPO" ]; then repo_path="repos/$REPO"; owner="${REPO%%/*}"; fi
  found="$(gh api "$repo_path/pulls?state=open&head=$owner:$BRANCH" --jq '.[] | "\(.number) \(.draft)"' 2>"$ERRF")" || { read_failed; return; }
  if [ -z "$found" ]; then emit skipped no-pr; return; fi
  found="${found%%$'\n'*}"; number="${found%% *}"; draft="${found#* }"
  is_num "$number" || { emit failed read-failed; return; }
  case "$draft" in
    true) ;;
    false)
      gh pr ready "$number" --undo ${REPO:+-R "$REPO"} >/dev/null 2>&1 || { emit failed write-failed; return; }
      [ "$(gh api "$repo_path/pulls/$number" --jq .draft 2>/dev/null)" = true ] || { emit failed write-failed; return; }
      ready=1 ;;
    *) emit failed read-failed; return ;;
  esac
  PR="$number"; MODE=untick
  spliced="$(body_splice_op)"
  case "$(printf '%s' "$spliced" | jq -r '.result + "/" + (.reason // "")' 2>/dev/null)" in
    skipped/*|failed/no-markers) if [ -n "$ready" ]; then emit written; else emit skipped unchanged; fi ;;
    *) printf '%s\n' "$spliced" ;;
  esac
}

minimize_op() {
  local cur
  if [ -z "$ID" ]; then emit failed bad-args; return; fi
  cur="$(gh api graphql -f query='query($id:ID!){node(id:$id){... on Minimizable{isMinimized}}}' -f id="$ID" --jq '.data.node.isMinimized' 2>"$ERRF")" || { read_failed; return; }
  case "$cur" in
    true) emit skipped already-minimized; return ;;
    false) ;;
    *) emit failed read-failed; return ;;
  esac
  if gh api graphql -f query='mutation($id:ID!){minimizeComment(input:{subjectId:$id,classifier:OUTDATED}){minimizedComment{isMinimized}}}' -f id="$ID" >/dev/null 2>&1; then
    emit written
  else
    emit failed write-failed
  fi
}

# run_state_op (#840): the file write, then the optional native status; the first failed of the two is printed, else the file line.
run_state_op() {
  local f n
  f="$(run_state_file_op)"
  if [ -z "$NATIVE" ] && [ -z "$STOPLABEL" ]; then printf '%s\n' "$f"; return; fi
  n="$(native_status_op)"
  if [ "$(printf '%s' "$f" | jq -r .result 2>/dev/null)" = failed ]; then printf '%s\n' "$f"
  elif [ "$(printf '%s' "$n" | jq -r .result 2>/dev/null)" = failed ]; then printf '%s\n' "$n"
  else printf '%s\n' "$f"; fi
}

# native_status_op (#840): REST only. Read the issue first (a failed read writes nothing), then at most one status PATCH and the
# stop label changes; the answer of a write is never read, the exit code and a read-back of .status.name decide.
native_status_op() {
  local repo_path path json state cur labels lab other did=0 skip=unchanged
  if ! is_num "$ISSUE" || [ "$NATIVE" != in-progress ]; then emit failed bad-args; return; fi
  case "$STOPLABEL" in ''|clear|needs-decision|run-failed) ;; *) emit failed bad-args; return ;; esac
  repo_path="repos/{owner}/{repo}"
  if [ -n "$REPO" ]; then repo_path="repos/$REPO"; fi
  path="$repo_path/issues/$ISSUE"
  json="$(gh api "$path" 2>"$ERRF")" || { read_failed; return; }
  state="$(printf '%s' "$json" | jq -r '.state // ""' 2>/dev/null)" || state=""
  if [ -z "$state" ]; then emit failed read-failed; return; fi
  if [ "$state" != open ]; then emit skipped issue-closed; return; fi
  cur="$(printf '%s' "$json" | jq -r '.status.name // ""' 2>/dev/null)" || cur=""
  labels="$(printf '%s' "$json" | jq -r '.labels[]?.name' 2>/dev/null)" || labels=""
  case "$cur" in
    "In review") skip=in-review ;;
    "In progress") skip=already-set ;;
    *)
      gh api -X PATCH "$path" -f status="In progress" >/dev/null 2>&1 || { emit failed write-failed; return; }
      cur="$(gh api "$path" --jq '.status.name // ""' 2>"$ERRF")" || { read_failed; return; }
      if [ "$cur" != "In progress" ]; then emit failed readback-mismatch; return; fi
      did=1 ;;
  esac
  case "$STOPLABEL" in
    clear)
      for lab in needs-decision run-failed; do
        if printf '%s\n' "$labels" | grep -Fxq "status:$lab"; then
          gh api -X DELETE "$path/labels/status%3A$lab" >/dev/null 2>&1 || { emit failed write-failed; return; }
          did=1
        fi
      done ;;
    needs-decision|run-failed)
      other=run-failed; [ "$STOPLABEL" = run-failed ] && other=needs-decision
      if printf '%s\n' "$labels" | grep -Fxq "status:$other"; then
        gh api -X DELETE "$path/labels/status%3A$other" >/dev/null 2>&1 || { emit failed write-failed; return; }
        did=1
      fi
      if ! printf '%s\n' "$labels" | grep -Fxq "status:$STOPLABEL"; then
        gh api -X POST "$path/labels" -f "labels[]=status:$STOPLABEL" >/dev/null 2>&1 || { emit failed write-failed; return; }
        did=1
      fi ;;
  esac
  if [ "$did" = 1 ]; then emit written; else emit skipped "$skip"; fi
}

run_state_file_op() {
  local gc root
  if ! is_num "$ISSUE"; then emit failed bad-args; return; fi
  case "$RSTATUS" in ''|*[!a-z-]*) emit failed bad-args; return ;; esac
  gc="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || gc=""
  case "$gc" in */.git) root="${gc%/.git}" ;; *) root="$PWD" ;; esac
  [ -n "$root" ] || root="$PWD"
  # Main checkout first (a Lead started there scans it), then this worktree's own .pipeline (#663: a session
  # started in the worktree has a sandbox that refuses the main checkout, and scans its own .pipeline).
  if run_state_try "$root/.pipeline"; then return; fi
  if [ "$PWD/.pipeline" != "$root/.pipeline" ] && run_state_try "$PWD/.pipeline"; then return; fi
  emit failed write-failed
}

# One candidate directory: mkdir, temp write, mv. Emits written and returns 0 on full success, else returns 1 silently.
run_state_try() {
  local dir="$1" tmp bytes
  tmp="$dir/issue-$ISSUE.json.tmp"
  mkdir -p "$dir" 2>/dev/null || return 1
  jq -nc --argjson i "$ISSUE" --arg s "$RSTATUS" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{issue:$i, status:$s, lastTouchedAt:$t}' > "$tmp" 2>/dev/null || return 1
  bytes="$(wc -c < "$tmp" | tr -d ' ')"
  mv -f "$tmp" "$dir/issue-$ISSUE.json" 2>/dev/null || return 1
  emit written "" "$bytes"
}

status_op() {
  local owner name res item cur
  if ! is_num "$ISSUE" || ! is_num "$PROJECT_NUMBER" || [ -z "$PID" ] || [ -z "$FID" ] || [ -z "$OID" ]; then emit failed bad-args; return; fi
  if [ -n "$REPO" ]; then
    owner="${REPO%%/*}"; name="${REPO#*/}"
  else
    owner="$(gh repo view --json owner -q .owner.login 2>"$ERRF")" || { read_failed; return; }
    name="$(gh repo view --json name -q .name 2>"$ERRF")" || { read_failed; return; }
  fi
  # The ISSUE's own project items, never a board scan (a scan of the board stops at its first 30 items).
  res="$(gh api graphql -f query='query($owner:String!,$repo:String!,$number:Int!){repository(owner:$owner,name:$repo){issue(number:$number){projectItems(first:20){nodes{id project{number} fieldValues(first:20){nodes{... on ProjectV2ItemFieldSingleSelectValue{optionId field{... on ProjectV2FieldCommon{id}}}}}}}}}}' \
    -f owner="$owner" -f repo="$name" -F number="$ISSUE" 2>"$ERRF")" || { read_failed; return; }
  item="$(printf '%s' "$res" | jq -r --argjson p "$PROJECT_NUMBER" '[.data.repository.issue.projectItems.nodes[]? | select(.project.number==$p)] | first | .id // ""' 2>/dev/null)" || { emit failed read-failed; return; }
  if [ -z "$item" ]; then emit skipped not-on-project; return; fi
  cur="$(printf '%s' "$res" | jq -r --argjson p "$PROJECT_NUMBER" --arg f "$FID" '[.data.repository.issue.projectItems.nodes[]? | select(.project.number==$p) | .fieldValues.nodes[]? | select((.field.id // "") == $f) | .optionId] | first // ""' 2>/dev/null)"
  if [ "$cur" = "$OID" ]; then emit skipped already-set; return; fi
  if gh project item-edit --id "$item" --field-id "$FID" --project-id "$PID" --single-select-option-id "$OID" >/dev/null 2>&1; then
    emit written
  else
    emit failed write-failed
  fi
}

# phase (#614): status then run-state, both always; one aggregate line (first failed, else the status line).
phase_op() {
  local s r
  s="$(status_op)"; r="$(run_state_op)"
  if [ "$(printf '%s' "$s" | jq -r .result 2>/dev/null)" = failed ]; then printf '%s\n' "$s"
  elif [ "$(printf '%s' "$r" | jq -r .result 2>/dev/null)" = failed ]; then printf '%s\n' "$r"
  else printf '%s\n' "$s"; fi
}

body_digest() { printf '%s\n' "$(cat "$1")" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -c1-12; }

# acceptance_from_list (#1024): TEXT from the latest published list of issue $NUMBER; emits the failure and returns 1.
acceptance_from_list() {
  local file
  if ! is_num "$NUMBER" || ! is_hex64 "$DIGEST"; then emit failed bad-args; return 1; fi
  file=".pipeline/acceptance-list-$NUMBER.md"
  node "$SD/../../templates/frozen-list.cjs" block "$NUMBER" "$DIGEST" "$file" "$REPO" "$FIXTURE_DIR" >/dev/null 2>&1
  case $? in
    0) ;;
    3) emit failed digest-mismatch; return 1 ;;
    *) emit failed render-failed; return 1 ;;
  esac
  TEXT="$(cat "$file")"
}

body_splice_op() {
  local pre_len post_len rc
  if ! is_num "$PR"; then emit failed bad-args; return; fi
  case "$MODE" in
    untick) ;; # no text: the new body is checked below
    decision-log|acceptance)
      # #1024: no list text on the command line: the block is rendered from the published list, judged by its digest
      if [ "$MODE" = "acceptance" ] && [ -z "$TEXT" ] && [ -n "$DIGEST" ]; then acceptance_from_list || return; fi
      if [ -z "$TEXT" ]; then emit failed bad-args; return; fi
      pii_check "$TEXT" || return ;;
    *) emit failed bad-args; return ;;
  esac
  mkdir -p .pipeline
  gh pr view "$PR" ${REPO:+-R "$REPO"} --json body -q .body > ".pipeline/pr-body-$PR.pre.md" 2>"$ERRF" || { read_failed; return; }
  if [ -n "$EXPECT" ] && [ "$(body_digest ".pipeline/pr-body-$PR.pre.md")" != "$EXPECT" ]; then emit failed stale-read; return; fi
  pre_len="$(wc -c < ".pipeline/pr-body-$PR.pre.md" | tr -d ' ')"
  if [ "$MODE" != "untick" ]; then
    printf '%s\n' "$TEXT" > ".pipeline/pr-body-$PR.text.md" || { emit failed splice-failed; return; }
  fi
  if [ "$MODE" = "untick" ]; then
    node "$SD/pr-body-splice.cjs" untick ".pipeline/pr-body-$PR.pre.md" ".pipeline/pr-body-$PR.md" >/dev/null 2>&1
  else
    node "$SD/pr-body-splice.cjs" splice "$MODE" ".pipeline/pr-body-$PR.pre.md" ".pipeline/pr-body-$PR.text.md" ".pipeline/pr-body-$PR.md" >/dev/null 2>&1
  fi
  rc=$?
  if [ "$rc" -eq 3 ]; then emit failed no-markers; return; fi
  if [ "$rc" -ne 0 ]; then emit failed splice-failed; return; fi
  if cmp -s ".pipeline/pr-body-$PR.pre.md" ".pipeline/pr-body-$PR.md"; then emit skipped unchanged; return; fi
  gh pr view "$PR" ${REPO:+-R "$REPO"} --json body -q .body > ".pipeline/pr-body-$PR.recheck.md" 2>"$ERRF" || { read_failed; return; }
  if [ "$(body_digest ".pipeline/pr-body-$PR.recheck.md")" != "$(body_digest ".pipeline/pr-body-$PR.pre.md")" ]; then emit failed stale-read; return; fi
  if [ "$MODE" = "untick" ]; then pii_check "$(cat ".pipeline/pr-body-$PR.md")" || return; fi
  gh pr edit "$PR" ${REPO:+-R "$REPO"} --body-file ".pipeline/pr-body-$PR.md" >/dev/null 2>&1 || { emit failed write-failed; return; }
  gh pr view "$PR" ${REPO:+-R "$REPO"} --json body -q .body > ".pipeline/pr-body-$PR.post.md" 2>"$ERRF"
  post_len="$(wc -c < ".pipeline/pr-body-$PR.post.md" | tr -d ' ')"
  # #808: a new acceptance list may be shorter than the old one, so that write is judged against the spliced body
  if [ "$MODE" = "acceptance" ]; then pre_len="$(wc -c < ".pipeline/pr-body-$PR.md" | tr -d ' ')"; fi
  if node "$SD/pr-body-splice.cjs" guard "$pre_len" ".pipeline/pr-body-$PR.post.md" >/dev/null 2>&1; then
    emit written "" "$post_len"
  else
    gh pr edit "$PR" ${REPO:+-R "$REPO"} --body-file ".pipeline/pr-body-$PR.pre.md" >/dev/null 2>&1
    emit failed guard-failed-restored "$post_len"
  fi
}

# issue_body_op (#900): the acceptance block of an ISSUE body holds the list lines (--text / --text-b64). REST only: read
# (state must be open), splice (pr-body-splice.cjs issue-block), unchanged -> skipped, re-read and compare the digest
# (stale-read), PATCH the body, read back by digest; a body that does not read back as written is restored.
issue_body_op() {
  local repo_path path pre out state again
  if ! is_num "$NUMBER" || [ -z "$TEXT" ]; then emit failed bad-args; return; fi
  pii_check "$TEXT" || return
  repo_path="repos/{owner}/{repo}"
  if [ -n "$REPO" ]; then repo_path="repos/$REPO"; fi
  path="$repo_path/issues/$NUMBER"
  pre=".pipeline/issue-$NUMBER-body.pre.md"
  out=".pipeline/issue-$NUMBER-body.md"
  mkdir -p .pipeline
  gh api "$path" > ".pipeline/issue-$NUMBER.json" 2>"$ERRF" || { read_failed; return; }
  state="$(jq -r '.state // ""' ".pipeline/issue-$NUMBER.json" 2>/dev/null)" || state=""
  if [ -z "$state" ]; then emit failed read-failed; return; fi
  if [ "$state" != "open" ]; then emit skipped issue-closed; return; fi
  jq -j '.body // ""' ".pipeline/issue-$NUMBER.json" > "$pre" 2>/dev/null || { emit failed read-failed; return; }
  printf '%s\n' "$TEXT" > ".pipeline/issue-$NUMBER-body.text.md" || { emit failed splice-failed; return; }
  node "$SD/pr-body-splice.cjs" issue-block "$pre" ".pipeline/issue-$NUMBER-body.text.md" "$out" >/dev/null 2>&1
  case $? in
    0) ;;
    3) emit failed no-markers; return ;;
    *) emit failed splice-failed; return ;;
  esac
  if cmp -s "$pre" "$out"; then emit skipped unchanged; return; fi
  gh api "$path" > ".pipeline/issue-$NUMBER.recheck.json" 2>"$ERRF" || { read_failed; return; }
  state="$(jq -r '.state // ""' ".pipeline/issue-$NUMBER.recheck.json" 2>/dev/null)" || state=""
  if [ "$state" != "open" ]; then emit skipped issue-closed; return; fi
  jq -j '.body // ""' ".pipeline/issue-$NUMBER.recheck.json" > ".pipeline/issue-$NUMBER-body.recheck.md" 2>/dev/null || { emit failed read-failed; return; }
  if [ "$(body_digest ".pipeline/issue-$NUMBER-body.recheck.md")" != "$(body_digest "$pre")" ]; then emit failed stale-read; return; fi
  gh api -X PATCH "$path" -F body=@"$out" >/dev/null 2>&1 || { emit failed write-failed; return; }
  again=".pipeline/issue-$NUMBER-body.post.md"
  gh api "$path" 2>"$ERRF" | jq -j '.body // ""' > "$again" 2>/dev/null
  if [ "$(body_digest "$again")" = "$(body_digest "$out")" ]; then
    emit written "" "$(wc -c < "$again" | tr -d ' ')"
  else
    gh api -X PATCH "$path" -F body=@"$pre" >/dev/null 2>&1
    emit failed guard-failed-restored "$(wc -c < "$again" | tr -d ' ')"
  fi
}

main() {
  if [ -n "$WORKTREE" ]; then cd "$WORKTREE" || { emit failed bad-args; return; }; fi
  mkdir -p .pipeline 2>/dev/null || ERRF=/dev/null
  case "$OP" in
    issue-comment) comment_op issue "$NUMBER" ;;
    pr-comment) comment_op pr "$PR" ;;
    frozen-list) frozen_list_op ;;
    redraft) redraft_op ;;
    minimize) minimize_op ;;
    status) status_op ;;
    run-state) run_state_op ;;
    phase) phase_op ;;
    body-splice) body_splice_op ;;
    issue-body) issue_body_op ;;
    *) emit failed bad-args ;;
  esac
}

main 2>/dev/null
exit 0
