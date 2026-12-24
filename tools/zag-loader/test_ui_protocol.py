"""Offline contract tests for the graphical installer prompt transport."""

import io
import json
import unittest
import subprocess
import sys

from ui_protocol import Channel, AppleFailure, run_native_install
import ui_protocol
import ipa_preview
import tempfile
import zipfile
import plistlib
from pathlib import Path


class ProtocolTests(unittest.TestCase):
    def make_channel(self, wire):
        output = io.BytesIO()
        channel = Channel(
            input_stream=io.BytesIO(wire), event_stream=output,
            isolate_output=False
        )
        return channel, output

    def test_secure_prompt_never_echoes_secret(self):
        channel, output = self.make_channel(b'{"value":"private-password"}\n')
        self.assertEqual(channel.ask("Apple ID password:", secret=True), "private-password")
        value = json.loads(output.getvalue())
        self.assertEqual(value, {
            "type": "prompt", "message": "Apple ID password:", "secure": True
        })
        self.assertNotIn(b"private-password", output.getvalue())

    def test_session_selection_is_private_and_explicit(self):
        wire = (json.dumps({"value": json.dumps({"email": "test@example.com", "keep": True})}) + "\n").encode()
        channel, output = self.make_channel(wire)
        self.assertEqual(channel.session_account(), ("test@example.com", True))
        self.assertNotIn(b"test@example.com", output.getvalue())
        self.assertEqual(json.loads(output.getvalue())["message"], "Apple ID session: ")
        for fields in ({"email": "a", "keep": 1}, {"email": "a", "keep": True, "token": "secret"}, {"email": "", "keep": True}):
            wire = (json.dumps({"value": json.dumps(fields)}) + "\n").encode()
            channel, output = self.make_channel(wire)
            with self.assertRaisesRegex(ValueError, "Invalid Apple ID session selection"):
                channel.session_account()
            self.assertNotIn(b"secret", output.getvalue())

    def test_persistent_combined_credentials(self):
        fields = {"email": " test@example.com ", "password": "private-password", "keep": True}
        wire = (json.dumps({"value": json.dumps(fields)}) + "\n").encode()
        channel, output = self.make_channel(wire)
        self.assertEqual(channel.session_credentials(), ("test@example.com", "private-password", True))
        self.assertEqual(json.loads(output.getvalue()), {
            "type": "prompt", "message": "Apple ID session credentials: ", "secure": True
        })
        self.assertNotIn(b"private-password", output.getvalue())
        fields["password"] = ""
        wire = (json.dumps({"value": json.dumps(fields)}) + "\n").encode()
        channel, _ = self.make_channel(wire)
        self.assertEqual(channel.session_credentials(), ("test@example.com", None, True))

    def test_combined_credentials_are_not_echoed(self):
        fields = {"email": " example@example.com ", "password": "private-password"}
        wire = (json.dumps({"value": json.dumps(fields)}) + "\n").encode()
        channel, output = self.make_channel(wire)
        self.assertEqual(channel.credentials(), ("example@example.com", "private-password"))
        self.assertEqual(json.loads(output.getvalue()), {
            "type": "prompt", "message": "Apple ID credentials: ", "secure": True
        })
        self.assertNotIn(b"private-password", output.getvalue())
        self.assertNotIn(b"example@example.com", output.getvalue())

    def test_combined_credentials_reject_invalid_fields(self):
        for fields in (
            {}, [], {"email": "a", "password": ""},
            {"email": " ", "password": "secret"},
            {"email": "a", "password": 123},
            {"email": "a", "password": "secret", "extra": True},
            {"email": "a" * 321, "password": "secret"},
            {"email": "a", "password": "x" * 1025},
        ):
            with self.subTest(kind=type(fields).__name__):
                wire = (json.dumps({"value": json.dumps(fields)}) + "\n").encode()
                channel, output = self.make_channel(wire)
                with self.assertRaisesRegex(ValueError, "^Invalid credential reply$"):
                    channel.credentials()
                self.assertNotIn(b"secret", output.getvalue())

    def test_combined_credentials_cancel_or_disconnect(self):
        for wire in (b'{"cancel":true}\n', b"", b'{"value":"not-json"}\n'):
            channel, output = self.make_channel(wire)
            with self.assertRaises(ValueError):
                channel.credentials()
            self.assertNotIn(b"not-json", output.getvalue())

    def test_plain_prompt_preserves_exact_response(self):
        channel, output = self.make_channel(b'{"value":"PROVISION"}\n')
        self.assertEqual(channel.ask("Confirm Apple provisioning"), "PROVISION")
        self.assertFalse(json.loads(output.getvalue())["secure"])

    def test_button_confirmation_contract(self):
        channel, output = self.make_channel(b'{"value":"INSTALL"}\n')
        self.assertEqual(channel.confirm("Install exact destination?", "INSTALL", "Install"), "INSTALL")
        self.assertEqual(json.loads(output.getvalue())["confirmation"], "INSTALL")
        self.assertEqual(json.loads(output.getvalue())["action"], "Install")
        for wire in (b'{"value":"wrong"}\n', b'{"cancel":true}\n'):
            channel, _ = self.make_channel(wire)
            with self.assertRaises(ValueError):
                channel.confirm("Install exact destination?", "INSTALL", "Install")

    def test_every_engine_confirmation_is_a_valid_contract(self):
        # 1.2.2 regression: the optional memory prompts used an action the
        # contract refused ("Invalid confirmation contract"), failing every
        # Containers installation. Check each button confirmation the engine sends.
        import re
        root = Path(__file__).resolve().parent
        sources = [root / n for n in ("desktop.py", "zag_loader.py")]
        pairs = set()
        for source in sources:
            pairs |= set(re.findall(r'"([A-Z][A-Z-]+)", *"([A-Z][A-Za-z ]+)"\) *== *"\1"', source.read_text()))
        self.assertIn(("MEMORY", "Request"), pairs)
        self.assertIn(("ADDRESSING", "Request"), pairs)
        for expected, action in sorted(pairs):
            channel, output = self.make_channel(('{"value":"%s"}\n' % expected).encode())
            self.assertEqual(channel.confirm("Confirm", expected, action), expected, (expected, action))
            self.assertEqual(json.loads(output.getvalue())["action"], action)

    def test_cancelled_and_broken_connection_fail_closed(self):
        for wire in (b'{"cancel":true}\n', b""):
            channel, _ = self.make_channel(wire)
            with self.assertRaises(ValueError):
                channel.ask("Approve installation")

    def test_malformed_and_oversized_fail_closed(self):
        for wire in (
            b'{"value":"ok","unexpected":1}\n',
            b'{"value":42}\n', b'not-json\n',
            b"x" * 4097 + b"\n",
            b'{"value":"without newline"}'
        ):
            channel, _ = self.make_channel(wire)
            with self.assertRaises(ValueError):
                channel.ask("Choose your Personal Team")

    def test_progress_contract(self):
        channel, out = self.make_channel(b"")
        channel.progress("signing")
        self.assertEqual(json.loads(out.getvalue()), {"type": "progress", "stage": "signing"})
        with self.assertRaises(ValueError):
            channel.progress("private-password")
        self.assertNotIn(b"private-password", out.getvalue())

    def test_native_progress_contract(self):
        channel, out = self.make_channel(b"")
        channel.installation_progress("transfer", 42)
        self.assertEqual(json.loads(out.getvalue()), {
            "type": "progress", "stage": "installation", "phase": "transfer", "percent": 42
        })
        for phase, percent in (("secret", 1), ("transfer", -1), ("transfer", 101),
                               ("installing", True), ("verification", "42")):
            with self.subTest(phase=phase, percent=percent), self.assertRaises(ValueError):
                channel.installation_progress(phase, percent)

    def test_native_stream_reports_measured_progress_in_order(self):
        records = [
            {"native_progress": "transfer", "percent": 0},
            {"native_progress": "transfer", "percent": 50},
            {"native_progress": "transfer", "percent": 20},
            {"native_progress": "transfer", "percent": 50},
            {"native_progress": "verification", "percent": 100},
            {"native_progress": "installing", "percent": 70},
            {"native_progress": "readback", "percent": 0},
            {"installed": True},
        ]
        wire = "".join(json.dumps(item) + "\n" for item in records)
        seen = []
        result = run_native_install(
            [sys.executable, "-c", "import sys; sys.stdout.write(" + repr(wire) + ")"],
            lambda phase, percent: seen.append((phase, percent)), timeout=5)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stdout), {"installed": True})
        self.assertEqual(seen, [("transfer", 0), ("transfer", 50), ("verification", 100),
                                ("installing", 70), ("readback", 0)])

    def test_native_stream_rejects_invalid_and_trailing_events(self):
        for wire in ('{"native_progress":"transfer","percent":101}\n',
                     '{"installed":true}\n{"native_progress":"transfer","percent":5}\n',
                     'not-json\n', '{"installed":true}', 'x' * 4097 + '\n'):
            with self.subTest(wire=wire[:60]), self.assertRaises(ValueError):
                run_native_install([sys.executable, "-c", "import sys; sys.stdout.write(" + repr(wire) + ")"],
                                   lambda *_: None, timeout=5)

    def test_native_stream_timeout(self):
        with self.assertRaises(subprocess.TimeoutExpired):
            run_native_install([sys.executable, "-c", "import time; time.sleep(10)"],
                               lambda *_: None, timeout=0.1)

    def test_imported_destination_mapping_is_separate_and_stable(self):
        original = "com.example.app"
        team = "FTB8PRW638"
        mapped = ipa_preview.mapped_import_bundle(original, team)
        self.assertRegex(mapped, r"^app\.zloader\.imported\.[a-f0-9]{32}\.FTB8PRW638$")
        self.assertEqual(mapped, ipa_preview.mapped_import_bundle(original, team))
        self.assertNotEqual(mapped, ipa_preview.mapped_import_bundle(original, "AAAAAAAAAA"))
        for protected in ("app.zagstore.ios", "app.zagstore.ios.FTB8PRW638", "com.cwd43.gu29"):
            with self.assertRaises(ValueError):
                ipa_preview.mapped_import_bundle(protected, team)

    def test_imported_component_inventory_preserves_airbrush_style_extensions(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Example.app"
            for name, identifier in (("Notification.appex", "com.example.app.Notification"),
                                     ("Share.appex", "com.example.app.ShareExtension")):
                folder = app / "PlugIns" / name
                folder.mkdir(parents=True)
                (folder / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": identifier}))
            expected = {"": "", "PlugIns/Notification.appex": ".Notification",
                        "PlugIns/Share.appex": ".ShareExtension"}
            self.assertEqual(ipa_preview.imported_components(app, "com.example.app"), expected)
            (app / "PlugIns" / "Share.appex" / "Info.plist").write_bytes(
                plistlib.dumps({"CFBundleIdentifier": "com.example.app.notification"}))
            with self.assertRaisesRegex(ValueError, "duplicate"):
                ipa_preview.imported_components(app, "com.example.app")

    def test_quota_failure_reports_validated_counts_without_raw_payload(self):
        from ui_protocol import AppIDCapacityFailure
        channel, out = self.make_channel(b"")
        error = AppIDCapacityFailure(10, 1, 2, 0)
        error.args = ("private-password",)
        channel.app_id_capacity_failure(error)
        message = json.loads(out.getvalue())["message"]
        self.assertIn("0 available slots", message)
        self.assertIn("2 new App IDs", message)
        self.assertIn("No certificate or App ID provisioning was started", message)
        self.assertNotIn("private-password", message)
        for values in ((10, 1, 0, 0), (10, 1, 1, True), (1, 2, 2, 0)):
            with self.assertRaises(ValueError):
                AppIDCapacityFailure(*values)

    def test_imported_failure_guidance_is_safe(self):
        channel, out = self.make_channel(b"")
        channel.failure("Invalid imported extension metadata")
        self.assertIn("Invalid imported extension metadata", json.loads(out.getvalue())["message"])
        channel, out = self.make_channel(b"")
        channel.failure("secret@example.com")
        self.assertNotIn(b"secret@example.com", out.getvalue())

    def test_ipa_metadata_uses_main_application_name(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "unrelated-file-name.ipa"
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("Payload/Example.app/Info.plist", plistlib.dumps({
                    "CFBundleDisplayName": "Example", "CFBundleIdentifier": "com.example.app",
                    "CFBundleShortVersionString": "2.1", "CFBundleVersion": "3"
                }))
                archive.writestr("Payload/Example.app/PlugIns/Extension.appex/Info.plist", b"ignored")
            self.assertEqual(ipa_preview.inspect(path), {
                "name": "Example", "bundle": "com.example.app", "version": "2.1", "build": "3",
                "minimumOS": "", "deviceFamilies": [], "platforms": [],
                "entitlements": None, "extensions": [],
                "unreadableExtensions": 1, "fileSharing": False
            })

    def test_ipa_metadata_lists_valid_extensions_and_compatibility(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "example.ipa"
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("Payload/Example.app/Info.plist", plistlib.dumps({
                    "CFBundleIdentifier": "com.example.app",
                    "CFBundleShortVersionString": "2.1", "CFBundleVersion": "3",
                    "MinimumOSVersion": "16.0", "UIDeviceFamily": [1, 2],
                    "UIFileSharingEnabled": True
                }))
                archive.writestr("Payload/Example.app/PlugIns/Widget.appex/Info.plist",
                                 plistlib.dumps({"CFBundleIdentifier": "com.example.app.widget"}))
            metadata = ipa_preview.inspect(path)
            self.assertEqual(metadata["minimumOS"], "16.0")
            self.assertEqual(metadata["deviceFamilies"], [1, 2])
            self.assertEqual(metadata["extensions"], ["com.example.app.widget"])
            self.assertEqual(metadata["unreadableExtensions"], 0)
            self.assertTrue(metadata["fileSharing"])

    def test_ipa_staging_rejects_unreadable_extension_before_extraction(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "example.ipa"
            snapshot = Path(directory) / "snapshot.ipa"
            with zipfile.ZipFile(source, "w") as archive:
                archive.writestr("Payload/Example.app/Info.plist", plistlib.dumps({
                    "CFBundleIdentifier": "com.example.app",
                    "CFBundleShortVersionString": "2.1", "CFBundleVersion": "3"
                }))
                archive.writestr("Payload/Example.app/PlugIns/Widget.appex/Info.plist", b"broken")
            with self.assertRaisesRegex(ValueError, "Invalid imported extension metadata"):
                ipa_preview.stage_for_signing(source, snapshot, None)
            self.assertFalse((Path(directory) / "imported-unsigned").exists())

    def test_ipa_metadata_rejects_ambiguous_and_oversized_plists(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "bad.ipa"
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("Payload/A.app/Info.plist", b"x")
                archive.writestr("Payload/B.app/Info.plist", b"x")
            with self.assertRaises(ValueError):
                ipa_preview.inspect(path)
            with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
                archive.writestr("Payload/A.app/Info.plist", b"x" * (ipa_preview.MAX_PLIST + 1))
            with self.assertRaises(ValueError):
                ipa_preview.inspect(path)

    def test_setup_capability_report_does_not_infer_support(self):
        for setup, transfer, expected in ((False, False, False), (False, True, False),
                                           (True, False, False), (True, True, True)):
            channel, output = self.make_channel(b"")
            channel.setup_capabilities(setup, transfer)
            self.assertEqual(json.loads(output.getvalue()), {
                "type": "setup_capabilities", "signing_setup": setup,
                "account_transfer": expected,
            })
        channel, output = self.make_channel(b"")
        with self.assertRaisesRegex(ValueError, "Invalid iOS setup capability"):
            channel.setup_capabilities(True, "yes")
        self.assertEqual(output.getvalue(), b"")

    def test_certificate_diagnostics_are_bounded_and_structured(self):
        channel, out = self.make_channel(b"")
        channel.certificate_diagnostic("initial inventory", 2, True, False)
        self.assertEqual(json.loads(out.getvalue()), {
            "type": "certificate_diagnostic", "phase": "initial inventory",
            "count": 2, "primary": True, "pending": False,
        })
        for args in (("private account", 2, True, False),
                     ("after Apple refusal", 65, True, False),
                     ("initial inventory", True, True, False),
                     ("initial inventory", 1, "secret", False)):
            with self.assertRaisesRegex(ValueError, "Invalid certificate diagnostics"):
                channel.certificate_diagnostic(*args)
        self.assertNotIn(b"secret", out.getvalue())

    def test_structured_apple_failure(self):
        channel, out = self.make_channel(b"")
        channel.apple_failure(AppleFailure("Apple Personal Team profile", 123,
            "The server is rate limiting requests. Wait and retry."))
        message = json.loads(out.getvalue())["message"]
        self.assertIn("provisioning profile", message)
        self.assertIn("rate limiting", message)
        self.assertIn("123", message)
        channel, out = self.make_channel(b"")
        channel.apple_failure(AppleFailure("private-token", "private-code", "private-hint"))
        self.assertNotIn(b"private-", out.getvalue())

    def test_post_two_factor_503_guidance(self):
        # The 90005 sequence: the code was accepted, the final SRP step got 503.
        trace = ("lookup 200 (text/x-xml-plist, 30482 B, http/1.1, 858 ms) > srp-init 200 (text/x-xml-plist) > "
                 "srp-complete 200 (text/x-xml-plist) > verification-request 200 (text/html) > "
                 "code-submission 200 (text/x-xml-plist) > reauth-srp-init 200 (text/x-xml-plist) > "
                 "reauth-srp-complete 503 (text/html, 190 B, http/1.1, 55 ms, skew -1s)")
        failure = AppleFailure("Apple sign-in or verification", None,
                               "The server is temporarily unavailable. Try again later.", trace, None)
        self.assertEqual(failure.failed_request(), ("reauth-srp-complete", 503))
        channel, out = self.make_channel(b"")
        channel.apple_failure(failure)
        message = json.loads(out.getvalue())["message"]
        for expected in ("verification code was accepted", "Nothing on this Mac", "may not ask for another code"):
            self.assertIn(ui_protocol.platform_wording(expected), message)
        self.assertNotIn("reset", message.lower())

    def test_retry_after_is_stated_and_validated(self):
        trace = "lookup 200 (text/x-xml-plist) > srp-init 503 (text/html, retry-after 300, 190 B, http/1.1, 40 ms)"
        channel, out = self.make_channel(b"")
        channel.apple_failure(AppleFailure("Apple sign-in or verification", None, None, trace, "300"))
        self.assertIn("Apple asked to wait 5 minutes", json.loads(out.getvalue())["message"])
        dated = AppleFailure("Apple sign-in or verification", None, None, trace, "Tue, 08 Dec 2026 11:00:00 GMT")
        self.assertIn("until Tue, 08 Dec 2026 11:00:00 GMT", dated.guidance())
        unsafe = AppleFailure("Apple sign-in or verification", None, None, 'x"<script>', "soon; token=abc")
        self.assertIsNone(unsafe.trace)
        self.assertIsNone(unsafe.retry_after)
        self.assertIsNone(unsafe.guidance())

    def test_app_id_quota_guidance_is_specific_and_safe(self):
        channel, out = self.make_channel(b"")
        channel.apple_failure(AppleFailure("Apple app identifier registration", 9120, "private-hint"))
        message = json.loads(out.getvalue())["message"]
        for expected in ("10 App IDs", "7 days", "9120", "another eligible Apple ID"):
            self.assertIn(expected, message)
        self.assertNotIn("private-hint", message)

    def test_certificate_refusal_guidance_is_specific_and_safe(self):
        channel, out = self.make_channel(b"")
        channel.apple_failure(AppleFailure("Apple certificate submission or issuance lookup", 7460, "private-hint"))
        message = json.loads(out.getvalue())["message"]
        for expected in ("7460", "certificate limit", "private key", "No certificate was revoked", "no second issuance"):
            self.assertIn(expected, message)
        self.assertNotIn("private-hint", message)

    def test_session_persistence_failure_guidance(self):
        channel, output = self.make_channel(b"")
        message = "Apple ID authenticated, but the saved Keychain session could not be read back"
        channel.failure(message)
        self.assertEqual(json.loads(output.getvalue())["message"], ui_protocol.platform_wording(message) + ".")

    def test_paid_team_only_guidance(self):
        import desktop
        channel, output = self.make_channel(b"")
        channel.failure(desktop.PAID_TEAM_ONLY)
        message = json.loads(output.getvalue())["message"]
        self.assertEqual(message, ui_protocol.platform_wording(ui_protocol.PAID_TEAM_GUIDANCE))
        self.assertIn("signed in", message)
        self.assertIn("nothing was changed", message)

    def test_failure_guidance_is_allowlisted(self):
        channel, out = self.make_channel(b"")
        channel.failure("Expected a six-digit Apple verification code")
        self.assertIn("six-digit", json.loads(out.getvalue())["message"])
        channel, out = self.make_channel(b"")
        channel.failure("unexpected private-token-value")
        self.assertNotIn(b"private-token-value", out.getvalue())
        self.assertIn("Diagnostics", json.loads(out.getvalue())["message"])

    def test_anticipated_validation_failures_are_explained(self):
        for message, phrase in (
                ("Runtime App Group or isolated Keychain entitlement mismatch", "Your device was not changed"),
                ("Signed release is not newer than the installed build", "Downgrades are blocked"),
                ("Local GUI candidates must be newer than the installed build", "Downgrades are blocked"),
                ("Unexpected integrated Store component inventory", "official Containers IPA")):
            with self.subTest(message=message):
                channel, out = self.make_channel(b"")
                try:
                    exec(compile("raise ValueError(message)", "zag-personal-ota.py", "exec"))
                except ValueError as error:
                    channel.failure(message, error=error)
                text = json.loads(out.getvalue())["message"]
                self.assertIn(phrase, text)
                self.assertNotIn("Unexpected Zag Loader engine failure", text)

    def test_failure_reports_safe_exception_context(self):
        for category in (ValueError, KeyError):
            with self.subTest(category=category.__name__):
                channel, out = self.make_channel(b"")
                secret = "SYNTHETIC_PRIVATE_TOKEN_DO_NOT_EXPOSE"

                try:
                    exec(compile(
                        "raise category(secret)",
                        "desktop.py",
                        "exec",
                    ))
                except category as error:
                    channel.failure(category.__name__, error=error)

                message = json.loads(out.getvalue())["message"]

                self.assertIn("Diagnostics", message)
                self.assertIn(category.__name__, message)
                self.assertIn("desktop.py:1", message)
                self.assertNotIn(secret, message)

    def test_event_contract_is_one_json_object_per_line(self):
        channel, out = self.make_channel(b"")
        channel.send({"type": "finished", "result": {"build": "5"}})
        self.assertEqual(
            json.loads(out.getvalue().decode("ascii")),
            {"type": "finished", "result": {"build": "5"}}
        )


if __name__ == "__main__":
    unittest.main(verbosity=2)
