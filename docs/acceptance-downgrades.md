# Acceptance criteria that were downgraded (bilan of issue #725)

Six pull requests shipped with a criterion of their issue rewritten, demoted or proven on reconstructed data. This page lists each one
with its original wording (the criterion as the issue states it) and where it stands today. A reference is either a fixture or test
path that exists in this repository (in backticks) or the number of a tracked issue. `bash tests/scripts/test-downgrade-list.sh`
reads this table and checks each reference.

Verified on 2026-12-17: the state of each pull request and issue by REST (`gh api repos/{owner}/{repo}/pulls/<n>`, `.../issues/<n>`),
the original wording against the body of the issue the pull request closes, the fixtures by `grep` and `ls` on the branch.

The check that keeps this from happening again is `plan-issue-criterion-dropped` (see `docs/consumer-reference.md`): a first
acceptance list must cover each criterion of the issue or give a written reason.

| Case | Original wording | State today | Reference |
|---|---|---|---|
| #711 | A replayed fixture covers a batch where one op's read fails: zero write is issued for that op. ; The count of probe agent calls per run before and after is recorded in the PR body (command and output from a recorded run). (criteria of #614) | Merged. Delivered three shell tests with a simulated `gh` and a "4 to 2" count deduced from the code, not measured. No fixture in `fixtures/incidents` exercises the `phase` op of `scripts/runtime/pr-write.sh`. Gap. | #987 |
| #591 | [human-gate] The maintainer launches one run and confirms the widget, the panel title and the panel description read as wanted. (criterion ac:4 of #580) | Merged. The box was ticked from a bundle read; the run card still showed `issue-<N>-<hash>` (measured in #605). #605 and #606 are closed as not planned. | #606 |
| #714 | Each of the four fixtures carries a `proof-command ac:` line in its recorded Sam plan (criterion of #688) | Merged. The fixtures were edited by hand and the engine takes the `plan-artifact-unreadable` fallback in 212, 257, 396 and 699 fixtures; a real recorded plan-stage run that reads the plan artifact (no fallback) is now published, `fixtures/incidents/962-plan-artifact-recorded.json`; the four hand-edited fixtures stay as they are. | `fixtures/incidents/962-plan-artifact-recorded.json` |
| #609 | The usage per agent shown by the mod for one replayed canary run equals the usage of the same agents in the run transcript within 2 percent; both figures are pasted in the PR body. (criterion ac:2 of #587) | Pull request closed, not merged: abandoned with #587, closed as not planned. | #587 |
| #686 | `node scripts/publish-fixture.cjs` on a capture of the `worktree-git-dir-not-writable` escalation ends with `[publish-fixture] status=ok`, or its refusal names the pass that changed the outcome. (criterion of #657) | Merged. Proven on a synthetic case; the cause class (a value echoed by the outcome and changed by redaction) is tested in the reference below; the original captures are lost. | `tests/scripts/lib/publish-fixture-setup.sh` |
| #703 | A test replays the review-attest keys of the incident with the window-end read carrying the nonce: 5 boxes proven, final status `ready`, no `nick-no-op`. (criterion of #699) | Merged. Proven on a recomposed fixture, not a faithful capture of the incident; the replay is green. | `fixtures/incidents/699-window-start-digest-verify-ready.json` |
