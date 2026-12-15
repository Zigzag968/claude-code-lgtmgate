"""`next` and `inbox` with `status_source: native`, through the real wrapper and a fake runner."""

import contextlib
import io
import json
import subprocess
import unittest

import _support
import backlog_config
import backlog_triage
import next_item
from backlog_gh import Gh

STATUSES = [{"id": i, "name": name} for i, name in enumerate(("Backlog", "Todo", "In progress", "Done"), 2)]
LABELS = ("type:bug", "size:S", "exec:agent")
BOX = "- [ ] it works\n"


def config(extra="status_source: native\n", repo="acme/widgets"):
    with _support.tmpdir() as project:
        head = "contract: 1\nmode: propose\n%s" % ("repo: %s\n" % repo if repo else "")
        _support.write_config(project, head + extra)
        cfg = backlog_config.load_config(project)
    assert cfg.mode == "propose", cfg.reason
    return cfg


def item(number, status="Todo", labels=LABELS, text=BOX, blockers=()):
    """One issue as `(gh issue list entry, REST entry)`."""
    listed = _support.issue(number, *labels, blockers=list(blockers))
    rest = {"number": number, "body": text, "status": None if status is None else {"id": 1, "name": status}}
    return listed, rest


def runner(*items, statuses=STATUSES, extra_rest=()):
    return _support.FakeRunner(
        issues=[listed for listed, _ in items],
        rest_issues=[rest for _, rest in items] + list(extra_rest),
        statuses=statuses,
    )


def run(entry, argv, fake, cfg=None):
    cfg = cfg or config()
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = entry(argv, cfg, gh=Gh(cfg, runner=fake))
    return code, out.getvalue()


def picked(fake, argv=(), cfg=None):
    code, out = run(next_item.main, ["--json"] + list(argv), fake, cfg)
    assert code == 0, out
    data = json.loads(out)
    skipped = {entry["number"]: entry["reasons"] for entry in data.get("skipped", [])}
    return data["candidates"], skipped


class NativeNextTest(unittest.TestCase):
    def test_todo_is_selected_although_promotion_is_off(self):
        self.assertEqual(config().promotion, "none")
        code, out = run(next_item.main, [], runner(item(1)))
        self.assertEqual(code, 0)
        self.assertIn("selected=#1 ", out)
        self.assertNotIn("skipped=", out)

    def test_refused_todo_is_skipped_with_its_reason_and_the_next_one_is_selected(self):
        cases = {
            "status-label:status:needs-info": item(1, labels=LABELS + ("status:needs-info",)),
            "no-acceptance": item(1, text="nothing to check"),
            "open-blocker:9": item(1, blockers=[{"number": 9, "state": "OPEN"}]),
        }
        for reason, first in cases.items():
            with self.subTest(reason):
                code, out = run(next_item.main, [], runner(first, item(2)))
                self.assertEqual(code, 0)
                self.assertIn("[next-item] skipped=#1 reasons=%s\n" % reason, out)
                self.assertIn("selected=#2 ", out)
                self.assertLess(out.index("skipped="), out.index("selected="))

    def test_todo_without_executor_is_never_selected(self):
        self.assertEqual(picked(runner(item(1, labels=("type:bug", "size:S")))), ([], {}))

    def test_nightly_needs_its_executor_flag(self):
        fake = lambda: runner(item(1, labels=("type:bug", "size:S", "nightly")))
        self.assertEqual(picked(fake()), ([], {1: ["protected-present:nightly"]}))
        self.assertEqual(picked(fake(), ["--executor", "nightly"]), ([1], {}))

    def test_missing_status_is_reported_and_other_statuses_are_silent(self):
        fake = runner(item(1, status=None), item(2, status="Backlog"), item(3, status="In progress"))
        self.assertEqual(picked(fake), ([], {1: ["no-native-status"]}))

    def test_issue_absent_from_the_rest_read_is_not_a_candidate(self):
        listed, _ = item(1)
        fake = _support.FakeRunner(issues=[listed], rest_issues=[], statuses=STATUSES)
        self.assertEqual(picked(fake), ([], {1: ["no-native-status"]}))

    def test_pull_request_entries_of_the_rest_read_are_ignored(self):
        pr = {"number": 1, "pull_request": {}, "status": None}
        self.assertEqual(picked(runner(item(1), extra_rest=[pr])), ([1], {}))

    def test_unavailable_statuses_fail_closed(self):
        cases = {
            "answered 404": runner(item(1), statuses=None),
            "roles.ready: 'Todo'": runner(item(1), statuses=[{"name": "Backlog"}]),
            "payload is not a list": runner(item(1), statuses={"message": "nope"}),
            "unexpected status on #1": runner(item(1), extra_rest=[{"number": 1, "status": "Todo"}]),
            "gh api planning-statuses failed": _support.FakeRunner(
                fail=subprocess.CalledProcessError(1, "gh", stderr="gh: Server Error (HTTP 500)")
            ),
        }
        for message, fake in cases.items():
            with self.subTest(message):
                code, out = run(next_item.main, [], fake)
                self.assertEqual(code, 1)
                self.assertIn("[next-item] error: ", out)
                self.assertIn(message, out)
                self.assertNotIn("queue empty", out)

    def test_rest_paths_are_fixed_and_nothing_is_written(self):
        for repo, prefix in (("acme/widgets", "repos/acme/widgets/"), (None, "repos/{owner}/{repo}/")):
            with self.subTest(repo=repo):
                fake = runner(item(1))
                picked(fake, cfg=config(repo=repo))
                self.assertEqual(
                    [call[2:] for call in fake.calls if call[1] == "api"],
                    [[prefix + "planning-statuses"], [prefix + "issues?state=open&per_page=100", "--paginate", "--slurp"]],
                )
                self.assertEqual(fake.writes(), [])
                self.assertNotIn(("issue", "create"), fake.verbs())

    def test_labels_mode_reads_no_rest_path_and_reports_no_skip(self):
        fake = runner(item(1, labels=LABELS + ("status:ready",)))
        code, out = run(next_item.main, ["--json"], fake, config(extra=""))
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["candidates"], [1])
        self.assertNotIn("skipped", json.loads(out))
        self.assertEqual([call for call in fake.calls if call[1] == "api"], [])


class NativeInboxTest(unittest.TestCase):
    def test_inbox_lists_backlog_no_status_and_waiting(self):
        fake = runner(
            item(1, status="Backlog"),
            item(2, status=None),
            item(3, status="In progress", labels=("status:needs-info",)),
            item(4, status="Todo"),
        )
        code, out = run(backlog_triage.main_inbox, [], fake)
        self.assertEqual(code, 0, out)
        self.assertEqual(
            [(entry["number"], entry["nativeStatus"]) for entry in json.loads(out)],
            [(1, "Backlog"), (2, None), (3, "In progress")],
        )
        self.assertNotIn(BOX.strip(), out)

    def test_inbox_counts_of_next(self):
        fake = runner(item(1, status="Backlog"), item(2, status=None), item(3, labels=("status:needs-info",)))
        code, out = run(next_item.main, ["--json"], fake)
        self.assertEqual((code, json.loads(out)["inbox"], json.loads(out)["needs_info"]), (0, 2, 1))


if __name__ == "__main__":
    unittest.main()
