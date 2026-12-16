# Trial record: adoption gate of the merge hook (#768)

Real-environment trial (`.claude/rules/slice-trial.md`): the real `hooks/block-merge-unchecked.sh` and the real `gh` (authenticated, real network), no fake for the config read. A thin wrapper `gh` (kept under `$TMPDIR`) forwards every call to `/opt/homebrew/bin/gh` except the read of `repos/<o>/<r>/pulls/7`, which it answers with a pull request json (one open acceptance box, `base.ref` main, head `feat/x`). No issue, pull request or merge was created anywhere.

Wrapper PATH: `PATH="$TMPDIR/trial/bin:$PATH"`. Input: `{"tool_name":"Bash","tool_input":{"command":"gh pr merge 7 -R <repo> --merge"}}` on stdin of `bash hooks/block-merge-unchecked.sh`.

## (a) Adopted repository: Zigzag968/claude-code-lgtmgate (real 200 on the config read)

```
BLOCKED by pr-acceptance gate: the PR acceptance checklist still has unchecked items (- [ ]).
Morgan must verify + tick every box (with proof) before merge — see .claude/rules/pr-acceptance.md; see docs/consumer-reference.md (hook messages).
rc=2
```

Expected: refusal, rc 2. Held.

## (b) Repository without `.claude/pipeline.config.json`: octocat/Hello-World (real 404 on both reads)

```
(no output)
rc=0
```

Expected: no gate, rc 0 (the real `gh` 404 text, `gh: Not Found (HTTP 404)`, matches `(HTTP 404)` in `target_prefix`). Held.

trial-result: pass
