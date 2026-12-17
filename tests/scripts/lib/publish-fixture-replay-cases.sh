#!/usr/bin/env bash
# cases #195, #213, #209 and the usage errors (sourced by tests/scripts/test-publish-fixture.sh, never executed).
# ---- #195: the plugin version probe answer follows the engine version, never the version of the day --------
# A real run journals the LITERAL engine version in that answer and lead-merge bumps it at every merge: a fixture published
# with the literal goes red at the next bump. The publication writes the token when the answer is the engine's version.
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
BUMPED="$TMP/engine-bumped.js"
bumped_engine "$BUMPED"
ENGV=$(node -e 'process.stdout.write(/const BUILD = \{[^}]*\bversion: \x27([^\x27]+)/.exec(require("fs").readFileSync(process.env.ROOT+"/workflows/deliver-pipeline.js","utf8"))[1])')
LIVE_RAW="$RAWD/123-live.json"
node "$TMP/gen.cjs" "$LIVE_RAW" liveversion
DLV="$(newdir out-live)"
pub "$LIVE_RAW" --out-dir "$DLV"
if [ "$RC" -eq 0 ] && [ -f "$DLV/123-live.json" ]; then
  LV="$DLV/123-live.json"
  [ "$(jsf "$LV" 'f.calls["probe-123-lines-plugin-version-r0"].line.includes("PLUGIN-VERSION:@@ENGINE_VERSION@@") && f.calls["probe-123-lines-plugin-version-r0"].verify.includes("PLUGIN-VERSION:@@ENGINE_VERSION@@")')" = "true" ] \
    && ok "version probe: the published answer (line and verify) is the token" || bad "version probe: token missing in the published file"
  case "$(cat "$LV")" in *"$ENGV"*) bad "version probe: the literal engine version $ENGV is still in the published file";; *) ok "version probe: no literal engine version left in the published file";; esac
  out=$(node scripts/run-offline.cjs "$LV" --fp "$BUMPED" 2>&1 | tail -n 1)
  case "$out" in *"status=ok passed=1"*) ok "version probe: the published fixture replays green against an engine whose version was bumped";; *) bad "version probe: bumped replay: $out";; esac
  out=$(node scripts/run-offline.cjs "$LV" 2>&1 | tail -n 1)
  case "$out" in *"status=ok passed=1"*) ok "version probe: and against the engine of the repo";; *) bad "version probe: replay: $out";; esac
else
  bad "version probe: publication of a live capture: rc=$RC out=$OUT err=$ERR"
fi

SKEW_RAW="$RAWD/123-skew.json"
node "$TMP/gen.cjs" "$SKEW_RAW" skew
DSK="$(newdir out-skew)"
pub "$SKEW_RAW" --out-dir "$DSK"
if [ "$RC" -eq 0 ] && [ -f "$DSK/123-skew.json" ]; then
  SK="$DSK/123-skew.json"
  [ "$(jsf "$SK" 'f.calls["probe-123-lines-plugin-version-r0"].line.includes("PLUGIN-VERSION:1.0.0-beta.3") && f.expect.status')" = '"escalate"' ] \
    && ok "version probe: a skew incident keeps the stale root's version literal" || bad "version probe: the stale root's version was rewritten: $(jsf "$SK" 'f.calls')"
  [ "$(jsf "$SK" 'f.expect.reason.startsWith("plugin-version-skew") && f.expect.reason.includes("engine is @@ENGINE_VERSION@@ (@@ENGINE_CHANNEL@@ channel);") && f.expect.reason.includes("@@ENGINE_VERSION@@") && !f.expect.reason.split("1.0.0-beta.3").join("").includes("'"$ENGV"'")')" = "true" ] \
    && ok "version probe: the published expect.reason of a skew quotes the engine version as the token" || bad "version probe: expect.reason of the skew: $(jsf "$SK" 'f.expect.reason')"
  out=$(node scripts/run-offline.cjs "$SK" --fp "$BUMPED" 2>&1 | tail -n 1)
  case "$out" in *"status=ok passed=1"*) ok "version probe: the skew fixture replays green against an engine whose version was bumped";; *) bad "version probe: skew bumped replay: $out";; esac
else
  bad "version probe: publication of a skew capture: rc=$RC out=$OUT err=$ERR"
fi

# ---- #213: a run whose buildStamp is older than the replaying engine publishes and replays to its recorded status ----
# A SYNTHETIC run (never the real projects directory) of an older engine: the record's result carries the engine's own
# buildStamp (1.0.0-beta.3), the pluginRoot names no version, the version probe answer is that literal version. The capture
# tokenizes the answer from the stamp, the publication keeps the token, and the fixture replays green on the current and on a
# bumped engine.
SPROJ="$TMP/stamp-projects"
SREPO="$TMP/stamp-repo"
rm -rf "$SPROJ" "$SREPO"
git init -q "$SREPO"
printf 'captures/\n' > "$SREPO/.gitignore"
node -e '
const fs = require("fs"), path = require("path"), crypto = require("crypto")
const [proj, runId] = process.argv.slice(1)
const smoke = JSON.parse(fs.readFileSync(path.join(process.env.ROOT, "fixtures/smoke/auto-lgtm.json"), "utf8"))
const src = fs.readFileSync(path.join(process.env.ROOT, "workflows/deliver-pipeline.js"), "utf8")
const blk = src.slice(src.indexOf("// --- pluginVersion:start ---"), src.indexOf("// --- pluginVersion:end ---"))
const root = "/main/checkout"
const padBlk = src.slice(src.indexOf("// --- base64Utf8:start ---"), src.indexOf("// --- base64Utf8:end ---"))
const padForBase64 = new Function(padBlk + "\nreturn padForBase64")() // the version probe is a b64 probe: padded before hashing (#846)
const h = crypto.createHash("sha256").update(padForBase64(new Function(blk + "\nreturn pluginVersionCommand")()(root))).digest("hex")
const VP = "probe-123-lines-plugin-version-r0"
for (const k of ["line", "verify"]) smoke.calls[VP][k] = smoke.calls[VP][k].split("@@ENGINE_VERSION@@").join("1.0.0-beta.3").replace(/cmd=[0-9a-f]{64}/, "cmd=" + h)
smoke.args.pluginRoot = root
// #429: with a plugin root the provisioning probe runs the plugin script, so its command (and cmd= digest) names that root
const PROV = "probe-123-provision-provision-r0"
const provCmd = `(SCRIPT="${root}/templates/provision-worktree.sh"; if [ -f "$SCRIPT" ]; then PROVISION_ENV_SYMLINK="required" bash "$SCRIPT" "${smoke.args.worktreePath}"; else echo "PROVISION-SKIPPED-NO-SCRIPT $SCRIPT (no provision.extraLinks configured - nothing to link)"; exit 0; fi) 2>&1`
for (const k of ["line", "verify"]) smoke.calls[PROV][k] = smoke.calls[PROV][k].replace(/cmd=[0-9a-f]{64}/, "cmd=" + crypto.createHash("sha256").update(provCmd).digest("hex"))
// #763: the plan returns items, so the frozen list is published (pr-write) and the merge-state read feeds the ready replay: both name the root
const sha = (x) => crypto.createHash("sha256").update(x).digest("hex")
const FROZEN = "bash \x27" + root + "/scripts/runtime/pr-write.sh\x27 frozen-list \x27--number\x27 \x27123\x27 \x27--version\x27 \x271\x27 \x27--digest\x27 \x276a68aae876e1a9ee4bdb9c5a250dc87651c9c86eaea0865492eb45d67569be2b\x27 \x27--branch\x27 \x27features/issue-123\x27 \x27--worktree\x27 \x27" + smoke.args.worktreePath + "\x27"
const fe = smoke.calls["probe-123-pr-write-frozen-list-v1-r0"]
fe.line = fe.line.replace(/cmd=[0-9a-f]{64}/, "cmd=" + sha(padForBase64(FROZEN)))
fe.verify = fe.verify.replace(/linesha=[0-9a-f]{64}/, "linesha=" + sha(fe.line))
// #613: the review preflight probe names the plugin script too, so its cmd= digest follows the root
const rpf = smoke.calls["probe-123-preflight-review-42-r0"]
const rpfCmd = "bash \x27" + root + "/scripts/runtime/preflight.sh\x27 review \x27--worktree\x27 \x27" + smoke.args.worktreePath + "\x27 \x27--pr\x27 \x2742\x27 \x27--issue\x27 \x27123\x27 \x27--base\x27 \x27develop\x27 \x27--repo\x27 \x27\x27 \x27--env-symlink\x27 \x27required\x27 \x27--deadline\x27 \x27540\x27 \x27--stamp\x27 \x27\x27"
rpf.line = rpf.line.replace(/cmd=[0-9a-f]{64}/, "cmd=" + sha(rpfCmd))
rpf.verify = rpf.verify.replace(/linesha=[0-9a-f]{64}/, "linesha=" + sha(rpf.line))
const PRS = { "probe-123-pr-state-window-start-r0": " \x27--mint-nonce\x27 \x271\x27", "probe-123-pr-state-window-end-r0": " \x27--since\x27 \x272026-01-01T00:00:00Z\x27", "probe-123-pr-state-merge-r0": "" }
for (const [label, tail] of Object.entries(PRS)) {
  const prCmd = "bash \x27" + root + "/scripts/runtime/pr-state.sh\x27 \x27--pr\x27 \x2742\x27 \x27--worktree\x27 \x27" + smoke.args.worktreePath + "\x27" + tail
  for (const k of ["line", "verify"]) smoke.calls[label][k] = smoke.calls[label][k].replace(/cmd=[0-9a-f]{64}/, "cmd=" + sha(prCmd))
}
const runDir = path.join(proj, "-proj", "sess1", "subagents", "workflows", runId)
const recFile = path.join(proj, "-proj", "sess1", "workflows", runId + ".json")
fs.mkdirSync(runDir, { recursive: true }); fs.mkdirSync(path.dirname(recFile), { recursive: true })
const calls = Object.keys(smoke.calls).map((label, i) => ({ label, agentId: "ag-" + i, key: "v2:" + (1000 + i).toString(16), value: smoke.calls[label] }))
const rows = [{ type: "launched" }]
for (const c of calls) {
  rows.push({ type: "started", agentId: c.agentId, key: c.key, label: c.label, phase: "p" })
  rows.push({ type: "result", agentId: c.agentId, key: c.key, result: c.value })
}
fs.writeFileSync(path.join(runDir, "journal.jsonl"), rows.map((r) => JSON.stringify(r)).join("\n") + "\n")
fs.writeFileSync(recFile, JSON.stringify({
  runId, status: "completed", args: smoke.args,
  result: { status: smoke.expect.status, buildStamp: "[pipeline] lgtmgate@1.0.0-beta.3 cutFrom=abc1234 workflow=deliver-pipeline" },
  agentCount: calls.length,
  workflowProgress: calls.map((c, i) => ({ type: "workflow_agent", index: i, label: c.label, agentId: c.agentId, state: "done" })),
}))
' "$SPROJ" wf_s213
SOUT=$(cd "$SREPO" && CLAUDE_PROJECTS_DIR="$SPROJ" bash "$ROOT/scripts/capture-incident.sh" wf_s213 213 stamp --out "$SREPO/captures" 2>&1); SRC=$?
SCAP="$SREPO/captures/213-stamp.json"
if [ "$SRC" -eq 0 ] && [ -f "$SCAP" ]; then
  DST="$(newdir out-stamp)"
  pub "$SCAP" --out-dir "$DST"
  SPUB="$DST/213-stamp.json"
  SMOKE_ST=$(node -e 'process.stdout.write(JSON.stringify(require(process.env.ROOT+"/fixtures/smoke/auto-lgtm.json").expect.status))')
  if [ "$RC" -eq 0 ] && [ -f "$SPUB" ]; then
    sout=$(node scripts/run-offline.cjs "$SPUB" 2>&1 | tail -n 1)
    bout=$(node scripts/run-offline.cjs "$SPUB" --fp "$BUMPED" 2>&1 | tail -n 1)
    if [ "$(jsf "$SPUB" 'f.expect.status')" = "$SMOKE_ST" ] && ! grep -q '1\.0\.0-beta\.3' "$SPUB" \
       && [ "$sout" = "[offline] status=ok passed=1 failed=0" ] && [ "$bout" = "[offline] status=ok passed=1 failed=0" ]; then
      ok "buildStamp older run published: replays to its recorded status (current and bumped engine)"
    else
      bad "buildStamp older run publication: status=$(jsf "$SPUB" 'f.expect.status') replay='$sout' bumped='$bout'"
    fi
  else
    bad "buildStamp older run publication: rc=$RC out=$OUT err=$ERR"
  fi
else
  bad "buildStamp older run capture: rc=$SRC out=$SOUT"
fi

# ---- #209: a capture of a run that retried a call holds one entry per engine label ----------------------
# A SYNTHETIC run (never the real projects directory) in the engine's real shape: the scout call was retried once and the
# diagnose call twice; the record holds ONE entry per call ('<label> (retry N)', the agentId of the last attempt), the journal
# N+1 `started` rows '<label>' under one key with a `result` row for the last only. The capture folds them (retries=3), the
# publication carries one entry per engine label on, and the replay reproduces the recorded status.
RPROJ="$TMP/retry-projects"
RREPO="$TMP/retry-repo"
rm -rf "$RPROJ" "$RREPO"
git init -q "$RREPO"
printf 'captures/\n' > "$RREPO/.gitignore"
node -e '
const fs = require("fs"), path = require("path")
const [proj, runId] = process.argv.slice(1)
const smoke = JSON.parse(fs.readFileSync(path.join(process.env.ROOT, "fixtures/smoke/auto-lgtm.json"), "utf8"))
const runDir = path.join(proj, "-proj", "sess1", "subagents", "workflows", runId)
const recFile = path.join(proj, "-proj", "sess1", "workflows", runId + ".json")
fs.mkdirSync(runDir, { recursive: true }); fs.mkdirSync(path.dirname(recFile), { recursive: true })
const RETRIED = { "scout-issue-123-1": 1, "diagnose-issue-123": 2 } // label -> N
const calls = Object.keys(smoke.calls).map((label, i) => ({ label, n: RETRIED[label] || 0, agentId: "ag-" + i, key: "v2:" + (1000 + i).toString(16), value: smoke.calls[label] }))
const rows = [{ type: "launched" }]
for (const c of calls) {
  for (let d = 0; d < c.n; d++) rows.push({ type: "started", agentId: "ag-dead-" + c.agentId + "-" + d, key: c.key, label: c.label, phase: "p" })
  rows.push({ type: "started", agentId: c.agentId, key: c.key, label: c.label, phase: "p" })
  rows.push({ type: "result", agentId: c.agentId, key: c.key, result: c.value })
}
fs.writeFileSync(path.join(runDir, "journal.jsonl"), rows.map((r) => JSON.stringify(r)).join("\n") + "\n")
fs.writeFileSync(recFile, JSON.stringify({
  runId, status: "completed", args: smoke.args, result: { status: smoke.expect.status }, agentCount: calls.length,
  workflowProgress: calls.map((c, i) => ({ type: "workflow_agent", index: i, label: c.n ? c.label + " (retry " + c.n + ")" : c.label, agentId: c.agentId, state: "done" })),
}))
' "$RPROJ" wf_r209
ROUT=$(cd "$RREPO" && CLAUDE_PROJECTS_DIR="$RPROJ" bash "$ROOT/scripts/capture-incident.sh" wf_r209 209 retry --out "$RREPO/captures" 2>&1); RRC=$?
RCAP="$RREPO/captures/209-retry.json"
RLAST=$(printf '%s\n' "$ROUT" | grep 'status=ok out=' || true)
case "$RLAST" in
  *" retries=3") RRET=yes;;
  *) RRET=no;;
esac
if [ "$RRC" -eq 0 ] && [ "$RRET" = yes ] && [ -f "$RCAP" ]; then
  DRT="$(newdir out-retry)"
  pub "$RCAP" --out-dir "$DRT"
  RPUB="$DRT/209-retry.json"
  SMOKE_ST=$(node -e 'process.stdout.write(JSON.stringify(require(process.env.ROOT+"/fixtures/smoke/auto-lgtm.json").expect.status))')
  SMOKE_N=$(node -e 'process.stdout.write(String(Object.keys(require(process.env.ROOT+"/fixtures/smoke/auto-lgtm.json").calls).length))')
  if [ "$RC" -eq 0 ] && [ -f "$RPUB" ]; then
    rout=$(node scripts/run-offline.cjs "$RPUB" 2>&1 | tail -n 1)
    if [ "$(jsf "$RPUB" 'f.expect.status')" = "$SMOKE_ST" ] && [ "$(jsf "$RPUB" 'Object.keys(f.calls).length')" = "$SMOKE_N" ] \
       && [ "$(jsf "$RCAP" 'Object.keys(f.calls).length')" = "$SMOKE_N" ] && [ "$(jsf "$RCAP" 'f.expect.status')" = "$SMOKE_ST" ] \
       && ! grep -q '(retry' "$RPUB" && [ "$rout" = "[offline] status=ok passed=1 failed=0" ]; then
      ok "a capture that holds a folded retry publishes: one entry per engine label, replays to its recorded status"
    else
      bad "folded retry publication: status=$(jsf "$RPUB" 'f.expect.status') entries=$(jsf "$RPUB" 'Object.keys(f.calls).length')/$SMOKE_N replay='$rout'"
    fi
  else
    bad "folded retry publication: rc=$RC out=$OUT err=$ERR"
  fi
else
  bad "folded retry capture: rc=$RRC retries-suffix=$RRET out=$ROUT"
fi

# ---- #337: rehash-fixtures re-records the probe digests after an engine change ---------------------------
# The variant engine composes another spelling of the worktree flag, so every probe command that carries it hashes differently.
REH_ENG="$TMP/engine-short-flag.js"
sed "s/'--worktree'/'--worktree-dir'/g" "$ROOT/workflows/deliver-pipeline.js" > "$REH_ENG"
REH_DIR="$(newdir rehash)"
cp "$ROOT/fixtures/smoke/ci-required-failing.json" "$REH_DIR/a.json"
cp "$ROOT/fixtures/smoke/ci-required-failing.json" "$TMP/rehash-orig.json"
out=$(node scripts/lib/rehash-fixtures.cjs --from workflows/deliver-pipeline.js --fp "$REH_ENG" "$REH_DIR" 2>&1 | tail -n 1)
rep=$(node scripts/run-offline.cjs "$REH_DIR/a.json" --fp "$REH_ENG" 2>&1 | tail -n 1)
case "$out" in "[rehash] status=ok files=1 hashes=0") R1=no;; "[rehash] status=ok files=1 hashes="*) R1=yes;; *) R1=no;; esac
case "$rep" in *"status=ok passed=1 failed=0"*) R2=yes;; *) R2=no;; esac
if [ "$R1" = yes ] && [ "$R2" = yes ] && ! cmp -s "$REH_DIR/a.json" "$TMP/rehash-orig.json"; then ok "rehash: digests rewritten to the variant engine and the copy replays green against it"; else bad "rehash forward: out='$out' replay='$rep' changed=$(cmp -s "$REH_DIR/a.json" "$TMP/rehash-orig.json" && echo no || echo yes)"; fi
out=$(node scripts/lib/rehash-fixtures.cjs --from "$REH_ENG" --fp workflows/deliver-pipeline.js "$REH_DIR" 2>&1 | tail -n 1)
if cmp -s "$REH_DIR/a.json" "$TMP/rehash-orig.json"; then ok "rehash: running it back restores the file byte for byte"; else bad "rehash back: out='$out' file differs from the original"; fi
cp "$ROOT/fixtures/incidents/151-probe-cmd-mismatch.json" "$REH_DIR/b.json"
out=$(node scripts/lib/rehash-fixtures.cjs --from workflows/deliver-pipeline.js --fp "$REH_ENG" "$REH_DIR/b.json" 2>&1 | tail -n 1)
if cmp -s "$REH_DIR/b.json" "$ROOT/fixtures/incidents/151-probe-cmd-mismatch.json"; then ok "rehash: a digest that never hashed a composed command is left untouched"; else bad "rehash uncoupled: out='$out' file changed"; fi

# ---- assertions a capture names are kept (#507) ----------------------------------------------------------

AS_DIR="$(newdir assertions)"
for v in assert assert-badres assert-badlog assert-badkey assert-empty; do node "$TMP/gen.cjs" "$AS_DIR/$v.json" "$v"; done
node "$TMP/gen.cjs" "$AS_DIR/123-plain.json" base
AS_OUT="$AS_DIR/out"; mkdir -p "$AS_OUT"
pub "$AS_DIR/assert.json" 123-assert --out-dir "$AS_OUT"
ASP="$AS_OUT/123-assert.json"; AS_STDOUT="$OUT"; AS_RC="$RC"
as_strict=$(node scripts/run-offline.cjs "$ASP" 2>&1 | tail -n 1)
as_keep=$(jsf "$ASP" 'JSON.stringify([f.expect.resultIncludes, f.expect.logsInclude]) === JSON.stringify([{ branch: f.calls["nick-issue-123"].branch }, ["Diagnosis confirmed: zzlogx9 marker"]]) && f.calls["nick-issue-123"].branch !== "_"' 2>/dev/null)
if [ "$AS_RC" -eq 0 ] && [ "$as_keep" = "true" ] && printf '%s' "$as_strict" | grep -q 'passed=1 failed=0'; then ok "assertions: the published fixture keeps the named resultIncludes and logsInclude, protects the value, and replays strict"; else bad "assertions keep: rc=$AS_RC keep=$as_keep strict=$as_strict"; fi

AS_ENG1="$AS_DIR/engine-badbranch.js"
sed "s/branch: nick?.branch ?? verifiedBranch ?? expectedBranchName/branch: 'x'/" "$ROOT/workflows/deliver-pipeline.js" > "$AS_ENG1"
as_bad=$(node scripts/run-offline.cjs "$ASP" --fp "$AS_ENG1" 2>&1)
pub "$AS_DIR/123-plain.json" 123-plain --out-dir "$AS_OUT"
as_plain=$(node scripts/run-offline.cjs "$AS_OUT/123-plain.json" --fp "$AS_ENG1" 2>&1 | tail -n 1)
if printf '%s' "$as_bad" | grep -q 'failed=1' && printf '%s' "$as_bad" | grep -q 'resultIncludes: result.branch' && printf '%s' "$as_plain" | grep -q 'passed=1 failed=0'; then ok "assertions: an engine without the fix fails the published resultIncludes (a plain publication still passes: the defect)"; else bad "assertions resultIncludes: bad=$as_bad plain=$as_plain"; fi

AS_ENG2="$AS_DIR/engine-badlog.js"
sed "s/Diagnosis confirmed: /Diagnosis ok: /" "$ROOT/workflows/deliver-pipeline.js" > "$AS_ENG2"
as_badlog=$(node scripts/run-offline.cjs "$ASP" --fp "$AS_ENG2" 2>&1)
if printf '%s' "$as_badlog" | grep -q 'failed=1' && printf '%s' "$as_badlog" | grep -q 'logs: missing'; then ok "assertions: an engine without the fix fails the published logsInclude"; else bad "assertions logsInclude: $as_badlog"; fi

as_refuse() { # <variant> <stderr needle> <label>
  local d; d="$(newdir "as-$1")"
  pub "$AS_DIR/$1.json" 123-r --out-dir "$d"
  if [ "$RC" -eq 1 ] && [ "$(last_line)" = "[publish-fixture] status=refused" ] && printf '%s' "$ERR" | grep -qF -- "$2" && ! printf '%s' "$ERR" | grep -q -e 'features/other' -e zzabsent -e zzlogx9 && [ -z "$(ls -A "$d")" ]; then ok "assertions: $3"; else bad "assertions refusal $1: rc=$RC err=$ERR left=$(ls -A "$d")"; fi
}
as_refuse assert-badres 'expect.resultIncludes.branch' "refuses a resultIncludes the replay does not reproduce, without its value"
as_refuse assert-badlog 'expect.logsInclude[0]' "refuses a logsInclude needle the replay does not reproduce, without its text"
as_refuse assert-badkey 'cannot keep: trace' "refuses an expect key it cannot keep"
as_refuse assert-empty 'expect.logsInclude must be' "refuses an empty logsInclude"

if [ "$AS_RC" -eq 0 ] && printf '%s\n' "$AS_STDOUT" | grep -q 'expect.resultIncludes.branch [0-9]* free-text' && printf '%s\n' "$AS_STDOUT" | grep -q 'expect.logsInclude\[0\] [0-9]* free-text' && ! printf '%s' "$AS_STDOUT" | grep -q zzlogx9; then ok "assertions: the report lists the kept assertions by path and length, never a value"; else bad "assertions report: $AS_STDOUT"; fi

# ---- #725: launch facts are bound to the redacted paths -----------------------------------------------

LF_RAW="$RAWD/123-launchfacts.json"
node "$TMP/gen.cjs" "$LF_RAW" launchfacts
DLF="$(newdir out-launchfacts)"
pub "$LF_RAW" --out-dir "$DLF"
LF="$DLF/123-launchfacts.json"
if [ "$RC" -eq 0 ] && [ -f "$LF" ]; then
  out=$(node scripts/run-offline.cjs "$LF" 2>&1 | tail -n 1)
  case "$out" in *"status=ok passed=1"*) ok "launch facts are bound to the redacted paths: the published file replays green";; *) bad "launch facts: replay: $out";; esac
  [ "$(jsf "$LF" 'f.args.launchFacts.pluginVersion.lines.length === 1 && f.args.launchFacts.pluginVersion.lines[0] === "PLUGIN-VERSION:@@ENGINE_VERSION@@"')" = "true" ] \
    && ok "launch facts are bound to the redacted paths: the version of the fact is the token" || bad "launch facts: version token: $(jsf "$LF" 'f.args.launchFacts')"
  case "$(cat "$LF")" in *"$ENGV"*) bad "launch facts: the literal engine version is still in the published file";; *) ok "launch facts are bound to the redacted paths: no literal engine version";; esac
  [ "$(jsf "$LF" '["pluginRoot","sessionRoot","worktreePath"].every((k) => f.args[k] === "_")')" = "true" ] && ! command grep -qF zqsession9 "$LF" \
    && ok "launch facts are bound to the redacted paths: no fictitious path survives" || bad "launch facts: a path survives: $(jsf "$LF" '[f.args.pluginRoot,f.args.sessionRoot,f.args.worktreePath]')"
  [ "$(jsf "$LF" 'const c=require("crypto");const h=(s)=>c.createHash("sha256").update(s,"utf8").digest("hex");const a=f.args,k=a.launchFacts;k.pluginVersion.for===h("plugin-version\n"+a.pluginRoot)&&k.sessionRoot.for===h("session-root\n"+a.sessionRoot+"\n"+a.worktreePath)&&k.configBaseBranch.for===h("config-base-branch\n"+a.worktreePath)')" = "true" ] \
    && ok "launch facts are bound to the redacted paths: each digest is the sha256 of the binding of the published paths" || bad "launch facts: digests: $(jsf "$LF" 'f.args')"
  [ "$(jsf "$LF" '"probe-123-lines-plugin-version-r0" in f.calls')" = "false" ] \
    && ok "launch facts are bound to the redacted paths: the probe the fact replaces is not in the published calls" || bad "launch facts: the version probe is in the calls"
else
  bad "launch facts are bound to the redacted paths: publication: rc=$RC out=$OUT err=$ERR"
fi

LFM_RAW="$RAWD/123-launchfacts-mismatch.json"
node "$TMP/gen.cjs" "$LFM_RAW" launchfacts-mismatch
DLFM="$(newdir out-launchfacts-mismatch)"
pub "$LFM_RAW" --out-dir "$DLFM"
LFM="$DLFM/123-launchfacts-mismatch.json"
if [ "$RC" -eq 0 ] && [ -f "$LFM" ]; then
  [ "$(jsf "$LFM" 'const c=require("crypto");const a=f.args;a.launchFacts.pluginVersion.for!==c.createHash("sha256").update("plugin-version\n"+a.pluginRoot,"utf8").digest("hex")')" = "true" ] \
    && ok "launch facts are bound to the redacted paths: a fact that did not match stays unmatched" || bad "launch facts: the wrong digest was recomputed"
  out=$(node scripts/run-offline.cjs "$LFM" 2>&1)
  case "$out" in *"status=ok passed=1"*) ok "launch facts are bound to the redacted paths: the mismatch fixture replays green";; *) bad "launch facts: mismatch replay: $out";; esac
  [ "$(rinfo "$LFM" 'r.logs.some((l) => l.includes("does not match this launch"))')" = "true" ] \
    && ok "launch facts are bound to the redacted paths: the replay logs 'does not match this launch'" || bad "launch facts: the mismatch is not logged"
else
  bad "launch facts are bound to the redacted paths: mismatch publication: rc=$RC out=$OUT err=$ERR"
fi

# ---- #840: the reviewKeys of a pr-state answer follow the redacted worktree path -----------------------

RK_JS='const c=require("crypto");const a=f.args;const st=(l)=>JSON.parse(l.slice(l.indexOf(" json=")+6));const cmds=f.calls["scout-issue-624-1"].acceptanceItems.map((i)=>i.command);const want=cmds.map((m)=>c.createHash("sha256").update("cd \u0027"+a.worktreePath+"\u0027 && "+m,"utf8").digest("hex").slice(0,16));const keys=st(f.calls["probe-624-pr-state-window-end-r0"].line).reviewKeys'

RK_RAW="$RAWD/123-reviewkeys.json"
node "$TMP/gen.cjs" "$RK_RAW" reviewkeys
DRK="$(newdir out-reviewkeys)"
pub "$RK_RAW" --out-dir "$DRK"
RK="$DRK/123-reviewkeys.json"
if [ "$RC" -eq 0 ] && [ -f "$RK" ]; then
  out=$(node scripts/run-offline.cjs "$RK" 2>&1 | tail -n 1)
  case "$out" in *"status=ok passed=1"*) ok "reviewKeys follow the redacted worktree path: the published file replays green";; *) bad "reviewKeys: replay: $out";; esac
  [ "$(jsf "$RK" 'f.args.worktreePath === "_" && !f.expect.trace.some((t) => t.startsWith("box-unattested"))')" = "true" ] \
    && ok "reviewKeys follow the redacted worktree path: the path is redacted and the trace holds no box-unattested" || bad "reviewKeys: trace: $(jsf "$RK" 'f.expect.trace.filter((t) => /box/.test(t))')"
  [ "$(jsf "$RK" "$RK_JS"';keys.length===cmds.length&&keys.every((k)=>want.includes(k))')" = "true" ] \
    && ok "reviewKeys follow the redacted worktree path: each key is the sha256-16 of cd '<published path>' && <command of a box>" || bad "reviewKeys: keys: $(jsf "$RK" "$RK_JS"';keys')"
else
  bad "reviewKeys follow the redacted worktree path: publication: rc=$RC out=$OUT err=$ERR"
fi

RKU_RAW="$RAWD/123-reviewkeys-unmatched.json"
node "$TMP/gen.cjs" "$RKU_RAW" reviewkeys-unmatched
DRKU="$(newdir out-reviewkeys-unmatched)"
pub "$RKU_RAW" --out-dir "$DRKU"
RKU="$DRKU/123-reviewkeys-unmatched.json"
if [ "$RC" -eq 0 ] && [ -f "$RKU" ]; then
  [ "$(jsf "$RKU" "$RK_JS"';keys[0]==="0123456789abcdef"&&keys.slice(1).every((k)=>want.includes(k))')" = "true" ] \
    && ok "reviewKeys that matched no command stay: the typed key is unchanged, the others follow the path" || bad "reviewKeys: unmatched keys: $(jsf "$RKU" "$RK_JS"';keys')"
  [ "$(jsf "$RKU" 'f.expect.trace.some((t) => t.startsWith("box-unattested:"))')" = "true" ] \
    && ok "reviewKeys that matched no command stay: the published trace keeps its box-unattested entry" || bad "reviewKeys: the box-unattested entry is gone: $(jsf "$RKU" 'f.expect.trace')"
  out=$(node scripts/run-offline.cjs "$RKU" 2>&1 | tail -n 1)
  case "$out" in *"status=ok passed=1"*) ok "reviewKeys that matched no command stay: the published file replays green";; *) bad "reviewKeys: unmatched replay: $out";; esac
else
  bad "reviewKeys that matched no command stay: publication: rc=$RC out=$OUT err=$ERR"
fi

# ---- usage errors (exit 2, before any filesystem access) ----------------------------------------------

pub
case "$(last_line)" in "[publish-fixture] status=usage-error") [ "$RC" -eq 2 ] && U1=yes || U1=no;; *) U1=no;; esac
UD="$(newdir out-usage)"
pub "$RAW" '../x' --out-dir "$UD"
case "$(last_line)" in "[publish-fixture] status=usage-error") [ "$RC" -eq 2 ] && U2=yes || U2=no;; *) U2=no;; esac
uleft=$(ls -A "$UD" | wc -l | tr -d ' ')
if [ "$U1" = yes ] && [ "$U2" = yes ] && [ "$uleft" = "0" ]; then ok "usage errors exit 2"; else bad "usage errors: no-arg=$U1 bad-name=$U2 left=$uleft"; fi

