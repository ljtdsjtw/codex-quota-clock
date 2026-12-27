"""All launchctl calls are replaced. Roots and locks exist only in a new temp folder."""
from pathlib import Path
import os
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

import quota_guard as guard


class GuardControl(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        self.root = root
        for name, leaf in {"ROOT": ".", "SETTINGS": "settings.json", "INSTALLED": "test.py",
                           "PLIST": "test.plist", "STATE": "state.json", "CTL": "fake-control"}.items():
            active = patch.object(guard, name, root / leaf)
            active.start()
            self.addCleanup(active.stop)
        fake = patch.object(guard.subprocess, "run")
        self.run_child = fake.start()
        self.addCleanup(fake.stop)
        self.run_child.return_value.returncode = 113
        self.new = {"enabled": False, "threshold": 12, "interval": 60}

    def test_disabled_snapshot_is_checked(self):
        guard.configure(self.new, None, "off,8,30")
        self.assertEqual(guard.settings(), self.new)
        self.assertEqual([c.args[0][1] for c in self.run_child.call_args_list], ["disable", "print"])
        for call in self.run_child.call_args_list:
            self.assertEqual(call.kwargs["timeout"], 3)
            self.assertIs(call.kwargs["stderr"], subprocess.DEVNULL)
        self.assertFalse(guard.INSTALLED.exists())

    def test_stale_form_cannot_change_a_different_policy(self):
        guard.write_settings(self.new)
        for expected in ("on,12,60", "off,8,60", "off,12,30", ""):
            with self.assertRaises(guard.SettingsChanged):
                guard.configure({**self.new, "threshold": 10}, None, expected)
            self.assertEqual(guard.settings(), self.new)
            self.run_child.assert_not_called()

    def test_unreadable_settings_are_preserved(self):
        for contents in ("[]", "{bad", "true", '{"enabled":true, "threshold":true, "interval":60}',
                         '{"enabled":false,"threshold":12,"interval":60.0}'):
            guard.SETTINGS.write_text(contents)
            with self.assertRaises(ValueError):
                guard.configure(self.new, None, "off,12,60")
            self.run_child.assert_not_called()
            self.assertEqual(guard.SETTINGS.read_text(), contents)

    def test_unknown_is_distinct_from_unloaded(self):
        for code, expected in [(0, True), (113, False)]:
            self.run_child.return_value.returncode = code
            self.assertEqual(guard.loaded(), expected)
        for code in (1, 2, -9, 112):
            self.run_child.return_value.returncode = code
            with self.assertRaises(RuntimeError):
                guard.loaded()

    def test_nonresponsive_status_does_not_enable_service(self):
        self.run_child.side_effect = subprocess.TimeoutExpired("fake-control", 3)
        with self.assertRaises(subprocess.TimeoutExpired):
            guard.configure({**self.new, "enabled": True}, Path(os.sys.executable), "off,8,30")
        self.assertFalse(guard.SETTINGS.exists())
        self.assertFalse(guard.INSTALLED.exists())
        self.run_child.assert_called_once()

    def test_timeout_on_contended_lock(self):
        with guard.locked("local.lock", 0.1):
            start = time.monotonic()
            with self.assertRaises(TimeoutError):
                with guard.locked("local.lock", 0.08):
                    self.fail("lock entered twice")
            self.assertLess(time.monotonic() - start, 1)
        with guard.locked("local.lock", 0.1):
            self.assertTrue((self.root / "local.lock").is_file())

    def test_enable_error_rolls_back(self):
        def launch(args, **kwargs):
            if args[1] == "bootstrap":
                raise subprocess.TimeoutExpired("test-only", 3)
            return subprocess.CompletedProcess(args, 113 if args[1] == "print" else 0)
        self.run_child.side_effect = launch
        with self.assertRaises(subprocess.TimeoutExpired):
            guard.configure({**self.new, "enabled": True}, Path(os.sys.executable), "off,8,30")
        self.assertEqual(guard.settings(), self.new)
        self.assertIn("disable", [call.args[0][1] for call in self.run_child.call_args_list])


if __name__ == "__main__":
    unittest.main()
