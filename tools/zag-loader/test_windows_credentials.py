"""Exercise the real Windows DPAPI boundary with disposable records."""

import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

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
