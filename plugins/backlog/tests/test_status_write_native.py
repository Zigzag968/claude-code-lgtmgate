"""`StatusGh` (the native-status write chokepoint) and `execute_status` (its applier): one place, journaled, undone.

In-process, fake runner only (no live gh).
"""

import contextlib
import io
import json
import unittest

import _support
import backlog_apply
import backlog_config
import backlog_gh
from backlog_common import LabelEdit
from backlog_gh import ApplyGh, DepGh, Gh, ModeError, StatusGh
from test_apply_surface import construction_sites
from test_set import SetBase

PATCH_TODO = ["gh", "api", "-X", "PATCH", "repos/acme/widgets/issues/5", "-f", "status=Todo"]


def native_cfg(mode="write-supervised", repo="acme/widgets", extra=""):
    with _support.tmpdir() as project:
        _support.write_repo_config(project, repo=repo, mode=mode, extra="status_source: native\n" + extra)
        cfg = backlog_config.load_config(project)
    assert cfg.mode == mode, cfg.reason
    return cfg


class TestStatusGh(unittest.TestCase):
    def test_it_is_built_in_one_place_only(self):
        self.assertEqual(construction_sites("StatusGh"), ["backlog_apply.py"])

    def test_it_is_a_sibling_and_the_allow_lists_are_untouched(self):
        for other in (Gh, ApplyGh, DepGh):
            self.assertFalse(issubclass(StatusGh, other))
        self.assertEqual(backlog_gh.WRITE_ALLOW, frozenset({("issue", "create")}))
        self.assertEqual(backlog_gh.APPLY_ALLOW, frozenset({("issue", "edit"), ("label", "create"), ("label", "edit")}))

    def test_it_builds_only_in_a_writing_mode_with_a_native_config_and_a_valid_repo(self):
        for mode in ("off", "propose"):
            with self.subTest(mode=mode), self.assertRaises(ModeError):
                StatusGh(native_cfg(mode=mode), runner=_support.FakeRunner())
        with self.assertRaises(ModeError):
            StatusGh(backlog_config.default_config("write-supervised", "acme/widgets"), runner=_support.FakeRunner())
        for repo in (None, "not a repo", "a/b c"):
            with self.subTest(repo=repo), self.assertRaises(ModeError):
                StatusGh(native_cfg_repo(repo))
        StatusGh(native_cfg("free"), runner=_support.FakeRunner())

    def test_the_argv_is_exactly_one_patch_shape(self):
        runner = _support.FakeRunner()
        StatusGh(native_cfg(), runner=runner).set_status(5, "Todo")
        self.assertEqual(runner.calls, [PATCH_TODO])

    def test_a_name_other_than_the_two_roles_or_a_bad_number_never_runs(self):
        runner = _support.FakeRunner()
        gh = StatusGh(native_cfg(), runner=runner)
        for number, name in ((5, "Done"), (5, "todo"), (5, ""), (5, None), (0, "Todo"), (-1, "Todo"), (True, "Todo"), ("5", "Todo")):
            with self.subTest(number=number, name=name), self.assertRaises(ModeError):
                gh.set_status(number, name)
        self.assertEqual(runner.calls, [])

    def test_the_roles_of_the_config_are_the_allowed_names(self):
        runner = _support.FakeRunner()
        gh = StatusGh(native_cfg(extra="roles:\n  ready: In progress\n"), runner=runner)
        gh.set_status(5, "In progress")
        self.assertEqual(runner.calls[0][-1], "status=In progress")

    def test_one_call_per_instance(self):
        gh = StatusGh(native_cfg(), runner=_support.FakeRunner())
        gh.set_status(5, "Todo")
        with self.assertRaises(ModeError):
            gh.set_status(5, "Backlog")

    def test_the_answer_is_never_read(self):
        for stdout in ("", "garbage {", "[1,2]", '{"status": 3}'):
            with self.subTest(stdout=stdout):
                gh = StatusGh(native_cfg(), runner=lambda argv, **kw: type("R", (), {"stdout": stdout})())
                gh.set_status(5, "Todo")

    def test_a_failing_call_is_a_runtime_error(self):
        runner = _support.FakeRunner(native_statuses={}, fail_status_at=1)
        with self.assertRaises(RuntimeError):
            StatusGh(native_cfg(), runner=runner).set_status(5, "Todo")


def native_cfg_repo(repo):
    from types import SimpleNamespace

    base = native_cfg()
    return SimpleNamespace(mode=base.mode, status_source="native", repo=repo, roles=base.roles)


class TestFetchNativeStatus(unittest.TestCase):
    def gh(self, **kw):
        kw.setdefault("statuses", [{"name": "Backlog"}, {"name": "Todo"}])
        return Gh(native_cfg(), runner=_support.FakeRunner(issues=[_support.issue(5, "type:bug")], **kw))

    def test_it_reads_the_status_name_and_none(self):
        self.assertEqual(self.gh(native_statuses={5: "Todo"}).fetch_native_status(5), "Todo")
        self.assertIsNone(self.gh().fetch_native_status(5))

    def test_it_fails_closed_without_statuses_and_on_a_bad_number(self):
        with self.assertRaises(RuntimeError):
            self.gh(statuses=None).fetch_native_status(5)
        with self.assertRaises(ModeError):
            self.gh().fetch_native_status(0)

    def test_it_fails_closed_on_a_payload_of_another_shape(self):
        for payload in ('[]', '{"number": 6}', '{"number": 5, "status": "Todo"}', '{"number": 5, "status": {"name": 3}}'):
            with self.subTest(payload=payload):
                def runner(argv, payload=payload, **kw):
                    out = json.dumps([{"name": "Backlog"}, {"name": "Todo"}]) if argv[2].endswith("planning-statuses") else payload
                    return type("R", (), {"stdout": out})()
                with self.assertRaises(RuntimeError):
                    Gh(native_cfg(), runner=runner).fetch_native_status(5)


class TestExecuteStatus(SetBase):
    def setUp(self):
        super().setUp()
        self.cfg = self.make_cfg(extra="status_source: native\n")

    def edit(self, add=(), remove=("status:needs-info",)):
        return LabelEdit(issue=1, before=("status:needs-info", "type:bug"), after=("type:bug",), add=tuple(add),
                         remove=tuple(remove), reason="r")

    def run_status(self, edit=None, status="Todo", before="Backlog", **kw):
        kw.setdefault("statuses", [{"name": "Backlog"}, {"name": "Todo"}])
        kw.setdefault("native_statuses", {1: before})
        runner = self.new_runner([_support.issue(1, "type:bug", "status:needs-info")], **kw)
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = backlog_apply.execute_status(self.cfg, edit or self.edit(), status, before, "r", apply_runner=runner)
        return rc, buf.getvalue(), runner

    def test_the_labels_then_the_patch_then_the_check_read(self):
        rc, out, runner = self.run_status()
        self.assertEqual(rc, 0, out)
        kinds = []
        for call in runner.calls:
            if call[1:3] == ["issue", "edit"]:
                kinds.append("labels")
            elif "PATCH" in call:
                kinds.append("patch")
            elif call[1] == "api" and call[2].endswith("/issues/1"):
                kinds.append("get")
        self.assertEqual(kinds, ["labels", "patch", "get"])

    def test_the_intent_line_is_written_before_the_first_write_and_the_outcome_after(self):
        seen = []
        runner_kw = {"before_write": lambda argv: seen.append(
            [line["status"] for line in self.journal_lines()] if self.journal_path().exists() else [])}
        rc, out, _ = self.run_status(**runner_kw)
        self.assertEqual(rc, 0, out)
        self.assertTrue(seen and all(state == ["intent"] for state in seen), seen)
        self.assertEqual([line["status"] for line in self.journal_lines()], ["intent", "applied"])
        self.assertEqual({line["kind"] for line in self.journal_lines()}, {"status"})

    def test_a_status_that_reads_back_unchanged_is_an_uncertain_state_not_a_rollback(self):
        rc, out, runner = self.run_status(ignore_status=True)
        self.assertEqual(rc, 1)
        self.assertIn("uncertain state", out)
        self.assertIn("may have been written", out)
        self.assertEqual(
            [c[4] for c in runner.writes()], ["--remove-label=status:needs-info", "--add-label=status:needs-info"])
        self.assertEqual([line["status"] for line in self.journal_lines()], ["intent", "partial"])

    def test_a_status_that_reads_back_unchanged_with_no_label_change_is_partial_too(self):
        rc, out, runner = self.run_status(edit=self.edit(remove=()), ignore_status=True)
        self.assertEqual(rc, 1)
        self.assertIn("uncertain state", out)
        self.assertEqual([line["status"] for line in self.journal_lines()], ["intent", "partial"])

    def test_a_patch_failure_after_a_label_change_restores_the_labels(self):
        rc, out, runner = self.run_status(fail_status_at=1)
        self.assertEqual(rc, 1)
        self.assertEqual(len(runner.status_writes()), 1)
        self.assertEqual(runner.issues[0]["labels"], [{"name": "type:bug"}, {"name": "status:needs-info"}])
        self.assertEqual([line["status"] for line in self.journal_lines()], ["intent", "rolled-back"])

    def test_a_patch_failure_with_no_label_change_is_journaled_failed(self):
        rc, out, runner = self.run_status(edit=self.edit(remove=()), fail_status_at=1)
        self.assertEqual(rc, 1)
        self.assertEqual(runner.writes(), [])
        self.assertEqual([line["status"] for line in self.journal_lines()], ["intent", "failed"])

    def test_a_failing_label_step_sends_no_patch(self):
        rc, out, runner = self.run_status(fail_write_at=1)
        self.assertEqual(rc, 1)
        self.assertEqual(runner.status_writes(), [])
        self.assertEqual([line["status"] for line in self.journal_lines()], ["intent", "failed"])

    def test_a_failing_undo_is_journaled_partial_never_a_silent_success(self):
        rc, out, runner = self.run_status(fail_status_at=1, fail_write_at=2)
        self.assertEqual(rc, 1)
        self.assertIn("could not be undone", out)
        self.assertEqual([line["status"] for line in self.journal_lines()], ["intent", "partial"])

    def test_a_refused_precondition_writes_nothing(self):
        self.cfg = self.make_cfg(mode="propose", extra="status_source: native\n")
        rc, out, runner = self.run_status()
        self.assertEqual(rc, 1)
        self.assertEqual((runner.calls, self.journal_path().exists()), ([], False))

    def test_no_journal_line_holds_issue_text(self):
        self.run_status()
        self.assertNotIn("the thing works", self.journal_path().read_text())


if __name__ == "__main__":
    unittest.main()
