"""`status_source` and the native roles of the config."""

import unittest

import _support
import backlog_config

NATIVE = "status_source: native\n"


def load(extra=""):
    with _support.tmpdir() as project:
        _support.write_repo_config(project, extra=extra)
        return backlog_config.load_config(project)


class StatusSourceTest(unittest.TestCase):
    def test_absent_key_keeps_labels_and_the_default_roles(self):
        cfg = load()
        self.assertEqual(cfg.mode, "propose", cfg.reason)
        self.assertEqual(cfg.status_source, "labels")
        self.assertEqual((cfg.roles["intake"], cfg.roles["ready"]), ("inbox", "ready"))
        self.assertEqual(cfg.role_label("ready"), "status:ready")

    def test_native_defaults_to_backlog_and_todo(self):
        cfg = load(NATIVE)
        self.assertEqual(cfg.mode, "propose", cfg.reason)
        self.assertEqual(cfg.status_source, "native")
        self.assertEqual((cfg.roles["intake"], cfg.roles["ready"]), ("Backlog", "Todo"))

    def test_explicit_status_names_load(self):
        cfg = load(NATIVE + 'roles:\n  intake: "To sort"\n  ready: "Ready to dev"\n')
        self.assertEqual(cfg.mode, "propose", cfg.reason)
        self.assertEqual((cfg.roles["intake"], cfg.roles["ready"]), ("To sort", "Ready to dev"))

    def test_role_label_keeps_the_replaced_labels(self):
        cfg = load(NATIVE)
        self.assertEqual(cfg.role_label("intake"), "status:inbox")
        self.assertEqual(cfg.role_label("ready"), "status:ready")
        self.assertEqual(cfg.role_label("waiting"), "status:needs-info")

    def test_native_does_not_need_inbox_and_ready_labels(self):
        cfg = load(NATIVE + "labels:\n  status: [needs-info]\ncaps:\n")
        self.assertEqual(cfg.mode, "propose", cfg.reason)

    def test_invalid_values_resolve_to_off(self):
        cases = {
            "unknown source": "status_source: project\n",
            "same status twice": NATIVE + "roles:\n  intake: Todo\n  ready: Todo\n",
            "waiting is not a label value": NATIVE + "roles:\n  waiting: Blocked\n",
            "bad status name": NATIVE + 'roles:\n  ready: " Todo"\n',
        }
        for name, extra in cases.items():
            with self.subTest(name):
                self.assertEqual(load(extra).mode, "off")

    def test_labels_mode_still_refuses_a_status_name(self):
        self.assertEqual(load("roles:\n  ready: Todo\n").mode, "off")

    def test_legacy_map_still_cannot_target_ready(self):
        cfg = load(NATIVE + "legacy_map:\n  triaged: status:ready\n")
        self.assertEqual(cfg.mode, "off")
        self.assertIn("human triage decision", cfg.reason)


if __name__ == "__main__":
    unittest.main()
