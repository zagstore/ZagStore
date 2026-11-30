import base64
import hashlib
import json
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import Mock, patch
import zipfile

import zag_installer as installer

TEAM = "FTB8PRW638"
BUNDLE = "app.zagstore.ios." + TEAM
APPTESTERS = {"bundleIdentifier": "com.cwd43.gu29", "version": "1.0.0", "bundleVersion": "4"}
INSTALLED = {"bundleIdentifier": BUNDLE, "version": "1.0.0", "bundleVersion": "4"}


class LocalCandidateTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.scratch = Path(directory.name)
        self.source = self.scratch / "source.ipa"
        self.device = Mock()
        self.device.usb_device.return_value = ("usb-device", "a" * 40)
        self.cache = Mock()

    def make_ipa(self, path, bundle="app.zagstore.ios", version="1.0.0", build="5", profile=False, setup=False):
        with zipfile.ZipFile(path, "w") as archive:
            archive.writestr("Payload/Zag.app/Info.plist", plistlib.dumps({
                "CFBundleIdentifier": bundle, "CFBundleShortVersionString": version,
                "CFBundleVersion": build, "MinimumOSVersion": "16.4", "ZagAutomaticSigningSetup": setup,
            }))
            if profile:
                archive.writestr("Payload/Zag.app/embedded.mobileprovision", b"profile")
        return hashlib.sha256(path.read_bytes()).hexdigest()

    def upgrade(self, digest, approve=lambda _: "1", version="1.0.0", build="5", *, replace_same_build=False):
        return installer.upgrade_local_candidate(self.source, digest, version, build, None,
                                                self.scratch, self.device, self.cache, approve,
                                                replace_same_build=replace_same_build)

    def test_wrong_digest_stops_before_device_or_authentication(self):
        self.make_ipa(self.source)
        with self.assertRaisesRegex(ValueError, "SHA-256 does not match"):
            self.upgrade("0" * 64)
        self.device.usb_device.assert_not_called()
        self.cache.installer_tools.assert_not_called()

    def test_metadata_and_unsigned_input_are_required(self):
        cases = [
            ({"bundle": "com.cwd43.gu29"}, "bundle identifier"),
            ({"version": "2.0.0"}, "version"),
            ({"build": "6"}, "build"),
            ({"profile": True}, "provisioning profile"),
        ]
        for index, (overrides, error) in enumerate(cases):
            with self.subTest(overrides=overrides):
                digest = self.make_ipa(self.source, **overrides)
                with self.assertRaisesRegex(ValueError, error):
                    installer.stage_local_candidate(self.source, self.scratch / f"staged-{index}.ipa",
                                                    digest, "1.0.0", "5")

    def test_existing_apptesters_copy_cannot_be_the_destination(self):
        self.device.apps.return_value = [APPTESTERS]
        digest = self.make_ipa(self.source)
        with self.assertRaisesRegex(ValueError, "Upgrade destination is not installed"):
            self.upgrade(digest)
        self.device.install.assert_not_called()
        self.cache.installer_tools.assert_not_called()

    def test_valid_candidate_uses_only_experimental_team_and_existing_identity(self):
        self.assert_install_uses_existing_identity(replace_same_build=False)

    def test_same_build_replacement_uses_existing_identity_and_distinct_confirmation(self):
        self.assert_install_uses_existing_identity(replace_same_build=True)

    def test_same_build_requires_opt_in_and_downgrade_is_refused_even_with_opt_in(self):
        digest = self.make_ipa(self.source)
        for installed_build, opt_in, message in (
            ("5", False, "not newer"),
            ("6", True, "exact installed version and build"),
        ):
            with self.subTest(installed_build=installed_build), tempfile.TemporaryDirectory() as directory:
                self.scratch = Path(directory)
                self.device.apps.return_value = [{**INSTALLED, "bundleVersion": installed_build}]
                with self.assertRaisesRegex(ValueError, message):
                    self.upgrade(digest, replace_same_build=opt_in)
        self.cache.installer_tools.assert_not_called()
        self.device.install.assert_not_called()

    def test_setup_capable_candidate_runs_automatic_setup_without_flag(self):
        self.assert_install_uses_existing_identity(replace_same_build=True, setup=True)

    def test_receipt_readback_failure_preserves_verified_install_result(self):
        self.assert_install_uses_existing_identity(replace_same_build=False, receipt_failure=True)

    def assert_install_uses_existing_identity(self, *, replace_same_build, setup=False, receipt_failure=False):
        digest = self.make_ipa(self.source, setup=setup)
        signed = self.scratch / "signed.ipa"
        self.make_ipa(signed, bundle=BUNDLE)
        newest = {**INSTALLED, "bundleVersion": "5"}
        prior = newest if replace_same_build else INSTALLED
        self.device.apps.side_effect = [[APPTESTERS, prior]] * 3 + [[APPTESTERS, newest]] * (2 if setup else 1)
        self.cache.installer_tools.return_value = ("auth", "signer", "openssl", "anisette")
        identity = Mock(certificate=b"existing-leaf", key=b"existing-key", key_item="a" * 64)

        def provision(portal, _):
            self.assertTrue(portal.upgrade)
            self.assertIsNone(portal.endpoint)
            self.assertEqual(portal.choose_team([
                {"id": "OTHERTEAM1", "name": "Other"},
                {"id": TEAM, "name": "Experimental"},
            ]), TEAM)
            portal.receipt_item = "receipt"
            portal.team = TEAM
            portal.account_id = "original-owner"
            portal.email = "owner@example.com"
            portal.identity = identity
            return TEAM, identity, {"": b"profile"}

        evidence = {
            "bundle_identifier": BUNDLE, "build": "5",
            "sha256": hashlib.sha256(signed.read_bytes()).hexdigest(),
            "signer_sha256": hashlib.sha256(identity.certificate).hexdigest(),
            "components": 1,
            "renewal_components": [{
                "identifier": BUNDLE, "cdhash": "b" * 40,
                "profile_uuid": "12345678-1234-1234-1234-123456789abc",
                "profile_sha256": "c" * 64,
                "profile_expires": "2030-01-01T00:00:00+00:00",
                "certificate_expires": "2030-06-01T00:00:00+00:00",
                "signed_entitlements": base64.b64encode(plistlib.dumps({
                    "application-identifier": TEAM + "." + BUNDLE,
                    "com.apple.developer.team-identifier": TEAM,
                    "get-task-allow": True,
                })).decode("ascii"),
            }],
        }
        stored = {}
        store = Mock()
        receipt_key = installer.desktop.renewal_receipt_scope("a" * 40, BUNDLE)

        def write(key, value):
            if key == receipt_key:
                self.device.install.assert_called_once()
                self.assertGreaterEqual(self.device.apps.call_count, 4)
            stored[key] = value

        store.write.side_effect = write
        store.read.side_effect = lambda key: None if receipt_failure and key == receipt_key else stored.get(key)
        action = "REPLACE" if replace_same_build else "UPGRADE"
        # Filtering to the exact requested team leaves one eligible team.
        # Production selects it automatically, without a numeric prompt.
        steps = iter(["PROVISION", f"{action} {BUNDLE}"])
        prompts = []
        def approve(message):
            prompts.append(message)
            response = next(steps)
            self.assertTrue(message.endswith(f"Type {response}: "), message)
            return response
        with patch.object(installer.desktop, "Keychain", return_value=store), \
             patch.object(installer.desktop.Provisioning, "run", provision), \
             patch.object(installer.desktop, "sign", return_value=signed), \
             patch.object(installer.artifact, "validate", return_value=evidence) as verify, \
             patch.object(installer.releases, "acquire") as download, \
             patch.object(installer.releases, "check_fresh") as production_check, \
             patch.object(installer.handoff, "automatic", return_value={"signing_setup": "verified"}) as automatic:
            result = self.upgrade(digest, approve=approve, replace_same_build=replace_same_build)
        self.assertEqual(len(prompts), 2)
        self.assertEqual(list(steps), [])
        expected = {"installed_bundle": BUNDLE, "version": "1.0.0", "build": "5"}
        if receipt_failure:
            expected["renewal_receipt_saved"] = False
        if replace_same_build:
            expected["replaced_same_build"] = True
        if setup:
            expected["signing_setup"] = "verified"
            automatic.assert_called_once()
            self.assertEqual(automatic.call_args.args[6:], (TEAM, identity.key_item, identity.certificate,
                                                            identity.key, "openssl", newest))
        else:
            automatic.assert_not_called()
        self.assertEqual(result, expected)
        self.assertEqual(verify.call_args.kwargs["expected_signer"], b"existing-leaf")
        self.assertTrue(verify.call_args.kwargs["renewal_evidence"])
        receipt = json.loads(stored[receipt_key])
        self.assertEqual(receipt["account_id"], "original-owner")
        self.assertEqual(receipt["account"], "owner@example.com")
        self.assertEqual(receipt["device"], "a" * 40)
        self.assertEqual(receipt["team"], TEAM)
        self.assertEqual(receipt["signer_sha256"], evidence["signer_sha256"])
        self.assertEqual(receipt["components"], evidence["renewal_components"])
        self.device.install.assert_called_once_with("usb-device", self.scratch / "staged/Payload/Zag.app")
        download.assert_not_called()
        production_check.assert_not_called()
        self.assertEqual(hashlib.sha256(self.source.read_bytes()).hexdigest(), digest)
