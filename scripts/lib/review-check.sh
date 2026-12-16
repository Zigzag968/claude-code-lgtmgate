#!/usr/bin/env bash
# Shared review-freshness check (#157). Sourced by scripts/lead-merge.sh and hooks/block-merge-unchecked.sh so both
# apply the SAME rule. bash 3.2 safe. Defines functions only; no side effect on source.
#
# A review VERDICT is a PR comment whose first line is exactly the marker
#   <!-- pipeline-review-round pr=<N> sha=<40hex> -->
# (Morgan's verdict; the commit-hygiene squash note re-attests the squashed head the same way). Nick's push-notes keep the
# bare marker `<!-- pipeline-review-round pr=<N> -->` and are never a review: only the sha-bearing form counts.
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
#     lead-merge's own: a `chore: bump X.Y.Z (lead-merge)` commit changing only the version line of the two version files, or a merge of the base
#     (review_is_base_merge below). A re-run after a partial run sees such a head.
#     The recount commit (#677) is tolerated too: `chore: recount README tests (lead-merge)` touching README.md only.
#   review_is_base_merge <commit> <base-ref>   rc 0 iff <commit> has exactly two parents, the second is an ancestor of <base-ref>,
#     and its tree is the one `git merge-tree --write-tree` computes for the two parents, the version line of the two
#     version files apart (a conflict there may be resolved by the script). A merge that carries any other change, a version
#     file changed outside its version line included, is not the base brought in (#931). Fail closed: a conflict hunk that
#     holds a non-version line next to the version line is refused, and a new review is needed.
#     Needs git 2.38 or later; an older git returns 1 (fail closed).
#   review_version_lines_only <tree-a> <tree-b> <allow-markers 0|1>   rc 0 iff the delta of the two trees is empty or is made of
#     version lines of .claude-plugin/plugin.json and workflows/deliver-pipeline.js (modified in place, same mode, no rename,
#     no other file). allow-markers 1: a removed line may also be a conflict marker line (the merge-tree side of a conflict).
#   review_is_recount_commit <commit>  rc 0 iff <commit> is lead-merge's own README recount commit (that subject, README.md only)
#   review_is_bump_commit <commit>   rc 0 iff <commit> is lead-merge's own bump commit (that subject, only the version line of the version files)
#   review_prebump_tree              the tree of HEAD without that bump: HEAD's, or HEAD^'s when HEAD is a bump commit (#821)

# the marker line of a verdict, as a python pattern with %s for the PR number: one definition for both readers below
_REV_MARKER_PAT='^<!--\s*pipeline-review-round\s+pr=%s\s+sha=([0-9a-fA-F]{40})\s*-->$'

review_fresh_state() {
  python3 -c '
import json, re, sys
pr, head = sys.argv[1], sys.argv[2].lower()
marker = sys.argv[3]
raw, dec, i, comments = sys.stdin.read(), json.JSONDecoder(), 0, []
while i < len(raw):
    if raw[i].isspace():
        i += 1; continue
    obj, i = dec.raw_decode(raw, i)
    comments.extend(obj if isinstance(obj, list) else [obj])
pat = re.compile(marker % re.escape(pr))
reviewed = None
for c in comments:
    first = ((c.get("body") or "").replace("\r", "").split("\n") or [""])[0].strip()
    m = pat.match(first)
    if m:
        reviewed = m.group(1).lower()
print("none" if reviewed is None else ("ok " if reviewed == head else "stale ") + reviewed)
' "$1" "$2" "$_REV_MARKER_PAT"
}

review_verdict_state() {
  python3 -c '
import json, re, sys
pr, marker = sys.argv[1], sys.argv[2]
raw, dec, i, comments = sys.stdin.read(), json.JSONDecoder(), 0, []
while i < len(raw):
    if raw[i].isspace():
        i += 1; continue
    obj, i = dec.raw_decode(raw, i)
    comments.extend(obj if isinstance(obj, list) else [obj])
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
' "$1" "$_REV_MARKER_PAT"
}

review_is_bump_commit() {
  case "$(git log -1 --format=%s "$1")" in
    "chore: bump "*" (lead-merge)") ;;
    *) return 1 ;;
  esac
  review_version_lines_only "$1^" "$1" 0
}

# the delta of two trees is version lines only (#931): the script edits one line of each version file, so one line is what
# is trusted, never the whole file. Patterns are stricter than the writer needs: a line cannot carry code after the object.
review_version_lines_only() {
  local a="$1" b="$2" mk="$3" raw row meta f pat patrm d n m1 m2 st
  raw="$(git diff --no-renames --raw "$a" "$b")" || return 1
  [ -n "$raw" ] || return 0
  while IFS= read -r row; do
    meta="${row%%$'\t'*}"; f="${row#*$'\t'}"
    set -- $meta
    m1="${1#:}"; m2="$2"; st="$5"
    [ "$st" = "M" ] && [ "$m1" = "$m2" ] || return 1
    case "$f" in
      .claude-plugin/plugin.json) pat='^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"[0-9A-Za-z.+-]+",?$' ;;
      workflows/deliver-pipeline.js) pat="^const BUILD = \\{[A-Za-z0-9 :',._-]*\\};?\$" ;;
      *) return 1 ;;
    esac
    patrm="$pat"
    [ "$mk" = 1 ] && patrm="($pat)|(^(<{7}|={7}|>{7}|[|]{7})( .*)?\$)"
    d="$(git diff --no-renames -U0 --no-color "$a" "$b" -- "$f")" || return 1
    n="$(printf '%s\n' "$d" | sed -n '/^@@/,$p' | command grep '^+' | cut -c2- | command grep -vcE "$pat" || true)"
    [ "$n" = 0 ] || return 1
    n="$(printf '%s\n' "$d" | sed -n '/^@@/,$p' | command grep '^-' | cut -c2- | command grep -vcE "$patrm" || true)"
    [ "$n" = 0 ] || return 1
  done <<EOF
$raw
EOF
  return 0
}

review_is_recount_commit() {
  [ "$(git log -1 --format=%s "$1")" = "chore: recount README tests (lead-merge)" ] || return 1
  [ "$(git diff --name-only "$1^" "$1")" = "README.md" ]
}

review_prebump_tree() {
  if review_is_bump_commit HEAD; then git rev-parse --verify 'HEAD^^{tree}'; else git rev-parse --verify 'HEAD^{tree}'; fi
}

review_is_base_merge() {
  local c="$1" base="$2" line mt rc=0
  line="$(git rev-list --parents -n 1 "$c")" || return 1
  set -- $line
  [ "$#" -eq 3 ] || return 1
  git merge-base --is-ancestor "$3" "$base" 2>/dev/null || return 1
  mt="$(git merge-tree --write-tree --no-messages "$2" "$3" 2>/dev/null)" || rc=$?
  [ "$rc" -le 1 ] || return 1
  mt="$(printf '%s\n' "$mt" | sed -n 1p)"
  [ -n "$mt" ] || return 1
  review_version_lines_only "$mt" "$c^{tree}" 1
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
