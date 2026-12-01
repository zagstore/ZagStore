import hashlib
import io
import json
from pathlib import Path
import plistlib
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
import zipfile

import zag_loader as loader


class LocalGUICandidateTests(unittest.TestCase):

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)

        self.root = Path(temporary.name)
        self.scratch = self.root / "scratch"
        self.scratch.mkdir()
        self.source = self.root / "candidate.ipa"

        self.device = Mock(spec=loader.StandaloneUSB)
        self.device.native_install_dev = True
        self.device.target_udid = "a" * 40
        self.device.target_transport = "usb"

        self.cache = Mock()
        self.events = io.BytesIO()

        self.channel = loader.ui_protocol.Channel(
            input_stream=io.BytesIO(
                b'{"value":"LOCAL-BUILD"}\n'
            ),
            event_stream=self.events,
            isolate_output=False,
        )

        mocked = patch.object(
            loader, "install_verified",
            return_value={"build": "6"}
        )
        self.install = mocked.start()
        self.addCleanup(mocked.stop)

    def make_ipa(self, **overrides):
        info = {
            "CFBundleIdentifier": "app.zagstore.ios",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "6",
            "MinimumOSVersion": "16.4",
            "ZagAutomaticSigningSetup": True,
            "ZagDesktopAccountBootstrap": True,
        }
        info.update(overrides)

        with zipfile.ZipFile(self.source, "w") as archive:
            archive.writestr(
                "Payload/Zag.app/Info.plist",
                plistlib.dumps(info),
            )

        return hashlib.sha256(
            self.source.read_bytes()
        ).hexdigest()

    def run_candidate(self, digest):
        return loader.install_local_gui(
            self.source, digest, "1.0.0", "6",
            self.scratch, self.device, self.cache,
            self.channel.ask,
        )

    def test_valid_candidate_uses_native_zag_store_flow(self):
        digest = self.make_ipa()

        self.assertEqual(
            self.run_candidate(digest),
            {"build": "6"},
        )

        self.install.assert_called_once()

        args = self.install.call_args.args
        kwargs = self.install.call_args.kwargs

        self.assertEqual(args[0]["sha256"], digest)
        self.assertEqual(args[0]["build"], "6")
        self.assertIsNone(args[4])
        self.assertIs(args[6], self.device)
        self.assertTrue(kwargs["defer_setup"])
        self.assertTrue(kwargs["local_gui"])

        prompts = [
            json.loads(line)
            for line in self.events.getvalue().splitlines()
        ]

        self.assertTrue(any(
            event.get("confirmation") == "LOCAL-BUILD"
            and event.get("action") == "Continue"
            for event in prompts
        ))

        authorization = args[9]
        authorization(args[0])

        args[1].write_bytes(b"changed")

        with self.assertRaisesRegex(
            ValueError, "changed after verification"
        ):
            authorization(args[0])

    def test_wrong_checksum(self):
        self.make_ipa()

        with self.assertRaisesRegex(
            ValueError, "SHA-256 does not match"
        ):
            self.run_candidate("0" * 64)

        self.install.assert_not_called()

    def test_wrong_bundle_identifier(self):
        digest = self.make_ipa(
            CFBundleIdentifier="com.example.other"
        )

        with self.assertRaisesRegex(
            ValueError, "bundle identifier"
        ):
            self.run_candidate(digest)

        self.install.assert_not_called()

    def test_wrong_build(self):
        digest = self.make_ipa(CFBundleVersion="5")

        with self.assertRaises(ValueError):
            self.run_candidate(digest)

        self.install.assert_not_called()

    def test_missing_account_transfer_capability(self):
        digest = self.make_ipa(
            ZagDesktopAccountBootstrap=False
        )

        with self.assertRaisesRegex(
            ValueError, "Signing Setup capabilities"
        ):
            self.run_candidate(digest)

        self.install.assert_not_called()

    def test_missing_signing_setup_capability(self):
        digest = self.make_ipa(
            ZagAutomaticSigningSetup=False
        )

        with self.assertRaisesRegex(
            ValueError, "Signing Setup capabilities"
        ):
            self.run_candidate(digest)

        self.install.assert_not_called()

    def test_wireless_target_is_rejected(self):
        self.device.target_transport = "network"

        with self.assertRaisesRegex(
            ValueError, "selected wired device"
        ):
            self.run_candidate(self.make_ipa())

        self.install.assert_not_called()

    def test_unselected_target_is_rejected(self):
        self.device.target_udid = None

        with self.assertRaises(ValueError):
            self.run_candidate(self.make_ipa())

        self.install.assert_not_called()

    def test_native_installation_disabled(self):
        self.device.native_install_dev = False

        with self.assertRaises(ValueError):
            self.run_candidate(self.make_ipa())

        self.install.assert_not_called()

    def test_cancelled_confirmation(self):
        self.channel.input = io.BytesIO(
            b'{"cancel":true}\n'
        )

        with self.assertRaisesRegex(
            ValueError, "cancelled"
        ):
            self.run_candidate(self.make_ipa())

        self.install.assert_not_called()

    def test_non_graphical_invocation_is_rejected(self):
        with self.assertRaisesRegex(
            ValueError, "interactive GUI"
        ):
            loader.install_local_gui(
                self.source, self.make_ipa(),
                "1.0.0", "6", self.scratch,
                self.device, self.cache,
                lambda _: "LOCAL-BUILD",
            )

        self.install.assert_not_called()

    def test_development_capability_gate(self):
        contents = self.root / "Test.app/Contents"
        engine = contents / "Resources/DesktopEngine"
        engine.mkdir(parents=True)

        args = SimpleNamespace(
            ui_pipe=True,
            usb_transport="standalone",
            mode="install-local-candidate",
            native_install_dev=False,
            native_dev_helper=None,
            precompiled_helpers=engine / "helpers",
            target_transport="usb",
        )

        plist = contents / "Info.plist"

        with patch.object(loader, "ROOT", engine), \
             patch.object(loader, "StandaloneUSB") as adapter:

            with self.assertRaisesRegex(
                ValueError, "capability unavailable"
            ):
                loader.native_gui_helper(args)

            plist.write_bytes(plistlib.dumps({
                "ZagLocalCandidateDevelopment": False,
                "ZagNativeInstallDevelopment": True,
                "ZagEngineBundled": True,
            }))

            with self.assertRaisesRegex(
                ValueError, "development mode is disabled"
            ):
                loader.native_gui_helper(args)

            adapter.assert_not_called()


if __name__ == "__main__":
    unittest.main()
