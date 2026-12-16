#!/usr/bin/env bash
# probe-run.cjs parsers, e2e, verify mode and preflight.sh cases (a) to (i) (sourced by tests/templates/test-probe-run.sh, never executed).
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../templates" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PR="$ROOT/scripts/runtime/probe-run.cjs"
HI_SHA=98ea6e4f216f2fb4b69fff9b3a44842c38686ca685f3f55dc48c5d3fb1107be4

# (a) every fixtures/probes/<parser>--<case>.raw through PARSERS deep-equals its .expected
n_raw=0
for raw in "$ROOT"/fixtures/probes/*.raw; do
  [ -f "$raw" ] || continue
  n_raw=$((n_raw + 1))
  base="$(basename "$raw" .raw)"
  parser="${base%%--*}"
  exp="$ROOT/fixtures/probes/$base.expected"
  ok=0
  if [ -f "$exp" ] && node -e '
    const fs = require("fs"), assert = require("assert")
    const { PARSERS } = require(process.argv[1])
    const got = PARSERS[process.argv[2]](fs.readFileSync(process.argv[3], "utf8"), "", 0)
    assert.deepStrictEqual(got, JSON.parse(fs.readFileSync(process.argv[4], "utf8")))
  ' "$PR" "$parser" "$raw" "$exp" 2>/dev/null; then ok=1; fi
  check "parser fixture $base" "$ok"
done
[ "$n_raw" -ge 12 ] && ok=1 || ok=0
check "at least 2 fixtures per parser (found $n_raw .raw files)" "$ok"

# (b) e2e: one PROBE line, exit=0, known sha, record with 8 keys
OUT1="$WORK/b"
LINE="$(node "$PR" --label t --round 0 --out "$OUT1" --parser lines --cmd "printf 'hi\n'")"
CMD_SHA="$(node -e 'process.stdout.write(require("crypto").createHash("sha256").update(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).cmd).digest("hex"))' "$OUT1/t-r0.json")"
RC=$?
ok=0
[ "$RC" -eq 0 ] && [ "$(printf '%s\n' "$LINE" | wc -l | tr -d ' ')" = "1" ] &&
  [ "$LINE" = "PROBE name=lines exit=0 sha=$HI_SHA cmd=$CMD_SHA json={\"lines\":[\"hi\"]}" ] && ok=1
check "e2e printf hi: single PROBE line with expected sha" "$ok"
ok=0
[ "$CMD_SHA" = "$(node -e 'process.stdout.write(require("crypto").createHash("sha256").update("printf '"'"'hi\\n'"'"'").digest("hex"))')" ] && case "$LINE" in *" cmd=$CMD_SHA json="*) ok=1 ;; esac
check "[151] PROBE line carries cmd= equal to the sha256 of the executed command" "$ok"
ok=0
[ "$(node -e 'const r=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));console.log(Object.keys(r).length)' "$OUT1/t-r0.json")" = "8" ] && ok=1
check "record has 8 keys" "$ok"

# (c) failing command: exit=3 reported, script exits 0
LINE="$(node "$PR" --label f --round 1 --out "$WORK/c" --parser lines --cmd 'exit 3')"
RC=$?
ok=0
[ "$RC" -eq 0 ] && case "$LINE" in "PROBE name=lines exit=3 "*) ok=1 ;; esac
check "failing cmd: exit=3 in line, script exit 0" "$ok"

# (d) idempotence: identical cmd + successful record -> reused, file unchanged, command NOT re-run
BEFORE="$(cat "$OUT1/t-r0.json")"
LINE2="$(node "$PR" --label t --round 0 --out "$OUT1" --parser lines --cmd "printf 'hi\n'")"
AFTER="$(cat "$OUT1/t-r0.json")"
ok=0
case "$LINE2" in *"sha=$HI_SHA "*) [ "$BEFORE" = "$AFTER" ] && ok=1 ;; esac
check "idempotent: identical successful record reused, bytes unchanged" "$ok"

# (d2) same label/round, DIFFERENT cmd -> rebuilt (record bound to its command, #82)
LINE3="$(node "$PR" --label t --round 0 --out "$OUT1" --parser lines --cmd "printf 'other\n'")"
ok=0
case "$LINE3" in *"sha=$HI_SHA "*) ok=0 ;; *'json={"lines":["other"]}') ok=1 ;; esac
[ "$(node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).cmd)' "$OUT1/t-r0.json")" = "printf 'other\n'" ] || ok=0
check "different cmd on same label/round re-executes and rewrites the record" "$ok"

# (d3) failed record -> re-executed on the next run (relaunch after a fix), then reused once it succeeds
RD="$WORK/relaunch"
MARK="$WORK/fixed-marker"
RCMD="test -f '$MARK' && echo ok"
L1="$(node "$PR" --label prov --round 0 --out "$RD" --parser lines --cmd "$RCMD")"
ok=0; case "$L1" in "PROBE name=lines exit=1 "*) ok=1 ;; esac
check "relaunch: first run fails (exit=1, record stored)" "$ok"
: > "$MARK"
L2="$(node "$PR" --label prov --round 0 --out "$RD" --parser lines --cmd "$RCMD")"
ok=0; case "$L2" in "PROBE name=lines exit=0 "*'json={"lines":["ok"]}') ok=1 ;; esac
check "relaunch: failed record re-executed after the cause is fixed (exit=0)" "$ok"
rm -f "$MARK"
L3="$(node "$PR" --label prov --round 0 --out "$RD" --parser lines --cmd "$RCMD")"
[ "$L3" = "$L2" ] && ok=1 || ok=0
check "relaunch: successful record is then reused without re-running" "$ok"

# (e) 70000 bytes -> truncated, stored length 65536
node "$PR" --label big --round 0 --out "$WORK/e" --parser lines --cmd "head -c 70000 /dev/zero | tr '\\0' x" >/dev/null
ok=0
[ "$(node -e 'const r=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));console.log(r.truncated+":"+Buffer.byteLength(r.stdout))' "$WORK/e/big-r0.json")" = "true:65536" ] && ok=1
check "70000-byte output: truncated true, stored 65536" "$ok"

# (f) invalid invocations exit 2
node "$PR" --label t --round 0 --out relative/dir --parser lines --cmd 'true' >/dev/null 2>&1
RC=$?
[ "$RC" -eq 2 ] && ok=1 || ok=0
check "relative --out exits 2" "$ok"
node "$PR" --label 'a b' --round 0 --out "$WORK/g" --parser lines --cmd 'true' >/dev/null 2>&1
RC=$?
[ "$RC" -eq 2 ] && ok=1 || ok=0
check "unsafe label exits 2" "$ok"

# unknown parser still prints a line
LINE="$(node "$PR" --label u --round 0 --out "$WORK/h" --parser nope --cmd 'true')"
case "$LINE" in *'json={"error":"unknown-parser"}') ok=1 ;; *) ok=0 ;; esac
check "unknown parser -> error json" "$ok"

# provision parser: unknown version is an error, not a silent v1 (#82)
ok=0
[ "$(node -e 'const {PARSERS}=require(process.argv[1]);console.log(JSON.stringify(PARSERS.provision("PROVISION-VERSION:9\nLINKED a -> /x\n")))' "$PR")" = '{"error":"unknown-version"}' ] && ok=1
check "provision parser: unknown version -> error" "$ok"

# (h) verify mode (#82): never re-runs the command, compares the recomputed line with the attestation
VD="$WORK/v"
VLINE="$(node "$PR" --label vt --round 0 --out "$VD" --parser lines --cmd "printf 'hi\n'")"
ATT="$WORK/v-attest.jsonl"
VOUT="$(node "$PR" --verify --label vt --round 0 --out "$VD" --parser lines --attest "$ATT")"
ok=0; [ "$VOUT" = "VERIFY fail reason=no-attestation" ] && ok=1
check "verify no-attestation: no attest file" "$ok"

node -e 'console.log(JSON.stringify({agent_id:"a",tool_use_id:"t",kind:"probe",label:"vt",round:0,line:process.argv[1],ts:new Date().toISOString()}))' "$VLINE" > "$ATT"
VOUT="$(node "$PR" --verify --label vt --round 0 --out "$VD" --parser lines --attest "$ATT")"
ok=0; [ "$VOUT" = "VERIFY ok linesha=$(node -e 'process.stdout.write(require("crypto").createHash("sha256").update(process.argv[1]).digest("hex"))' "$VLINE")" ] && ok=1
check "verify ok: attested line equals the recomputed one, VERIFY carries its sha256 not the line (entry bound to label and round, #699)" "$ok"

# the attestation is bound to the call (#83): the same line attested for another label or round does not verify
cp "$VD/vt-r0.json" "$VD/vt-r1.json"; cp "$VD/vt-r0.json" "$VD/other-r0.json"
VOUT="$(node "$PR" --verify --label vt --round 1 --out "$VD" --parser lines --attest "$ATT")"
ok=0; [ "$VOUT" = "VERIFY fail reason=no-attestation" ] && ok=1
check "verify no-attestation: entry attested for another round" "$ok"
VOUT="$(node "$PR" --verify --label other --round 0 --out "$VD" --parser lines --attest "$ATT")"
ok=0; [ "$VOUT" = "VERIFY fail reason=no-attestation" ] && ok=1
check "verify no-attestation: entry attested for another label" "$ok"

VOUT="$(node "$PR" --verify --label nope --round 0 --out "$VD" --parser lines --attest "$ATT")"
ok=0; [ "$VOUT" = "VERIFY fail reason=no-record" ] && ok=1
check "verify no-record: missing record" "$ok"

node -e 'const fs=require("fs");const f=process.argv[1];const r=JSON.parse(fs.readFileSync(f,"utf8"));r.stdout="tampered\n";fs.writeFileSync(f,JSON.stringify(r))' "$VD/vt-r0.json"
VOUT="$(node "$PR" --verify --label vt --round 0 --out "$VD" --parser lines --attest "$ATT")"
ok=0; [ "$VOUT" = "VERIFY fail reason=sha-mismatch" ] && ok=1
check "verify sha-mismatch: tampered record" "$ok"

VOUT="$(node "$PR" --verify --label vt --round 0 --out "$VD" --parser git-rev-list-count --attest "$ATT")"
ok=0; [ "$VOUT" = "VERIFY fail reason=no-attestation" ] && ok=1
check "verify no-attestation: entries exist only for another parser name" "$ok"

node "$PR" --verify --label vt --round 0 --out "$VD" --parser lines --attest relative.jsonl >/dev/null 2>&1
RC=$?
[ "$RC" -eq 2 ] && ok=1 || ok=0
check "verify relative --attest exits 2" "$ok"

# --no-reuse (#83): a live-state probe re-executes even with an identical cmd and a stored exit-0 record
NR="$WORK/nr"
NRC="printf '%s\\n' \"\$(cat $WORK/nr-prefix)\""
printf 'a/' > "$WORK/nr-prefix"
node "$PR" --label nr --round 0 --out "$NR" --parser lines --cmd "$NRC" >/dev/null
printf 'b/' > "$WORK/nr-prefix"
O1="$(node "$PR" --label nr --round 0 --out "$NR" --parser lines --cmd "$NRC")"
case "$O1" in *'"a/"'*) ok=1 ;; *) ok=0 ;; esac
check "default: identical cmd + exit 0 is reused (still a/)" "$ok"
O2="$(node "$PR" --label nr --round 0 --out "$NR" --parser lines --no-reuse --cmd "$NRC")"
case "$O2" in *'"b/"'*) ok=1 ;; *) ok=0 ;; esac
check "--no-reuse: same cmd re-executes (b/)" "$ok"
node "$PR" --verify --label nr --round 0 --out "$NR" --parser lines --no-reuse --attest "$WORK/nr-a.jsonl" >/dev/null 2>&1
[ "$?" -eq 2 ] && ok=1 || ok=0
check "--no-reuse with --verify exits 2" "$ok"

# --call (#848, #874): a gated write is replayed, retired and verified only against a record made under its own call id
CD="$WORK/call"; CCMD="printf '%s\\n' \"\$(cat $WORK/call-prefix)\""
printf 'first/' > "$WORK/call-prefix"
node "$PR" --label cl --round 0 --out "$CD" --parser lines --call c0ffee000001 --no-reuse --cmd "$CCMD" >/dev/null
printf 'second/' > "$WORK/call-prefix"
CR="$(node "$PR" --label cl --round 0 --out "$CD" --parser lines --call c0ffee000001 --cmd "$CCMD")"
case "$CR" in *'"first/"'*) ok=1 ;; *) ok=0 ;; esac
CR2="$(node "$PR" --label cl --round 0 --out "$CD" --parser lines --call c0ffee000002 --cmd "$CCMD")"
case "$CR2" in "PROBE name=lines exit=-1 "*) [ "$ok" = 1 ] && ok=1 ;; *) ok=0 ;; esac
check "[874] --call replay prints the record of its own call and does not re-run the command" "$ok"

RT="$WORK/retire"; RCM="printf 'stale-earlier-launch\\n'"
node "$PR" --label L --round 0 --out "$RT" --parser lines --call c0ffee000003 --no-reuse --cmd "$RCM" >/dev/null
node "$PR" --label X --round 0 --out "$RT" --parser lines --call c0ffee000003 --no-reuse --cmd "$RCM" >/dev/null
RR="$(node "$PR" --label L --round 0 --out "$RT" --parser lines --call c0ffee000003 --cmd "$RCM")"
ok=0
case "$RR" in "PROBE name=lines exit=-1 "*) case "$RR" in *stale-earlier-launch*) ok=0 ;; *) ok=1 ;; esac ;; esac
[ "$ok" = 1 ] && { [ ! -e "$RT/L-r0.json" ] || ok=0; }
check "[874] a first attempt under another label retires the record of an earlier launch, the replay is refused and prints nothing of it" "$ok"

# [932] a replay-only refusal prints a refusal line and leaves the stored record of the first run untouched
RF="$WORK/refuse932"; RFM="printf 'first-run\\n' >> $WORK/refuse932-marker"; : > "$WORK/refuse932-marker"
RFD="$(node -e 'process.stdout.write(require("crypto").createHash("sha256").update(process.argv[1]).digest("hex"))' "$RFM")"
node "$PR" --label rf --round 0 --out "$RF" --parser lines --call c0ffee000032 --no-reuse --expect-cmd "$RFD" --cmd "$RFM" >/dev/null 2>&1
RFS1="$(cksum < "$RF/rf-r0.json")"
RFL="$(node "$PR" --label rf --round 0 --out "$RF" --parser lines --call c0ffee000032 --expect-cmd "$RFD" --cmd "${RFM}x" 2>"$WORK/refuse932-err")"
RFS2="$(cksum < "$RF/rf-r0.json")"
ok=0
case "$RFL" in "PROBE name=lines exit=-1 "*) [ "$RFS1" = "$RFS2" ] && [ "$(wc -l < "$WORK/refuse932-marker" | tr -d ' ')" = 1 ] && command grep -F -q 'no command was run by this attempt' "$WORK/refuse932-err" && ok=1 ;; esac
check "[932] a replay-only refusal leaves the stored record unchanged and prints that no command was run" "$ok"

VC="$WORK/vcall"; VCA="$WORK/vcall-attest.jsonl"
node "$PR" --label vc --round 0 --out "$VC" --parser lines --call c0ffee000004 --no-reuse --cmd "printf 'hi\\n'" >/dev/null
VCL="$(node "$PR" --label vc --round 0 --out "$VC" --parser lines --call c0ffee000004 --cmd "printf 'hi\\n'")"
node -e 'console.log(JSON.stringify({agent_id:"a",tool_use_id:"t",kind:"probe",label:"vc",round:0,line:process.argv[1],ts:new Date(Date.now()+5000).toISOString()}))' "$VCL" > "$VCA"
V1="$(node "$PR" --verify --label vc --round 0 --out "$VC" --parser lines --call c0ffee000004 --attest "$VCA")"
V2="$(node "$PR" --verify --label vc --round 0 --out "$VC" --parser lines --call c0ffee000005 --attest "$VCA")"
V3="$(node "$PR" --verify --label vc --round 0 --out "$VC" --parser lines --attest "$VCA")"
ok=0
case "$V1" in "VERIFY ok linesha="*) [ "$V2" = "VERIFY fail reason=no-record" ] && case "$V3" in "VERIFY ok "*) ok=1 ;; esac ;; esac
check "[874] --verify under --call refuses a record made before the current call even with an identical PROBE line" "$ok"

PD="$WORK/par"; PA="$WORK/par-attest.jsonl"; : > "$PA"
ok=1
for n in 1 2; do
  node "$PR" --label "p$n" --round 0 --out "$PD" --parser lines --call "c0ffee00001$n" --no-reuse --cmd "printf 'p$n\\n'" >/dev/null
  PL="$(node "$PR" --label "p$n" --round 0 --out "$PD" --parser lines --call "c0ffee00001$n" --cmd "printf 'p$n\\n'")"
  node -e 'console.log(JSON.stringify({agent_id:"a",tool_use_id:"t",kind:"probe",label:process.argv[2],round:0,line:process.argv[1],ts:new Date(Date.now()+5000).toISOString()}))' "$PL" "p$n" >> "$PA"
done
P1="$(node "$PR" --verify --label p1 --round 0 --out "$PD" --parser lines --call c0ffee000011 --attest "$PA")"
P2="$(node "$PR" --verify --label p2 --round 0 --out "$PD" --parser lines --call c0ffee000012 --attest "$PA")"
P3="$(node "$PR" --verify --label p1 --round 0 --out "$PD" --parser lines --call c0ffee000012 --attest "$PA")"
case "$P1" in "VERIFY ok "*) ;; *) ok=0 ;; esac
case "$P2" in "VERIFY ok "*) ;; *) ok=0 ;; esac
[ "$P3" = "VERIFY fail reason=no-record" ] || ok=0
check "[874] parallel probes in one out directory: each --verify accepts its own call and no other" "$ok"

# VERIFY needs an attestation newer than the record, and the latest one for the call (#83)
SD="$WORK/sv"; SA="$WORK/sv-attest.jsonl"
SL="$(node "$PR" --label sv --round 0 --out "$SD" --parser lines --cmd "printf 'x\\n'")"
node -e 'const l=process.argv[1];const e=(ts,line)=>JSON.stringify({agent_id:"a",tool_use_id:"t",kind:"probe",label:"sv",round:0,line,ts});console.log(e("2000-01-01T00:00:00Z",l))' "$SL" > "$SA"
SOUT="$(node "$PR" --verify --label sv --round 0 --out "$SD" --parser lines --attest "$SA")"
ok=0; [ "$SOUT" = "VERIFY fail reason=stale-attestation" ] && ok=1
check "verify: an attestation older than the record does not satisfy VERIFY" "$ok"
node -e 'const l=process.argv[1];const e=(ts,line)=>JSON.stringify({agent_id:"a",tool_use_id:"t",kind:"probe",label:"sv",round:0,line,ts});console.log(e("2000-01-01T00:00:00Z",l));console.log(e(new Date().toISOString(),l))' "$SL" > "$SA"
SOUT="$(node "$PR" --verify --label sv --round 0 --out "$SD" --parser lines --attest "$SA")"
ok=0; [ "$SOUT" = "VERIFY ok linesha=$(node -e 'process.stdout.write(require("crypto").createHash("sha256").update(process.argv[1]).digest("hex"))' "$SL")" ] && ok=1
check "verify: a fresh latest attestation after an old one passes" "$ok"
node -e 'const l=process.argv[1];const e=(ts,line)=>JSON.stringify({agent_id:"a",tool_use_id:"t",kind:"probe",label:"sv",round:0,line,ts});console.log(e(new Date().toISOString(),l));console.log(e(new Date().toISOString(),"PROBE name=lines exit=0 sha=0 json={}"))' "$SL" > "$SA"
SOUT="$(node "$PR" --verify --label sv --round 0 --out "$SD" --parser lines --attest "$SA")"
ok=0; [ "$SOUT" = "VERIFY fail reason=sha-mismatch" ] && ok=1
check "verify: the latest entry for the call must match (older matching entry is not enough)" "$ok"

# (i) preflight.sh end to end (#83): stub gh first on PATH, temp git repo with a local bare origin. No network.
PF="$ROOT/scripts/runtime/preflight.sh"
if command -v jq >/dev/null 2>&1 && command -v git >/dev/null 2>&1; then
  PFD="$WORK/pf"; mkdir -p "$PFD/bin" "$PFD/wt/.claude"
  cat > "$PFD/bin/gh" <<'GHEOF'
#!/usr/bin/env bash
case "$*" in
  *"pr view"*) [ -n "${GH_FAIL:-}" ] && { [ -n "${GH_ERR:-}" ] && printf '%s\n' "$GH_ERR" >&2; exit 1; }; echo "feat/issue-83" ;;
  *"issue view"*) [ -n "${GH_FAIL:-}" ] && exit 1; echo "${GH_TOTAL:-0}" ;;
  *"sub_issues"*) if [ -n "${GH_PAGE1:-}" ]; then
      printf '%s\n' "$GH_PAGE1"
      case "$*" in *--paginate*) [ -n "${GH_PAGE2_FAIL:-}" ] && exit 1; printf '%s\n' "$GH_PAGE2" ;; esac
      exit 0
    fi
    DEF='[{"number":12,"state":"open","body":"a"},{"number":15,"state":"open","body":"b"},{"number":99,"state":"closed","body":"c"}]'; printf '%s\n' "${GH_SUBS:-$DEF}" ;;
  *) exit 1 ;;
esac
GHEOF
  chmod +x "$PFD/bin/gh"
  echo '{"branchPrefix":"feat/"}' > "$PFD/wt/.claude/pipeline.config.json"

  OUT="$(PATH="$PFD/bin:$PATH" bash "$PF" branch --worktree "$PFD/wt" --pr 7 --repo o/r --stamp 1)"
  ok=0; [ "$OUT" = '{"mode":"branch","headRef":"feat/issue-83","branchPrefix":"feat/"}' ] && ok=1
  check "preflight.sh branch: head ref and branch prefix in one JSON line" "$ok"

  OUT="$(GH_FAIL=1 PATH="$PFD/bin:$PATH" bash "$PF" branch --worktree "$PFD/nowt" --pr 7)"; RC=$?
  ok=0; [ "$RC" -eq 0 ] && [ "$OUT" = '{"mode":"branch","headRef":null,"branchPrefix":null}' ] && ok=1
  check "preflight.sh branch: failing gh and missing config -> nulls, exit 0, one line" "$ok"

  # [239] a failing head-ref read names its cause (closed set), the config read is kept, no raw stderr text leaves the script
  OUT="$(GH_FAIL=1 GH_ERR='Post "https://api.github.com/graphql": tls: failed to verify certificate: x509: certificate signed by unknown authority' PATH="$PFD/bin:$PATH" bash "$PF" branch --worktree "$PFD/wt" --pr 7 --repo o/r)"; RC=$?
  ok=0; [ "$RC" -eq 0 ] && [ "$OUT" = '{"mode":"branch","headRef":null,"branchPrefix":"feat/","readFailed":"tls"}' ] && ok=1
  check "[239] preflight.sh branch: a failing PR read names its cause as readFailed (tls), branchPrefix kept, no stderr text" "$ok"

  echo '{}' > "$PFD/wt/.claude/pipeline.config.json"
  OUT="$(PATH="$PFD/bin:$PATH" bash "$PF" branch --worktree "$PFD/wt" --pr '')"
  ok=0; [ "$OUT" = '{"mode":"branch","headRef":null,"branchPrefix":""}' ] && ok=1
  check "preflight.sh branch: no PR number, key absent -> headRef null, branchPrefix empty string" "$ok"


  # dev: temp repo, local bare origin with one target changed upstream
  git init -q --bare "$PFD/origin.git" 2>/dev/null
  git init -q -b main "$PFD/repo" 2>/dev/null
  git -C "$PFD/repo" config user.email t@t; git -C "$PFD/repo" config user.name t
  echo a > "$PFD/repo/a.txt"; echo b > "$PFD/repo/b.txt"
  git -C "$PFD/repo" add . >/dev/null; git -C "$PFD/repo" commit -q -m base
  git -C "$PFD/repo" remote add origin "$PFD/origin.git"; git -C "$PFD/repo" push -q origin main 2>/dev/null
  echo a2 > "$PFD/repo/a.txt"; git -C "$PFD/repo" commit -q -am upstream; git -C "$PFD/repo" push -q origin main 2>/dev/null
  git -C "$PFD/repo" reset -q --hard HEAD~1 2>/dev/null

  OUT="$(PATH="$PFD/bin:$PATH" GH_TOTAL=0 bash "$PF" dev --worktree "$PFD/repo" --issue 83 --base main --repo o/r --targets 'a.txt b.txt')"
  ok=0
  [ "$(printf '%s' "$OUT" | jq -c '[.mode, .planStale, .openSubIssues, .writable]')" = '["dev",["a.txt"],[],true]' ] && ok=1
  check "preflight.sh dev: changed plan target listed, sub-issues total 0 -> [], git dir writable" "$ok"
  ok=0
  [ "$(printf '%s' "$OUT" | jq -r '.gitDir')" = "$(git -C "$PFD/repo" rev-parse --absolute-git-dir)" ] && ok=1
  check "preflight.sh dev: gitDir is the absolute git dir of the worktree" "$ok"

  OUT="$(PATH="$PFD/bin:$PATH" GH_TOTAL=2 bash "$PF" dev --worktree "$PFD/repo" --issue 83 --base main --repo o/r --targets '')"
  ok=0
  [ "$(printf '%s' "$OUT" | jq -c '[.planStale, .openSubIssues]')" = '[null,["12","15"]]' ] && ok=1
  check "preflight.sh dev: empty targets -> planStale null, open sub-issues listed" "$ok"

  SUBS='[{"number":20,"state":"open","body":"<!-- pipeline-followup:issue-83:slug -->\nx"},{"number":21,"state":"open","body":"pipeline-followup:issue-8:slug"},{"number":22,"state":"open","body":"plain"},{"number":23,"state":"open","body":null}]'
  OUT="$(PATH="$PFD/bin:$PATH" GH_TOTAL=4 GH_SUBS="$SUBS" bash "$PF" dev --worktree "$PFD/repo" --issue 83 --base main --repo o/r --targets '')"
  ok=0
  [ "$(printf '%s' "$OUT" | jq -c '.openSubIssues')" = '["21","22","23"]' ] && ok=1
  check "preflight.sh dev: the run's own follow-up is not an open sub-issue (own follow-up is not an open sub-issue)" "$ok"

  OUT="$(GH_FAIL=1 PATH="$PFD/bin:$PATH" bash "$PF" dev --worktree "$PFD/repo" --issue 83 --base main --repo o/r --targets 'a.txt')"
  ok=0
  [ "$(printf '%s' "$OUT" | jq -c '.openSubIssues')" = "null" ] && [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = "1" ] && ok=1
  check "preflight.sh dev: failing gh -> openSubIssues null, still exactly one line" "$ok"

  # [730] 31 sub-issues over two pages; the stub serves page 2 only to a --paginate call, as GitHub does.
  PAGE1="$(jq -nc '[range(101;131) | {number:., state:"closed", body:""}]')"
  PAGE2='[{"number":131,"state":"open","body":"x"}]'
  OUT="$(PATH="$PFD/bin:$PATH" GH_TOTAL=31 GH_PAGE1="$PAGE1" GH_PAGE2="$PAGE2" bash "$PF" dev --worktree "$PFD/repo" --issue 83 --base main --repo o/r --targets '')"
  ok=0; [ "$(printf '%s' "$OUT" | jq -c '.openSubIssues')" = '["131"]' ] && ok=1
  check "[730] preflight.sh dev: the only open sub-issue, on page 2 of 31, is listed" "$ok"

  PAGE1_OPEN="$(printf '%s' "$PAGE1" | jq -c '.[0].state = "open"')"
  OUT="$(PATH="$PFD/bin:$PATH" GH_TOTAL=31 GH_PAGE1="$PAGE1_OPEN" GH_PAGE2_FAIL=1 bash "$PF" dev --worktree "$PFD/repo" --issue 83 --base main --repo o/r --targets '')"
  ok=0; [ "$(printf '%s' "$OUT" | jq -c '[.mode, .openSubIssues]')" = '["dev",null]' ] && ok=1
  check "[730] preflight.sh dev: a failed page 2 gives openSubIssues null, never a partial list" "$ok"

  OUT="$(bash "$PF" bogus)"; ok=0; [ "$(printf '%s' "$OUT" | jq -c '.mode')" = "null" ] && ok=1
  check "preflight.sh unknown mode -> mode null (parser reports bad-mode)" "$ok"
else
  echo "SKIP - preflight.sh e2e needs jq and git"
fi

