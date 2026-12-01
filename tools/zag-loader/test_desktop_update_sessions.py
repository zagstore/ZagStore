import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch
import subprocess

spec = importlib.util.spec_from_file_location(
    "update_sessions", Path(__file__).with_name("verify-desktop-update-sessions.py"))
model = importlib.util.module_from_spec(spec)
spec.loader.exec_module(model)


class UpdateSessionReadbackTests(unittest.TestCase):
    def test_counts_only_valid_sessions(self):
        self.assertEqual(model.signed_count({"a": (2000, "A"), "b": (1060, "B"), "c": (None, "")}, 1000), 1)

    def test_status_command_returns_only_expected_metadata(self):
        result = subprocess.CompletedProcess([], 0,
            b'[{"account":"example@example.invalid","expires":2000,"name":"Example"}]', b"")
        with patch.object(model.subprocess, "run", return_value=result) as run:
            self.assertEqual(model.read_sessions(Path("/engine"), ["example@example.invalid"]),
                             {"example@example.invalid": (2000, "Example")})
            command = run.call_args.args[0]
            self.assertIn("session-status", command)
            self.assertNotIn("sign-in", command)
            self.assertNotIn("sign-out", command)

    def test_rejects_unexpected_secret_fields_and_missing_accounts(self):
        for data in [b'[]', b'[{"account":"x","expires":2000,"name":"","token":"secret"}]',
                     b'[{"account":"other","expires":2000,"name":""}]']:
            with patch.object(model.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, data, b"")):
                with self.assertRaises(model.CheckFailed):
                    model.read_sessions(Path("/engine"), ["x"])
