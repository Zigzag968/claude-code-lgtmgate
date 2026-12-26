#!/usr/bin/env bash
# Self-test of the full mode of scripts/runtime/init-specifics.cjs (--answers <file> --full, scripts/lib/init-full.cjs, #669):
# a file of answers runs init without a question; everything is validated before the first write; every write is
# create-if-absent or append-only. Everything runs in $TMPDIR trees; nothing is written in the repository.
# Declared limit: the skill's own steps (sections 1 and 3bis of skills/init/SKILL.md) are model-run and not tested here.
# bash 3.2 compatible. Trailer: [test-init-full] status=<ok|fail> passed=<n> failed=<n>
set -u
# repo-bound GIT_* variables leak in from a hook; a scratch repo must not act on the surrounding repo (#687)
for _gv in $(git rev-parse --local-env-vars); do unset "$_gv"; done; unset _gv
cd "$(dirname "$0")/../.." || exit 1
ROOT=$(pwd)
IS="$ROOT/scripts/runtime/init-specifics.cjs"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
# check <name>: judges the status of the command right before the call, and reports the last run next to a failure
check() { local s=$?; if [ "$s" -eq 0 ]; then ok "$1"; else bad "$1 (rc=$RC) $(head -c 600 "$TMP/out") $(head -c 600 "$TMP/err")"; fi; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/init-full-selftest.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
RC=0

# tree [name]: a new empty directory; with a name, the directory carries it (worktreeRoot derives from it)
tree() { local d; d=$(mktemp -d "$TMP/t.XXXXXX"); if [ $# -gt 0 ]; then mkdir "$d/$1"; d="$d/$1"; fi; echo "$d"; }
run() { node "$IS" --root "$1" --answers "$2" --full > "$TMP/out" 2>"$TMP/err"; RC=$?; }
# js <file> <expression over j>: exit 0 when the expression is true
js() { node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.exit(new Function("j","return ("+process.argv[2]+")")(j)?0:1)' "$1" "$2"; }
# edit <in> <out> <js statement over j>
edit() { node -e 'const fs=require("fs");const j=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));new Function("j",process.argv[3])(j);fs.writeFileSync(process.argv[2],JSON.stringify(j))' "$1" "$2" "$3"; }
# snapshot <dir>: every path outside .git with its content hash (links by target)
snapshot() {
  (cd "$1" && find . -path ./.git -prune -o -print | LC_ALL=C sort | while IFS= read -r p; do
    if [ -L "$p" ]; then echo "$p -> $(readlink "$p")"; elif [ -f "$p" ]; then shasum -a 256 "$p"; else echo "$p"; fi
  done)
}
CFG=.claude/pipeline.config.json

# MIN: the six questions and what a repository without origin needs
MIN="$TMP/min.json"
cat > "$MIN" <<'JSON'
{"docs/issues language":"default","test policy":"default","forbidden actions":"default","tools/CLI allowed":{"nick":"default"},
 "rules to target":{"sam":"default"},"branch protection":"default",
 "commands.build":"make","commands.test":"make test","commands.format":"make fmt","baseBranch":"main","branchPrefix":"feat/"}
JSON
# ALL: every key of the file
ALL="$TMP/all.json"
cat > "$ALL" <<'JSON'
{"docs/issues language":"English","test policy":"unit tests for every change","forbidden actions":"no force push",
 "tools/CLI allowed":{"nick":"node, gh","theo":"gh read-only"},
 "rules to target":{"sam":"rules/git.md","nick":"rules/git.md, rules/absent.md","morgan":"default","theo":"rules/framed.md","mia":"../out.md"},
 "branch protection":"default",
 "commands.build":"npm run build","commands.test":"npm test","commands.format":"npx prettier -w",
 "baseBranch":"trunk","branchPrefix":"work/","worktreeRoot":"../wt","preflight.envSymlink":"required",
 "ciChecks":["build"],"regressionGuard":{"testGlob":"*.test.js"},
 "ghProject":{"owner":"o","projectNumber":1},"planAudit":true,"stack":"Node",
 "direction docs":true,"CLAUDE.md imports":true,"GitHub templates":true,
 "lanes":{"ios":{"paths":["ios/**"],"hint":"the app"},"ios:sam":{"persona":"Ada"}}}
JSON
seed_rules() { mkdir -p "$1/rules"; printf 'rules\n' > "$1/rules/git.md"; printf -- '---\npaths: ["a"]\n---\nrules\n' > "$1/rules/framed.md"; }

# full-config-expected: the config equals a hand-written object
A=$(tree app); seed_rules "$A"
run "$A" "$ALL"
node -e '
const fs=require("fs"); const assert=require("assert")
const c=JSON.parse(fs.readFileSync(process.argv[1],"utf8"))
const version=JSON.parse(fs.readFileSync(process.argv[2],"utf8")).version
const t=JSON.parse(fs.readFileSync(process.argv[3],"utf8"))
assert.deepStrictEqual(c,{ baseBranch:"trunk", branchPrefix:"work/", worktreeRoot:"../wt",
  commands:{build:"npm run build",test:"npm test",format:"npx prettier -w"}, ciChecks:["build"], replayPrepare:"true", testPaths:[],
  regressionGuard:{testGlob:"*.test.js",testFnPattern:"",baselineCmd:""}, provision:t.provision,
  preflight:{canonicalStringBan:[],envSymlink:"required"}, planAudit:true, planFreshness:t.planFreshness, issueStatus:false, stack:"Node",
  projectSpecifics:".claude/lgtmgate", agentContext:{"*":[],Sam:["rules/git.md"],Nick:["rules/git.md"]}, specifics:t.specifics,
  ghProject:{owner:"o",projectNumber:1}, minPluginVersion:version })
' "$A/$CFG" "$ROOT/.claude-plugin/plugin.json" "$ROOT/templates/pipeline.config.template.json" 2>>"$TMP/err"; S=$?
[ "$RC" -eq 0 ] && [ "$S" -eq 0 ]; check "full-config-expected"

# full-not-listed: a token that cannot be listed is reported with its reason, the stub line keeps the whole answer
js "$TMP/out" 'j.notListed.map((x)=>x.role+":"+x.file).join()==="Nick:rules/absent.md,Theo:rules/framed.md,Mia:../out.md" && j.notListed.every((x)=>x.reason) && j.ignored.length===0 && j.default.join()==="rules to target (morgan),branch protection"' \
  && command grep -qF 'rules to target: rules/git.md, rules/absent.md' "$A/.claude/lgtmgate/nick.md"; check "full-not-listed"

# full-every-key-writes: lanes, direction docs, imports, templates; every written path exists
[ -f "$A/VISION.md" ] && [ -f "$A/ARCHITECTURE.md" ] && [ -f "$A/docs/codemap.md" ] \
  && command grep -qxF '@VISION.md' "$A/CLAUDE.md" && command grep -qxF '@ARCHITECTURE.md' "$A/CLAUDE.md" \
  && command grep -qF 'id: pm_review' "$A/.github/ISSUE_TEMPLATE/feature.yml" && command grep -qxF 'body:' "$A/.github/ISSUE_TEMPLATE/feature.yml" \
  && command grep -qF '<!-- acceptance:start -->' "$A/.github/pull_request_template.md" \
  && command grep -qxF 'persona: "Ada"' "$A/.claude/lgtmgate/sam.ios.md" && command grep -qxF 'paths: ["ios/**"]' "$A/.claude/lgtmgate/sam.ios.md" \
  && command grep -qxF 'hint: "the app"' "$A/.claude/lgtmgate/nick.ios.md" && ! command grep -qF 'persona: ' "$A/.claude/lgtmgate/nick.ios.md" \
  && [ -f "$A/.claude/lgtmgate/morgan.ios.md" ] && [ ! -e "$A/.claude/settings.json" ] && [ ! -e "$A/.gitignore" ] && [ ! -e "$A/.claude/scripts" ] \
  && ( cd "$A" && node -e 'const fs=require("fs");const j=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));process.exit(j.written.length===16&&j.written.every((p)=>fs.existsSync(p))?0:1)' "$TMP/out" ); check "full-every-key-writes"

# full-same-file-same-bytes: two trees of the same name, the same file
B=$(tree app); seed_rules "$B"
run "$B" "$ALL"
[ "$RC" -eq 0 ] && [ "$(snapshot "$A")" = "$(snapshot "$B")" ]; check "full-same-file-same-bytes"

# full-rerun-writes-nothing: the data keys are then reported as ignored
BEFORE=$(snapshot "$A")
run "$A" "$ALL"
[ "$RC" -eq 0 ] && [ "$BEFORE" = "$(snapshot "$A")" ] && js "$TMP/out" 'j.written.length===0 && j.ignored.includes("commands.build") && j.ignored.includes("stack") && !j.ignored.includes("lanes")'; check "full-rerun-writes-nothing"

# full-defaults: develop from origin, the most frequent branch prefix, the other stated defaults
D=$(tree proj)
git init -q -b main "$D"
git -C "$D" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m seed
for r in develop main feature/a feature/b fix/c; do git -C "$D" update-ref "refs/remotes/origin/$r" HEAD; done
printf '{}' > "$D/package.json"
edit "$MIN" "$TMP/det.json" 'delete j.baseBranch;delete j.branchPrefix;j.ciChecks="default";j.stack="default"'
run "$D" "$TMP/det.json"
[ "$RC" -eq 0 ] && js "$D/$CFG" 'j.baseBranch==="develop" && j.branchPrefix==="feature/" && j.worktreeRoot==="../worktrees/proj" && j.stack==="node" && j.ciChecks.length===0 && j.planAudit===false && j.preflight.envSymlink==="ignore" && !("ghProject" in j) && !("repo" in j) && !JSON.stringify(j).includes("<")'; check "full-defaults"

# full-replay-keys: the lockfile gives the install command and the test folders give testPaths; an unknown manifest
# leaves replayPrepare empty (the config check then warns); a given value wins
R=$(tree)
: > "$R/package.json"; : > "$R/package-lock.json"; mkdir "$R/tests" "$R/AppUITests" "$R/src"; : > "$R/spec"
run "$R" "$MIN"
[ "$RC" -eq 0 ] && js "$R/$CFG" 'j.replayPrepare==="npm ci" && j.testPaths.join()==="AppUITests,tests"'; check "full-replay-keys-detected"
R=$(tree)
: > "$R/pyproject.toml"
run "$R" "$MIN"
[ "$RC" -eq 0 ] && js "$R/$CFG" 'j.replayPrepare==="" && j.testPaths.length===0'; check "full-replay-prepare-unknown"
R=$(tree)
: > "$R/Pipfile"; mkdir "$R/spec"
run "$R" "$MIN"
[ "$RC" -eq 0 ] && js "$R/$CFG" 'j.replayPrepare==="" && j.testPaths.length===0'; check "full-spec-documents-not-tests"
R=$(tree)
edit "$MIN" "$TMP/replay.json" 'j.replayPrepare="make deps";j.testPaths=["src/t"]'
run "$R" "$TMP/replay.json"
[ "$RC" -eq 0 ] && js "$R/$CFG" 'j.replayPrepare==="make deps" && j.testPaths.join()==="src/t"'; check "full-replay-keys-given"

# full-env-file-required: an environment example file at the root makes the preflight require the link
C=$(tree)
: > "$C/.env.example"
run "$C" "$MIN"
[ "$RC" -eq 0 ] && js "$C/$CFG" 'j.preflight.envSymlink==="required"'; check "full-env-file-required"

# full-base-from-origin-head, and a tie between two prefixes is refused
E=$(tree)
git init -q -b main "$E"
git -C "$E" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m seed
for r in main feature/a fix/b; do git -C "$E" update-ref "refs/remotes/origin/$r" HEAD; done
git -C "$E" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
edit "$MIN" "$TMP/tie.json" 'delete j.baseBranch;delete j.branchPrefix'
run "$E" "$TMP/tie.json"
[ "$RC" -eq 2 ] && command grep -qF 'cannot detect "branchPrefix"' "$TMP/err" && [ ! -e "$E/.claude" ]; check "full-prefix-tie-refused"
edit "$MIN" "$TMP/head.json" 'delete j.baseBranch'
run "$E" "$TMP/head.json"
[ "$RC" -eq 0 ] && js "$E/$CFG" 'j.baseBranch==="main"'; check "full-base-from-origin-head"

# full-missing-commands-refused: all missing names in one message, nothing written
C=$(tree)
edit "$MIN" "$TMP/nocmd.json" 'delete j["commands.build"];delete j["commands.test"];j["commands.format"]="default"'
run "$C" "$TMP/nocmd.json"
[ "$RC" -eq 2 ] && command grep -qF 'missing question(s): "commands.build", "commands.test", "commands.format"' "$TMP/err" && command grep -qF 'entry "Init answers file"' "$TMP/err" && [ -z "$(ls -A "$C")" ]; check "full-missing-commands-refused"

# full-refusals: <name>|<statement over MIN>|<message part>; nothing written
while IFS='|' read -r name statement want; do
  C=$(tree)
  edit "$MIN" "$TMP/ref.json" "$statement"
  run "$C" "$TMP/ref.json"
  [ "$RC" -eq 2 ] && command grep -qF -- "$want" "$TMP/err" && [ -z "$(ls -A "$C")" ]; check "full-refused-$name"
done <<'CASES'
unknown-keys|j.zz=1;j.yes=true|unknown key(s) "zz", "yes"
bad-gate|j["direction docs"]="yes"|"direction docs" must be true or false
bad-data|j.ciChecks="build"|"ciChecks" must be an array
bad-command|j["commands.build"]="a\nb"|"commands.build" must be a non-empty one-line string
bad-guard|j.regressionGuard={nope:""}|"regressionGuard" must be an object
missing-question|delete j["test policy"]|missing question(s): "test policy"
no-base|delete j.baseBranch|cannot detect "baseBranch"
bad-lane-name|j.lanes={"Bad Name":{}}|bad lane name
bad-lane-key|j.lanes={ios:{color:"x"}}|must be an object with paths
persona-on-bare-lane|j.lanes={ios:{persona:"Ada"}}|frontmatter-persona-duplicate
field-twice|j.lanes={ios:{hint:"a"},"ios:sam":{hint:"b"}}|"hint" is given twice
long-hint|j.lanes={"ios:sam":{hint:"x".repeat(121)}}|frontmatter-hint-too-long
CASES

# full-screen-refused: an owned file the content screen refuses stops the run before any write
C=$(tree)
mkdir -p "$C/.claude/rules"; printf '@include\n' > "$C/.claude/rules/bad.md"
BEFORE=$(snapshot "$C")
run "$C" "$MIN"
[ "$RC" -eq 2 ] && command grep -qF 'at-line at line 1' "$TMP/err" && [ "$BEFORE" = "$(snapshot "$C")" ]; check "full-screen-refused"

# full-config-not-object-refused
C=$(tree)
mkdir "$C/.claude"; printf '[1]' > "$C/$CFG"
run "$C" "$MIN"
[ "$RC" -eq 2 ] && command grep -qF 'is not a JSON object' "$TMP/err" && [ ! -e "$C/.claude/lgtmgate" ]; check "full-config-not-object-refused"

# full-gates-off: absent and false gate keys create none of the gated files
for v in absent false; do
  C=$(tree)
  if [ "$v" = false ]; then edit "$MIN" "$TMP/off.json" 'for (const k of ["lanes","direction docs","CLAUDE.md imports","GitHub templates"]) j[k]=false'; else cp "$MIN" "$TMP/off.json"; fi
  run "$C" "$TMP/off.json"
  [ "$RC" -eq 0 ] && [ ! -e "$C/VISION.md" ] && [ ! -e "$C/docs" ] && [ ! -e "$C/CLAUDE.md" ] && [ ! -e "$C/.github" ] && [ "$(ls "$C/.claude/lgtmgate" | wc -l | tr -d ' ')" = "6" ] && [ -f "$C/$CFG" ]; check "full-gates-$v"
done

# full-existing-kept: config (keys present), doc, templates (upper-case PR template) and lane file keep their bytes
C=$(tree)
mkdir -p "$C/.claude/lgtmgate" "$C/.github/ISSUE_TEMPLATE" "$C/docs"
printf '%s' '{"baseBranch":"x","projectSpecifics":"p","minPluginVersion":"1.0.0"}' > "$C/$CFG"
for f in VISION.md docs/PULL_REQUEST_TEMPLATE.md .github/ISSUE_TEMPLATE/feature.yaml .claude/lgtmgate/sam.ios.md; do printf 'mine\n' > "$C/$f"; done
printf -- '---\nlane: ios\n---\nmine\n' > "$C/.claude/lgtmgate/nick.ios.md"
printf 'mine\n' > "$TMP/mine"; cp "$C/$CFG" "$TMP/config.before"; cp "$C/.claude/lgtmgate/nick.ios.md" "$TMP/lane.before"
edit "$MIN" "$TMP/keep.json" 'j["direction docs"]=true;j["GitHub templates"]=true;j.lanes={"ios:nick":{paths:["a"]}}'
run "$C" "$TMP/keep.json"
[ "$RC" -eq 0 ] && cmp -s "$TMP/config.before" "$C/$CFG" && cmp -s "$TMP/mine" "$C/VISION.md" && cmp -s "$TMP/mine" "$C/docs/PULL_REQUEST_TEMPLATE.md" \
  && cmp -s "$TMP/mine" "$C/.github/ISSUE_TEMPLATE/feature.yaml" && cmp -s "$TMP/lane.before" "$C/.claude/lgtmgate/nick.ios.md" \
  && [ ! -e "$C/.github/pull_request_template.md" ] && [ ! -e "$C/.github/ISSUE_TEMPLATE/feature.yml" ] && [ -f "$C/ARCHITECTURE.md" ] && [ ! -e "$C/.claude/settings.json" ] \
  && js "$TMP/out" '["VISION.md","docs/PULL_REQUEST_TEMPLATE.md",".github/ISSUE_TEMPLATE/feature.yaml",".claude/pipeline.config.json",".claude/lgtmgate/nick.ios.md"].every((p)=>j.kept.includes(p))'; check "full-existing-kept"

# full-existing-config-additive: agentContext gains, a present entry is kept, the two --config keys are set
C=$(tree); seed_rules "$C"; printf 'rules\n' > "$C/rules/two.md"
mkdir "$C/.claude"
printf '%s' '{"baseBranch":"x","agentContext":{"Sam":["rules/git.md"]}}' > "$C/$CFG"
edit "$MIN" "$TMP/add.json" 'j["rules to target"].sam="rules/git.md,rules/two.md"'
run "$C" "$TMP/add.json"
[ "$RC" -eq 0 ] && js "$C/$CFG" 'j.baseBranch==="x" && j.agentContext.Sam.join()==="rules/git.md,rules/two.md" && j.projectSpecifics===".claude/lgtmgate" && Boolean(j.minPluginVersion) && !("commands" in j)' \
  && js "$TMP/out" 'j.written.includes(".claude/pipeline.config.json") && j.ignored.includes("commands.build")'; check "full-existing-config-additive"

# full-claude-md-append: an existing file is appended to once, a present line is not repeated
C=$(tree)
printf 'mine\n@ARCHITECTURE.md' > "$C/CLAUDE.md"
edit "$MIN" "$TMP/imp.json" 'j["direction docs"]=true;j["CLAUDE.md imports"]=true'
run "$C" "$TMP/imp.json"; run "$C" "$TMP/imp.json"
[ "$RC" -eq 0 ] && [ "$(cat "$C/CLAUDE.md")" = "$(printf 'mine\n@ARCHITECTURE.md\n@VISION.md')" ]; check "full-claude-md-append"

# full-claude-md-nested: .claude/CLAUDE.md takes the ../ form and no root CLAUDE.md is created
C=$(tree)
mkdir "$C/.claude"; printf 'mine\n' > "$C/.claude/CLAUDE.md"
run "$C" "$TMP/imp.json"
[ "$RC" -eq 0 ] && [ ! -e "$C/CLAUDE.md" ] && [ "$(cat "$C/.claude/CLAUDE.md")" = "$(printf 'mine\n@../VISION.md\n@../ARCHITECTURE.md')" ]; check "full-claude-md-nested"

# full-symlink-not-written-through: linked parents and a linked CLAUDE.md lead outside, nothing is written there
C=$(tree); OUT=$(tree)
mkdir "$OUT/claude" "$OUT/docs" "$OUT/github"; printf 'mine\n' > "$OUT/CLAUDE.md"
ln -s "$OUT/claude" "$C/.claude"; ln -s "$OUT/docs" "$C/docs"; ln -s "$OUT/github" "$C/.github"; ln -s "$OUT/CLAUDE.md" "$C/CLAUDE.md"
edit "$ALL" "$TMP/link.json" 'j["rules to target"]={sam:"default"}'
BEFORE=$(snapshot "$OUT")
run "$C" "$TMP/link.json"
[ "$RC" -eq 0 ] && [ "$BEFORE" = "$(snapshot "$OUT")" ] && js "$TMP/out" '[".claude/pipeline.config.json",".claude/lgtmgate/sam.md",".claude/lgtmgate/sam.ios.md","docs/codemap.md","CLAUDE.md",".github/pull_request_template.md"].every((p)=>j.kept.includes(p))'; check "full-symlink-not-written-through"

# full-symlinked-config-not-rewritten
C=$(tree); seed_rules "$C"
mkdir "$C/.claude"; printf '{}' > "$C/real.json"; ln -s ../real.json "$C/$CFG"
edit "$MIN" "$TMP/sym.json" 'j["rules to target"].sam="rules/git.md"'
run "$C" "$TMP/sym.json"
[ "$RC" -eq 0 ] && [ "$(cat "$C/real.json")" = "{}" ] && js "$TMP/out" 'j.notListed.length===1 && j.notListed[0].file==="rules/git.md"'; check "full-symlinked-config-not-rewritten"

# full-needs-answers
node "$IS" --root "$C" --full > "$TMP/out" 2>"$TMP/err"; RC=$?
[ "$RC" -eq 2 ] && command grep -qF -- '--full needs --answers' "$TMP/err"; check "full-needs-answers"

STATUS=ok; [ "$FAIL" -eq 0 ] || STATUS=fail
echo "[test-init-full] status=$STATUS passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
