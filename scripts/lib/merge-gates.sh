#!/usr/bin/env bash
# Merge gates 1b (declared exceptions, #122), 1b2 (R2 waivers, #174) and 1b3 (self-reference, #455) of scripts/lead-merge.sh. Sourced by it.
# bash 3.2 safe. Defines functions only; no side effect on source.
#   lm_gate_declared_exceptions   validates the `exception:` lines of the acceptance block; sets the global $exc_lines
#   lm_gate_r2_waivers            needs $exc_lines (empty: no exception declared); refuses an R2 fixture neither present nor waived by name
#   lm_gate_parent_close          refuses a closing keyword on an issue that still has open sub-issues (1b2b, #656)
#   lm_gate_self_reference        refuses when the PR changes scripts/lead-merge.sh or scripts/lib/ and the running copy is not the PR's (needs $LM_ARGS, $SCRIPT_DIR)
# Both take (body, pr_head[, tmp dir]), read the globals PR, REPO, WORKFLOW, use die() of the main script and issue_refs() below;
# lm_gate_declared_exceptions runs first and resets $lm_tips. $LM_BASE is the base branch of the PR (diffs, runner, base workflow),
# $LM_DEFAULT the repository's default branch (every configuration read) (#756).

# issue_refs <keyword alternation> <header|all> [<owner/repo>]: the issue numbers named by `<keyword> <ref>`. Input on stdin:
# text chunks separated by NUL (the PR body, then one chunk per commit message), each parsed on its own. Fenced code blocks
# and inline `code` spans are stripped before matching, so proofs quoting `Closes #N` never count. Case-insensitive,
# deduplicated. Scope `header` (#119): only the lines before the first `## ` line of a chunk (the PR body order puts
# `Closes #N` first); `all`: the whole chunk. Without <owner/repo> only `#N` matches (owner/repo#N never does); with it
# `#N`, `<owner/repo>#N` and `https://github.com/<owner/repo>/issues/N` match, a reference to another repo never does. `GH-N` (#962)
# matches with and without <owner/repo>, as a same-repository form: the GitHub documentation lists `KEYWORD #N` and
# `KEYWORD OWNER/REPO#N` only, so `GH-N` is read fail-closed (one more issue judged, closed like `#N` at step 8).
issue_refs() {
  KW="$1" SCOPE="$2" SAME_REPO="${3:-}" python3 -c '
import os, re, sys
ref = r"(?:#|GH-)(\d+)"
if os.environ["SAME_REPO"]:
    r = re.escape(os.environ["SAME_REPO"])
    ref = r"(?:#|GH-|" + r + r"#|https://github\.com/" + r + r"/issues/)(\d+)"
pat = re.compile(r"(?<![\w/])(?:" + os.environ["KW"] + r")\s*:?\s+" + ref + r"\b", re.I)
seen = []
for chunk in sys.stdin.read().split("\0"):
    kept, fenced = [], False
    for line in chunk.splitlines():
        if os.environ["SCOPE"] == "header" and not fenced and line.startswith("## "):
            break
        if re.match(r"\s*(```|~~~)", line):
            fenced = not fenced
            continue
        if not fenced:
            kept.append(re.sub(r"`[^`]*`", " ", line))
    for m in pat.finditer("\n".join(kept)):
        if m.group(1) not in seen:
            seen.append(m.group(1))
print("\n".join(seen))'
}

exc_fail() { echo "FAIL: declared-exception: $*" >&2; die "PR #$PR declared exception refused; nothing bumped, nothing merged"; }
# lm_sync_head: the gates below judge the tip(s) that WILL be merged, in $lm_tips: the PR head as the remote has it (fetched,
# checked against the head sha the review check read) and, when the local branch holds commits the remote lacks, the local
# head, since step 2 pushes those commits (#174). Local behind the remote (step 2 fast-forwards): the remote head. Local ahead
# (it contains the remote head): the local head alone, it carries everything the remote head has. Diverged (step 2 refuses
# it later): both heads, each must pass. A checkout on another branch than the PR head is judged on the remote head only
# (step 2 refuses it).
lm_sync_head() {
  [ -z "$lm_tips" ] || return 0
  local pr_head="$1" hb got cur loc
  hb="$(gh pr view "$PR" -R "$REPO" --json headRefName -q .headRefName)" || die "cannot read PR #$PR head branch"
  [ -n "$hb" ] || die "empty head branch for PR #$PR"
  git fetch origin "+refs/heads/$hb:refs/remotes/origin/$hb" || die "git fetch origin $hb failed"
  got="$(git rev-parse "refs/remotes/origin/$hb")" || die "cannot resolve origin/$hb"
  [ "$got" = "$pr_head" ] || die "FAIL: review-stale: the PR head moved to $got after the review check read $pr_head; re-run"
  lm_tips="$got"
  cur="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  if [ "$cur" = "$hb" ]; then
    loc="$(git rev-parse HEAD)" || die "cannot resolve the local head"
    if [ "$loc" != "$got" ] && ! git merge-base --is-ancestor "$loc" "$got"; then
      if git merge-base --is-ancestor "$got" "$loc"; then lm_tips="$loc"; else lm_tips="$got $loc"; fi
    fi
  fi
}
# exc_marker_in_every_tip <n>: a `DEBT(#n)` marker among the added lines of the diff against the PR's base, on every tip judged
exc_marker_in_every_tip() {
  local t added
  for t in $lm_tips; do
    added="$(git diff "origin/$LM_BASE...$t" | grep -E '^\+' | grep -vE '^\+\+\+ ' || true)"
    grep -qE "DEBT\(#$1\)" <<<"$added" || return 1
  done
}

lm_gate_declared_exceptions() {
  local body="$1" pr_head="$2" info kind val
  lm_tips=""
  # the block is the engine's one (acceptance_extract_block): fences and markers are read in one place; no block = no exception
  exc_lines="$(printf '%s\n' "$body" | { acceptance_extract_block || true; } | python3 -c '
import re, sys
for line in sys.stdin.read().splitlines():
    m = re.match(r"\s*(?:-\s*(?:\[[ xX]\]\s*)?)?exception:\s*(.*)$", line, re.I)
    if m:
        parts = [p.strip() for p in re.split(r"\s+(?:\u2014|--)\s+", m.group(1))]
        if len(parts) == 3 and parts[0] and parts[1] and re.fullmatch(r"#\d+", parts[2]):
            print("OK\t" + parts[2][1:] + "\t" + line.strip())
        else:
            print("BAD\t" + line.strip())')" || die "cannot parse declared exceptions"
  git fetch origin "+refs/heads/$LM_BASE:refs/remotes/origin/$LM_BASE" || die "git fetch origin $LM_BASE failed"
  if [ -n "$exc_lines" ]; then
    lm_sync_head "$pr_head"
    while IFS="$(printf '\t')" read -r kind val _; do
      [ -n "$kind" ] || continue
      [ "$kind" = OK ] || exc_fail "malformed line (want: exception: <what> — <why> — #N): $val"
      info="$(gh api "repos/$REPO/issues/$val" --jq '.state + " " + ([.labels[].name] | join(","))')" \
        || exc_fail "cannot read follow-up issue #$val"
      case "${info%% *}" in open) ;; *) exc_fail "follow-up issue #$val is not open (${info%% *})" ;; esac
      case ",${info#* }," in *,tech-debt,*|*,type:tech-debt,*) ;; *) exc_fail "follow-up issue #$val lacks the tech-debt label" ;; esac
      exc_marker_in_every_tip "$val" || exc_fail "no DEBT(#$val) marker in the PR diff"
    done <<EOX
$exc_lines
EOX
  fi
}

# lm_gate_self_reference <pr_head> (#455): refuses when the PR changes scripts/lead-merge.sh or scripts/lib/ and the copy being run
# ($SCRIPT_DIR) is not the judged tip's: the merge would apply the old logic to the new state. Content comparison (cmp), not path
# only, so the run from the PR worktree passes. Needs $LM_ARGS (original arguments); runs before any tick, fetch-merge, bump or push.
# It applies only to a repository that holds scripts/lead-merge.sh, on the base or on a judged tip: a consumer's own scripts/lib/ is not
# the merge logic being run. A consumer with its own copy of that script is still gated.
lm_gate_self_reference() {
  lm_sync_head "$1"
  local t p changed bad="" run_file holds=0
  if git cat-file -e "origin/$LM_BASE:scripts/lead-merge.sh" 2>/dev/null; then holds=1; fi
  for t in $lm_tips; do
    if git cat-file -e "$t:scripts/lead-merge.sh" 2>/dev/null; then holds=1; fi
  done
  [ "$holds" -eq 1 ] || return 0
  for t in $lm_tips; do
    changed="$(git diff --name-only --no-renames "origin/$LM_BASE...$t" -- scripts/lead-merge.sh scripts/lib)" \
      || die "cannot diff the PR against origin/$LM_BASE (self-reference check)"
    for p in $changed; do
      run_file="$SCRIPT_DIR/${p#scripts/}"
      if git cat-file -e "$t:$p" 2>/dev/null; then
        git show "$t:$p" | cmp -s - "$run_file" 2>/dev/null || bad="$bad $p"
      else
        [ ! -e "$run_file" ] || bad="$bad $p"
      fi
    done
  done
  [ -n "$bad" ] || return 0
  bad="$(printf '%s\n' $bad | sort -u | tr '\n' ' ')"
  echo "FAIL: self-reference: PR #$PR changes ${bad% } and this run executes $SCRIPT_DIR/lead-merge.sh, not the PR's copy (the merge would apply the old logic to the new state, class self-reference, .claude/rules/pr-acceptance.md)" >&2
  echo "Run the branch's copy from the PR worktree: bash scripts/lead-merge.sh $LM_ARGS" >&2
  die "PR #$PR merge refused (self-reference); nothing ticked, bumped, pushed or merged"
}

# R2 scope = engine repo (`engineRepo: true` in .claude/pipeline.config.json ON the default branch, never the PR's own copy, so a PR
# cannot switch the rule off) + an issue named by a closing keyword or Refs (`#N`, `<this repo>#N` or its URL; anywhere in the
# PR body or in a commit message of the PR) labelled with the scope's issueType + a PR head touching one of the scope's paths. Such
# a PR must add or modify <fixtureDir>/<N>-*.json holding valid JSON at the PR head, REPLAYED green on the PR head and red on
# the base, or carry a valid declared exception (validated by 1b above) whose line names `<fixtureDir>/<N>-` (#756: a line naming no
# fixture waives nothing). The scope (issueType, paths, fixtureDir) is `r2Scope` of the same config, the one definition
# workflows/deliver-pipeline.js reads too (#200, r2ScopeOf; same shape rule). Dispatch applies it to Sam's planned targets, merge to
# the real diff. Known limits of the replay: red = any failing replay (a harness error counts as red), and the runner executed is the
# one on the base. The PR is each tip judged (lm_sync_head: the remote head, the local head when it holds unpushed commits) against
# the base (three dots) and every tip that changes workflows/ needs its own fixture. Renames are not detected (a file moved out of
# workflows/ is still a change there; a fixture moved in is still an addition). Only the exact line the bump writes
# (`const BUILD = { plugin: 'lgtmgate', version: '<semver>', cutFrom: '<literal>' }`) is not a workflows/ change (a re-run after a
# partial run carries that bump). Issue numbers are normalised (#030 = 30). Local tests first: no gh call unless engine holds.
# An issue named only by Refs that is already closed is not judged (#961); a closing keyword is always judged, open or closed, an
# open issue named by Refs is judged, the same issue named both ways is judged, a failed read refuses. Limit written: an issue
# closed by hand while the fixing PR names it by Refs only is not judged. An empty answer reading an issue refuses like a failed read (#962).
r2_fail() { echo "FAIL: r2-waiver: $*" >&2; die "PR #$PR R2 waiver not declared; nothing bumped, nothing merged"; }
# r2_fixtures_of <tip> <n>: the files fixtures/incidents/<n>-<name>.json (that exact path, no subfolder) the PR added or modified
# between the base and <tip>, NUL-separated. `-z` keeps non-ASCII names unquoted; renames are split into their parts.
r2_fixtures_of() {   # needs $r2_dir (set by lm_gate_r2_waivers)
  git diff -z --no-renames --name-status "origin/$LM_BASE...$1" | N="$2" D="$r2_dir" python3 -c '
import os, re, sys
parts = sys.stdin.buffer.read().split(b"\0")
pat = re.compile(re.escape(os.environ["D"].encode()) + rb"/" + re.escape(os.environ["N"].encode()) + rb"-[^/]+\.json")
for status, path in zip(parts[0::2], parts[1::2]):
    if status in (b"A", b"M") and pat.fullmatch(path):
        sys.stdout.buffer.write(path + b"\0")'
}
# r2_changes_workflows <tip>: prints 1 when the PR (base...<tip>) really changes the scope's paths ($r2_paths), 0 when it only rewrites the BUILD
# line of the workflow (the bump). Renames are not detected: a file moved out of workflows/ is still a change there.
r2_changes_workflows() {
  git diff --no-renames -U0 "origin/$LM_BASE...$1" -- "${r2_paths[@]}" | WORKFLOW="$WORKFLOW" python3 -c '
import os, re, sys
own = "diff --git a/%s b/%s" % (os.environ["WORKFLOW"], os.environ["WORKFLOW"])
# the one line the bump writes (see step 4): known keys in order, quoted literals only (\x27 = the single quote), no code fits in it
build = re.compile(r"[+-]const BUILD = \{\s*plugin:\s*\x27lgtmgate\x27\s*,\s*version:\s*\x27[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?\x27\s*,\s*cutFrom:\s*\x27[0-9A-Za-z._-]{1,40}\x27\s*\}\s*;?\s*")
blocks = []   # [header, hunk seen, changed lines, extended header lines (mode change, new or deleted file, binary...)]
for line in sys.stdin.read().split("\n"):
    if line.startswith("diff --git "):
        blocks.append([line, False, [], []])
    elif blocks:
        if line.startswith("@@"):
            blocks[-1][1] = True
        elif blocks[-1][1]:
            if line and line[0] in "+-":
                blocks[-1][2].append(line)
        elif line and not line.startswith(("index ", "--- ", "+++ ")):
            blocks[-1][3].append(line)
# a file is a real change unless it is the workflow with hunks made only of BUILD lines (no mode change, not created or deleted)
print(1 if any(h != own or not seen or not lines or ext or any(not build.fullmatch(l) for l in lines) for h, seen, lines, ext in blocks) else 0)'
}

# r2_scope_read <config.json>: prints issueType, fixtureDir, then one path per line, exit 0; exit 1 when r2Scope is missing or
# malformed. SAME shape rule as r2ScopeOf in workflows/deliver-pipeline.js (non-empty strings, non-empty paths array).
r2_scope_read() {
  python3 -c '
import json, sys
s = json.load(open(sys.argv[1])).get("r2Scope")
ok = lambda v: isinstance(v, str) and v != "" and "\n" not in v
if not (isinstance(s, dict) and ok(s.get("issueType")) and ok(s.get("fixtureDir"))):
    sys.exit(1)
p = s.get("paths")
if not (isinstance(p, list) and p and all(ok(x) for x in p)):
    sys.exit(1)
print(s["issueType"]); print(s["fixtureDir"])
for x in p:
    print(x)' "$1" 2>/dev/null
}
# r2_replay_tip <tip> <fixture-path> <tmp>: the fixture must replay green with the PR workflow and red with the base one
# (offline). The runner is the one on origin/base, which may predate #872 and then exits 0 on a failed run unless
# OFFLINE_STRICT=1 is set: the prefix stays on purpose (ignored by a newer runner). Refused when the base has no runner.
r2_replay_tip() {
  local t="$1" fx="$2" d="$3/r2-replay" out
  git cat-file -e "origin/$LM_BASE:scripts/run-offline.cjs" 2>/dev/null || r2_fail "r2-replay: no scripts/run-offline.cjs on origin/$LM_BASE, the fixture cannot be replayed (replay-fixture)"
  mkdir -p "$d"
  git show "origin/$LM_BASE:scripts/run-offline.cjs" > "$d/run-offline.cjs" || r2_fail "r2-replay: cannot read the runner on origin/$LM_BASE"
  git show "origin/$LM_BASE:$WORKFLOW" > "$d/base-workflow.js" 2>/dev/null || r2_fail "r2-replay: cannot read $WORKFLOW on origin/$LM_BASE"
  git show "$t:$WORKFLOW" > "$d/tip-workflow.js" 2>/dev/null || r2_fail "r2-replay: cannot read $WORKFLOW on the PR head"
  git show "$t:$fx" > "$d/fixture.json" || r2_fail "r2-replay: cannot read $fx on the PR head"
  if ! out="$(cd "$d" && OFFLINE_STRICT=1 node run-offline.cjs fixture.json --fp tip-workflow.js 2>&1)"; then
    r2_fail "r2-replay: fixture is not green on the branch ($fx): $(printf '%s' "$out" | tail -n 1)"
  fi
  if out="$(cd "$d" && OFFLINE_STRICT=1 node run-offline.cjs fixture.json --fp base-workflow.js 2>&1)"; then
    r2_fail "r2-replay: fixture is not red on base ($fx): it does not reproduce the bug ($(printf '%s' "$out" | tail -n 1))"
  fi
}

# lm_r2_waived <n>: rc 0 when a declared exception line names the fixture of issue <n> (`<fixtureDir>/<n>-`)
lm_r2_waived() {
  case "${exc_lines-}" in *"$r2_dir/$1-"*) return 0 ;; esac
  return 1
}

lm_gate_r2_waivers() {
  local body="$1" pr_head="$2" lm_tmp="$3"
  local r2_engine r2_wf_tips r2_wf r2_refs r2_closing r2_norm r2_seen n info t covered fx r2_scope p
  r2_type=""; r2_dir=""; r2_paths=()
  r2_engine=0
  if git show "origin/$LM_DEFAULT:.claude/pipeline.config.json" > "$lm_tmp/base-config.json" 2>/dev/null \
     && python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("engineRepo") is True else 1)' "$lm_tmp/base-config.json" 2>/dev/null; then
    r2_engine=1
  fi
  [ "$r2_engine" -eq 1 ] || return 0
  r2_scope="$(r2_scope_read "$lm_tmp/base-config.json")" || die "engineRepo is true on origin/$LM_DEFAULT but r2Scope is missing or invalid in .claude/pipeline.config.json; fix it (README, config table, r2Scope row)"
  r2_type="$(printf '%s\n' "$r2_scope" | sed -n 1p)"
  r2_dir="$(printf '%s\n' "$r2_scope" | sed -n 2p)"
  while IFS= read -r p; do r2_paths+=("$p"); done <<EOP
$(printf '%s\n' "$r2_scope" | sed -n '3,$p')
EOP
  lm_sync_head "$pr_head"
  r2_wf_tips=""
  for t in $lm_tips; do
    r2_wf="$(r2_changes_workflows "$t")" || die "cannot diff the PR against origin/$LM_BASE"
    if [ "$r2_wf" = 1 ]; then r2_wf_tips="$r2_wf_tips $t"; fi
  done
  [ -n "$r2_wf_tips" ] || return 0
  r2_refs="$({ printf '%s\0' "$body"; git log -z --format=%B $lm_tips "^origin/$LM_BASE"; } \
    | issue_refs 'close[sd]?|fix(?:e[sd])?|resolve[sd]?|refs?' all "$REPO")" || die "cannot parse issue references"
  r2_closing="$({ printf '%s\0' "$body"; git log -z --format=%B $lm_tips "^origin/$LM_BASE"; } \
    | issue_refs 'close[sd]?|fix(?:e[sd])?|resolve[sd]?' all "$REPO")" || die "cannot parse issue references"
  r2_norm=" "
  for n in $r2_closing; do r2_norm="$r2_norm$(printf '%s' "$n" | sed -E 's/^0+([0-9])/\1/') "; done
  r2_closing="$r2_norm"
  r2_seen=" "
  for n in $r2_refs; do
    n="$(printf '%s' "$n" | sed -E 's/^0+([0-9])/\1/')"   # #030 is issue 30 for the API and for the fixture name
    case "$r2_seen" in *" $n "*) continue ;; esac
    r2_seen="$r2_seen$n "
    info="$(gh api "repos/$REPO/issues/$n" --jq '.state + " " + ([.labels[].name] | join(","))')" || r2_fail "cannot read issue #$n"
    [ -n "$info" ] || r2_fail "empty answer reading issue #$n"
    case "${info%% *}" in closed) case "$r2_closing" in *" $n "*) ;; *) continue ;; esac ;; esac   # #961: closed and named by Refs only = not judged
    case ",${info#* }," in *",type:$r2_type,"*) ;; *) continue ;; esac
    if lm_r2_waived "$n"; then continue; fi
    for t in $r2_wf_tips; do   # every tip that changes workflows/ carries its own valid fixture
      covered=0
      r2_fixtures_of "$t" "$n" > "$lm_tmp/fixtures.list" || die "cannot diff the PR against origin/$LM_BASE"
      while IFS= read -r -d '' fx; do
        if git show "$t:$fx" 2>/dev/null | python3 -c 'import json,sys; json.load(sys.stdin)' >/dev/null 2>&1; then covered=1; break; fi
      done < "$lm_tmp/fixtures.list"
      if [ "$covered" -eq 1 ]; then r2_replay_tip "$t" "$fx" "$lm_tmp"; continue; fi
      r2_fail "issue #$n is type:$r2_type and the PR changes ${r2_paths[*]} but adds or modifies no valid (non-empty JSON) $r2_dir/$n-*.json; add the fixture (replayed red on base, green on the branch) or declare the waiver with 'exception: <what, naming $r2_dir/$n-> — <why> — #M' in the acceptance block (#M an open tech-debt issue, DEBT(#M) marker in the diff)"
    done
  done
}

# lm_gate_parent_close <body> <pr_head> <tmp dir> (#656): a closing keyword (PR body or a commit message of the PR, the places GitHub
# itself reads) must not name an issue that still has open sub-issues, unless this PR closes them too, they are that issue's own
# pipeline follow-ups (same rule as openSubIssues of scripts/runtime/preflight.sh), or the named issue is itself not open (nothing
# would close it, an open sub-issue of its own or not). The issue's own state is read ONLY once an open, uncovered sub-issue is
# otherwise found (never unconditionally: the existing "no issue call" cases of lead-merge-gate-cases.sh, run before any merge
# outcome is known, refuse a bare `issues/<n>` read that is not actually needed). A number that does not exist (404) is skipped.
# The set of "will really close" refs is the header block (step 8, scripts/lead-merge.sh, closes regardless of base) plus, ONLY
# when the PR's base is the repository's default branch, every other closing keyword of the body and of a commit message of the
# PR (the only case GitHub itself auto-closes those too).
parent_fail() { echo "FAIL: parent-close: $*; see docs/consumer-reference.md (parent-close)" >&2; die "PR #$PR refused; nothing bumped, nothing merged"; }
lm_gate_parent_close() {
  local body="$1" pr_head="$2" tmp="$3" refs n kids k left filter state
  lm_sync_head "$pr_head"
  if [ "$LM_BASE" = "$LM_DEFAULT" ]; then
    refs="$({ printf '%s\0' "$body"; git log -z --format=%B $lm_tips "^origin/$LM_BASE"; } \
      | issue_refs 'close[sd]?|fix(?:e[sd])?|resolve[sd]?' all "$REPO")" || die "cannot parse closing references"
  else
    refs="$(printf '%s\n' "$body" | issue_refs 'close[sd]?|fix(?:e[sd])?|resolve[sd]?' header)" || die "cannot parse closing references"
  fi
  refs=" $(printf '%s\n' "$refs" | sed -E 's/^0+([0-9])/\1/' | tr '\n' ' ') "
  for n in $refs; do
    filter=".[] | select(.state == \"open\") | select((.body // \"\") | contains(\"pipeline-followup:issue-$n:\") | not) | .number"
    if ! kids="$(gh api "repos/$REPO/issues/$n/sub_issues" --paginate --jq "$filter" 2>"$tmp/parent.err")"; then
      if grep -qF 'HTTP 404' "$tmp/parent.err"; then continue; fi
      parent_fail "cannot read the sub-issues of #$n"
    fi
    left=""
    for k in $kids; do case "$refs" in *" $k "*) ;; *) left="$left #$k" ;; esac; done
    [ -n "$left" ] || continue
    if ! state="$(gh api "repos/$REPO/issues/$n" --jq .state 2>"$tmp/parent-state.err")"; then
      if grep -qF 'HTTP 404' "$tmp/parent-state.err"; then continue; fi
      parent_fail "cannot read the state of #$n"
    fi
    [ "$state" = "open" ] || continue
    parent_fail "PR #$PR closes #$n, which still has open sub-issues:$left; write Refs #$n instead"
  done
}
