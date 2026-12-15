"""Offline fixtures for installer authorization and version binding."""

import base64
import contextlib
import hashlib
import http.server
import json
import threading
from unittest import mock
import datetime as dt
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

import windows_update as update
from windows_release import _encode

_OPENSSL = os.getenv("ZAG_TEST_OPENSSL") or shutil.which("openssl")
_NOW = dt.datetime(2026, 12, 11, 12, tzinfo=dt.timezone.utc)


class WindowsUpdateTests(unittest.TestCase):
    def test_production_trust_is_exactly_the_reviewed_windows_key(self):
        import hashlib as _h
        self.assertEqual(set(update._TRUSTED), {"zlw-2571e55c8e90"})
        key = update._TRUSTED["zlw-2571e55c8e90"]
        self.assertEqual(_h.sha256(key).hexdigest(),
                         "2571e55c8e90e39c63f5c032035b8c1264259dadfe2ab40b2d702a43c676a3cb")
        # Never the Zag Store iOS release key.
        from windows_release import _KEY as ios_key
        self.assertNotEqual(key, ios_key)
        import sys
        details = subprocess.check_output([sys.executable, update.__file__, "--capabilities"], text=True)
        self.assertEqual(json.loads(details), {"signed_installer_updates": True, "automatic_updates": True,
                                               "rehearsal": False})
        # The repository never carries a rehearsal feed or test trust.
        self.assertIsNone(update._REHEARSAL)
        self.assertEqual(update._feed_configuration()[0], update._FEED_URL)
        self.assertEqual(update._FEED_URL, "https://zagloader.zagstore.app/updates/stable/windows-x64/release.json")

    @unittest.skipUnless(_OPENSSL, "requires OpenSSL 3 or newer")
    def test_installer_manifest_requires_dedicated_signature_and_newer_target(self):
        version = subprocess.check_output([_OPENSSL, "version"], text=True)
        if not version.startswith(("OpenSSL 3.", "OpenSSL 4.")):
            self.skipTest("requires OpenSSL 3 or newer")

        def encode(value):
            return base64.b64encode(value).decode("ascii")

        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            private, public, message, signature = (base / name for name in ("key.pem", "key.der", "message", "sig"))
            subprocess.run([_OPENSSL, "genpkey", "-algorithm", "ED25519", "-out", private], check=True)
            subprocess.run([_OPENSSL, "pkey", "-in", private, "-pubout", "-outform", "DER", "-out", public], check=True)
            trust = {"fixture": public.read_bytes()[-32:]}

            def signed(domain=update._DOMAIN, **changes):
                payload = _encode({
                    "schema": 1, "appId": "app.zagstore.loader", "platform": "windows", "architecture": "x64",
                    "sequence": 9, "version": "1.2.1", "build": 1, "publishedAt": "2026-12-11T00:00:00Z",
                    "expiresAt": "2026-12-13T00:00:00Z", "sha256": "a" * 64,
                    "installerName": "ZagLoader-1.2.1-build.1-windows-x64.exe", **changes,
                })
                message.write_bytes(domain + payload)
                subprocess.run([_OPENSSL, "pkeyutl", "-sign", "-inkey", private, "-rawin", "-in", message,
                                "-out", signature], check=True)
                return _encode({"schema": 1, "keyId": "fixture", "payload": encode(payload),
                                "signature": encode(signature.read_bytes())})

            manifest = signed()
            result, _ = update.verify(manifest, _OPENSSL, "1.2.0", 5, trusted_keys=trust, now=_NOW)
            self.assertEqual(result["sha256"], "a" * 64)
            for invalid in (signed(b"ZAG-STORE-UPDATE-V2\n"), signed(architecture="arm64"),
                            signed(installerName="ZagLoader-9.9.9-build.1-windows-x64.exe"),
                            signed(expiresAt="2026-12-20T00:00:00Z"),
                            signed(appId="app.zagstore.ios")):
                with self.assertRaises(ValueError):
                    update.verify(invalid, _OPENSSL, "1.2.0", 5, trusted_keys=trust, now=_NOW)
            with self.assertRaises(ValueError):
                update.verify(manifest, _OPENSSL, "1.2.1", 1, trusted_keys=trust, now=_NOW)
            with self.assertRaises(ValueError):
                update.verify(manifest, _OPENSSL, "1.2.0", 5, now=_NOW)


class _Store:
    def __init__(self, directory):
        self.directory, self.values = Path(directory), {}

    def read(self, key):
        return self.values.get(key)

    def write(self, key, value):
        self.values[key] = value


@unittest.skipUnless(_OPENSSL and subprocess.run([_OPENSSL, "version"], capture_output=True, text=True)
                     .stdout.startswith(("OpenSSL 3.", "OpenSSL 4.")), "requires OpenSSL 3 or newer")
class WindowsAutomaticUpdateTests(unittest.TestCase):
    """Feed, rollback, mode selection and verified download against a loopback rehearsal server."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.base = Path(self.tmp.name)
        self.files = self.base / "served"
        self.files.mkdir()
        self.key = self.base / "test.pem"
        subprocess.run([_OPENSSL, "genpkey", "-algorithm", "ED25519", "-out", self.key], check=True)
        public = subprocess.run([_OPENSSL, "pkey", "-in", self.key, "-pubout", "-outform", "DER"],
                                check=True, capture_output=True).stdout
        self.trust = {"rehearsal-test": public[-32:]}
        handler = lambda *a, **k: http.server.SimpleHTTPRequestHandler(*a, directory=str(self.files), **k)
        http.server.SimpleHTTPRequestHandler.log_message = lambda *a: None
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.root = f"http://127.0.0.1:{self.server.server_port}/feed/"
        (self.files / "feed").mkdir()
        self.installer = b"MZ" + os.urandom(4096)
        self.portable = b"PK\x03\x04" + os.urandom(4096)
        stem = "ZagLoader-1.2.0-build.6-windows-x64"
        (self.files / "feed" / f"{stem}-unsigned.exe").write_bytes(self.installer)
        (self.files / "feed" / f"{stem}.zip").write_bytes(self.portable)
        self.store = _Store(self.base / "store")
        patches = [mock.patch.object(update, "_REHEARSAL", {"feed": self.root + "release.json", "keys": self.trust}),
                   mock.patch.object(update, "_history_lock", lambda directory: contextlib.nullcontext())]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.tmp.cleanup()

    def payload(self, **changes):
        stem = "ZagLoader-1.2.0-build.6-windows-x64"
        document = {
            "schema": 2, "appId": "app.zagstore.loader", "platform": "windows", "architecture": "x64",
            "channel": "rehearsal", "sequence": 10, "version": "1.2.0", "build": 6,
            "publishedAt": "2026-12-11T00:00:00Z", "expiresAt": "2026-12-14T00:00:00Z",
            "minimumWindowsBuild": 19041, "releaseNotes": "Rehearsal release.\n- Verified updates",
            "packages": {
                "installer": {"name": f"{stem}-unsigned.exe", "url": self.root + f"{stem}-unsigned.exe",
                              "sha256": hashlib.sha256(self.installer).hexdigest(), "size": len(self.installer)},
                "portable": {"name": f"{stem}.zip", "url": self.root + f"{stem}.zip",
                             "sha256": hashlib.sha256(self.portable).hexdigest(), "size": len(self.portable)},
            },
        }
        document.update(changes)
        return document

    def sign(self, document, domain=update._DOMAIN, key_id="rehearsal-test", schema=2, key=None):
        contents = _encode(document)
        message, signature = self.base / "message", self.base / "signature"
        message.write_bytes(domain + contents)
        subprocess.run([_OPENSSL, "pkeyutl", "-sign", "-inkey", key or self.key, "-rawin", "-in", message,
                        "-out", signature], check=True)
        return _encode({"schema": schema, "keyId": key_id,
                        "payload": base64.b64encode(contents).decode(),
                        "signature": base64.b64encode(signature.read_bytes()).decode()})

    def publish(self, document, **options):
        (self.files / "feed" / "release.json").write_bytes(self.sign(document, **options))

    def check(self, version="1.2.0", build=5, mode="installed", windows=22631):
        result = update.check(_OPENSSL, version, build, mode, windows_build=windows, now=_NOW, store=self.store)
        return result[0] if isinstance(result, tuple) else result

    def test_newer_release_is_offered_with_notes_for_each_mode(self):
        self.publish(self.payload())
        installed = self.check()
        self.assertEqual(installed["status"], "available")
        self.assertEqual((installed["version"], installed["build"], installed["kind"]), ("1.2.0", 6, "installer"))
        self.assertIn("Verified updates", installed["notes"])
        portable = self.check(mode="portable")
        self.assertEqual(portable["kind"], "portable")
        self.assertTrue(portable["name"].endswith(".zip"), "a portable copy never receives the installer")

    def test_up_to_date_only_after_a_verified_check(self):
        self.publish(self.payload())
        self.assertEqual(self.check(build=6)["status"], "current")
        self.assertEqual(self.check(version="1.3.0", build=1)["status"], "current")
        (self.files / "feed" / "release.json").write_bytes(b"not json")
        with self.assertRaises(ValueError):
            self.check()

    def test_minimum_windows_build_is_enforced(self):
        self.publish(self.payload(minimumWindowsBuild=26100))
        self.assertEqual(self.check(windows=22631)["status"], "unsupported")

    def test_tampered_or_foreign_metadata_is_refused(self):
        other = self.base / "other.pem"
        subprocess.run([_OPENSSL, "genpkey", "-algorithm", "ED25519", "-out", other], check=True)
        stem = "ZagLoader-1.2.0-build.6-windows-x64"
        packages = self.payload()["packages"]
        cases = {
            "other key": dict(key=other),
            "unknown key id": dict(key_id="production"),
            "iOS domain": dict(domain=b"ZAG-STORE-UPDATE-V2\n"),
            "schema 1 envelope": dict(schema=1),
        }
        for label, options in cases.items():
            with self.subTest(label):
                self.publish(self.payload(), **options)
                with self.assertRaises(ValueError):
                    self.check()
        bad_payloads = {
            "production channel": dict(channel="release"),
            "arm64": dict(architecture="arm64"),
            "expired": dict(expiresAt="2026-12-11T06:00:00Z"),
            "too long validity": dict(expiresAt="2026-12-30T00:00:00Z"),
            "foreign host": dict(packages={**packages, "installer": {**packages["installer"],
                                 "url": "https://example.invalid/" + stem + "-unsigned.exe"}}),
            "query string": dict(packages={**packages, "portable": {**packages["portable"],
                                 "url": packages["portable"]["url"] + "?x=1"}}),
            "name mismatch": dict(packages={**packages, "portable": {**packages["portable"],
                                  "name": "ZagLoader-9.9.9-build.6-windows-x64.zip"}}),
            "bidi notes": dict(releaseNotes="safe\u202eexe.txt"),
            "extra field": dict(extra=True),
        }
        for label, changes in bad_payloads.items():
            with self.subTest(label):
                self.publish(self.payload(**changes))
                with self.assertRaises(ValueError):
                    self.check()

    def test_production_configuration_rejects_loopback_and_rehearsal_channel(self):
        with mock.patch.object(update, "_REHEARSAL", None):
            self.assertFalse(update._package_url_allowed(self.root + "x.exe", "x.exe", False))
            self.assertTrue(update._package_url_allowed(
                "https://zagloader.zagstore.app/updates/stable/windows-x64/x.exe", "x.exe", False))
            self.assertFalse(update._package_url_allowed(
                "http://zagloader.zagstore.app/updates/stable/windows-x64/x.exe", "x.exe", False))
            with self.assertRaises(ValueError):
                update.verify_feed(self.sign(self.payload()), _OPENSSL, self.trust, _NOW, rehearsal=False)

    def test_older_signed_feed_cannot_roll_back(self):
        self.publish(self.payload(sequence=11))
        self.check()
        self.publish(self.payload(sequence=10))
        with self.assertRaisesRegex(ValueError, "roll back"):
            self.check()
        self.publish(self.payload(sequence=11, releaseNotes="changed"))
        with self.assertRaisesRegex(ValueError, "conflicts"):
            self.check()

    def test_verified_download_and_recovery(self):
        self.publish(self.payload())
        target = self.base / "updates"
        target.mkdir()
        seen = []
        ready = update.download(_OPENSSL, "1.2.0", 5, "installed", lambda r, t: seen.append((r, t)),
                                directory=target, windows_build=22631, now=_NOW, store=self.store)
        self.assertEqual(ready["status"], "ready")
        self.assertEqual(Path(ready["path"]).read_bytes(), self.installer)
        self.assertEqual(seen[-1], (len(self.installer), len(self.installer)))
        again = update.download(_OPENSSL, "1.2.0", 5, "installed", directory=target, windows_build=22631,
                                now=_NOW, store=self.store)
        self.assertTrue(again["reused"])
        # An interrupted earlier transfer leaves a .part that is discarded.
        Path(ready["path"]).unlink()
        (target / (ready["sha256"] + ".exe.part")).write_bytes(b"MZ partial")
        resumed = update.download(_OPENSSL, "1.2.0", 5, "installed", directory=target, windows_build=22631,
                                  now=_NOW, store=self.store)
        self.assertEqual(Path(resumed["path"]).read_bytes(), self.installer)
        self.assertFalse(list(target.glob("*.part")))
        # A package changed on the server after signing is never kept.
        Path(resumed["path"]).unlink()
        stem = "ZagLoader-1.2.0-build.6-windows-x64"
        (self.files / "feed" / f"{stem}-unsigned.exe").write_bytes(b"MZ" + b"\0" * 4096)
        with self.assertRaisesRegex(ValueError, "differs from the signed release"):
            update.download(_OPENSSL, "1.2.0", 5, "installed", directory=target, windows_build=22631,
                            now=_NOW, store=self.store)
        self.assertFalse(list(target.iterdir()))
