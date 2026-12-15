#!/usr/bin/env bash
# Regression test for scripts/audit.cjs (the code-quality ratchet, #289). Every case runs the real tools and the real
# configs of this repository against a throwaway git repository under $TMPDIR (audit.cjs lints the repository of its
# cwd): the PR worktree is never written. Each case prints `PASS: <id> <label>`; the ids are what the acceptance
# items grep. Needs `npm ci` and ruff at the version of ruff.toml on PATH.
# Cases: P-30 size budget, P-31 function length (plain, nested, template literal), P-32 naming (identifier, abbreviation,
# file name), P-33 baseline freeze and the hook-name exemption, P-34 ShellCheck (planted warning; direct binary and wrapper fallback), P-35 baseline-vs-origin (raised, bootstrap),
# P-41 slack, P-42 stale key and folder, P-43 suppression comments, P-36 fixtures out of scope, P-37 unreadable file, P-38 default list of guards.cjs, P-39 same verdict line through
# guards.cjs, P-40 clean repo (one line, timing), ruff-missing, ruff-version, baseline-missing, P-07 folder key and rule
# name, P-08 root folders, folder names, forbidden extensions, file names, ignore:, git-ignored paths, P-09 misplaced
# fixtures folder and extensionless shebang script.
# Ends with `[test-audit] status=<ok|fail> passed=<n> failed=<n>`.
set -u
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1
T="$(mktemp -d "${TMPDIR:-/tmp}/test-audit.XXXXXX")"
trap 'rm -rf "$T"' EXIT
PASS_N=0; FAIL_N=0
ok() { echo "PASS: $1"; PASS_N=$((PASS_N + 1)); }
ko() { echo "FAIL: $1"; FAIL_N=$((FAIL_N + 1)); }
NODE="$(command -v node)"
OUT=""; RC=0

gitq() { git -c user.name=t -c user.email=t@t "$@"; }

# mkrepo <name> [baseline-json]: a throwaway repo with a bare origin; sets REPO. With a baseline argument the baseline is
# committed and pushed (origin holds it); without, the baseline `{}` is written after the push (origin has none).
mkrepo() {
  REPO="$T/$1"
  git init -q --bare "$T/$1.git" && git init -q "$REPO" && mkdir -p "$REPO/scripts"
  printf 'seed\n' > "$REPO/seed.md"
  if [ $# -ge 2 ]; then printf '%s\n' "$2" > "$REPO/scripts/audit-baseline.json"; fi
  git -C "$REPO" add -A && gitq -C "$REPO" commit -qm seed && git -C "$REPO" branch -M main \
    && git -C "$REPO" remote add origin "$T/$1.git" && git -C "$REPO" push -q origin main && git -C "$REPO" fetch -q origin main
  if [ $# -lt 2 ]; then printf '{}\n' > "$REPO/scripts/audit-baseline.json"; fi
}

# run_audit <repo>: sets RC and OUT (stdout and stderr).
run_audit() { OUT="$(cd "$1" && "$NODE" "$REPO_ROOT/scripts/audit.cjs" --check 2>&1)"; RC=$?; }
has() { printf '%s\n' "$OUT" | grep -qF -- "$1"; }
# red_with <id> <label> <fixed text>: rc 1 and the text in the output.
red_with() { if [ "$RC" -eq 1 ] && has "$3"; then ok "$1 $2"; else ko "$1 $2 (rc=$RC, wanted '$3') $OUT"; fi; }
green() { if [ "$RC" -eq 0 ]; then ok "$1 $2"; else ko "$1 $2 (rc=$RC) $OUT"; fi; }

# put_lines <file> <prefix> <count>: a file of <count> lines.
put_lines() { awk -v n="$3" -v p="$2" 'BEGIN { for (k = 1; k <= n; k++) print p }' > "$1"; }
# body_lines <count>: <count> statement lines for a JS function body.
body_lines() { awk -v n="$1" 'BEGIN { for (k = 1; k <= n; k++) print "  void 0" }'; }

plant_size() {
  put_lines "$1/big.cjs" '// filler' 601
  put_lines "$1/big.sh" '# filler' 601
  put_lines "$1/big.py" '# filler' 601
}

plant_functions() {
  { echo 'function longOne() {'; body_lines 88; echo '}'; echo 'module.exports = longOne'; } > "$1/plain.cjs"
  { echo 'function outerOne() {'; echo '  const innerOne = () => {'; body_lines 88; echo '  }'; echo '  return innerOne'; echo '}'; echo 'module.exports = outerOne'; } > "$1/nested.cjs"
  { echo 'const text = `a}${[1].map(() => {'; body_lines 88; echo '})}b}`'; echo 'module.exports = text'; } > "$1/template.cjs"
}

plant_naming() {
  printf 'const my_value = 1\nmodule.exports = my_value\n' > "$1/snake.cjs"
  printf 'const cfgPath = 1\nmodule.exports = cfgPath\n' > "$1/cfgpath.cjs"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$1/Foo_bar.sh"
  printf '#!/usr/bin/env bash\nunused=1\n' > "$1/warn.sh"
}

case_plants() {
  mkrepo plants
  plant_size "$REPO"; plant_functions "$REPO"; plant_naming "$REPO"
  run_audit "$REPO"
  if [ "$RC" -eq 1 ] && has 'FAIL: audit: big.cjs max-lines 1 > baseline 0' && has 'FAIL: audit: big.sh max-lines 1 > baseline 0' && has 'FAIL: audit: big.py max-lines 1 > baseline 0'; then ok "P-30 a file over 600 lines outside the baseline is red, named with its rule (.cjs, .sh, .py)"; else ko "P-30 (rc=$RC) $OUT"; fi
  red_with P-31 "a plain 90-line JS function is red" 'FAIL: audit: plain.cjs max-lines-per-function 1 > baseline 0'
  red_with P-31 "a nested 90-line function is counted on its own (outer and inner)" 'FAIL: audit: nested.cjs max-lines-per-function 2 > baseline 0'
  red_with P-32 "a new snake_case identifier is red" 'FAIL: audit: snake.cjs camelcase '
  red_with P-32 "a new cfgPath identifier is red" 'FAIL: audit: cfgpath.cjs unicorn/name-replacements '
  red_with P-32 "a new file Foo_bar.sh is red" 'FAIL: audit: Foo_bar.sh ls-lint:.sh:kebabcase 1 > baseline 0'
  red_with P-34 "a new ShellCheck warning (SC2034) is red" 'FAIL: audit: warn.sh SC2034 1 > baseline 0'
  PLANTS_OUT="$OUT"; PLANTS_RC="$RC"
}

case_template() {
  # The template literal holding `}` and a 90-line arrow function is red (checked on the plants run); a short function whose
  # template literal contains `}` is green.
  mkrepo template
  printf 'function shortOne() {\n  return `}`\n}\nmodule.exports = shortOne\n' > "$REPO/short.cjs"
  run_audit "$REPO"
  if [ "$PLANTS_RC" -eq 1 ] && printf '%s\n' "$PLANTS_OUT" | grep -qF 'FAIL: audit: template.cjs max-lines-per-function 1 > baseline 0' && [ "$RC" -eq 0 ]; then ok "P-31 a 90-line function inside a template literal is red, a short function with } in a template is green"; else ko "P-31 template (rc=$RC) $OUT"; fi
}

case_baseline_freeze() {
  mkrepo freeze
  printf 'const cfg = 1\nmodule.exports = cfg\n' > "$REPO/old.cjs"
  (cd "$REPO" && "$NODE" "$REPO_ROOT/scripts/audit.cjs" --report > scripts/audit-baseline.json)
  run_audit "$REPO"
  green P-33 "a file in the baseline keeping the same findings is green"
  printf 'const cfg = 1\nmodule.exports = cfg\n' > "$REPO/fresh.cjs"
  run_audit "$REPO"
  red_with P-33 "the same identifier in a file outside the baseline is red" 'FAIL: audit: fresh.cjs unicorn/name-replacements '
  mkrepo hooks
  mkdir -p "$REPO/hooks"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$REPO/hooks/PostToolUse-x.sh"
  run_audit "$REPO"
  green P-33 "a hooks/PostToolUse-*.sh file name is exempt"
}

case_unreadable() {
  mkrepo locked
  printf 'module.exports = 1\n' > "$REPO/locked.cjs"; chmod 000 "$REPO/locked.cjs"
  run_audit "$REPO"
  chmod 644 "$REPO/locked.cjs"
  if [ "$(id -u)" -eq 0 ]; then echo "SKIP: P-37 (root reads mode 000)"; ok "P-37 unreadable file (skipped as root)"; return; fi
  red_with P-37 "an unreadable file is red and named" 'FAIL: audit: locked.cjs unreadable'
}

case_clean_and_guards() {
  mkrepo clean
  printf 'module.exports = 1\n' > "$REPO/ok.cjs"
  mkdir -p "$REPO/fixtures"; put_lines "$REPO/fixtures/huge.cjs" '// filler' 2000
  CLEAN="$REPO"
  local started ended direct_out direct_rc
  started=$(date +%s)
  direct_out="$(cd "$CLEAN" && "$NODE" "$REPO_ROOT/scripts/audit.cjs" --check 2>/dev/null)"; direct_rc=$?
  ended=$(date +%s)
  if [ "$direct_rc" -eq 0 ]; then ok "P-36 a 2000-line file under fixtures/ is out of scope"; else ko "P-36 (rc=$direct_rc) $direct_out"; fi
  if [ "$direct_rc" -eq 0 ] && [ "$(printf '%s\n' "$direct_out" | wc -l | tr -d ' ')" -eq 1 ] && printf '%s\n' "$direct_out" | grep -qxE 'PASS: audit: [0-9]+ findings, all under baseline'; then ok "P-40 a clean repo prints exactly one PASS line (elapsed $((ended - started))s)"; else ko "P-40 (rc=$direct_rc) $direct_out"; fi
  local guards_out guards_rc
  guards_out="$(GUARDS_ROOT="$CLEAN" GUARDS_ONLY=audit node scripts/guards.cjs 2>&1)"; guards_rc=$?
  if [ "$direct_rc" -eq 0 ] && [ "$guards_rc" -eq 0 ] && [ -n "$direct_out" ] && [ "$(printf '%s\n' "$guards_out" | grep '^PASS: audit')" = "$direct_out" ]; then ok "P-39 audit.cjs and guards.cjs print the same PASS: audit line"; else ko "P-39 (rc=$guards_rc) $direct_out / $guards_out"; fi
  BOOTSTRAP_OUT="$guards_out"; BOOTSTRAP_RC="$guards_rc"
}

case_origin() {
  mkrepo raised '{"a.sh":{"max-lines":1}}'
  printf '{"a.sh":{"max-lines":2}}\n' > "$REPO/scripts/audit-baseline.json"
  local only_out only_rc default_out default_rc
  only_out="$(GUARDS_ROOT="$REPO" GUARDS_ONLY=audit node scripts/guards.cjs 2>&1)"; only_rc=$?
  default_out="$(GUARDS_ROOT="$REPO" node scripts/guards.cjs 2>&1)"; default_rc=$?
  local wanted='FAIL: audit: baseline-vs-origin a.sh max-lines 2 > origin/main 1'
  if [ "$only_rc" -ne 0 ] && printf '%s\n' "$only_out" | grep -qF "$wanted" && [ "$BOOTSTRAP_RC" -eq 0 ] && printf '%s\n' "$BOOTSTRAP_OUT" | grep -qxF 'SKIP: baseline-vs-origin (no base baseline)'; then ok "P-35 a baseline raised vs origin/main is red; with no base baseline the check is skipped"; else ko "P-35 (rc=$only_rc/$BOOTSTRAP_RC) $only_out $BOOTSTRAP_OUT"; fi
  if [ "$default_rc" -ne 0 ] && printf '%s\n' "$default_out" | grep -qF "$wanted"; then ok "P-38 the default list of guards.cjs runs the audit check"; else ko "P-38 (rc=$default_rc) $default_out"; fi
}

case_slack_stale() {
  mkrepo slack '{"warn.sh":{"SC2034":1}}'
  printf '#!/usr/bin/env bash\nunused=1\n' > "$REPO/warn.sh"
  run_audit "$REPO"
  green P-41 "a baseline count equal to the real count is green: no slack"
  printf '{"warn.sh":{"SC2034":3}}\n' > "$REPO/scripts/audit-baseline.json"
  run_audit "$REPO"
  red_with P-41 "a baseline count above the real count is red, named as slack" 'FAIL: audit: warn.sh SC2034 slack 1 < baseline 3'
  mkrepo stale '{"gone.sh":{"max-lines":1}}'
  run_audit "$REPO"
  red_with P-42 "a key naming an absent file is red, named as a stale key" 'FAIL: audit: gone.sh stale baseline key'
  mkrepo folder '{"docs":{}}'
  mkdir "$REPO/docs"
  run_audit "$REPO"
  green P-42 "a key naming an existing folder is not stale"
}

case_suppression() {
  mkrepo suppression
  printf '%s\n' '// eslint-''disable-next-line no-undef' 'module.exports = 1' > "$REPO/sup-eslint.cjs"
  printf 'import os  # noqa: F401\n' > "$REPO/sup_noqa.py"
  printf '%s\n' '#!/usr/bin/env bash' '# shellcheck ''disable=SC2034' 'unused=1' > "$REPO/sup-shell.sh"
  run_audit "$REPO"
  if [ "$RC" -eq 1 ] && has 'FAIL: audit: sup-eslint.cjs suppression 1 > baseline 0' && has 'FAIL: audit: sup_noqa.py suppression 1 > baseline 0' && has 'FAIL: audit: sup-shell.sh suppression 1 > baseline 0'; then ok "P-43 an eslint, a noqa and a shellcheck suppression comment are each counted as suppression"; else ko "P-43 (rc=$RC) $OUT"; fi
  (cd "$REPO" && "$NODE" "$REPO_ROOT/scripts/audit.cjs" --report > "$T/suppression-baseline.json") && cp "$T/suppression-baseline.json" "$REPO/scripts/audit-baseline.json"
  run_audit "$REPO"
  green P-43 "the frozen suppression baseline is green"
  mkrepo notcomment
  printf "const text = 'eslint-disable'\nmodule.exports = text\n" > "$REPO/not-comment.cjs"
  printf '#!/usr/bin/env bash\necho noqa\n' > "$REPO/not-comment.sh"
  run_audit "$REPO"
  green P-43 "strings that are not comments count 0"
}

case_tool_setup() {
  local bin="$T/nobin"
  mkdir -p "$bin" && ln -s "$NODE" "$bin/node" && ln -s "$(command -v git)" "$bin/git"
  OUT="$(cd "$CLEAN" && PATH="$bin" "$NODE" "$REPO_ROOT/scripts/audit.cjs" --check 2>&1)"; RC=$?
  red_with ruff-missing "ruff off PATH exits 1 naming ruff" 'FAIL: audit: ruff not found'
  mkdir -p "$T/fakeruff" && printf '#!/bin/sh\necho "ruff 0.0.1"\n' > "$T/fakeruff/ruff" && chmod +x "$T/fakeruff/ruff"
  OUT="$(cd "$CLEAN" && PATH="$T/fakeruff:$PATH" "$NODE" "$REPO_ROOT/scripts/audit.cjs" --check 2>&1)"; RC=$?
  red_with ruff-version "a ruff at another version exits 1 naming it" 'FAIL: audit: ruff 0.0.1 != required'
  mkrepo nobaseline && rm -f "$REPO/scripts/audit-baseline.json"
  run_audit "$REPO"
  red_with baseline-missing "no baseline file exits 1 naming it" 'FAIL: audit: scripts/audit-baseline.json missing or invalid'
}

# put_file <path>...: an empty-ish file, parents created.
put_file() { local f; for f in "$@"; do mkdir -p "$(dirname "$f")" && printf 'x\n' > "$f"; done; }

case_layout() {
  mkrepo newdir; put_file "$REPO/newdir/x.md"; run_audit "$REPO"
  red_with P-08 "a new root folder newdir is red, named" 'FAIL: audit: newdir ls-lint:.dir:regex 1 > baseline 0'
  mkrepo baddir; put_file "$REPO/Bad_Dir/x.md"; run_audit "$REPO"
  red_with P-08 "a folder Bad_Dir/ is red, named" 'FAIL: audit: Bad_Dir ls-lint:.dir:regex 1 > baseline 0'
  local dir_out="$OUT"
  mkrepo forbidden; put_file "$REPO/agents/x.txt"; run_audit "$REPO"
  red_with P-08 "a forbidden extension (agents/x.txt) is red, named" 'FAIL: audit: agents ls-lint:.txt:exists:0 1 > baseline 0'
  if printf '%s\n%s\n' "$dir_out" "$OUT" | grep -qF 'Bad_Dir ls-lint:.dir:regex' && has 'agents ls-lint:.txt:exists:0' && ! has '(found' && ! printf '%s\n' "$dir_out" | grep -qF -e '(found' -e 'regex:('; then ok "P-07 a directory violation is keyed by the folder path, rule name without (found N) and without the regex"; else ko "P-07 $dir_out $OUT"; fi
  mkrepo foobar; put_file "$REPO/docs/Foo_bar.md"; run_audit "$REPO"
  local name_rc="$RC" name_out="$OUT"
  mkrepo rootdocs; put_file "$REPO/README.md" "$REPO/CODE_OF_CONDUCT.md"; run_audit "$REPO"
  if [ "$name_rc" -eq 1 ] && printf '%s\n' "$name_out" | grep -qF 'FAIL: audit: docs/Foo_bar.md ls-lint:.md:kebabcase 1 > baseline 0' && [ "$RC" -eq 0 ]; then ok "P-08 docs/Foo_bar.md is red, README.md and CODE_OF_CONDUCT.md are green"; else ko "P-08 Foo_bar (rc=$name_rc/$RC) $name_out $OUT"; fi
}

case_layout_extra() {
  mkrepo exceptions
  put_file "$REPO/.claude/x.md" "$REPO/.claude-plugin/x.md" "$REPO/.devcontainer/x.md" "$REPO/.githooks/x.md" \
    "$REPO/.github/ISSUE_TEMPLATE/x.md" "$REPO/hooks/SessionStart/inject_stub.py" "$REPO/plugins/backlog/.claude-plugin/x.md"
  run_audit "$REPO"
  local accepted_rc="$RC" accepted_out="$OUT"
  put_file "$REPO/.claude/Bad_Dir/x.md"; run_audit "$REPO"
  if [ "$accepted_rc" -eq 0 ] && [ "$RC" -eq 1 ] && has '.claude/Bad_Dir ls-lint:.dir:'; then ok "P-08 the 8 declared directory exceptions are accepted"; else ko "P-08 exceptions (rc=$accepted_rc/$RC) $accepted_out $OUT"; fi
  mkrepo ignored
  put_file "$REPO/.pipeline/Bad_Dir/x.md" "$REPO/node_modules/Bad_X/y.md" "$REPO/.venv/Bad_Z/a.md" "$REPO/.probes/Bad_V/b.md" \
    "$REPO/evals/results/Bad_Y/z.md" "$REPO/.claude/.backlog-snapshots/Bad_W/c.md" "$REPO/scripts/__pycache__/Bad_File.pyc" \
    "$REPO/x.log" "$REPO/.DS_Store" "$REPO/.claude/settings.local.json" "$REPO/.claude/pipeline.config.local.json"
  run_audit "$REPO"
  green P-08 "paths named by ignore: are not audited"
  mkrepo gitignored
  printf 'Ignored_Dir/\n' > "$REPO/.gitignore"; put_file "$REPO/Ignored_Dir/x.md"
  run_audit "$REPO"
  green P-08 "a folder ignored by git is not audited"
}

case_fixtures_and_shebang() {
  mkrepo misplaced; put_file "$REPO/scripts/fixtures/data.json"; run_audit "$REPO"
  local misplaced_rc="$RC" misplaced_out="$OUT"
  mkrepo allowed; put_file "$REPO/fixtures/a.cjs" "$REPO/plugins/backlog/tests/fixtures/Bad_Name.json"; run_audit "$REPO"
  if [ "$misplaced_rc" -eq 1 ] && printf '%s\n' "$misplaced_out" | grep -qF 'FAIL: audit: scripts/fixtures fixtures-location 1 > baseline 0' && [ "$RC" -eq 0 ]; then ok "P-09 scripts/fixtures/ is red naming the fixtures segment; fixtures/ and plugins/backlog/tests/fixtures/ stay green"; else ko "P-09 fixtures (rc=$misplaced_rc/$RC) $misplaced_out $OUT"; fi
  mkrepo shebang; printf '#!/bin/sh\nunused=1\n' > "$REPO/tool"; run_audit "$REPO"
  local shebang_rc="$RC" shebang_out="$OUT"
  mkrepo plaintext; printf 'unused=1\n' > "$REPO/notes"; run_audit "$REPO"
  if [ "$shebang_rc" -eq 1 ] && printf '%s\n' "$shebang_out" | grep -qF 'FAIL: audit: tool SC2034 1 > baseline 0' && [ "$RC" -eq 0 ]; then ok "P-09 an extensionless #!/bin/sh script with a ShellCheck warning is red, named"; else ko "P-09 shebang (rc=$shebang_rc/$RC) $shebang_out $OUT"; fi
}

# fake_shellcheck <path> <code> <mode>: a stand-in shellcheck reporting one SC<code> warning on a.sh.
fake_shellcheck() {
  mkdir -p "$(dirname "$1")"
  printf '#!/bin/sh\necho '"'"'{"comments":[{"file":"a.sh","code":%s,"level":"warning","message":"x"}]}'"'"'\nexit 1\n' "$2" > "$1"
  chmod "$3" "$1"
}

case_shellcheck_binary() {
  local root="$T/toolroot" direct="$T/toolroot/node_modules/shellcheck/bin/shellcheck" tool
  mkdir -p "$root/scripts" "$root/node_modules/.bin"
  cp "$REPO_ROOT/scripts/audit.cjs" "$root/scripts/audit.cjs"
  cp "$REPO_ROOT/ruff.toml" "$REPO_ROOT/.ls-lint.yml" "$REPO_ROOT/eslint.config.js" "$root/"
  for tool in eslint ls-lint; do ln -s "$REPO_ROOT/node_modules/.bin/$tool" "$root/node_modules/.bin/$tool"; done
  fake_shellcheck "$root/node_modules/.bin/shellcheck" 9002 755
  mkrepo scbin
  printf '#!/usr/bin/env bash\nexit 0\n' > "$REPO/a.sh"
  fake_shellcheck "$direct" 9001 555
  OUT="$(cd "$REPO" && "$NODE" "$root/scripts/audit.cjs" --report 2>&1)"; RC=$?
  if has SC9001 && ! has SC9002; then ok "P-34 the vendored shellcheck binary is run directly while the wrapper exists"; else ko "P-34 direct (rc=$RC) $OUT"; fi
  chmod 644 "$direct"
  OUT="$(cd "$REPO" && "$NODE" "$root/scripts/audit.cjs" --report 2>&1)"; RC=$?
  if has SC9002 && ! has SC9001; then ok "P-34 a vendored binary without the execute bit falls back to the wrapper"; else ko "P-34 non-executable (rc=$RC) $OUT"; fi
  rm -f "$direct"
  OUT="$(cd "$REPO" && "$NODE" "$root/scripts/audit.cjs" --report 2>&1)"; RC=$?
  if has SC9002 && ! has SC9001; then ok "P-34 with no vendored binary the wrapper is used"; else ko "P-34 wrapper (rc=$RC) $OUT"; fi
}

case_plants
case_template
case_baseline_freeze
case_unreadable
case_clean_and_guards
case_origin
case_slack_stale
case_suppression
case_layout
case_layout_extra
case_fixtures_and_shebang
case_tool_setup
case_shellcheck_binary

RESULT=ok; [ "$FAIL_N" -eq 0 ] || RESULT=fail
echo "[test-audit] status=${RESULT} passed=${PASS_N} failed=${FAIL_N}"
[ "$FAIL_N" -eq 0 ]
