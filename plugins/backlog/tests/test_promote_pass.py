"""`backlog_cli.py promote-pass`: seasoning, author guard, daily cap, digest. In-process, fake runner only."""

import contextlib
import io
import json
import os
import re
import subprocess
import unittest
from datetime import datetime, timezone

import _support
import backlog_config
import backlog_promote_pass as bpp
from backlog_gh import Gh

BODY = "Do the thing.\n\n- [ ] it works\n"
GOOD = ("type:feature", "status:inbox", "size:S", "exec:agent")
DAY1 = datetime(2026, 12, 21, 7, 0, tzinfo=timezone.utc)
DAY2 = datetime(2026, 12, 22, 7, 0, tzinfo=timezone.utc)
STALE = "2026-12-10T10:00:00Z"
ACTOR = "bot-account"


class PassRunner(_support.FakeRunner):
    """FakeRunner plus the REST reads of the pass: user, pulls, blocked_by, events."""

    def __init__(self, *args, prs_rest=None, blocked=None, events=None, actor=ACTOR, **kw):
        super().__init__(*args, **kw)
        self.prs_rest = prs_rest or []
        self.blocked = blocked or {}
        self.events = events or {}
        self.actor = actor

    def _api(self, argv):
        path = argv[2]
        if "-X" not in argv:
            if path == "user":
                if self.actor is None:
                    raise subprocess.CalledProcessError(1, argv)
                return json.dumps({"login": self.actor})
            if "/pulls?" in path:
                return json.dumps([self.prs_rest])
            if "/dependencies/blocked_by" in path:
                return json.dumps([self.blocked.get(int(re.search(r"/issues/(\d+)/", path).group(1)), [])])
            if "/events" in path:
                return json.dumps([self.events.get(int(re.search(r"/issues/(\d+)/", path).group(1)), [])])
        return super()._api(argv)

    def graphql_calls(self):
        return [c for c in self.calls if tuple(c[1:3]) in (("issue", "list"), ("issue", "view"), ("pr", "list"))]


def world(*specs):
    """specs: (number, labels, body, updated_at, creator) -> (graphql-shaped issues, REST-shaped issues)."""
    issues, rest = [], []
    for number, labels, body, updated, creator in specs:
        issues.append(_support.issue(number, *labels, body=body, blockers=[]))
        rest.append({"number": number, "state": "open", "labels": [{"name": n} for n in labels], "body": body,
                     "updated_at": updated, "created_at": updated, "user": {"login": creator}})
    return issues, rest


class PassBase(_support.ApplyBase):
    def setUp(self):
        super().setUp()
        self.cfg = self.make_cfg(extra="promotion: checked\n")

    def paths(self, cfg=None):
        directory = bpp._directory(cfg or self.cfg)
        return directory / bpp.STATE_FILE, directory / bpp.JOURNAL_FILE

    def state(self):
        return json.loads(self.paths()[0].read_text())["issues"]

    def run_pass(self, specs, argv=(), now=DAY1, cfg=None, labels=None, **kw):
        cfg = cfg or self.cfg
        issues, rest = world(*specs)
        runner = PassRunner(issues=issues, rest_issues=rest,
                            labels=list(_support.APPLY_LIVE_LABELS if labels is None else labels), **kw)
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = bpp.main(list(argv), cfg, gh=Gh(cfg, runner=runner, max_calls=200), apply_runner=runner, now=now,
                          set_gh=lambda: Gh(cfg, runner=runner))
        return rc, buf.getvalue(), runner

    def digest(self, out):
        line = next(l for l in out.splitlines() if l.startswith("[promote-pass] json: "))
        return json.loads(line.split("json: ", 1)[1])


def good(number, body=BODY, updated=STALE, creator="someone", labels=GOOD):
    return (number, labels, body, updated, creator)


class TestSeasoning(PassBase):
    def test_first_sight_records_and_never_promotes(self):
        rc, out, runner = self.run_pass([good(1)], ["--apply"])
        self.assertEqual(rc, 0, out)
        d = self.digest(out)
        self.assertEqual((d["promoted"], d["recorded"]), ([], [{"issue": 1, "reason": "first-seen"}]))
        self.assertEqual(runner.writes(), [])
        self.assertEqual(self.state()["1"]["body_sha256"], bpp._body_hash(BODY))
        self.assertFalse(self.paths()[1].exists())

    def test_dry_run_writes_nothing_not_even_the_state(self):
        rc, out, runner = self.run_pass([good(1)])
        self.assertEqual(rc, 0, out)
        self.assertIn("dry-run only: nothing was written", out)
        self.assertFalse(self.paths()[0].exists())
        self.assertEqual(runner.writes(), [])

    def test_a_later_day_with_the_same_body_promotes_through_set(self):
        self.run_pass([good(1)], ["--apply"])
        rc, out, runner = self.run_pass([good(1)], ["--apply"], now=DAY2)
        self.assertEqual(rc, 0, out)
        self.assertEqual(self.digest(out)["promoted"], [1])
        self.assertEqual(len(runner.writes()), 2)  # set: add status:ready, then remove status:inbox
        self.assertIn("status:ready", " ".join(" ".join(c) for c in runner.writes()))
        lines = [json.loads(l) for l in self.paths()[1].read_text().splitlines()]
        self.assertEqual([l["status"] for l in lines], ["intent", "applied"])
        self.assertEqual(lines[0]["reason"], "promote-pass")
        self.assertTrue(lines[0]["promotion"]["ok"])
        self.assertNotIn("1", self.state())  # no longer inbox

    def test_the_same_day_second_pass_does_not_promote(self):
        self.run_pass([good(1)], ["--apply"])
        rc, out, runner = self.run_pass([good(1)], ["--apply"], now=DAY1.replace(hour=20))
        self.assertEqual(rc, 0, out)
        d = self.digest(out)
        self.assertEqual((d["promoted"], d["deferred"]), ([], [{"issue": 1, "reason": "seasoning:recorded-today"}]))
        self.assertEqual(runner.writes(), [])

    def test_a_changed_body_is_recorded_again_not_promoted(self):
        self.run_pass([good(1)], ["--apply"])
        rc, out, runner = self.run_pass([good(1, body=BODY + "- [ ] one more\n")], ["--apply"], now=DAY2)
        d = self.digest(out)
        self.assertEqual((d["promoted"], d["recorded"]), ([], [{"issue": 1, "reason": "body-changed"}]))
        self.assertEqual(runner.writes(), [])
        self.assertEqual(self.state()["1"]["first_seen"], "2026-12-22T07:00:00Z")

    def test_a_malformed_state_file_means_first_sight_for_everyone(self):
        path = self.paths()[0]
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("{not json")
        rc, out, runner = self.run_pass([good(1)], ["--apply"], now=DAY2)
        self.assertEqual(self.digest(out)["recorded"], [{"issue": 1, "reason": "first-seen"}])
        self.assertEqual(runner.writes(), [])

    def test_state_file_is_private(self):
        self.run_pass([good(1)], ["--apply"])
        self.assertEqual(os.stat(self.paths()[0]).st_mode & 0o777, 0o600)


class TestConditions(PassBase):
    def seasoned(self, specs, **kw):
        self.run_pass(specs, ["--apply"])
        return self.run_pass(specs, ["--apply"], now=DAY2, **kw)

    def test_no_agent_executor_is_refused_without_a_record(self):
        rc, out, _ = self.run_pass([good(1, labels=("type:feature", "status:inbox", "size:S"))], ["--apply"])
        self.assertEqual(self.digest(out)["refused"], [{"issue": 1, "codes": ["no-agent-executor"]}])
        self.assertEqual(self.state(), {})

    def test_an_open_pull_request_naming_the_issue_refuses_it(self):
        prs = [{"number": 50, "title": "feat: thing", "body": "Refs #1", "head": {"ref": "feat/x"}}]
        _, out, runner = self.run_pass([good(1)], ["--apply"], prs_rest=prs)
        self.assertEqual(self.digest(out)["refused"], [{"issue": 1, "codes": ["open-pr:50"]}])
        prs = [{"number": 51, "title": "x", "body": "", "head": {"ref": "feat/issue-2"}}]
        _, out, _ = self.run_pass([good(2)], ["--apply"], prs_rest=prs)
        self.assertEqual(self.digest(out)["refused"], [{"issue": 2, "codes": ["open-pr:51"]}])

    def test_an_issue_number_inside_another_number_is_not_a_link(self):
        prs = [{"number": 50, "title": "x", "body": "Refs #12 and #100", "head": {"ref": "feat/issue-120"}}]
        _, out, _ = self.run_pass([good(1)], ["--apply"], prs_rest=prs)
        self.assertEqual(self.digest(out)["refused"], [])

    def test_the_deterministic_check_refuses_with_every_code(self):
        specs = [good(1, body="no boxes", labels=("type:feature", "status:inbox", "size:L", "exec:agent"))]
        _, out, runner = self.seasoned(specs)
        self.assertEqual(self.digest(out)["refused"], [{"issue": 1, "codes": ["no-acceptance", "size-not-candidate"]}])
        self.assertEqual(runner.writes(), [])

    def test_an_open_native_blocker_refuses(self):
        _, out, runner = self.seasoned([good(1)], blocked={1: [{"number": 9, "state": "open"}]})
        self.assertEqual(self.digest(out)["refused"], [{"issue": 1, "codes": ["open-blocker:9"]}])
        self.assertEqual(runner.writes(), [])

    def test_a_closed_blocker_does_not_refuse(self):
        _, out, _ = self.seasoned([good(1)], blocked={1: [{"number": 9, "state": "closed"}]})
        self.assertEqual(self.digest(out)["promoted"], [1])

    def test_epics_and_waiting_issues_stay_out(self):
        specs = [good(1, labels=("type:epic", "status:inbox", "size:S", "exec:agent")),
                 good(2, labels=("type:feature", "status:needs-info", "size:S", "exec:agent"))]
        _, out, runner = self.seasoned(specs)
        d = self.digest(out)
        self.assertEqual(d["promoted"], [])
        self.assertEqual(d["scanned"], 1)
        self.assertEqual(d["refused"], [{"issue": 1, "codes": ["no-type"]}])

    def test_pull_requests_in_the_issue_list_are_skipped(self):
        issues, rest = world(good(1))
        rest.append({"number": 7, "state": "open", "labels": [{"name": "status:inbox"}], "pull_request": {}, "body": BODY})
        runner = PassRunner(issues=issues, rest_issues=rest, labels=list(_support.APPLY_LIVE_LABELS))
        gh = Gh(self.cfg, runner=runner)
        self.assertEqual([e["number"] for e in gh.fetch_rest_open_issues()], [1])

    def test_a_set_refusal_is_reported_not_forced(self):
        specs = [good(1)]
        self.run_pass(specs, ["--apply"])
        issues, rest = world(*specs)
        runner = PassRunner(issues=issues, rest_issues=rest, labels=["type:feature"])  # status:ready is not a live label
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = bpp.main(["--apply"], self.cfg, gh=Gh(self.cfg, runner=runner, max_calls=200), apply_runner=runner,
                          now=DAY2, set_gh=lambda: Gh(self.cfg, runner=runner))
        d = self.digest(buf.getvalue())
        self.assertEqual(rc, 0)
        self.assertEqual(d["promoted"], [])
        self.assertTrue(d["refused"][0]["codes"][0].startswith("set-refused: "), d)
        self.assertEqual(runner.writes(), [])


class TestAuthorGuard(PassBase):
    def seasoned(self, specs, **kw):
        self.run_pass(specs, ["--apply"])
        return self.run_pass(specs, ["--apply"], now=DAY2, **kw)

    def test_touched_today_by_the_actor_who_created_it_is_refused(self):
        _, out, runner = self.seasoned([good(1, creator=ACTOR, updated="2026-12-22T01:00:00Z")])
        self.assertEqual(self.digest(out)["refused"], [{"issue": 1, "codes": ["author-guard:touched-today-by-actor"]}])
        self.assertEqual(runner.writes(), [])

    def test_touched_today_with_the_last_event_by_the_actor_is_refused(self):
        events = {1: [{"actor": {"login": "other"}}, {"actor": {"login": ACTOR}}]}
        _, out, _ = self.seasoned([good(1, creator="someone", updated="2026-12-22T01:00:00Z")], events=events)
        self.assertEqual(self.digest(out)["refused"], [{"issue": 1, "codes": ["author-guard:touched-today-by-actor"]}])

    def test_touched_today_by_someone_else_is_allowed(self):
        events = {1: [{"actor": {"login": "other"}}]}
        _, out, _ = self.seasoned([good(1, creator="someone", updated="2026-12-22T01:00:00Z")], events=events)
        self.assertEqual(self.digest(out)["promoted"], [1])

    def test_the_actor_old_edits_do_not_refuse(self):
        _, out, _ = self.seasoned([good(1, creator=ACTOR, updated=STALE)])
        self.assertEqual(self.digest(out)["promoted"], [1])

    def test_an_unknown_actor_fails_closed(self):
        _, out, runner = self.seasoned([good(1)], actor=None)
        self.assertEqual(self.digest(out)["refused"], [{"issue": 1, "codes": ["author-guard:actor-unknown"]}])
        self.assertEqual(runner.writes(), [])

    def test_an_issue_the_journal_shows_touched_today_is_refused(self):
        specs = [good(1)]
        self.run_pass(specs, ["--apply"])
        journal = self.paths()[1]
        journal.write_text(json.dumps({"issue": 1, "status": "applied", "at": "2026-12-22T00:30:00Z"}) + "\n")
        _, out, _ = self.run_pass(specs, ["--apply"], now=DAY2)
        self.assertEqual(self.digest(out)["refused"], [{"issue": 1, "codes": ["author-guard:journal-touched-today"]}])


class TestCap(PassBase):
    def test_over_the_cap_is_deferred_and_listed(self):
        cfg = self.make_cfg(extra="promotion: checked\npromote_cap: 2\n")
        specs = [good(n) for n in (1, 2, 3)]
        self.run_pass(specs, ["--apply"], cfg=cfg)
        _, out, runner = self.run_pass(specs, ["--apply"], now=DAY2, cfg=cfg)
        d = self.digest(out)
        self.assertEqual((d["promoted"], d["deferred"]), ([1, 2], [{"issue": 3, "reason": "cap"}]))
        self.assertEqual(len(runner.writes()), 4)

    def test_the_cap_counts_the_journal_of_the_day_manual_promotions_included(self):
        cfg = self.make_cfg(extra="promotion: checked\npromote_cap: 1\n")
        specs = [good(1)]
        self.run_pass(specs, ["--apply"], cfg=cfg)
        journal = self.paths(cfg)[1]
        journal.write_text("".join(json.dumps(l) + "\n" for l in (
            {"issue": 40, "status": "intent", "promotion": {"ok": True}, "at": "2026-12-22T00:10:00Z"},
            {"issue": 40, "status": "applied", "at": "2026-12-22T00:10:01Z"},
            {"issue": 41, "status": "intent", "promotion": {"ok": True}, "at": "2026-12-21T00:10:00Z"},
            {"issue": 41, "status": "applied", "at": "2026-12-21T00:10:01Z"},
            {"issue": 42, "status": "intent", "promotion": None, "at": "2026-12-22T00:11:00Z"},
            {"issue": 42, "status": "applied", "at": "2026-12-22T00:11:01Z"},
        )))
        _, out, runner = self.run_pass(specs, ["--apply"], now=DAY2, cfg=cfg)
        d = self.digest(out)
        self.assertEqual((d["promoted_before"], d["promoted"], d["deferred"]), (1, [], [{"issue": 1, "reason": "cap"}]))
        self.assertEqual(runner.writes(), [])

    def test_a_failed_or_partial_promotion_is_not_counted(self):
        journal = self.paths()[1]
        journal.parent.mkdir(parents=True, exist_ok=True)
        journal.write_text("".join(json.dumps(l) + "\n" for l in (
            {"issue": 40, "status": "intent", "promotion": {"ok": True}, "at": "2026-12-22T00:10:00Z"},
            {"issue": 40, "status": "failed", "at": "2026-12-22T00:10:01Z"},
        )))
        self.assertEqual(bpp.journal_today(journal, "2026-12-22")[0], 0)

    def test_cap_zero_promotes_nothing(self):
        cfg = self.make_cfg(extra="promotion: checked\npromote_cap: 0\n")
        self.run_pass([good(1)], ["--apply"], cfg=cfg)
        _, out, runner = self.run_pass([good(1)], ["--apply"], now=DAY2, cfg=cfg)
        self.assertEqual(self.digest(out)["deferred"], [{"issue": 1, "reason": "cap"}])
        self.assertEqual(runner.writes(), [])

    def test_the_default_cap_is_ten(self):
        self.assertEqual(self.cfg.promote_cap, 10)

    def test_the_cap_key_is_validated(self):
        for bad in ("-1", "1001", "x", "true", "1.5"):
            with self.subTest(value=bad):
                with _support.tmpdir() as tmp:
                    _support.write_repo_config(tmp, "acme/widgets", "propose", "promote_cap: %s\n" % bad)
                    self.assertEqual(backlog_config.load_config(tmp).mode, "off")
        with _support.tmpdir() as tmp:
            _support.write_repo_config(tmp, "acme/widgets", "propose", "promote_cap: 3\n")
            self.assertEqual(backlog_config.load_config(tmp).promote_cap, 3)


class TestModes(PassBase):
    def test_propose_mode_reads_but_never_writes_and_refuses_apply(self):
        cfg = self.make_cfg(mode="propose", extra="promotion: checked\n")
        rc, out, runner = self.run_pass([good(1)], cfg=cfg)
        self.assertEqual(rc, 0, out)
        self.assertEqual(runner.writes(), [])
        rc, out, runner = self.run_pass([good(1)], ["--apply"], cfg=cfg)
        self.assertEqual(rc, 1)
        self.assertIn("refused: mode: mode propose never writes", out)
        self.assertEqual(runner.calls, [])
        self.assertFalse(self.paths(cfg)[0].exists())

    def test_promotion_none_refuses_before_any_read(self):
        cfg = self.make_cfg()
        rc, out, runner = self.run_pass([good(1)], cfg=cfg)
        self.assertEqual(rc, 1)
        self.assertIn("promotion-off", out)
        self.assertEqual(runner.calls, [])

    def test_apply_needs_repo(self):
        cfg = self.make_cfg(repo=None, extra="promotion: checked\n")
        rc, out, runner = self.run_pass([good(1)], ["--apply"], cfg=cfg)
        self.assertEqual(rc, 1)
        self.assertEqual(runner.calls, [])

    def test_repo_assertion_must_match(self):
        rc, out, runner = self.run_pass([good(1)], ["--repo", "other/repo"])
        self.assertEqual(rc, 1)
        self.assertEqual(runner.calls, [])

    def test_reads_are_rest_only_and_the_set_path_is_the_only_graphql(self):
        _, _, runner = self.run_pass([good(1)], ["--apply"])
        self.assertEqual(runner.graphql_calls(), [])  # first sight: no `gh issue ...` at all
        self.run_pass([good(1)], ["--apply"])
        _, _, runner = self.run_pass([good(1)], ["--apply"], now=DAY2)
        self.assertEqual({tuple(c[1:3]) for c in runner.graphql_calls()}, {("issue", "view")})
        self.assertNotIn(("issue", "list"), runner.verbs())

    def test_no_comment_and_no_nightly(self):
        self.run_pass([good(1)], ["--apply"])
        _, _, runner = self.run_pass([good(1)], ["--apply"], now=DAY2)
        self.assertNotIn("comment", " ".join(" ".join(c) for c in runner.calls))
        self.assertFalse(any("nightly" in " ".join(c) for c in runner.calls))

    def test_dry_run_reports_what_would_be_promoted(self):
        self.run_pass([good(1)], ["--apply"])
        rc, out, runner = self.run_pass([good(1)], now=DAY2)
        self.assertEqual(rc, 0)
        self.assertIn("would-promote (1): #1", out)
        self.assertEqual(runner.writes(), [])
        self.assertEqual(self.digest(out)["apply"], False)

    def test_format_flags(self):
        _, out, _ = self.run_pass([good(1)], ["--format", "text"])
        self.assertNotIn("json:", out)
        _, out, _ = self.run_pass([good(1)], ["--format", "json"])
        self.assertEqual(json.loads(out.strip())["scanned"], 1)

    def test_the_text_digest_never_prints_issue_text(self):
        secret = "SECRET-TEXT\n- [ ] x\n"
        _, out, _ = self.run_pass([good(1, body=secret)], ["--apply"])
        self.assertNotIn("SECRET", out)


class TestNative(PassBase):
    def test_native_intake_is_read_from_the_status_and_dry_run_lists_it(self):
        cfg = self.make_cfg(extra="promotion: checked\nstatus_source: native\n")
        labels = ("type:feature", "size:S", "exec:agent")
        issues, rest = world((1, labels, BODY, STALE, "someone"), (2, labels, BODY, STALE, "someone"))
        rest[0]["status"] = {"id": 1, "name": "Backlog"}
        rest[1]["status"] = {"id": 2, "name": "Todo"}
        runner = PassRunner(issues=issues, rest_issues=rest, labels=list(_support.APPLY_LIVE_LABELS))
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = bpp.main([], cfg, gh=Gh(cfg, runner=runner, max_calls=200), apply_runner=runner, now=DAY1)
        self.assertEqual(rc, 0)
        d = self.digest(buf.getvalue())
        self.assertEqual((d["scanned"], d["recorded"]), (1, [{"issue": 1, "reason": "first-seen"}]))

    def test_native_apply_writes_the_ready_status(self):
        cfg = self.make_cfg(extra="promotion: checked\nstatus_source: native\n")
        issues, rest = world((1, ("type:feature", "size:S", "exec:agent"), BODY, STALE, "someone"))
        rest[0]["status"] = {"id": 1, "name": "Backlog"}
        runner = PassRunner(issues=issues, rest_issues=rest, labels=list(_support.APPLY_LIVE_LABELS),
                            native_statuses={1: "Backlog"},
                            statuses=[{"id": 1, "name": "Backlog", "category": "x"},
                                      {"id": 2, "name": "Todo", "category": "y"}])
        for now in (DAY1, DAY2):
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = bpp.main(["--apply"], cfg, gh=Gh(cfg, runner=runner, max_calls=200), apply_runner=runner, now=now,
                              set_gh=lambda: Gh(cfg, runner=runner))
            self.assertEqual(rc, 0, buf.getvalue())
        self.assertEqual(self.digest(buf.getvalue())["promoted"], [1])
        writes = runner.status_writes()
        self.assertEqual(len(writes), 1)
        self.assertIn("status=Todo", writes[0])


class TestMappedReady(PassBase):
    def test_apply_writes_the_mapped_ready_value(self):
        cfg = self.make_cfg(extra="promotion: checked\nlabels:\n  status: [inbox, needs-info, dev-ready]\n"
                                  "roles:\n  ready: dev-ready\n")
        live = _support.APPLY_LIVE_LABELS + ["status:dev-ready"]
        self.run_pass([good(1)], ["--apply"], cfg=cfg, labels=live)
        rc, out, runner = self.run_pass([good(1)], ["--apply"], now=DAY2, cfg=cfg, labels=live)
        self.assertEqual(rc, 0, out)
        self.assertEqual(self.digest(out)["promoted"], [1])
        self.assertIn("status:dev-ready", " ".join(" ".join(c) for c in runner.writes()))


class TestGhReads(PassBase):
    def test_the_rest_reads_use_gh_api_get_only(self):
        runner = PassRunner(issues=[], rest_issues=[], labels=[])
        gh = Gh(self.cfg, runner=runner)
        gh.fetch_rest_open_issues()
        gh.fetch_rest_open_prs()
        gh.fetch_blocked_by(3)
        gh.fetch_issue_events(3)
        self.assertEqual(gh.fetch_actor(), ACTOR)
        for argv in runner.calls:
            self.assertEqual(argv[:2], ["gh", "api"])
            self.assertNotIn("-X", argv)
            self.assertNotIn("graphql", " ".join(argv))
        self.assertEqual(runner.calls[-1][2], "user")

    def test_actor_is_none_when_it_cannot_be_read(self):
        gh = Gh(self.cfg, runner=PassRunner(issues=[], actor=None))
        self.assertIsNone(gh.fetch_actor())


if __name__ == "__main__":
    unittest.main()
