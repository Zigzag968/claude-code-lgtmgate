"""`set --status ready|inbox` and `file` with `status_source: native`: the native status is written, no status label.

In-process, fake runner only (no live gh).
"""

import contextlib
import io
import unittest

import _support
import backlog_file
import backlog_set
from backlog_gh import Gh
from test_set import BODY, SetBase, edit_argv

STATUSES = [{"name": "Backlog"}, {"name": "Todo"}]
PATCH_TODO = ["gh", "api", "-X", "PATCH", "repos/acme/widgets/issues/1", "-f", "status=Todo"]
PATCH_BACKLOG = ["gh", "api", "-X", "PATCH", "repos/acme/widgets/issues/1", "-f", "status=Backlog"]


class NativeBase(SetBase):
    EXTRA = "status_source: native\npromotion: checked\n"

    def setUp(self):
        super().setUp()
        self.cfg = self.make_cfg(extra=self.EXTRA)

    def candidate(self, *labels, body=BODY, state="OPEN"):
        labels = labels or ("type:feature", "status:needs-info", "size:S", "exec:agent")
        return _support.issue(1, *labels, blockers=[], body=body, state=state)

    def native(self, argv, issues=None, status="Backlog", **kw):
        kw.setdefault("statuses", STATUSES)
        kw.setdefault("native_statuses", {} if status is None else {1: status})
        return self.run_set(argv, issues=[self.candidate()] if issues is None else issues, **kw)


class TestNativeStatusWrite(NativeBase):
    def test_ready_sends_one_patch_and_removes_the_stop_label(self):
        rc, out, runner = self.native(["--issue", "1", "--status", "ready", "--apply", "--reason", "clear"])
        self.assertEqual(rc, 0, out)
        self.assertEqual(runner.status_writes(), [PATCH_TODO])
        self.assertEqual(runner.writes(), [edit_argv(1, "--remove-label", ["status:needs-info"])])
        self.assertIn("[set] #1 native status Backlog -> Todo", out)
        self.assertIn("[set] applied: status Backlog -> Todo", out)
        lines = self.journal_lines()
        self.assertEqual([line["status"] for line in lines], ["intent", "applied"])
        self.assertEqual((lines[0]["status_before"], lines[0]["status_after"]), ("Backlog", "Todo"))

    def test_the_labels_are_changed_before_the_status(self):
        _, _, runner = self.native(["--issue", "1", "--status", "ready", "--apply"])
        self.assertEqual([c[1] for c in runner.calls if c[1] == "api" and "-X" in c or tuple(c[1:3]) == ("issue", "edit")],
                         ["issue", "api"])

    def test_inbox_sends_one_patch_to_backlog(self):
        rc, out, runner = self.native(["--issue", "1", "--status", "inbox", "--apply"], status="Todo")
        self.assertEqual(rc, 0, out)
        self.assertEqual(runner.status_writes(), [PATCH_BACKLOG])
        self.assertEqual(runner.writes(), [edit_argv(1, "--remove-label", ["status:needs-info"])])

    def test_every_live_status_label_goes_away_including_the_legacy_ones(self):
        issues = [self.candidate("type:feature", "status:inbox", "status:needs-info", "size:S", "exec:agent")]
        rc, out, runner = self.native(["--issue", "1", "--status", "ready", "--apply"], issues=issues)
        self.assertEqual(rc, 0, out)
        self.assertEqual(runner.writes(), [edit_argv(1, "--remove-label", ["status:inbox,status:needs-info"])])

    def test_without_a_label_to_remove_only_the_status_is_written(self):
        issues = [self.candidate("type:feature", "size:S", "exec:agent")]
        rc, out, runner = self.native(["--issue", "1", "--status", "ready", "--apply"], issues=issues)
        self.assertEqual(rc, 0, out)
        self.assertEqual(runner.writes(), [])
        self.assertEqual(runner.status_writes(), [PATCH_TODO])

    def test_a_closed_issue_is_refused_with_no_patch_and_no_label_call(self):
        rc, out, runner = self.native(["--issue", "1", "--status", "ready", "--apply"], issues=[self.candidate(state="CLOSED")])
        self.assertEqual(rc, 1)
        self.assertIn("issue-not-open", out)
        self.assertEqual((runner.status_writes(), runner.writes()), ([], []))

    def test_ready_without_the_promotion_opt_in_is_refused_before_any_call(self):
        cfg = self.make_cfg(extra="status_source: native\n")
        rc, out, runner = self.native(["--issue", "1", "--status", "ready", "--apply"], cfg=cfg)
        self.assertEqual(rc, 1)
        self.assertIn("promotion-off", out)
        self.assertEqual(runner.calls, [])

    def test_a_candidate_missing_the_checkbox_the_size_or_the_type_is_refused(self):
        for issue in (
            self.candidate(body="no list"),
            self.candidate("type:feature", "status:needs-info", "exec:agent"),
            self.candidate("size:S", "status:needs-info", "exec:agent"),
        ):
            with self.subTest(issue=issue["labels"]):
                rc, out, runner = self.native(["--issue", "1", "--status", "ready", "--apply"], issues=[issue])
                self.assertEqual(rc, 1, out)
                self.assertRegex(out, "rejected: lint:|promotion:")
                self.assertEqual((runner.status_writes(), runner.writes()), ([], []))

    def test_ready_needs_an_executor_like_the_label_path(self):
        issues = [self.candidate("type:feature", "size:S")]
        rc, out, runner = self.native(["--issue", "1", "--status", "ready", "--apply"], issues=issues)
        self.assertEqual(rc, 1)
        self.assertIn("lint:ready-no-executor", out)
        self.assertEqual((runner.status_writes(), runner.writes()), ([], []))

    def test_ready_is_a_promotion_even_when_no_label_changes(self):
        issues = [self.candidate("type:feature", "size:S", "exec:agent", body="no list")]
        rc, out, runner = self.native(["--issue", "1", "--status", "ready", "--apply"], issues=issues)
        self.assertEqual(rc, 1)
        self.assertIn("no-acceptance", out)
        self.assertEqual(runner.status_writes(), [])

    def test_a_status_already_in_the_target_state_is_a_noop(self):
        issues = [self.candidate("type:feature", "size:S", "exec:agent")]
        rc, out, runner = self.native(["--issue", "1", "--status", "ready", "--apply"], issues=issues, status="Todo")
        self.assertEqual(rc, 0, out)
        self.assertIn("noop (already in the target state)", out)
        self.assertEqual((runner.status_writes(), runner.writes()), ([], []))

    def test_a_status_already_in_target_with_a_label_change_writes_the_labels_only(self):
        rc, out, runner = self.native(["--issue", "1", "--status", "ready", "--apply"], status="Todo")
        self.assertEqual(rc, 0, out)
        self.assertEqual(runner.status_writes(), [])
        self.assertEqual(runner.writes(), [edit_argv(1, "--remove-label", ["status:needs-info"])])

    def test_dry_run_writes_nothing_and_prints_the_native_plan(self):
        rc, out, runner = self.native(["--issue", "1", "--status", "ready"])
        self.assertEqual(rc, 0, out)
        self.assertIn("[set] #1 native status Backlog -> Todo", out)
        self.assertIn("dry-run only", out)
        self.assertEqual((runner.status_writes(), runner.writes()), ([], []))
        self.assertFalse(self.journal_path().exists())

    def test_an_issue_with_no_status_prints_none(self):
        _, out, _ = self.native(["--issue", "1", "--status", "inbox"], status=None)
        self.assertIn("native status none -> Backlog", out)

    def test_a_repository_without_statuses_fails_closed_with_no_write(self):
        rc, out, runner = self.native(["--issue", "1", "--status", "ready", "--apply"], statuses=None)
        self.assertEqual(rc, 1)
        self.assertIn("unavailable", out)
        self.assertEqual((runner.status_writes(), runner.writes()), ([], []))

    def test_needs_info_stays_a_label_write_with_no_patch(self):
        issues = [self.candidate("type:feature", "status:inbox", "size:S")]
        rc, out, runner = self.native(["--issue", "1", "--status", "needs-info", "--apply"], issues=issues)
        self.assertEqual(rc, 0, out)
        self.assertEqual(runner.status_writes(), [])
        self.assertEqual(runner.writes(), [
            edit_argv(1, "--add-label", ["status:needs-info"]), edit_argv(1, "--remove-label", ["status:inbox"])])

    def test_the_labels_mode_is_unchanged(self):
        cfg = self.make_cfg(extra="promotion: checked\n")
        issues = [_support.issue(1, "type:feature", "status:inbox", "size:S", "exec:agent", blockers=[], body=BODY)]
        rc, out, runner = self.run_set(["--issue", "1", "--status", "ready", "--apply"], issues=issues, cfg=cfg)
        self.assertEqual(rc, 0, out)
        self.assertEqual(runner.status_writes(), [])
        self.assertEqual(runner.writes(), [
            edit_argv(1, "--add-label", ["status:ready"]), edit_argv(1, "--remove-label", ["status:inbox"])])

    def test_ready_still_counts_an_open_blocker_added_in_the_same_call(self):
        issues = [self.candidate(), _support.issue(2, "type:bug")]
        rc, out, runner = self.native(["--issue", "1", "--status", "ready", "--blocked-by", "2", "--apply"], issues=issues)
        self.assertEqual(rc, 1)
        self.assertIn("open-blocker:2", out)
        self.assertEqual(runner.status_writes(), [])


class TestFileNative(NativeBase):
    def file_cfg(self, extra=""):
        return self.make_cfg(extra="status_source: native\n" + extra)

    def run_file(self, argv, cfg, labels=("type:bug", "type:feature")):
        runner = _support.FakeRunner(issues=[], labels=list(labels), statuses=STATUSES)
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = backlog_file.main(["--title", "A new thing", "--body", "b"] + argv, cfg, gh=Gh(cfg, runner=runner))
        return rc, buf.getvalue(), runner

    def test_the_dry_run_labels_hold_no_status_label(self):
        rc, out, _ = self.run_file(["--label", "type:bug"], self.file_cfg())
        self.assertEqual(rc, 0, out)
        self.assertIn("verdict=ok", out)
        self.assertIn("[backlog-file] labels=type:bug\n", out)

    def test_the_create_call_carries_no_status_label(self):
        rc, out, runner = self.run_file(["--label", "type:bug", "--apply", "--confirm", self.digest(
            self.run_file(["--label", "type:bug"], self.file_cfg())[1], "payload-digest=")], self.file_cfg())
        self.assertEqual(rc, 0, out)
        create = next(c for c in runner.calls if tuple(c[1:3]) == ("issue", "create"))
        self.assertEqual([a for a in create if a.startswith("--label=")], ["--label=type:bug"])

    def test_a_status_label_is_refused(self):
        for label in ("status:inbox", "status:ready", "status:needs-info"):
            with self.subTest(label=label):
                rc, out, _ = self.run_file(["--label", "type:bug", "--label", label], self.file_cfg())
                self.assertIn("status-not-intake", out)

    def test_an_intake_status_other_than_backlog_is_refused(self):
        statuses = STATUSES + [{"name": "Draft"}]
        cfg = self.file_cfg("roles:\n  intake: Draft\n")
        self.assertEqual(cfg.roles["intake"], "Draft")
        self.assertIn("intake-status-not-backlog", backlog_file.validate_intake("t", "", ["type:bug"], cfg, []))
        self.assertNotIn("intake-status-not-backlog", backlog_file.validate_intake("t", "", ["type:bug"], self.file_cfg(), []))
        self.assertTrue(statuses)

    def test_the_labels_mode_still_forces_the_intake_label(self):
        cfg = self.make_cfg(extra="")
        self.assertEqual(backlog_file.final_labels(["type:bug"], cfg), ["type:bug", "status:inbox"])


if __name__ == "__main__":
    unittest.main()
