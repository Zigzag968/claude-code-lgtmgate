#!/usr/bin/env bash
# Shared review-freshness check (#157). Sourced by scripts/lead-merge.sh and hooks/block-merge-unchecked.sh so both
# apply the SAME rule. bash 3.2 safe. Defines functions only; no side effect on source.
#
# A review VERDICT is a PR comment whose first line is exactly the marker
#   <!-- pipeline-review-round pr=<N> sha=<40hex> -->
# (Morgan's verdict; the commit-hygiene squash note re-attests the squashed head the same way). Nick's push-notes keep the
# bare marker `<!-- pipeline-review-round pr=<N> -->` and are never a review: only the sha-bearing form counts.
# Only a comment written by an account tied to the repository is read (_REV_TRUSTED below; same set as templates/frozen-list.cjs):
# `author_association` (REST) or `authorAssociation` (`gh ... --json comments`). A comment with neither is not read.
#
#   review_fresh_state <pr> <head-sha>   comments JSON on stdin (`gh api repos/<r>/issues/<pr>/comments --paginate`:
#                                        one JSON array per page, concatenated)
#     stdout `ok <sha>`     the LATEST verdict was made on <head-sha>
#     stdout `stale <sha>`  the latest verdict was made on <sha> != <head-sha>
#     stdout `none`         no comment carries the sha-bearing marker for this PR
#     rc 0 always; a non-zero rc means the comments could not be parsed
#   review_verdict_state <pr>   comments JSON on stdin (same input); the VERDICT of the LATEST sha-bearing marker comment (#755, P-10)
#     stdout `none`                           no comment carries the sha-bearing marker for this PR
#     stdout `<verdict> <sha> <created_at>`   verdict = lgtm | changes | regression | unknown, read from the verdict line: the first
#                                             non-blank line after the marker and any leading attribution lines
#                                             (a line starting `Agent note` or `Lead note`, Markdown decoration aside), lowercased,
#                                             `*` and backticks removed: `regression_detected` -> regression; `changes requested` or
#                                             `required_changes` -> changes; `lgtm` first (after leading non-alphanumerics) or
#                                             `ready to merge` as the start of the line only -> lgtm; anything else unknown. A blocking
#                                             word in a skipped line still counts; `lgtm` never counts there. Ticks never enter.
#     rc 0 always; a non-zero rc means the comments could not be parsed
#   review_own_commits_only <reviewed> <head> <base-ref>   (git, run inside the PR checkout; objects already fetched)
#     rc 0 iff <reviewed> is an ancestor of <head> and every commit on the first-parent line <reviewed>..<head> is
#     lead-merge's own: a `chore: bump X.Y.Z (lead-merge)` commit, a merge of the base (review_is_base_merge below) or the README recount
#     commit (#677). A re-run after a partial run sees such a head.
#     "Own" is never read from a diff (#931): each such commit is REBUILT from its parent with the writer the script itself uses, and the
#     tree id of the rebuilt commit must equal the commit's tree id. Git cannot hide anything from a tree id (a NUL byte, diff.external,
#     a -diff attribute, ignore=all on a submodule change nothing there).
#   review_bump_write <version> <cutFrom> <have_build 0|1> <manifest-path> <workflow-path>   THE bump writer: lead-merge.sh calls it and
#     the replay below runs it on copies of the parent's files, so there is one copy of the edit.
#   review_is_base_merge <commit> <base-ref>   rc 0 iff <commit> has exactly two parents, the second is an ancestor of <base-ref>,
#     and its tree is the tree `git merge-tree --write-tree` computes for the two parents; when that merge conflicts, only in the version
#     files, each conflicting file is resolved with the script's own masked 3-way merge (_rev_version_merge, the one lm_resolve_version_file runs).
#     Any other difference is not the base brought in, a hand edit of a version line included.
#   review_is_recount_commit <commit>  rc 0 iff <commit> is lead-merge's own README recount commit: that subject, one parent, and the commit's
#     README.md is the parent's with the test counts rewritten (scripts/readme-recount.cjs --replay), the rest of the tree unchanged
#   review_is_bump_commit <commit>   rc 0 iff <commit> is lead-merge's own bump commit: that subject, one parent, and the bump writer run on the
#     parent's version files gives the commit's tree
#   review_prebump_tree              the tree of HEAD without that bump: HEAD's, or HEAD^'s when HEAD is a bump commit (#821)
#   review_git_supported            rc 0 when git is 2.38 or newer (`merge-tree --write-tree`); else `FAIL: git-too-old` on stderr, rc 1 (#946)
# Written limits: git older than 2.38 is refused by name (git-too-old); a repository filter (core.autocrlf, a clean
# filter) can make the blob `git add` stored differ from the one rebuilt here (the commit is refused and a new review is needed). Both fail closed.

# the marker line of a verdict, as a python pattern with %s for the PR number: one definition for both readers below
_REV_MARKER_PAT='^<!--\s*pipeline-review-round\s+pr=%s\s+sha=([0-9a-fA-F]{40})\s*-->$'
# the author associations whose comments are read
_REV_TRUSTED='OWNER MEMBER COLLABORATOR'

review_fresh_state() {
  python3 -c '
import json, re, sys
pr, head = sys.argv[1], sys.argv[2].lower()
marker, trusted = sys.argv[3], sys.argv[4].split()
raw, dec, i, comments = sys.stdin.read(), json.JSONDecoder(), 0, []
while i < len(raw):
    if raw[i].isspace():
        i += 1; continue
    obj, i = dec.raw_decode(raw, i)
    comments.extend(obj if isinstance(obj, list) else [obj])
comments = [c for c in comments if (c.get("author_association") or c.get("authorAssociation")) in trusted]
pat = re.compile(marker % re.escape(pr))
reviewed = None
for c in comments:
    first = ((c.get("body") or "").replace("\r", "").split("\n") or [""])[0].strip()
    m = pat.match(first)
    if m:
        reviewed = m.group(1).lower()
print("none" if reviewed is None else ("ok " if reviewed == head else "stale ") + reviewed)
' "$1" "$2" "$_REV_MARKER_PAT" "$_REV_TRUSTED"
}

review_verdict_state() {
  python3 -c '
import json, re, sys
pr, marker, trusted = sys.argv[1], sys.argv[2], sys.argv[3].split()
raw, dec, i, comments = sys.stdin.read(), json.JSONDecoder(), 0, []
while i < len(raw):
    if raw[i].isspace():
        i += 1; continue
    obj, i = dec.raw_decode(raw, i)
    comments.extend(obj if isinstance(obj, list) else [obj])
comments = [c for c in comments if (c.get("author_association") or c.get("authorAssociation")) in trusted]
pat = re.compile(marker % re.escape(pr))
last = None
for c in comments:
    lines = (c.get("body") or "").replace("\r", "").split("\n")
    m = pat.match(lines[0].strip())
    if m:
        last = (m.group(1).lower(), c.get("created_at") or "", [l for l in lines[1:] if l.strip() != ""])
if last is None:
    print("none"); sys.exit(0)
rows = [l.lower().replace("*", "").replace("`", "") for l in last[2]]
leads = []
for row in rows:
    while row and not row[0].isalnum():
        row = row[1:]
    leads.append(row)
n = 0
while n < len(leads) and re.match(r"(agent|lead) note(?![a-z0-9])", leads[n]):
    n += 1
# the skipped lines stay in `text`: a blocking word in one of them still blocks
text = "\n".join(rows[:n + 1])
lead = leads[n] if n < len(leads) else ""
if "regression_detected" in text:
    verdict = "regression"
elif "changes requested" in text or "required_changes" in text:
    verdict = "changes"
elif lead.startswith("lgtm") or lead.startswith("ready to merge"):
    verdict = "lgtm"
else:
    verdict = "unknown"
print("%s %s %s" % (verdict, last[0], last[1]))
' "$1" "$_REV_MARKER_PAT" "$_REV_TRUSTED"
}

# --- replay of the script's own commits (#931) ---------------------------------------------------------------------------------------------
# Helpers are private (_rev_*). Every read failure returns 1. Temp files live in a mktemp dir, removed by name then rmdir (no `rm -r`).
_REV_MANIFEST=".claude-plugin/plugin.json"
_REV_WORKFLOW="workflows/deliver-pipeline.js"
_REV_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

_rev_rm() { # <tmp dir>
  local d="$1" f
  for f in ours base theirs ours.m base.m theirs.m merged out manifest workflow after readme.before readme.after idx idx.lock; do rm -f "$d/$f"; done
  rmdir "$d" 2>/dev/null || true
}

# _rev_entry <tree-ish> <path>: prints "<mode> <oid>" when the path is a regular file (100644 or 100755) of the tree; rc 1 otherwise
_rev_entry() {
  local row meta
  row="$(git ls-tree "$1" -- "$2" 2>/dev/null)" || return 1
  [ -n "$row" ] && [ "${row#*$'\t'}" = "$2" ] || return 1
  meta="${row%%$'\t'*}"
  set -- $meta
  case "$1 $2" in
    "100644 blob"|"100755 blob") printf '%s %s\n' "$1" "$3" ;;
    *) return 1 ;;
  esac
}

# _rev_tree_with <base-tree> <mode,oid,path>...: the id of the base tree with these entries set (a private index, the checkout's is untouched)
_rev_tree_with() {
  local tree="$1" ent tdir idx rc=0
  shift
  tdir="$(mktemp -d "${TMPDIR:-/tmp}/rev.XXXXXX")" || return 1
  idx="$tdir/idx"
  if GIT_INDEX_FILE="$idx" git read-tree "$tree" 2>/dev/null; then
    for ent in "$@"; do
      GIT_INDEX_FILE="$idx" git update-index --add --cacheinfo "$ent" 2>/dev/null || { rc=1; break; }
    done
    if [ "$rc" = 0 ]; then GIT_INDEX_FILE="$idx" git write-tree 2>/dev/null || rc=1; fi
  else
    rc=1
  fi
  _rev_rm "$tdir"
  return "$rc"
}

# THE bump writer: lead-merge.sh runs it on the checkout, the replay runs it on copies of the parent's files.
review_bump_write() { # <version> <cutFrom> <have_build 0|1> <manifest-path> <workflow-path>
  NEW_VER="$1" CUT_FROM="$2" HAVE_BUILD="$3" MANIFEST="$4" WORKFLOW="$5" command python3 -I - <<'PY'
import os, re, sys
v, cut = os.environ["NEW_VER"], os.environ["CUT_FROM"]
def edit(path, pat, repl):
    s = open(path).read()
    out, n = re.subn(pat, repl, s, count=1)
    if n != 1:
        sys.exit("pattern not found in " + path)
    open(path, "w").write(out)
edit(os.environ["MANIFEST"], r'("version"\s*:\s*")[^"]*(")', lambda m: m.group(1) + v + m.group(2))
if os.environ["HAVE_BUILD"] == "1":
    edit(os.environ["WORKFLOW"], r"const BUILD = \{[^}]*\}",
         "const BUILD = { plugin: 'lgtmgate', version: '%s', cutFrom: '%s' }" % (v, cut))
PY
}

_rev_bump_replay() { # <commit> <tmp dir>
  local c="$1" tdir="$2" line p subj ver mrow wrow mmode moid wmode="" woid="" cut="" have_build=0 re bre n tree mblob wblob
  re='^chore: bump ([0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?) \(lead-merge\)$'
  line="$(git rev-list --parents -n 1 "$c" 2>/dev/null)" || return 1
  set -- $line
  [ "$#" -eq 2 ] || return 1
  p="$2"
  # --no-show-signature: log.showSignature=true prints the signature check before the subject (#946)
  subj="$(git log --no-show-signature -1 --format=%s "$c" 2>/dev/null)" || return 1
  [[ $subj =~ $re ]] || return 1
  ver="${BASH_REMATCH[1]}"
  mrow="$(_rev_entry "$p" "$_REV_MANIFEST")" || return 1
  set -- $mrow; mmode="$1"; moid="$2"
  git cat-file blob "$moid" > "$tdir/manifest" 2>/dev/null || return 1
  if wrow="$(_rev_entry "$p" "$_REV_WORKFLOW")"; then
    set -- $wrow; wmode="$1"; woid="$2"
    git cat-file blob "$woid" > "$tdir/workflow" 2>/dev/null || return 1
    if command grep -q '^const BUILD' "$tdir/workflow"; then have_build=1; fi
  fi
  if [ "$have_build" = 1 ]; then
    # the short sha of the base is the one input the commit alone holds: read it from the commit's BUILD line, exactly one.
    # 4 hex is git's own minimum of core.abbrev; an optional `;` is what the writer leaves after the object (#946)
    bre="^const BUILD = \\{ plugin: 'lgtmgate', version: '[^']*', cutFrom: '([0-9a-f]{4,40})' \\};?\$"
    git cat-file blob "$c:$_REV_WORKFLOW" > "$tdir/after" 2>/dev/null || return 1
    n="$(command grep -cE "$bre" "$tdir/after" || true)"
    [ "$n" = 1 ] || return 1
    cut="$(command sed -nE "s/$bre/\\1/p" "$tdir/after")" || return 1
    [ -n "$cut" ] || return 1
  fi
  review_bump_write "$ver" "$cut" "$have_build" "$tdir/manifest" "$tdir/workflow" >/dev/null 2>&1 || return 1
  mblob="$(git hash-object -w --no-filters "$tdir/manifest" 2>/dev/null)" || return 1
  if [ "$have_build" = 1 ]; then
    wblob="$(git hash-object -w --no-filters "$tdir/workflow" 2>/dev/null)" || return 1
    tree="$(_rev_tree_with "$p^{tree}" "$mmode,$mblob,$_REV_MANIFEST" "$wmode,$wblob,$_REV_WORKFLOW")" || return 1
  else
    tree="$(_rev_tree_with "$p^{tree}" "$mmode,$mblob,$_REV_MANIFEST")" || return 1
  fi
  [ "$tree" = "$(git rev-parse --verify "$c^{tree}" 2>/dev/null)" ]
}

review_is_bump_commit() {
  local tdir rc=1
  tdir="$(mktemp -d "${TMPDIR:-/tmp}/rev.XXXXXX")" || return 1
  if _rev_bump_replay "$1" "$tdir"; then rc=0; fi
  _rev_rm "$tdir"
  return "$rc"
}

_rev_recount_replay() { # <commit> <tmp dir>
  local c="$1" tdir="$2" line p rrow rmode roid tree
  [ "$(git log --no-show-signature -1 --format=%s "$c" 2>/dev/null)" = "chore: recount README tests (lead-merge)" ] || return 1
  line="$(git rev-list --parents -n 1 "$c" 2>/dev/null)" || return 1
  set -- $line
  [ "$#" -eq 2 ] || return 1
  p="$2"
  rrow="$(_rev_entry "$p" README.md)" || return 1
  set -- $rrow; rmode="$1"
  git cat-file blob "$p:README.md" > "$tdir/readme.before" 2>/dev/null || return 1
  rrow="$(_rev_entry "$c" README.md)" || return 1
  set -- $rrow; roid="$2"
  git cat-file blob "$roid" > "$tdir/readme.after" 2>/dev/null || return 1
  command node "$_REV_DIR/../readme-recount.cjs" --replay "$tdir/readme.before" "$tdir/readme.after" >/dev/null 2>&1 || return 1
  tree="$(_rev_tree_with "$p^{tree}" "$rmode,$roid,README.md")" || return 1
  [ "$tree" = "$(git rev-parse --verify "$c^{tree}" 2>/dev/null)" ]
}

review_is_recount_commit() {
  local tdir rc=1
  tdir="$(mktemp -d "${TMPDIR:-/tmp}/rev.XXXXXX")" || return 1
  if _rev_recount_replay "$1" "$tdir"; then rc=0; fi
  _rev_rm "$tdir"
  return "$rc"
}

review_prebump_tree() {
  if review_is_bump_commit HEAD; then git rev-parse --verify 'HEAD^^{tree}'; else git rev-parse --verify 'HEAD^{tree}'; fi
}

# The ERE of the version line of a version file (the BUILD line of the workflow, the "version" key of the manifest); rc 1 for any other file.
_rev_version_pattern() {
  case "$1" in
    "$_REV_WORKFLOW") printf '%s' '^const BUILD = ' ;;
    "$_REV_MANIFEST") printf '%s' '^[[:space:]]*"version"[[:space:]]*:' ;;
    *) return 1 ;;
  esac
}

# The script's own resolution of a version file that conflicts with the base: the version line of <theirs> (the base) wins, the rest is a
# 3-way merge with that line masked in the three copies (the first match only: a nested "version" key is code), so an engine edit of either
# side is kept. Prints the merged text. rc 1: any conflict left, a missing copy or no version line.
_rev_version_merge() { # <path> <ours-file> <base-file> <theirs-file>
  local pat line tdir rc=0
  pat="$(_rev_version_pattern "$1")" || return 1
  tdir="$(mktemp -d "${TMPDIR:-/tmp}/rev.XXXXXX")" || return 1
  {
    line="$(command grep -E -m1 -e "$pat" "$4")" && [ -n "$line" ] \
      && _REV_VPAT="$pat" awk 'BEGIN { p = ENVIRON["_REV_VPAT"] } !d && $0 ~ p { print "@@VERSION-LINE@@"; d = 1; next } { print }' "$2" > "$tdir/ours.m" \
      && _REV_VPAT="$pat" awk 'BEGIN { p = ENVIRON["_REV_VPAT"] } !d && $0 ~ p { print "@@VERSION-LINE@@"; d = 1; next } { print }' "$3" > "$tdir/base.m" \
      && _REV_VPAT="$pat" awk 'BEGIN { p = ENVIRON["_REV_VPAT"] } !d && $0 ~ p { print "@@VERSION-LINE@@"; d = 1; next } { print }' "$4" > "$tdir/theirs.m" \
      && git merge-file -p "$tdir/ours.m" "$tdir/base.m" "$tdir/theirs.m" > "$tdir/merged" \
      && _REV_VLINE="$line" awk '$0 == "@@VERSION-LINE@@" { print ENVIRON["_REV_VLINE"]; next } { print }' "$tdir/merged" > "$tdir/out"
  } 2>/dev/null || rc=1
  if [ "$rc" = 0 ]; then cat "$tdir/out" || rc=1; fi
  _rev_rm "$tdir"
  return "$rc"
}

# rc 0 when git has `merge-tree --write-tree` (2.38+); else a named refusal on stderr, rc 1
review_git_supported() {
  local v maj min
  v="$(git --version 2>/dev/null)" || v=""
  v="${v#git version }"
  maj="${v%%.*}"; min="${v#*.}"; min="${min%%.*}"
  case "$maj$min" in ''|*[!0-9]*) maj=""; esac
  if [ -n "$maj" ] && { [ "$maj" -gt 2 ] || { [ "$maj" -eq 2 ] && [ "$min" -ge 38 ]; }; }; then return 0; fi
  echo "FAIL: git-too-old: git ${v:-unknown} has no git merge-tree --write-tree; git 2.38 or newer is needed; see docs/consumer-reference.md (git-too-old)" >&2
  return 1
}

_rev_merge_replay() { # <commit> <base-ref> <tmp dir>
  local c="$1" base="$2" tdir="$3" line out mt rc=0 row meta path stage mode oid i ctree
  local -a ents m1 m2 m3 mm
  review_git_supported || return 1
  line="$(git rev-list --parents -n 1 "$c" 2>/dev/null)" || return 1
  set -- $line
  [ "$#" -eq 3 ] || return 1
  git merge-base --is-ancestor "$3" "$base" 2>/dev/null || return 1
  out="$(git merge-tree --write-tree --no-messages "$2" "$3" 2>/dev/null)" || rc=$?
  [ "$rc" -le 1 ] || return 1
  mt="$(printf '%s\n' "$out" | sed -n 1p)"
  [ -n "$mt" ] || return 1
  ctree="$(git rev-parse --verify "$c^{tree}" 2>/dev/null)" || return 1
  if [ "$rc" = 0 ]; then [ "$mt" = "$ctree" ]; return; fi
  # conflicted: only the two version files may conflict, each with its three stages, all regular files of one mode
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    meta="${row%%$'\t'*}"; path="${row#*$'\t'}"
    case "$path" in "$_REV_MANIFEST") i=0 ;; "$_REV_WORKFLOW") i=1 ;; *) return 1 ;; esac
    set -- $meta; mode="$1"; oid="$2"; stage="$3"
    case "$mode" in 100644|100755) ;; *) return 1 ;; esac
    case "$stage" in
      1) m1[$i]="$oid"; mm[$i]="${mm[$i]:-$mode}" ;;
      2) m2[$i]="$oid"; mm[$i]="${mm[$i]:-$mode}" ;;
      3) m3[$i]="$oid"; mm[$i]="${mm[$i]:-$mode}" ;;
      *) return 1 ;;
    esac
    [ "${mm[$i]}" = "$mode" ] || return 1
  done <<EOF
$(printf '%s\n' "$out" | sed 1d)
EOF
  for i in 0 1; do
    if [ -z "${m1[$i]:-}${m2[$i]:-}${m3[$i]:-}" ]; then continue; fi
    [ -n "${m1[$i]:-}" ] && [ -n "${m2[$i]:-}" ] && [ -n "${m3[$i]:-}" ] || return 1
    case "$i" in 0) path="$_REV_MANIFEST" ;; *) path="$_REV_WORKFLOW" ;; esac
    git cat-file blob "${m2[$i]}" > "$tdir/ours" 2>/dev/null && git cat-file blob "${m1[$i]}" > "$tdir/base" 2>/dev/null \
      && git cat-file blob "${m3[$i]}" > "$tdir/theirs" 2>/dev/null || return 1
    _rev_version_merge "$path" "$tdir/ours" "$tdir/base" "$tdir/theirs" > "$tdir/merged" || return 1
    oid="$(git hash-object -w --no-filters "$tdir/merged" 2>/dev/null)" || return 1
    ents+=("${mm[$i]},$oid,$path")
  done
  [ "${#ents[@]}" -gt 0 ] || return 1
  [ "$(_rev_tree_with "$mt" "${ents[@]}")" = "$ctree" ]
}

review_is_base_merge() {
  local tdir rc=1
  tdir="$(mktemp -d "${TMPDIR:-/tmp}/rev.XXXXXX")" || return 1
  if _rev_merge_replay "$1" "$2" "$tdir"; then rc=0; fi
  _rev_rm "$tdir"
  return "$rc"
}

review_own_commits_only() {
  local reviewed="$1" head="$2" base="$3" c
  git merge-base --is-ancestor "$reviewed" "$head" 2>/dev/null || return 1
  for c in $(git rev-list --first-parent "$reviewed..$head"); do
    if [ "$(git rev-list --parents -n 1 "$c" | wc -w | tr -d ' ')" -gt 2 ]; then
      review_is_base_merge "$c" "$base" || return 1
    else
      review_is_bump_commit "$c" || review_is_recount_commit "$c" || return 1
    fi
  done
  return 0
}
