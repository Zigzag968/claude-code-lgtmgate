#!/usr/bin/env bash
# Self-test of scripts/config-check.cjs (#398, #769, #770) and of the config warning of
# hooks/SessionStart/inject_stub.py. Everything runs in $TMPDIR; nothing is written in the repository.
# bash 3.2 compatible. Trailer: [test-config-check] status=<ok|fail> passed=<n> failed=<n>
set -u
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
cd "$(dirname "$0")/../.." || exit 1
ROOT=$(pwd)
CC="$ROOT/scripts/config-check.cjs"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/config-check-selftest.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# run <file> : output in $TMP/out, exit code in $rc
run() { node "$CC" "$1" > "$TMP/out" 2>&1; rc=$?; }
last() { tail -n 1 "$TMP/out"; }
has() { grep -qF -- "$1" "$TMP/out"; }

# S1 complete
printf '{"minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":".claude/lgtmgate"}' > "$TMP/s1.json"
run "$TMP/s1.json"
if [ "$rc" -eq 0 ] && [ "$(last)" = "[config-check] status=ok retired=0 missing=0" ] && ! has 'warn:'; then ok "S1 complete config is quiet"; else bad "S1 rc=$rc $(cat "$TMP/out")"; fi

# S2 complete via agentContext
printf '{"minPluginVersion":"1.3.0","replayPrepare":"true","agentContext":{"*":["a.md"]}}' > "$TMP/s2.json"
run "$TMP/s2.json"
if [ "$rc" -eq 0 ] && [ "$(last)" = "[config-check] status=ok retired=0 missing=0" ] && ! has 'warn:'; then ok "S2 agentContext counts as the conventions key"; else bad "S2 rc=$rc $(cat "$TMP/out")"; fi

# S3 stale
printf '{"conventionsRule":"x.md"}' > "$TMP/s3.json"
run "$TMP/s3.json"
if [ "$rc" -eq 0 ] && has 'conventionsRule' && has 'agentContext or projectSpecifics' && has 'minPluginVersion' && has '/lgtmgate:init' && [ "$(last)" = "[config-check] status=warn retired=1 missing=2" ]; then ok "S3 stale config names the retired and missing keys"; else bad "S3 rc=$rc $(cat "$TMP/out")"; fi

# S4 only minPluginVersion missing
printf '{"projectSpecifics":".claude/lgtmgate","replayPrepare":"true"}' > "$TMP/s4.json"
run "$TMP/s4.json"
if [ "$rc" -eq 0 ] && has 'minPluginVersion' && ! has 'agentContext or projectSpecifics' && [ "$(last)" = "[config-check] status=warn retired=0 missing=1" ]; then ok "S4 one missing key"; else bad "S4 rc=$rc $(cat "$TMP/out")"; fi

# S5 unreadable JSON
printf '{not json' > "$TMP/s5.json"
run "$TMP/s5.json"
if [ "$rc" -eq 0 ] && [ "$(grep -c '^warn:' "$TMP/out")" = 1 ] && [ "$(last)" = "[config-check] status=warn retired=0 missing=0" ]; then ok "S5 unreadable JSON is one warn line"; else bad "S5 rc=$rc $(cat "$TMP/out")"; fi

# S6 absent file
run "$TMP/does-not-exist.json"
if [ "$rc" -eq 0 ] && [ "$(grep -c '^warn:' "$TMP/out")" = 1 ] && [ "$(last)" = "[config-check] status=warn retired=0 missing=0" ]; then ok "S6 absent file is one warn line"; else bad "S6 rc=$rc $(cat "$TMP/out")"; fi

# S7 blank values count as missing; an array is not an object
printf '{"agentContext":{},"projectSpecifics":"","minPluginVersion":"  "}' > "$TMP/s7a.json"
run "$TMP/s7a.json"
A=$(last); RA=$rc
printf '[]' > "$TMP/s7b.json"
run "$TMP/s7b.json"
if [ "$RA" -eq 0 ] && [ "$rc" -eq 0 ] && [ "$A" = "[config-check] status=warn retired=0 missing=2" ] && [ "$(last)" = "[config-check] status=warn retired=0 missing=0" ] && has 'not a readable JSON object'; then ok "S7 blank values are missing, [] is not an object"; else bad "S7 [$A] [$(cat "$TMP/out")]"; fi

# S8 retired key states its effect and its gesture
printf '{"conventionsRule":"x.md","minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":".claude/lgtmgate"}' > "$TMP/s8.json"
run "$TMP/s8.json"
if [ "$rc" -eq 0 ] && has 'reaches no agent' && has 'fix before the run: replace it with agentContext["*"]' && [ "$(last)" = "[config-check] status=warn retired=1 missing=0" ]; then ok "S8 retired key says effect and gesture"; else bad "S8 rc=$rc $(cat "$TMP/out")"; fi

# S9 both recommended keys missing: the conventions line asks for a fix
printf '{}' > "$TMP/s9.json"
run "$TMP/s9.json"
if [ "$rc" -eq 0 ] && grep -F 'agentContext or projectSpecifics' "$TMP/out" | grep -qF 'fix before the run' && has '/lgtmgate:init' && ! has 'warn: run /lgtmgate:init and choose'; then ok "S9 missing conventions key asks for a fix before the run"; else bad "S9 rc=$rc $(cat "$TMP/out")"; fi

# S10 only minPluginVersion missing: no effect on the run
run "$TMP/s4.json"
if [ "$rc" -eq 0 ] && grep -F 'minPluginVersion' "$TMP/out" | grep -qF 'no effect on the run' && ! has 'fix before the run'; then ok "S10 missing minPluginVersion has no effect on the run"; else bad "S10 rc=$rc $(cat "$TMP/out")"; fi

# S11 absent file: one warn line with the gesture
run "$TMP/does-not-exist.json"
if [ "$rc" -eq 0 ] && [ "$(grep -c '^warn:' "$TMP/out")" = 1 ] && has 'fix before the run: run /lgtmgate:init'; then ok "S11 absent file asks for init before the run"; else bad "S11 rc=$rc $(cat "$TMP/out")"; fi

# S12-S16 (#467): preflight.envSymlink required (or absent) with no .env file in the repository
CONV='"minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":".claude/lgtmgate"'
mkdir -p "$TMP/e1/.claude" "$TMP/e2/.claude" "$TMP/e3/.claude" "$TMP/e4/.claude"
printf '{%s,"preflight":{"envSymlink":"required"}}' "$CONV" > "$TMP/e1/.claude/pipeline.config.json"
run "$TMP/e1/.claude/pipeline.config.json"
if [ "$rc" -eq 0 ] && has 'preflight.envSymlink' && has '"ignore"' && has 'fix before the run' && [ "$(last)" = "[config-check] status=warn retired=0 missing=0" ]; then ok "S12 required without .env warns with the remedy"; else bad "S12 rc=$rc $(cat "$TMP/out")"; fi

: > "$TMP/e1/.env"
run "$TMP/e1/.claude/pipeline.config.json"
if [ "$rc" -eq 0 ] && ! has 'preflight.envSymlink' && [ "$(last)" = "[config-check] status=ok retired=0 missing=0" ]; then ok "S13 required with a .env is quiet"; else bad "S13 rc=$rc $(cat "$TMP/out")"; fi

printf '{%s,"preflight":{"envSymlink":"ignore"}}' "$CONV" > "$TMP/e2/.claude/pipeline.config.json"
run "$TMP/e2/.claude/pipeline.config.json"
if [ "$rc" -eq 0 ] && ! has 'preflight.envSymlink' && [ "$(last)" = "[config-check] status=ok retired=0 missing=0" ]; then ok "S14 ignore without .env is quiet"; else bad "S14 rc=$rc $(cat "$TMP/out")"; fi

printf '{%s}' "$CONV" > "$TMP/e3/.claude/pipeline.config.json"
run "$TMP/e3/.claude/pipeline.config.json"
if [ "$rc" -eq 0 ] && has 'preflight.envSymlink' && [ "$(last)" = "[config-check] status=warn retired=0 missing=0" ]; then ok "S15 absent key without .env warns (engine default is required)"; else bad "S15 rc=$rc $(cat "$TMP/out")"; fi

E4M="$TMP/e4main"; mkdir -p "$E4M/.git/worktrees/wt"
: > "$E4M/.env"
printf 'gitdir: %s/.git/worktrees/wt\n' "$E4M" > "$TMP/e4/.git"
printf '{%s}' "$CONV" > "$TMP/e4/.claude/pipeline.config.json"
run "$TMP/e4/.claude/pipeline.config.json"
if [ "$rc" -eq 0 ] && ! has 'preflight.envSymlink' && [ "$(last)" = "[config-check] status=ok retired=0 missing=0" ]; then ok "S16 linked worktree uses the .env of the main checkout"; else bad "S16 rc=$rc $(cat "$TMP/out")"; fi

# S17 (#769, #770): the stale consumer fixture reports every stale finding
run "$ROOT/fixtures/config-check/stale/.claude/pipeline.config.json"
if [ "$rc" -eq 0 ] && has 'retired key conventionsRule' && has 'rule file rules/refused.md is refused as agent context (at-line' && has 'commands.test is not a command' && has 'preflight.envSymlink' && has 'fix before the run' && [ "$(last)" = "[config-check] status=warn retired=1 missing=0" ]; then ok "S17 stale fixture reports the four findings"; else bad "S17 rc=$rc $(cat "$TMP/out")"; fi

# S18 commands.test that is not a command
S18=1
for v in 'N/A no tests' 'n/a' '  '; do
  printf '{"commands":{"test":"%s"},"minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":"x"}' "$v" > "$TMP/t.json"
  run "$TMP/t.json"
  if [ "$rc" -ne 0 ] || ! has 'commands.test is not a command' || ! has 'fix before the run'; then S18=0; echo "S18 value [$v]: $(cat "$TMP/out")"; fi
done
if [ "$S18" -eq 1 ]; then ok "S18 N/A and blank commands.test warn"; else bad "S18"; fi

# S19 real commands and an absent key are quiet
S19=1
for v in 'npm test' 'bash tests/run.sh'; do
  printf '{"commands":{"test":"%s"},"minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":"x"}' "$v" > "$TMP/t.json"
  run "$TMP/t.json"
  if [ "$rc" -ne 0 ] || has 'commands.test' || [ "$(last)" != "[config-check] status=ok retired=0 missing=0" ]; then S19=0; echo "S19 value [$v]: $(cat "$TMP/out")"; fi
done
printf '{"minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":"x"}' > "$TMP/t.json"
run "$TMP/t.json"
if [ "$rc" -ne 0 ] || has 'commands.test'; then S19=0; fi
if [ "$S19" -eq 1 ]; then ok "S19 real commands and absent key are quiet"; else bad "S19"; fi

# S20 a clean rule file is quiet
mkdir -p "$TMP/r1/.claude" "$TMP/r1/rules"
printf '# Rules\n\nKeep functions short.\n' > "$TMP/r1/rules/ok.md"
: > "$TMP/r1/.env"
printf '{"minPluginVersion":"1.3.0","replayPrepare":"true","agentContext":{"*":["rules/ok.md"]}}' > "$TMP/r1/.claude/pipeline.config.json"
run "$TMP/r1/.claude/pipeline.config.json"
if [ "$rc" -eq 0 ] && ! has 'rule file' && [ "$(last)" = "[config-check] status=ok retired=0 missing=0" ]; then ok "S20 clean rule file is quiet"; else bad "S20 rc=$rc $(cat "$TMP/out")"; fi

# S21 a missing rule file and unsafe paths are quiet
printf '{"minPluginVersion":"1.3.0","replayPrepare":"true","agentContext":{"*":["rules/missing.md","/etc/passwd.md","../x.md","a//b.md"]}}' > "$TMP/r1/.claude/pipeline.config.json"
run "$TMP/r1/.claude/pipeline.config.json"
if [ "$rc" -eq 0 ] && ! has 'rule file' && [ "$(last)" = "[config-check] status=ok retired=0 missing=0" ]; then ok "S21 missing and unsafe rule paths are quiet"; else bad "S21 rc=$rc $(cat "$TMP/out")"; fi

# S22 a projectSpecifics folder reports only its refused file
mkdir -p "$TMP/r2/.claude" "$TMP/r2/specifics"
: > "$TMP/r2/.env"
printf '@not-allowed-here\n' > "$TMP/r2/specifics/shared.md"
printf '# Notes\n' > "$TMP/r2/specifics/notes.md"
printf '{"minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":"specifics"}' > "$TMP/r2/.claude/pipeline.config.json"
run "$TMP/r2/.claude/pipeline.config.json"
if [ "$rc" -eq 0 ] && has 'rule file specifics/shared.md is refused' && ! has 'notes.md'; then ok "S22 only the refused shared.md is reported"; else bad "S22 rc=$rc $(cat "$TMP/out")"; fi

# hook cases
hook() { CLAUDE_PLUGIN_ROOT="$2" CLAUDE_PROJECT_DIR="$1" python3 "$ROOT/hooks/SessionStart/inject_stub.py" > "$TMP/hook.json" 2>/dev/null; hrc=$?; }
P="$TMP/proj"; mkdir -p "$P/.claude"
: > "$P/.env"
printf '{"conventionsRule":"x.md"}' > "$P/.claude/pipeline.config.json"
hook "$P" "$ROOT"
if [ "$hrc" -eq 0 ] && grep -q 'conventionsRule' "$TMP/hook.json" && ! grep -q 'pipeline ready to use' "$TMP/hook.json"; then ok "H1 hook names the retired key"; else bad "H1 rc=$hrc"; fi

printf '{"minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":".claude/lgtmgate"}' > "$P/.claude/pipeline.config.json"
hook "$P" "$ROOT"
if [ "$hrc" -eq 0 ] && ! grep -q 'conventionsRule' "$TMP/hook.json" && ! grep -q 'out of date' "$TMP/hook.json" && grep -q 'pipeline ready to use' "$TMP/hook.json"; then ok "H2 hook is quiet on a complete config"; else bad "H2 rc=$hrc"; fi

printf '{"conventionsRule":"x.md"}' > "$P/.claude/pipeline.config.json"
mkdir -p "$TMP/empty-root"
hook "$P" "$TMP/empty-root"
if [ "$hrc" -eq 0 ] && grep -q 'pipeline ready to use' "$TMP/hook.json"; then ok "H3 missing script fails silently"; else bad "H3 rc=$hrc"; fi

# H4-H6: loaded plugin version and marketplace (fixture root laid out like the plugin cache)
CR="$TMP/data/plugins/cache/market-stable-beta/lgtmgate/9.9.9"
mkdir -p "$CR/.claude-plugin"
printf '{"name":"lgtmgate","version":"9.9.9"}' > "$CR/.claude-plugin/plugin.json"
printf '{"minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":".claude/lgtmgate"}' > "$P/.claude/pipeline.config.json"
rm -f "$P/.claude/settings.json" "$P/.claude/settings.local.json"
hook "$P" "$CR"
if [ "$hrc" -eq 0 ] && grep -qF 'Loaded plugin: lgtmgate 9.9.9 from marketplace market-stable-beta.' "$TMP/hook.json" && ! grep -q 'WARNING' "$TMP/hook.json"; then ok "H4 hook names the loaded version and marketplace"; else bad "H4 rc=$hrc $(cat "$TMP/hook.json")"; fi

printf '{"enabledPlugins":{"lgtmgate@market-stable":true}}' > "$P/.claude/settings.json"
hook "$P" "$CR"
W1=0; grep -qF 'enable lgtmgate@market-stable but this session loaded lgtmgate 9.9.9 from market-stable-beta' "$TMP/hook.json" && W1=1
rm -f "$P/.claude/settings.json"
printf '{"enabledPlugins":{"lgtmgate@market-stable":true}}' > "$P/.claude/settings.local.json"
hook "$P" "$CR"
W2=0; grep -qF 'enable lgtmgate@market-stable but' "$TMP/hook.json" && W2=1
printf '{"enabledPlugins":{"lgtmgate@market-stable-beta":true,"lgtmgate@market-stable":false}}' > "$P/.claude/settings.local.json"
hook "$P" "$CR"
W3=0; grep -q 'WARNING' "$TMP/hook.json" && W3=1
if [ "$W1" -eq 1 ] && [ "$W2" -eq 1 ] && [ "$W3" -eq 0 ] && [ "$hrc" -eq 0 ]; then ok "H5 warning only for another marketplace"; else bad "H5 W1=$W1 W2=$W2 W3=$W3"; fi

mkdir -p "$TMP/nomanifest"
printf '{not json' > "$P/.claude/settings.json"
printf '[1,2]' > "$P/.claude/settings.local.json"
hook "$P" "$TMP/nomanifest"
R1=$hrc; M1=0; grep -q 'pipeline ready to use' "$TMP/hook.json" && grep -qF 'version unknown' "$TMP/hook.json" && M1=1
printf '{"enabledPlugins":["x"]}' > "$P/.claude/settings.json"
hook "$P" "$CR"
if [ "$R1" -eq 0 ] && [ "$M1" -eq 1 ] && [ "$hrc" -eq 0 ] && grep -q 'pipeline ready to use' "$TMP/hook.json" && ! grep -q 'WARNING' "$TMP/hook.json"; then ok "H6 hook stays fail-open on odd manifest and settings"; else bad "H6 R1=$R1 M1=$M1 hrc=$hrc"; fi

# H7-H10: effective settings across a linked worktree (hand-built fixtures, no git needed)
MAIN="$TMP/main"; WT="$TMP/wt"
mkdir -p "$MAIN/.git/worktrees/wt" "$MAIN/.claude" "$WT/.claude"
: > "$MAIN/.env"
printf '../..' > "$MAIN/.git/worktrees/wt/commondir"
printf 'gitdir: %s/.git/worktrees/wt\n' "$MAIN" > "$WT/.git"
printf '{"minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":".claude/lgtmgate"}' > "$WT/.claude/pipeline.config.json"
printf '{"enabledPlugins":{"lgtmgate@market-stable":true}}' > "$WT/.claude/settings.json"
printf '{"enabledPlugins":{"lgtmgate@market-stable":false,"lgtmgate@market-stable-beta":true}}' > "$MAIN/.claude/settings.local.json"
hook "$WT" "$CR"
if [ "$hrc" -eq 0 ] && grep -q 'pipeline ready to use' "$TMP/hook.json" && ! grep -q 'WARNING' "$TMP/hook.json"; then ok "H7 main checkout local false silences the worktree warning"; else bad "H7 rc=$hrc $(cat "$TMP/hook.json")"; fi

printf '{"enabledPlugins":{"lgtmgate@market-stable":true}}' > "$MAIN/.claude/settings.json"
printf '{"minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":".claude/lgtmgate"}' > "$MAIN/.claude/pipeline.config.json"
hook "$MAIN" "$CR"
if [ "$hrc" -eq 0 ] && grep -q 'pipeline ready to use' "$TMP/hook.json" && ! grep -q 'WARNING' "$TMP/hook.json"; then ok "H8 local false over shared true in the main checkout gives no warning"; else bad "H8 rc=$hrc $(cat "$TMP/hook.json")"; fi

rm -f "$MAIN/.claude/settings.local.json"
hook "$WT" "$CR"
if [ "$hrc" -eq 0 ] && grep -q 'WARNING' "$TMP/hook.json" && grep -qF "plugin root $CR" "$TMP/hook.json" && grep -qF '/plugin' "$TMP/hook.json" && ! grep -q 'plugin-versions.sh' "$TMP/hook.json" && ! grep -q 'claude plugin list' "$TMP/hook.json"; then ok "H9 worktree without override warns with the plugin root and /plugin"; else bad "H9 rc=$hrc $(cat "$TMP/hook.json")"; fi

printf 'garbage' > "$WT/.git"
: > "$WT/.env"
hook "$WT" "$CR"
G1=$hrc; G2=0; grep -q 'WARNING' "$TMP/hook.json" && grep -q 'pipeline ready to use' "$TMP/hook.json" && G2=1
printf 'gitdir: %s/.git/worktrees/nocommon\n' "$MAIN" > "$WT/.git"
mkdir -p "$MAIN/.git/worktrees/nocommon"
hook "$WT" "$CR"
if [ "$G1" -eq 0 ] && [ "$G2" -eq 1 ] && [ "$hrc" -eq 0 ] && grep -q 'WARNING' "$TMP/hook.json" && grep -q 'pipeline ready to use' "$TMP/hook.json"; then ok "H10 hook stays fail-open on a malformed .git file or missing commondir"; else bad "H10 G1=$G1 G2=$G2 hrc=$hrc"; fi

# H11-H14: .pipeline/ ignore hint (temporary git repository, never the real one)
PYBIN="$(command -v python3)"
GP="$TMP/gitproj"; mkdir -p "$GP/.claude"
: > "$GP/.env"
printf '{"minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":".claude/lgtmgate"}' > "$GP/.claude/pipeline.config.json"
GIT_CONFIG_GLOBAL=/dev/null git init -q "$GP"
GIT_CONFIG_GLOBAL=/dev/null hook "$GP" "$ROOT"
if [ "$hrc" -eq 0 ] && grep -qF 'Fast launches by reference are not used' "$TMP/hook.json" && grep -qF '.pipeline/' "$TMP/hook.json"; then ok "H11 hook hints when .pipeline/ is not ignored"; else bad "H11 rc=$hrc $(cat "$TMP/hook.json")"; fi

printf '.pipeline/\n' > "$GP/.gitignore"
GIT_CONFIG_GLOBAL=/dev/null hook "$GP" "$ROOT"
if [ "$hrc" -eq 0 ] && ! grep -qF 'Fast launches by reference are not used' "$TMP/hook.json" && grep -q 'pipeline ready to use' "$TMP/hook.json"; then ok "H12 hook is quiet when .pipeline/ is ignored"; else bad "H12 rc=$hrc $(cat "$TMP/hook.json")"; fi

NG="$TMP/nogit"; mkdir -p "$NG/.claude"
: > "$NG/.env"
printf '{"minPluginVersion":"1.3.0","replayPrepare":"true","projectSpecifics":".claude/lgtmgate"}' > "$NG/.claude/pipeline.config.json"
GIT_CEILING_DIRECTORIES="$TMP" hook "$NG" "$ROOT"
if [ "$hrc" -eq 0 ] && ! grep -qF 'Fast launches by reference are not used' "$TMP/hook.json" && grep -q 'pipeline ready to use' "$TMP/hook.json"; then ok "H13 hook is quiet outside a git repository"; else bad "H13 rc=$hrc $(cat "$TMP/hook.json")"; fi

rm -f "$GP/.gitignore"
mkdir -p "$TMP/nogit-bin"
CLAUDE_PLUGIN_ROOT="$ROOT" CLAUDE_PROJECT_DIR="$GP" PATH="$TMP/nogit-bin" "$PYBIN" "$ROOT/hooks/SessionStart/inject_stub.py" > "$TMP/hook.json" 2>/dev/null; hrc=$?
if [ "$hrc" -eq 0 ] && ! grep -qF 'Fast launches by reference are not used' "$TMP/hook.json" && grep -q 'pipeline ready to use' "$TMP/hook.json"; then ok "H14 hook is quiet when git is missing"; else bad "H14 rc=$hrc $(cat "$TMP/hook.json")"; fi

# S23 (#826) replayPrepare absent or blank warns (a line, no refusal, exit 0, counter unchanged); a set one is quiet
printf '{"minPluginVersion":"1.3.0","projectSpecifics":".claude/lgtmgate"}' > "$TMP/s23a.json"
run "$TMP/s23a.json"; RA=$rc; LA=$(last); HA=0; has 'replayPrepare' && has 'fix before the run' && HA=1
printf '{"minPluginVersion":"1.3.0","projectSpecifics":".claude/lgtmgate","replayPrepare":"  "}' > "$TMP/s23b.json"
run "$TMP/s23b.json"; RB=$rc; LB=$(last); HB=0; has 'replayPrepare' && HB=1
printf '{"minPluginVersion":"1.3.0","projectSpecifics":".claude/lgtmgate","replayPrepare":"npm ci"}' > "$TMP/s23c.json"
run "$TMP/s23c.json"
if [ "$RA" -eq 0 ] && [ "$RB" -eq 0 ] && [ "$HA" = 1 ] && [ "$HB" = 1 ] && [ "$LA" = "[config-check] status=warn retired=0 missing=0" ] && [ "$LB" = "[config-check] status=warn retired=0 missing=0" ] && [ "$rc" -eq 0 ] && ! has 'warn:' && [ "$(last)" = "[config-check] status=ok retired=0 missing=0" ]; then ok "S23 replayPrepare absent or blank warns, a set one is quiet, missing unchanged"; else bad "S23 [$LA] [$LB] $(cat "$TMP/out")"; fi

RESULT=ok; [ "$FAIL" -eq 0 ] || RESULT=fail
echo "[test-config-check] status=${RESULT} passed=${PASS} failed=${FAIL}"
[ "$FAIL" -eq 0 ]
