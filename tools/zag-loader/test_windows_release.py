"""Offline fixtures for Windows signed iOS release verification."""

import base64
import datetime as dt
from io import BytesIO
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

import windows_release as release


_OPENSSL = os.getenv("ZAG_TEST_OPENSSL") or shutil.which("openssl")
_NOW = dt.datetime(2026, 12, 11, 12, tzinfo=dt.timezone.utc)
_URL = "https://github.com/zagorskey/zag-store-releases/releases/download/beta-5/ZagStore.ipa"


def payload(**changes):
    return release._encode({
        "schema": 2, "appId": "app.zagstore.ios", "channel": "beta", "sequence": 3,
        "version": "1.2.0", "build": "5", "minimumIOSVersion": "16.4",
        "ipaURL": _URL, "sha256": "b" * 64, "releaseNotes": "Détail des changements 🎉",
        "publishedAt": "2026-12-11T00:00:00Z", "expiresAt": "2026-12-13T00:00:00Z",
        **changes,
    })


def encoded(contents, signature, key_id="fixture"):
    def encode(value):
        return base64.b64encode(value).decode("ascii")


    return release._encode({"schema": 2, "keyId": key_id, "payload": encode(contents),
                            "signature": encode(signature)})


class WindowsReleaseTests(unittest.TestCase):
    def test_trust_anchor_matches_macos(self):
        path = Path(__file__).resolve().parents[2] / "Feather/Utilities/ZagUpdateTrustStore.swift"
        self.assertIn('"zag-v2-2026-b": Data([' + ", ".join(f"0x{i:02x}" for i in release._KEY) + "])",
                      path.read_text(encoding="utf-8"))

    def test_schema_channel_and_lifetime_are_checked(self):
        self.assertEqual(release._accept_payload(payload(), "beta", _NOW)["sequence"], 3)
        for changed in ({"sequence": True}, {"sequence": 2**53}, {"sequence": 0},
                        {"version": "1..2"}, {"build": "𝟝"}, {"minimumIOSVersion": "six"},
                        {"expiresAt": "2026-12-20T00:00:00Z"}, {"publishedAt": "2026-12-12T00:00:00Z"},
                        {"expiresAt": "2026-12-11T11:59:59Z"},
                        {"ipaURL": _URL + "?redirect"}, {"appId": "app.other"}):
            with self.subTest(changed=changed), self.assertRaises(ValueError):
                release._accept_payload(payload(**changed), "beta", _NOW)
        with self.assertRaises(ValueError):
            release._accept_payload(payload(), "stable", _NOW)
        with self.assertRaises(ValueError):
            release._accept_payload(payload() + b" ", "beta", _NOW)

    def test_channel_history_is_monotonic_and_rejects_equivocation(self):
        state = {}
        store = Mock()
        store.read.side_effect = state.get
        store.write.side_effect = state.__setitem__
        release._record_accepted(store, "beta", 7, b"manifest")
        release._record_accepted(store, "beta", 7, b"manifest")
        store.write.assert_called_once()
        for sequence, contents in ((6, b"manifest"), (7, b"unrelated")):
            with self.assertRaises(ValueError):
                release._record_accepted(store, "beta", sequence, contents)
        release._record_accepted(store, "stable", 2, b"manifest")
        self.assertEqual(len(state), 2)
        state[next(iter(state))] = b"{}"
        with self.assertRaises(ValueError):
            release._record_accepted(store, "beta", 8, b"manifest")

    @unittest.skipUnless(os.name == "nt", "requires Windows DPAPI")
    def test_dpapi_history_survives_process_store_reopen(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            store = release.WindowsCredentials(directory)
            with release._history_lock(directory):
                release._record_accepted(store, "beta", 17, b"manifest")
            stored, = directory.glob("*.dpapi")
            self.assertNotIn(b"payloadSHA256", stored.read_bytes())
            reopened = release.WindowsCredentials(directory)
            with release._history_lock(directory), self.assertRaisesRegex(ValueError, "roll back"):
                release._record_accepted(reopened, "beta", 16, b"older manifest")

    def test_transfer_limits_and_redirect_binding(self):
        original = release._release_path(_URL)
        for url in ("http://github.com/foo", "https://github.com:443/foo",
                    "https://release-assets.githubusercontent.com@evil.invalid/x",
                    _URL.replace("beta-5", "beta-6"),
                    _URL.replace("ZagStore.ipa", "other.ipa"),
                    _URL + "#fragment"):
            self.assertFalse(release._allow_asset(url, original), url)
        for url in (_URL.replace("zagorskey", "zagstore"),
                    "https://release-assets.githubusercontent.com/object?token=abc"):
            self.assertTrue(release._allow_asset(url, original), url)

        class Fixture(BytesIO):
            def __init__(self, status, body, headers):
                super().__init__(body)
                self.status = status
                self.getheader = headers.get

        def run(fixtures, max_bytes=5, asset=None):
            destination = BytesIO()
            with patch.object(release.http.client, "HTTPSConnection") as connection:
                connection.return_value.getresponse.side_effect = fixtures
                release._transfer(_URL, destination, max_bytes, 10, asset)
            return destination.getvalue()

        redirect = "https://release-assets.githubusercontent.com/asset?token=fixture"
        self.assertEqual(run([Fixture(302, b"", {"Location": redirect}),
                              Fixture(200, b"hello", {"Content-Length": "5"})], asset=original), b"hello")
        for fixture in (Fixture(302, b"", {"Location": redirect}),
                        Fixture(200, b"wrong!", {}), Fixture(200, b"short", {"Content-Length": "6"}),
                        Fixture(200, b"", {})):
            with self.assertRaises(ValueError):
                run([fixture], max_bytes=5)

    @unittest.skipUnless(_OPENSSL, "requires OpenSSL 3 or newer")
    def test_openssl_ed25519_verifies_signed_bytes(self):
        version = subprocess.check_output([_OPENSSL, "version"], text=True)
        if not version.startswith(("OpenSSL 3.", "OpenSSL 4.")):
            self.skipTest("requires OpenSSL 3 or newer")
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            private, public, message, signature = (directory / name for name in ("key.pem", "key.der", "message", "sig"))
            subprocess.run([_OPENSSL, "genpkey", "-algorithm", "ED25519", "-out", private], check=True)
            subprocess.run([_OPENSSL, "pkey", "-in", private, "-pubout", "-outform", "DER",
                            "-out", public], check=True)
            message.write_bytes(release._DOMAIN + payload())
            subprocess.run([_OPENSSL, "pkeyutl", "-sign", "-inkey", private, "-rawin", "-in", message,
                            "-out", signature], check=True)
            signature = signature.read_bytes()
            trust = {"fixture": public.read_bytes()[-32:]}
            valid = encoded(payload(), signature)
            result, _ = release.verify_envelope(valid, _OPENSSL, "beta", now=_NOW, trusted_keys=trust)
            self.assertEqual(result["ipaURL"], _URL)
            for invalid in (valid[:-1] + b',"schema":2}', encoded(payload(sequence=4), signature),
                            encoded(payload(), signature, "other")):
                with self.assertRaises(ValueError):
                    release.verify_envelope(invalid, _OPENSSL, "beta", now=_NOW, trusted_keys=trust)
