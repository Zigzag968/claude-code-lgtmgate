"""Guard rule 4: a raw `gh api` PATCH of an issue `status` is denied in propose and write-supervised."""

import json
import re
import shutil
import unittest

import _support
import backlog_config
import backlog_guard
from test_guard_hook import hook

PATH = "repos/acme/widgets/issues/5"
DENIED = (
    "gh api -X PATCH %s -f status=Todo" % PATH,
    "gh api -XPATCH %s -f status=Todo" % PATH,
    "gh api --method PATCH %s -f status=Todo" % PATH,
    "gh api --method=PATCH %s -f status=Todo" % PATH,
    "gh api -X patch %s -f status=Todo" % PATH,
    "gh api %s -X PATCH -f status=Backlog" % PATH,
    "gh api -X PATCH %s -F status=Todo" % PATH,
    "gh api -X PATCH %s --raw-field status=Todo" % PATH,
    "gh api -X PATCH %s --field status=Todo" % PATH,
    "gh api -X PATCH %s --raw-field=status=Todo" % PATH,
    "gh api -X PATCH %s -fstatus=Todo" % PATH,
    "gh api -X PATCH %s -f 'status=Todo'" % PATH,
    'gh api -X PATCH %s -f "status=In progress"' % PATH,
    "gh api -X PATCH %s -f title=x -f status=Todo" % PATH,
    "gh api -X PATCH repos/{owner}/{repo}/issues/5 -f status=Todo",
    "gh api -X PATCH repos/acme/widgets/issues/{number} -f status=Todo",
    "cd repo && gh api -X PATCH %s -f status=Todo" % PATH,
    "echo hi; gh api -X PATCH %s -f status=Todo && echo done" % PATH,
)
ALLOWED = (
    "gh api %s" % PATH,
    "gh api %s --jq .status" % PATH,
    "gh api -X PATCH %s -f title=x" % PATH,
    "gh api -X PATCH %s -f state=closed" % PATH,
    "gh api -X PATCH %s -f 'description=status=Todo'" % PATH,
    "gh api -X PATCH %s/labels -f status=Todo" % PATH,
    "gh api -X POST %s/dependencies/blocked_by -F issue_id=7" % PATH,
    "gh api -X PATCH repos/acme/widgets/milestones/5 -f status=Todo",
    "gh api -X POST %s -f status=Todo" % PATH,
    "gh issue list --label status:ready",
    "echo gh api -X PATCH is documented",
    # the written limit: the guard reads the command text, a JSON `--input` payload is not seen
    "gh api -X PATCH %s --input payload.json" % PATH,
)


class TestGuardCheck(unittest.TestCase):
    def check(self, command, mode="propose"):
        return backlog_guard.check(command, backlog_config.default_config(mode))

    def test_denied_in_the_two_gated_modes(self):
        for mode in ("propose", "write-supervised"):
            for command in DENIED:
                with self.subTest(mode=mode, command=command):
                    reason = self.check(command, mode)
                    self.assertIsNotNone(reason)
                    self.assertIn("raw gh api PATCH of an issue status", reason)
                    self.assertIn(mode, reason)
                    self.assertIn("set --issue N --status ready|inbox --apply", reason)

    def test_allowed_in_free_and_off(self):
        for mode in ("free", "off"):
            for command in DENIED:
                with self.subTest(mode=mode, command=command):
                    self.assertIsNone(self.check(command, mode))

    def test_the_other_shapes_are_allowed(self):
        for mode in ("propose", "write-supervised"):
            for command in ALLOWED:
                with self.subTest(mode=mode, command=command):
                    self.assertIsNone(self.check(command, mode))

    def test_the_label_rules_still_apply(self):
        command = "gh issue edit 5 --add-" + "label status:ready"
        self.assertIn("gh label write", self.check(command))


class TestRealHook(unittest.TestCase):
    """The real hook script (bash, jq, python3) with a real PreToolUse payload on stdin."""

    def setUp(self):
        self.assertIsNotNone(shutil.which("jq"), "jq is required to run the real hook")
        self.assertIsNotNone(shutil.which("python3"), "python3 is required to run the real hook")
        self._tmp = _support.tmpdir()
        self.project = _support.Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def test_denied_with_exit_2_and_the_deny_json_in_the_gated_modes(self):
        for mode in ("propose", "write-supervised"):
            with self.subTest(mode=mode):
                _support.write_mode(self.project, mode)
                proc = hook(self.project, "gh api -X PATCH %s -f status=Todo" % PATH)
                self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
                out = json.loads(proc.stdout)["hookSpecificOutput"]
                self.assertEqual((out["hookEventName"], out["permissionDecision"]), ("PreToolUse", "deny"))
                self.assertIn("raw gh api PATCH of an issue status", out["permissionDecisionReason"])
                self.assertIn("backlog_cli.py set", proc.stderr)

    def test_allowed_in_free_and_off(self):
        for mode in ("free", "off"):
            with self.subTest(mode=mode):
                _support.write_mode(self.project, mode)
                proc = hook(self.project, "gh api -X PATCH %s -f status=Todo" % PATH)
                self.assertEqual((proc.returncode, proc.stdout), (0, ""))

    def test_a_read_and_a_patch_without_status_pass(self):
        _support.write_mode(self.project, "propose")
        for command in ("gh api %s" % PATH, "gh api -X PATCH %s -f title=x" % PATH):
            with self.subTest(command=command):
                self.assertEqual(hook(self.project, command).returncode, 0)


class TestReadmeStatesTheLimit(unittest.TestCase):
    def test_the_bullet_of_the_status_rule_names_the_unread_json_payload(self):
        text = (_support.PLUGIN_ROOT / "README.md").read_text(encoding="utf-8")
        bullets = [b for b in re.split(r"\n(?=[*-] )", text) if b[:2] in ("* ", "- ") and "raw status PATCH" in b]
        self.assertEqual(len(bullets), 1, bullets)
        self.assertIn("`--input`", bullets[0])
        self.assertRegex(bullets[0], r"is not read|is not seen")
        self.assertIn("Deny, raw status PATCH", bullets[0])
        self.assertNotIn("\n", bullets[0].strip())


if __name__ == "__main__":
    unittest.main()
