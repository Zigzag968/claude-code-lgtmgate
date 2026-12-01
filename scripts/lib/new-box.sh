#!/usr/bin/env bash
# Does a proof command target a file the base does not have (#752)? Such a box cannot be run on the base.
#
#   bash scripts/lib/new-box.sh <base-ref> <head-ref> <command>     (run at the repository root; bash 3.2)
#
# Added files: those <head-ref> has and <base-ref> lacks (a renamed file counts as added). A word of the command targets an
# added file when it equals its repository-relative path, or, for a word holding `/`, matches it as a glob (git's
# `:(glob)` pathspec: `*` does not cross `/`). Quotes, a trailing `;`, a `--flag=` prefix and a leading `./` are stripped
# from each word.
#
#   exit 0  the command targets at least one added file ("new"); the targeted paths are printed, one per line
#   exit 1  it targets none
#   exit 2  usage or git error
#
# Limits: a test-filter name (the command names a test, not its file) and a path relative to a `cd` are not recognised.
set -u
set -f

if [ "$#" -ne 3 ]; then
  echo "usage: new-box.sh <base-ref> <head-ref> <command>" >&2
  exit 2
fi

added_files() { git -c core.quotePath=false diff --name-only --diff-filter=A --no-renames "$@"; }

added="$(added_files "$1" "$2" --)" || exit 2

targeted=""
for word in $3; do
  word="${word//\"/}"
  word="${word//\'/}"
  while [ "${word%;}" != "$word" ]; do word="${word%;}"; done
  case "$word" in --*=*) word="${word#*=}" ;; esac
  word="${word#./}"
  [ -n "$word" ] || continue
  matches="$word"
  case "$word" in
    */*)
      case "$word" in
        # Only a word with a wildcard is a glob (a bare directory names no file). A word git cannot read as a
        # pathspec (a path outside the repository) matches nothing.
        *'*'* | *'?'* | *'['*) matches="$(added_files "$1" "$2" -- ":(glob)$word" 2>/dev/null)" || matches="" ;;
      esac
      ;;
  esac
  targeted="$targeted$matches
"
done

# The added files named by a word, in git's order, each once.
found=1
while IFS= read -r file; do
  [ -n "$file" ] || continue
  case "
$targeted" in
    *"
$file
"*) printf '%s\n' "$file"; found=0 ;;
  esac
done <<EOF
$added
EOF
exit "$found"
