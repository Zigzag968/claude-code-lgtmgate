#!/usr/bin/env bash
# The cases of tests/scripts/test-ready-replay.sh about the calling session (sourced, never executed; #830): a harness sandbox. On the
# helpers of ready-replay-cases.sh. RUN_ENV is word-split by run(): its values hold no space.

# ---- sandbox ---------------------------------------------------------------------------------
SB_PASSWORD='fake-proxy-password-830'
SB_PROXY="http://agent:$SB_PASSWORD@127.0.0.1:9"
SB_SETTING="'lgtmgate.probe=injected-830'" # the quotes are part of the format of GIT_CONFIG_PARAMETERS

sb_env() { echo "SANDBOX_RUNTIME=1 HTTPS_PROXY=$SB_PROXY SSL_CERT_FILE=$BASE/ca-bundle.pem GIT_CONFIG_PARAMETERS=$SB_SETTING"; }

# a `git` first on PATH that records what each network command of the replay saw
sb_git_shim() {
  mkdir -p "$D/shim"
  cat > "$D/shim/git" <<SHIM
#!/bin/sh
if [ "\$1" = -C ]; then command="\$3"; else command="\$1"; fi
case "\$command" in
  clone|fetch|ls-remote) printf '%s %s %s %s\n' "\$command" "\${HTTPS_PROXY:-none}" "\${SSL_CERT_FILE:-none}" "\${GIT_CONFIG_PARAMETERS:-none}" >> '$D/git-seen' ;;
esac
exec '$(command -v git)' "\$@"
SHIM
  chmod +x "$D/shim/git"
}

sb_git_saw() { # every recorded command saw the three values, and each of the three commands was recorded
  local command
  for command in clone fetch ls-remote; do grep -q "^$command " "$D/git-seen" || return 1; done
  ! grep -vF -- " $SB_PROXY $BASE/ca-bundle.pem $SB_SETTING" "$D/git-seen" | grep -q .
}

no_secret_posted() { ! grep -qF -- "$SB_PASSWORD" "$D/out" && ! grep -qF -- "$SB_PASSWORD" "$D/log.comment"; }

case_ready_sandbox() {
  : > "$BASE/ca-bundle.pem"
  qsetup sb "non-regression|0|test \"\$HTTPS_PROXY\" = '$SB_PROXY' && test \"\$SSL_CERT_FILE\" = '$BASE/ca-bundle.pem' && test \"\$(git config --get lgtmgate.probe)\" = injected-830"
  sb_git_shim
  PATH="$D/shim:$PATH" RUN_ENV="$(sb_env)" qrun
  expect_ready "sandbox: the ready replay runs, and a box sees the proxy, the certificate and the git setting"
  check_that "sandbox: the record says sandbox" field_is "$D/log.comment" sandbox=yes
  check_that "sandbox: clone, fetch and ls-remote saw them" sb_git_saw

  qsetup sb-red 'non-regression|0|word=${HTTPS_PROXY#*agent:}; echo "word ${word%@*}"; echo "url $HTTPS_PROXY"; false'
  RUN_ENV="$(sb_env)" qrun
  expect_ready_refusal "sandbox: a box that prints the values and fails" 'ready-replay: REFUSED replay-red: box ac:2' 1
  check_that "sandbox: no value in the output or in the comment" no_secret_posted
  check_that "sandbox: the output names the variable" has 'url [HTTPS_PROXY]'
  check_that "sandbox: the password alone is replaced too" has 'word [HTTPS_PROXY]'

  qsetup sb-outside 'non-regression|0|test -z "${HTTPS_PROXY:-}"'
  RUN_ENV="HTTPS_PROXY=$SB_PROXY" qrun
  expect_ready "sandbox: control, outside a sandbox a box sees no proxy variable"
  check_that "sandbox: control: the record says no sandbox" field_is "$D/log.comment" sandbox=no

  rrsetup ready-sb-merge
  RUN_ENV="SANDBOX_RUNTIME=1 LM_SANDBOX_ACCEPTED=1" rrun
  expect_refusal "sandbox: the merge still refuses, whatever the environment says" replay-sandbox 3
}
