#!/usr/bin/env bash
# Shared helper of the shell test scripts under tests/scripts (sourced, never executed).
# Holds the PASS/FAIL counters, the `ok`/`bad` reporters and `bumped_engine`.
# HARNESS_OK_PREFIX sets the word printed before an `ok` line (default `ok`); `bad` always prints `FAIL:`.
# The caller prints its own summary line.
PASS=0
FAIL=0
OK_LIST=""
ok()  { PASS=$((PASS+1)); OK_LIST="$OK_LIST$1"$'\n'; echo "${HARNESS_OK_PREFIX:-ok}: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
bumped_engine() { # <out file>: the engine with another BUILD version
  ROOT="$ROOT" node -e 'const fs=require("fs");const s=fs.readFileSync(process.env.ROOT+"/workflows/deliver-pipeline.js","utf8");fs.writeFileSync(process.argv[1],s.replace(/(const BUILD = \{[^}]*\bversion: \x27)[^\x27]+/,"$19.9.9-bumped"))' "$1"
}
# case_verdict [name...] (#633): no name = 0; with names, 0 only when each is exactly the text of a passing `ok` (OK_LIST), else
# prints `no passing case: <name>` and returns 1. Lets a proof command judge one case by its own exit code.
case_verdict() {
  local n rc=0
  for n in "$@"; do
    if ! printf '%s' "$OK_LIST" | grep -qxF -- "$n"; then echo "no passing case: $n"; rc=1; fi
  done
  return "$rc"
}
