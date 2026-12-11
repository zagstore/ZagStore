"""Offline fixtures for installer authorization and version binding."""

import base64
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
    def test_production_installer_trust_is_disabled(self):
        self.assertFalse(update._TRUSTED)
        import sys
        details = subprocess.check_output([sys.executable, update.__file__, "--capabilities"], text=True)
        self.assertEqual(details.strip(), '{"signed_installer_updates": false}')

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
