#!/usr/bin/env bash
# Does a proof command target a file the base does not have (#752)? Such a box cannot be run on the base.
#
#   bash scripts/lib/new-box.sh <base-ref> <head-ref> <command>     (run inside the repository; bash 3.2)
#
# Added files: those <head-ref> has and <base-ref> lacks (a renamed file counts as added). A word of the command targets an
# added file when it equals its repository-relative path, or, for a word holding `/`, matches it as a glob. Quotes, a
# trailing `;`, a `--flag=` prefix and a leading `./` are stripped from each word.
#
#   exit 0  the command targets at least one added file ("new"); the targeted paths are printed, one per line
#   exit 1  it targets none
#   exit 2  usage or git error
#
# Limits: a test-filter name (the command names a test, not its file) and a path relative to a `cd` are not recognised;
# a glob's `*` also crosses `/`.
set -u
set -f

if [ "$#" -ne 3 ]; then
  echo "usage: new-box.sh <base-ref> <head-ref> <command>" >&2
  exit 2
fi

added="$(git -c core.quotePath=false diff --name-only --diff-filter=A --no-renames "$1" "$2" --)" || exit 2

words=()
for word in $3; do
  word="${word//\"/}"
  word="${word//\'/}"
  while [ "${word%;}" != "$word" ]; do word="${word%;}"; done
  case "$word" in --*=*) word="${word#*=}" ;; esac
  word="${word#./}"
  [ -n "$word" ] && words+=("$word")
done

found=1
while IFS= read -r file; do
  [ -n "$file" ] || continue
  for word in ${words[@]+"${words[@]}"}; do
    matched=0
    if [ "$word" = "$file" ]; then
      matched=1
    else
      case "$word" in
        */*) case "$file" in $word) matched=1 ;; esac ;;
      esac
    fi
    if [ "$matched" -eq 1 ]; then
      printf '%s\n' "$file"
      found=0
      break
    fi
  done
done <<EOF
$added
EOF
exit "$found"
