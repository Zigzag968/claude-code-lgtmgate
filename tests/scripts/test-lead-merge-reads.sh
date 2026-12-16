#!/usr/bin/env bash
# Regression test for #962 (the reads of scripts/lead-merge.sh and its no-ci and R2 gates): the real lead-merge.sh against a throwaway
# repo and the fake `gh` of lib/lead-merge-fixture.sh. Offline.
# Usage: test-lead-merge-reads.sh [<case>]   (rules-paged, protection-unreadable, protection-rules, noci-guards, noci-mutants, r2-empty,
#        gh-form, texts; exit 2 on another name)
# Cases: rules-paged           the rules of the base are read to the last page: a required check on page 2 is waited for, one never
#                              registered refuses;
#        protection-unreadable the classic protection read answers something other than `Branch not protected` (404 `Not Found`, a plain
#                              403, an unknown message, an unparseable text) and no rule is readable: refused unless GitHub says the
#                              base is not protected; `Branch not protected` stays "none";
#        protection-rules      the same unreadable classic read beside a readable ruleset: judged on its rules, one notice line;
#        noci-guards           the two guards of lm_no_ci_repo: a check run on the pushed head only, and a base name holding a slash
#                              (encoded for the branch read);
#        noci-mutants          the same two tests fail on a copy of the scripts without the matching guard (the real scripts are never edited);
#        r2-empty              an empty answer reading an issue refuses in the R2 gate;
#        gh-form               `Closes GH-30` is read like `Closes #30`;
#        texts                 the words, the entry and the registrations this change ships exist in the branch's files.
set -uo pipefail
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ONLY="${1:-}"
case "$ONLY" in
  ''|rules-paged|protection-unreadable|protection-rules|noci-guards|noci-mutants|r2-empty|gh-form|texts) ;;
  *) echo "unknown case: $ONLY (rules-paged, protection-unreadable, protection-rules, noci-guards, noci-mutants, r2-empty, gh-form, texts)" >&2; exit 2 ;;
esac
# shellcheck source=lib/harness.sh
. "$ROOT/tests/scripts/lib/harness.sh"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/lead-merge-reads-test.XXXXXX")"
# shellcheck source=lib/lead-merge-fixture.sh
. "$ROOT/tests/scripts/lib/lead-merge-fixture.sh"   # fake gh and claude on $BASE/bin, setup/run (defines SCRIPT)
export CLAUDE_CONFIG_DIR="$BASE/userclaude"; mkdir -p "$CLAUDE_CONFIG_DIR"

want() { [ -z "$ONLY" ] || [ "$ONLY" = "$1" ]; }
printf 'Refs #1\n<!-- acceptance:start -->\n- [x] a\n<!-- acceptance:end -->\n' > "$BASE/good.md"
merged() { grep -q 'pr merge 7 -R o/r --merge' "$D/log"; }
mode_none() { [ "$rc" -eq 0 ] && merged && grep -qF '(mode: no-required-checks)' "$D/out" && ! grep -qE -- '--required|--watch' "$D/log"; }
# cant_tell: refused for the unreadable protection, nothing read through `pr checks`, no merge
cant_tell() { [ "$rc" -ne 0 ] && grep -qF 'cannot tell whether main requires status checks' "$D/out" && ! grep -q 'pr checks' "$D/log" && ! merged; }
NOTICE='the classic protection of main could not be read; judged on its rules'

if want rules-paged; then
  # a required check on the second page of the rules: the first page alone reads "no required check" and the wait is skipped
  D="$(setup paged-late)"; FAKE_PROTECTION=rulespaged FAKE_LATE_NAME=guards FAKE_LATE_AFTER=99 LEAD_MERGE_REQUIRED_POLL_MAX=3 run "$D" "$BASE/good.md"; rc=$?
  [ "$rc" -ne 0 ] && grep -qF 'guards' "$D/out" && grep -qF 'never reported' "$D/out" && ! merged \
    && ok "rules-paged: a required check from page 2 that never registers refuses, naming it" || bad "rules-paged late (rc=$rc): $(tail -3 "$D/out")"
  D="$(setup paged-ok)"; FAKE_PROTECTION=rulespaged FAKE_LATE_NAME=guards FAKE_LATE_AFTER=0 run "$D" "$BASE/good.md"; rc=$?
  [ "$rc" -eq 0 ] && merged && grep -q 'pr checks 7 -R o/r --required' "$D/log" && ! grep -qF 'no-required-checks' "$D/out" \
    && ok "rules-paged: both pages read, the checks register, merged with --required" || bad "rules-paged ok (rc=$rc): $(tail -3 "$D/out")"
  # a paged read that ends empty or half way is never "no rule" (#962): the script refuses, and so do both library functions
  for m in emptytext halfread; do
    D="$(setup "paged-$m")"; FAKE_PROTECTION=none404 FAKE_RULES=$m FAKE_BRANCH_READ=true run "$D" "$BASE/good.md"; rc=$?
    cant_tell && ok "rules-paged: rules read '$m', base protected: refused" || bad "rules-paged-$m (rc=$rc): $(tail -3 "$D/out")"
  done
  mkdir -p "$BASE/fgh"
  cat > "$BASE/fgh/gh" <<'GHEOF'
#!/usr/bin/env bash
case "$2" in
  */protection/required_status_checks) echo "gh: Branch not protected (HTTP 404)"; exit 1 ;;
  */rules/branches/*) case "$FAKE_RULES" in
      emptytext) exit 0 ;;
      halfread) echo '[{"type":"deletion"}]'; echo "gh: Not Found (HTTP 404)"; exit 1 ;;
      pages) echo '[{"type":"deletion"}]'; echo '[]'; exit 0 ;;
    esac ;;
  *) echo true ;;
esac
GHEOF
  chmod +x "$BASE/fgh/gh"
  libcall() { # <function> <FAKE_RULES>: rc of the library function against the fake gh, in a clean shell
    ( export PATH="$BASE/fgh:$PATH" REPO=o/r base_branch=main REPLAY_STATUS=lgtmgate/proof-replay FAKE_RULES="$2"
      . "$ROOT/scripts/lib/no-ci-gate.sh"; . "$ROOT/scripts/lib/base-checks.sh"; "$1" >/dev/null 2>&1 )
  }
  for m in emptytext halfread; do
    libcall base_requires_checks $m; r1=$?; libcall required_check_names $m; r2=$?
    [ "$r1" -eq 2 ] && [ "$r2" -eq 2 ] && ok "rules-paged: '$m': base_requires_checks and required_check_names return 2" || bad "rules-paged-lib-$m (rc=$r1/$r2)"
  done
  libcall required_check_names pages; r1=$?
  [ "$r1" -eq 0 ] && ok "rules-paged: two pages still read (rc 0)" || bad "rules-paged-lib-pages (rc=$r1)"
fi

if want protection-unreadable; then
  D="$(setup unr-bnp)"; FAKE_PROTECTION=none404 FAKE_RULES=empty FAKE_BRANCH_READ=false run "$D" "$BASE/good.md"; rc=$?
  mode_none && ! grep -qF "$NOTICE" "$D/out" && ok "protection-unreadable: Branch not protected, base not protected: none, as before" || bad "unr-bnp (rc=$rc): $(tail -3 "$D/out")"
  D="$(setup unr-bnp-true)"; FAKE_PROTECTION=none404 FAKE_RULES=empty FAKE_BRANCH_READ=true run "$D" "$BASE/good.md"; rc=$?
  mode_none && ok "protection-unreadable: Branch not protected is conclusive even when the base reads protected (a ruleset): none" || bad "unr-bnp-true (rc=$rc): $(tail -3 "$D/out")"
  for c in notfound forbidden odd garbage; do
    D="$(setup "unr-$c")"; FAKE_PROTECTION=none404 FAKE_CLASSIC=$c FAKE_RULES=unreadable FAKE_BRANCH_READ=true run "$D" "$BASE/good.md"; rc=$?
    cant_tell && ok "protection-unreadable: classic answer '$c', no rule readable, base protected: refused" || bad "unr-$c (rc=$rc): $(tail -3 "$D/out")"
  done
  D="$(setup unr-notenabled)"; FAKE_PROTECTION=none404 FAKE_CLASSIC=notenabled FAKE_RULES=empty FAKE_BRANCH_READ=true run "$D" "$BASE/good.md"; rc=$?
  mode_none && ! grep -qF "$NOTICE" "$D/out" && ok "protection-unreadable: Required status checks not enabled is conclusive none, even when the base reads protected" || bad "unr-notenabled (rc=$rc): $(tail -3 "$D/out")"
  D="$(setup unr-empty-rules)"; FAKE_PROTECTION=none404 FAKE_CLASSIC=notfound FAKE_RULES=empty FAKE_BRANCH_READ=true run "$D" "$BASE/good.md"; rc=$?
  cant_tell && ok "protection-unreadable: Not Found, no rule at all, base protected: refused" || bad "unr-empty-rules (rc=$rc): $(tail -3 "$D/out")"
  for b in 500 empty; do
    D="$(setup "unr-read-$b")"; FAKE_PROTECTION=none404 FAKE_CLASSIC=notfound FAKE_RULES=unreadable FAKE_BRANCH_READ=$b run "$D" "$BASE/good.md"; rc=$?
    cant_tell && ok "protection-unreadable: Not Found, base read '$b': refused" || bad "unr-read-$b (rc=$rc): $(tail -3 "$D/out")"
  done
  D="$(setup unr-none)"; FAKE_PROTECTION=none404 FAKE_CLASSIC=notfound FAKE_RULES=empty FAKE_BRANCH_READ=false run "$D" "$BASE/good.md"; rc=$?
  mode_none && ok "protection-unreadable: Not Found, no rule, GitHub says the base is not protected: none" || bad "unr-none (rc=$rc): $(tail -3 "$D/out")"
  D="$(setup unr-403)"; FAKE_PROTECTION=none403 run "$D" "$BASE/good.md"; rc=$?
  mode_none && ok "protection-unreadable: private Free repository (both 403, base not protected): none, unchanged" || bad "unr-403 (rc=$rc): $(tail -3 "$D/out")"
fi

if want protection-rules; then
  D="$(setup rul-check)"; FAKE_PROTECTION=ruleset FAKE_CLASSIC=notfound FAKE_BRANCH_READ=500 run "$D" "$BASE/good.md"; rc=$?
  [ "$rc" -eq 0 ] && merged && grep -q 'pr checks 7 -R o/r --required' "$D/log" && ! grep -qF 'no-required-checks' "$D/out" \
    && ok "protection-rules: classic not readable, ruleset with a required check: waited for (the base read is not needed)" || bad "rul-check (rc=$rc): $(tail -3 "$D/out")"
  D="$(setup rul-nocheck)"; FAKE_PROTECTION=rulesetnoci FAKE_CLASSIC=notfound run "$D" "$BASE/good.md"; rc=$?
  mode_none && [ "$(grep -cF "$NOTICE" "$D/out")" -eq 1 ] && ok "protection-rules: classic not readable, ruleset with no required check: none, one notice line" || bad "rul-nocheck (rc=$rc): $(tail -3 "$D/out")"
  D="$(setup rul-conclusive)"; FAKE_PROTECTION=rulesetnoci run "$D" "$BASE/good.md"; rc=$?
  mode_none && ! grep -qF "$NOTICE" "$D/out" && ok "protection-rules: Branch not protected beside a ruleset with no required check: none, no notice" || bad "rul-conclusive (rc=$rc): $(tail -3 "$D/out")"
  D="$(setup rul-replay)"; FAKE_PROTECTION=rulesetreplay run "$D" "$BASE/good.md"; rc=$?
  mode_none && ! grep -qF "$NOTICE" "$D/out" && ok "protection-rules: the replay status alone in a ruleset keeps its meaning (none)" || bad "rul-replay (rc=$rc): $(tail -3 "$D/out")"
fi

# --- no-ci (#771), the two guards of lm_no_ci_repo ---
declare_noci() { # <dir> [json]: commit .claude/pipeline.config.json on main (the base the script merges), default {"noCi": true}
  git clone -q "$1/origin.git" "$1/other" 2>/dev/null
  ( cd "$1/other" && git config user.email t@t && git config user.name t && mkdir -p .claude && printf '%s\n' "${2:-{\"noCi\": true\}}" > .claude/pipeline.config.json \
    && git add -A && git commit -qm "declare noCi" && git push -q origin main ) >/dev/null 2>&1
}
nci() { FAKE_ROLLUP='[]' FAKE_PROTECTION="${FAKE_PROTECTION:-none404}" LEAD_MERGE_POLL_MAX=3 run "$@"; }
nci_refused() { [ "$rc" -ne 0 ] && grep -q 'never reported checks' "$D/out" && ! grep -q 'pr merge' "$D/log" && ! grep -qF '(mode: no-ci)' "$D/out"; }
nci_merged() { [ "$rc" -eq 0 ] && grep -q 'pr merge 7 -R o/r --merge' "$D/log" && grep -qF '(mode: no-ci)' "$D/out" && ! grep -q 'pr checks' "$D/log" && ! grep -q 'headRefOid' "$D/log"; }
# guard_a <name>: a check run on the pushed head alone (the reviewed head is silent): rc 0 when the script refuses, as it must
guard_a() {
  local rv
  D="$(setup "$1")"; declare_noci "$D"; main_commit "$D" 0 other.txt x; rv="$(head_of "$D")"
  FAKE_REVIEWED_SHA="$rv" FAKE_REVIEWED_CI=none FAKE_HEAD_CI=run nci "$D" "$BASE/good.md"; rc=$?
  nci_refused
}
# guard_b <name>: a base named rel/1 (a slash): the branch read must encode it; rc 0 when the script merges in mode no-ci, as it must
guard_b() {
  D="$(setup "$1")"; declare_noci "$D"; ( cd "$D/other" && git push -q origin main:refs/heads/rel/1 ) >/dev/null 2>&1
  RUN_ENV="FAKE_BASE=rel/1" nci "$D" "$BASE/good.md"; rc=$?
  nci_merged
}

if want noci-guards; then
  guard_a guard-pushed && ok "noci-guards: a check run on the pushed head only (reviewed head silent): refused" || bad "guard-pushed (rc=$rc): $(tail -3 "$D/out")"
  guard_b guard-slash && ok "noci-guards: a base named rel/1 (slash encoded for the branch read): mode no-ci" || bad "guard-slash (rc=$rc): $(tail -3 "$D/out")"
fi

if want noci-mutants; then
  # mutate <copy> <literal text to remove>: a literal replace in the copy's lib/no-ci-gate.sh; fails (rc 1) when the text is not found
  mutate() {
    MUT="$1" OLD="$2" python3 -I -c '
import os
p = os.environ["MUT"] + "/lib/no-ci-gate.sh"
s = open(p).read()
old = os.environ["OLD"]
if s.count(old) != 1:
    raise SystemExit("mutation text not found exactly once: " + old)
new = "sys.stdin.read()" if old.startswith("urllib") else ""
open(p, "w").write(s.replace(old, new))'
  }
  REAL_SCRIPT="$SCRIPT"
  # a copy of scripts/ with the sibling folders its libs require (templates/ and workflows/ are linked, never edited)
  for m in clean a b; do mkdir -p "$BASE/mutant-$m" && cp -R "$ROOT/scripts" "$BASE/mutant-$m/scripts" && ln -s "$ROOT/templates" "$BASE/mutant-$m/templates" && ln -s "$ROOT/workflows" "$BASE/mutant-$m/workflows"; done
  if mutate "$BASE/mutant-a/scripts" 'lm_no_ci_silent "$sha" && ' && mutate "$BASE/mutant-b/scripts" 'urllib.parse.quote(sys.stdin.read(), safe="")'; then
    SCRIPT="$BASE/mutant-clean/scripts/lead-merge.sh"
    guard_a mut-clean-a && guard_b mut-clean-b && ok "noci-mutants: the unmutated copy passes both guard tests" || bad "mut-clean (rc=$rc): $(tail -3 "$D/out")"
    SCRIPT="$BASE/mutant-a/scripts/lead-merge.sh"
    guard_a mut-a && bad "noci-mutants: without the pushed-head read the pushed-head test still passes" || ok "noci-mutants: without the pushed-head read the pushed-head test fails"
    SCRIPT="$BASE/mutant-b/scripts/lead-merge.sh"
    guard_b mut-b && bad "noci-mutants: without the encoding the slash test still passes" || ok "noci-mutants: without the encoding the slash test fails"
    SCRIPT="$REAL_SCRIPT"
  else
    bad "noci-mutants: a mutation text was not found in scripts/lib/no-ci-gate.sh (the guard moved or was reworded)"
  fi
fi

# --- R2 gate (#174) helpers, copied from lib/lead-merge-release-cases.sh (that file runs its cases when sourced) ---
R2_FAKE_RUNNER="const fs = require('fs'); process.exit(fs.readFileSync(process.argv[process.argv.indexOf('--fp') + 1], 'utf8').includes(' fix') ? 0 : 1)"
r2_main_cfg() { # <dir> <json>
  local d="$1"
  [ -d "$d/other" ] || git clone -q "$d/origin.git" "$d/other" 2>/dev/null
  ( cd "$d/other" && git config user.email t@t && git config user.name t && git checkout -q main \
    && mkdir -p .claude scripts && printf '%s\n' "$2" > .claude/pipeline.config.json && printf '%s\n' "$R2_FAKE_RUNNER" > scripts/run-offline.cjs \
    && git add -A && git commit -qm "main: config" && git push -q origin main ) >/dev/null 2>&1
}
r2_branch() { # <dir>: feat/x touches workflows/
  ( cd "$1/work" && echo '// fix' >> workflows/deliver-pipeline.js && git add -A && git commit -qm "fix: r2" && git push -q origin feat/x ) >/dev/null 2>&1
}
r2_prep() { # <name> <first-line> <labels-of-issue-30> -> sets D and the body file $R2_BODY
  D="$(setup "$1")"; mkdir -p "$D/issues"
  printf '%s\n' "$3" > "$D/issues/30.labels"
  R2_BODY="$BASE/$1.md"
  printf '%s\n<!-- acceptance:start -->\n- [x] a\n<!-- acceptance:end -->\n' "$2" > "$R2_BODY"
}
r2_go() { run "$D" "$R2_BODY"; rc=$?; }
R2_ENGINE='{"engineRepo": true, "r2Scope": {"issueType": "bug", "paths": ["workflows/"], "fixtureDir": "fixtures/incidents"}}'
r2_refused() { [ "$rc" -ne 0 ] && grep -qF "FAIL: r2-waiver: $1" "$D/out" && [ ! -s "$D/pushes" ] && ! grep -qE 'pr merge|pr checks' "$D/log"; }

if want r2-empty; then
  r2_prep r2-empty 'Closes #30' 'open type:bug'; : > "$D/issues/30.labels"; r2_main_cfg "$D" "$R2_ENGINE"; r2_branch "$D"; r2_go
  r2_refused 'empty answer reading issue #30' && ok "r2-empty: an empty answer (exit 0) reading the issue refuses, no push, no merge" || bad "r2-empty (rc=$rc): $(tail -3 "$D/out")"
fi

if want gh-form; then
  r2_prep r2-gh-form 'Closes GH-30' 'open type:bug'; r2_main_cfg "$D" "$R2_ENGINE"; r2_branch "$D"; r2_go
  r2_refused 'issue #30 is type:bug' && ok "gh-form: Closes GH-30 is judged by the R2 gate (refused, no fixture)" || bad "gh-form R2 (rc=$rc): $(tail -3 "$D/out")"
  # shellcheck source=../../scripts/lib/merge-gates.sh
  . "$ROOT/scripts/lib/merge-gates.sh"
  got="$(printf 'Closes GH-30\nCloses #31\nFixes o/other#32\n' | issue_refs 'close[sd]?' header | paste -sd, -)"
  [ "$got" = "30,31" ] && ok "gh-form: issue_refs reads GH-30 and #31, never another repository's reference" || bad "gh-form issue_refs: got '$got'"
  got="$(printf 'Closes GH-30\nCloses o/r#31\nCloses o/other#32\n' | issue_refs 'close[sd]?' header o/r | paste -sd, -)"
  [ "$got" = "30,31" ] && ok "gh-form: with a repository, GH-30 and o/r#31 are read, o/other#32 is not" || bad "gh-form issue_refs repo: got '$got'"
fi

if want texts; then
  # the files of the branch carry the words, the entry and the registrations (red on the base: none of them exists there)
  has() { # <label> <file> <literal>
    command grep -qF -- "$3" "$ROOT/$2" && ok "texts: $1" || bad "texts: $1 ($2 lacks '$3')"
  }
  lacks() { # <label> <file> <literal>
    command grep -qF -- "$3" "$ROOT/$2" && bad "texts: $1 ($2 still holds '$3')" || ok "texts: $1"
  }
  has "SKILL.md says a closed issue named only by Refs is not judged" skills/deliver/SKILL.md 'named only by Refs is not judged'
  has "lead-merge.sh header says a closed issue named only by Refs is not judged" scripts/lead-merge.sh 'named only by Refs is not judged'
  lacks "SKILL.md no longer says every issue found is checked" skills/deliver/SKILL.md 'every issue found is checked'
  lacks "lead-merge.sh header no longer says every issue found is checked" scripts/lead-merge.sh 'every issue found is checked'
  has "SKILL.md names the Branch not protected answer" skills/deliver/SKILL.md 'Branch not protected'
  has "consumer-reference.md has the protection-unreadable entry" docs/consumer-reference.md 'protection-unreadable'
  has "consumer-reference.md names the not-enabled line" docs/consumer-reference.md 'gh: Required status checks not enabled (HTTP 404)'
  has "consumer-reference.md names the observed source" docs/consumer-reference.md 'pr0d1r2/pklith/issues/116'
  has "consumer-reference.md says the notice is printed for verdict no only" docs/consumer-reference.md 'require no check (verdict `no`)'
  has "guards.yml runs this suite" .github/workflows/guards.yml 'tests/scripts/test-lead-merge-reads.sh'
  has "counter-tests.tsv registers this suite" tests/counter-tests.tsv 'test-lead-merge-reads.sh'
fi

echo "[lead-merge-reads test] passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
