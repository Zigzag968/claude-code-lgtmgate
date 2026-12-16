"""`lint` with `status_source: native`, and the two write-side consequences it forces."""

import contextlib
import io
import unittest

import _support
import backlog_catchup
import backlog_config
import backlog_file
import backlog_lint
from backlog_gh import Gh


def config():
    with _support.tmpdir() as project:
        _support.write_repo_config(project, extra="status_source: native\n")
        cfg = backlog_config.load_config(project)
    assert cfg.mode == "propose", cfg.reason
    return cfg


def codes(*labels, status=None):
    issue = dict(_support.issue(1, *labels), nativeStatus=status)
    return [violation.code for violation in backlog_lint.lint([issue], config(), caps={})]


class NativeLintTest(unittest.TestCase):
    def test_no_status_label_is_accepted(self):
        self.assertEqual(codes("type:bug"), [])
        self.assertEqual(codes("type:bug", "status:needs-info"), [])

    def test_replaced_labels_are_flagged(self):
        self.assertEqual(codes("type:bug", "status:inbox"), ["status-legacy"])
        self.assertEqual(codes("type:bug", "status:ready"), ["status-legacy"])

    def test_a_second_status_label_is_flagged(self):
        self.assertEqual(codes("type:bug", "status:needs-info", "status:ready"), ["status-legacy", "status-multiple"])

    def test_ready_checks_follow_the_native_status(self):
        self.assertEqual(codes("type:bug", "size:S", status="Todo"), ["ready-no-executor"])
        self.assertEqual(codes("type:bug", "size:S", status="Backlog"), [])

    def test_main_reads_the_native_status(self):
        cfg = config()
        fake = _support.FakeRunner(
            issues=[_support.issue(1, "type:bug", "size:S")],
            rest_issues=[{"number": 1, "status": {"name": "Todo"}}],
            statuses=[{"name": "Backlog"}, {"name": "Todo"}],
        )
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = backlog_lint.main(["--strict"], cfg, gh=Gh(cfg, runner=fake))
        self.assertEqual(code, 1)
        self.assertIn("#1 ready-no-executor: Todo needs an Executor", out.getvalue())


class NativeWriteSideTest(unittest.TestCase):
    def test_intake_sets_no_status_label(self):
        self.assertEqual(backlog_file.validate_intake("a title", "", ["type:bug"], config(), []), [])
        self.assertEqual(backlog_file.final_labels(["type:bug"], config()), ["type:bug"])

    def test_catchup_adds_no_status_label(self):
        result = backlog_catchup.map_legacy({"type:bug"}, config())
        self.assertEqual(result.after, frozenset({"type:bug"}))


if __name__ == "__main__":
    unittest.main()
