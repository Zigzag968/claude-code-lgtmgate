# Trial: replay keys read on the base branch (issue 1022)

Real run of the branch's `scripts/ready-replay.sh` on a pull request of a canary repository whose base is not the default branch.

- Run 2026-12-26 inside the harness sandbox, from a checkout of the canary, script at head 3a7194b3 of the fix branch.
- Default branch of the canary: no `replayPrepare`, no `testPaths`. Base branch of the pull request: `"replayPrepare": "true"`, `"testPaths": ["test"]`.
- Exit 0, six boxes proven, record posted.

Lines of the output and of the replay comment:

```
Replay keys taken from the base branch (unset on the default branch): replayPrepare, testPaths
ready-replay: replay record not used (record-keys): it was made with other replay keys
Old version: base overlaid with testPaths (test)
```

The earlier record of the same pull request, made by 1.7.0-beta.95 on the same head and base, had another `keys` digest: that version read neither key.

trial-result: pass
