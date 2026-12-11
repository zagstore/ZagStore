"""Exercise the real Windows DPAPI boundary with disposable records."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

from desktop import session_scope
from windows_credentials import WindowsCredentials


@unittest.skipUnless(os.name == "nt", "requires Windows DPAPI")
class WindowsCredentialTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.store = WindowsCredentials(self.directory)
        self.first = "a" * 64
        self.second = "b" * 64

    def test_persistence_replacement_and_session_deletion(self):
        self.assertIsNone(self.store.read_session(self.first))
        self.store.write_session(self.first, b"first-session")
        self.store.write_session(self.second, b"second-session")
        self.store.write(self.first, b"local-signing-key")
        self.store.write(self.first, b"replacement")
        fresh = WindowsCredentials(self.directory)
        self.assertEqual(fresh.read_session(self.first), b"first-session")
        self.assertEqual(fresh.read(self.first), b"replacement")
        fresh.delete_session(self.first)
        fresh.delete_session(self.first)
        self.assertIsNone(fresh.read_session(self.first))
        self.assertEqual(fresh.read_session(self.second), b"second-session")
        self.assertEqual(fresh.read(self.first), b"replacement")
        fresh.write(self.second, b"")
        self.assertEqual(fresh.read(self.second), b"")

    def test_ciphertext_is_bound_to_record(self):
        secret = b"mock-session-" * 64
        self.store.write_session(self.first, secret)
        ciphertext = (self.directory / f"session-{self.first}.dpapi").read_bytes()
        self.assertNotIn(secret, ciphertext)
        for name, read, item in (
            (f"session-{self.second}", self.store.read_session, self.second),
            (f"item-{self.first}", self.store.read, self.first),
        ):
            with self.subTest(name=name):
                (self.directory / f"{name}.dpapi").write_bytes(ciphertext)
                with self.assertRaises(OSError):
                    read(item)
        (self.directory / f"session-{self.first}.dpapi").write_bytes(ciphertext[:20])
        with self.assertRaises(OSError):
            self.store.read_session(self.first)

    def test_interrupted_replace_preserves_previous_record(self):
        self.store.write(self.first, b"pending")
        with patch("windows_credentials.os.replace", side_effect=PermissionError):
            with self.assertRaises(PermissionError):
                self.store.write(self.first, b"new-state")
        self.assertEqual(self.store.read(self.first), b"pending")
        self.assertEqual(list(self.directory.glob("*.tmp")), [])

    def test_rejects_non_scope_paths(self):
        with self.assertRaises(ValueError):
            self.store.write("../outside", b"secret")


    def test_private_engine_signout_is_account_scoped(self):
        engine = Path(__file__).with_name("zag_loader.py")
        accounts = ("first@example.invalid", "second@example.invalid")
        env = {**os.environ, "LOCALAPPDATA": str(self.directory)}
        with patch.dict(os.environ, {"LOCALAPPDATA": str(self.directory)}):
            store = WindowsCredentials()
        for account in accounts:
            store.write_session(session_scope(account), json.dumps({
                "account": account, "accountID": "fixture-id", "token": "fixture-token",
                "expires": int(time.time()) + 3600, "teamName": "Test Personal Team",
            }).encode())
        helper_args = [sys.executable, str(engine), "--precompiled-helpers", str(self.directory)]
        result = subprocess.run(
            [*helper_args, "--ui-pipe", "sign-out", "--account", accounts[0]],
            input="", text=True, capture_output=True, env=env, timeout=20,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["result"]["signed_out"], accounts[0])
        status = subprocess.run(
            [*helper_args, "session-status", "--account", accounts[0], "--account", accounts[1]],
            text=True, capture_output=True, env=env, timeout=20,
        )
        self.assertEqual(status.returncode, 0, status.stderr)
        first, second = json.loads(status.stdout)
        self.assertIsNone(first["expires"])
        self.assertEqual(second["name"], "Test Personal Team")
        self.assertNotIn("fixture-token", status.stdout)
