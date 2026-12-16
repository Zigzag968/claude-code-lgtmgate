## A slice that touches replay or a hook asks for a real trial

> Rule of this repository only; it reaches Sam through `agentContext` in `.claude/pipeline.config.json`.

When you plan a slice, ask in the impact table whether it touches replay or a hook: the plugin's `hooks/` directory or the proof replay (the ready replay, the merge script's replay).

If it touches replay or a hook, the first slice of the epic (or the lone slice) carries one real-environment trial: the real tool run in a real session, not only a unit test.

The trial is a normal acceptance box, never `[human-gate]`: its command reads the result recorded in the pull request or in a file of the branch, for example `command grep -F 'trial-result: pass' <recorded file>` with `expectedExit` 0.

A later slice of the epic builds on it only once that result is recorded.
