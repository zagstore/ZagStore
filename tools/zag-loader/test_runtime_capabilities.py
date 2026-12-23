"""Offline regression checks for integrated Store provisioning and mode preparation."""
import datetime as dt
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import Mock, patch

import desktop

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("artifact", ROOT / "scripts/zag-personal-ota.py")
artifact = importlib.util.module_from_spec(spec)
spec.loader.exec_module(artifact)
TEAM = "FTB8PRW638"
UDID = "00000000-0000000000000000"
GROUP = "group.app.zagstore.runtime." + TEAM
LEAF = b"synthetic certificate"
KEY = "com.apple.security.application-groups"


def profile(suffix="", groups=(GROUP,)):
    qualified = TEAM + "." + artifact.mapped_bundle(TEAM) + suffix
    return {
        "LocalProvision": True,
        "TeamIdentifier": [TEAM],
        "ProvisionedDevices": [UDID],
        "DeveloperCertificates": [LEAF],
        "ExpirationDate": dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=1),
        "Entitlements": {
            "application-identifier": qualified,
            "com.apple.developer.team-identifier": TEAM,
            "get-task-allow": True,
            "keychain-access-groups": [TEAM + ".*"],
            KEY: list(groups),
        },
    }


class RuntimeCapabilitiesTests(unittest.TestCase):
    def test_layout(self):
        self.assertTrue(desktop.runtime_components({"": "", "PlugIns/LiveProcess.appex": ".LiveProcess"}))
        self.assertFalse(desktop.runtime_components({"": "", "PlugIns/Widget.appex": ".Widget"}))
        with self.assertRaises(ValueError):
            desktop.runtime_components({"": "", "PlugIns/Unexpected.appex": ".LiveProcess"})
        with self.assertRaises(ValueError):
            desktop.runtime_components({"": "", "PlugIns/LiveProcess.appex": ".LiveProcess", "PlugIns/Other.appex": ".Other"})

    def test_distinct_keychain_and_shared_group(self):
        rows = [desktop.personal_entitlements(artifact, profile(s), LEAF, TEAM, UDID, s, runtime_group=True)
                for s in ("", ".LiveProcess")]
        self.assertEqual(rows[0][KEY], [GROUP])
        self.assertEqual(rows[1][KEY], [GROUP])
        self.assertNotEqual(rows[0]["keychain-access-groups"], rows[1]["keychain-access-groups"])

    def test_no_wildcard_or_other_group_grant(self):
        for group in ("group.*", "group.app.zagstore.runtime.AAAAAAAAAA", None):
            with self.subTest(group=group), self.assertRaises(ValueError):
                desktop.personal_entitlements(artifact, profile(groups=() if group is None else (group,)),
                                               LEAF, TEAM, UDID, runtime_group=True)

    def test_no_wildcard_app_id(self):
        p = profile()
        p["Entitlements"]["application-identifier"] = TEAM + ".*"
        with self.assertRaises(ValueError):
            desktop.personal_entitlements(artifact, p, LEAF, TEAM, UDID, runtime_group=True)

    def test_ordinary_signing_does_not_acquire_group(self):
        self.assertNotIn(KEY, desktop.personal_entitlements(artifact, profile(), LEAF, TEAM, UDID))

    def test_no_overbroad_signed_group(self):
        p = profile(groups=(GROUP, "group.unrelated"))
        entitlements = desktop.personal_entitlements(artifact, p, LEAF, TEAM, UDID, runtime_group=True)
        self.assertEqual(entitlements[KEY], [GROUP])

    def test_invalid_cert_device_and_team(self):
        for leaf, device, team in ((b"wrong certificate", UDID, TEAM), (LEAF, "wrong", TEAM),
                                   (LEAF, UDID, "AAAAAAAAAA")):
            with self.subTest(leaf=leaf, device=device, team=team), self.assertRaises(ValueError):
                desktop.personal_entitlements(artifact, profile(), leaf, team, device, runtime_group=True)

    def test_foreign_components_refused(self):
        with self.assertRaises(ValueError):
            desktop.personal_entitlements(artifact, profile(".Other"), LEAF, TEAM, UDID, ".Other", runtime_group=True)

    def test_upgrade_without_receipt_refused_before_identity_selection(self):
        store = Mock()
        store.read.return_value = None
        portal = desktop.Provisioning(None, UDID, store, "openssl", lambda _: TEAM, Mock(),
                                      native_helper="native", upgrade=True, runtime_group=True,
                                      components={"": "", "PlugIns/LiveProcess.appex": ".LiveProcess"})
        with self.assertRaisesRegex(ValueError, "original installed signing receipt"):
            portal.handle({"event": "team", "account": "test", "teams": [{"id": TEAM, "name": "test"}]})

    def test_group_consent_exact_and_cancellable(self):
        portal = desktop.Provisioning(None, UDID, Mock(), "openssl", lambda _: TEAM, Mock(),
                                      native_helper="native", runtime_group=True,
                                      components={"": "", "PlugIns/LiveProcess.appex": ".LiveProcess"})
        portal.team, portal.identity = TEAM, Mock()
        with patch.object(desktop, "confirm_action", return_value="RUNTIME-GROUP") as confirm:
            with self.assertRaisesRegex(ValueError, "Unexpected runtime App Group"):
                portal.handle({"event": "runtime_group_consent", "group": "group.foreign"})
            confirm.assert_not_called()
            self.assertTrue(portal.handle({"event": "runtime_group_consent", "group": GROUP}))
        with patch.object(desktop, "confirm_action", return_value="cancel"):
            with self.assertRaisesRegex(ValueError, "cancelled"):
                portal.handle({"event": "runtime_group_consent", "group": GROUP})
        with self.assertRaises(ValueError):
            portal.handle({"event": "certificate_replacement", "candidates": []})

    def test_memory_limit_signed_only_when_profile_grants_it(self):
        iml = desktop.INCREASED_MEMORY_LIMIT
        self.assertNotIn(iml, desktop.personal_entitlements(artifact, profile(), LEAF, TEAM, UDID, runtime_group=True))
        for value in (1, "true", [True]):
            p = profile()
            p["Entitlements"][iml] = value
            self.assertNotIn(iml, desktop.personal_entitlements(artifact, p, LEAF, TEAM, UDID, runtime_group=True))
        for suffix in ("", ".LiveProcess"):
            p = profile(suffix)
            p["Entitlements"][iml] = True
            rows = desktop.personal_entitlements(artifact, p, LEAF, TEAM, UDID, suffix, runtime_group=True)
            self.assertIs(rows[iml], True)
            self.assertEqual(set(rows) - {iml}, set(desktop.personal_entitlements(
                artifact, profile(suffix), LEAF, TEAM, UDID, suffix, runtime_group=True)))
        p = profile()
        p["Entitlements"][iml] = True
        self.assertNotIn(iml, desktop.personal_entitlements(artifact, p, LEAF, TEAM, UDID))

    def test_extended_addressing_signed_only_when_profile_grants_it(self):
        eva = desktop.EXTENDED_VIRTUAL_ADDRESSING
        self.assertEqual(eva, "com.apple.developer.kernel.extended-virtual-addressing")
        for value in (1, "true", None):
            p = profile()
            if value is not None:
                p["Entitlements"][eva] = value
            self.assertNotIn(eva, desktop.personal_entitlements(artifact, p, LEAF, TEAM, UDID, runtime_group=True))
        for suffix in ("", ".LiveProcess"):
            p = profile(suffix)
            p["Entitlements"][eva] = True
            p["Entitlements"][desktop.INCREASED_MEMORY_LIMIT] = True
            rows = desktop.personal_entitlements(artifact, p, LEAF, TEAM, UDID, suffix, runtime_group=True)
            self.assertIs(rows[eva], True)
            self.assertIs(rows[desktop.INCREASED_MEMORY_LIMIT], True)
        p = profile()
        p["Entitlements"][eva] = True
        self.assertNotIn(eva, desktop.personal_entitlements(artifact, p, LEAF, TEAM, UDID))

    def test_post_signing_validation_expects_exactly_what_signing_produces(self):
        # 1.2.2 regression (Local Zag Store, Containers, iPhone 12): when Apple's profile granted a
        # memory entitlement, signing added it and post-signing validation then refused the app:
        # "Runtime App Group or isolated Keychain entitlement mismatch".
        iml, eva = desktop.INCREASED_MEMORY_LIMIT, desktop.EXTENDED_VIRTUAL_ADDRESSING
        self.assertEqual(artifact.MEMORY_ENTITLEMENTS, (iml, eva))
        for suffix in ("", ".LiveProcess"):
            identifier = artifact.mapped_bundle(TEAM) + suffix
            for grant in ({}, {iml: True}, {eva: True}, {iml: True, eva: True}, {iml: 1, eva: "true"}):
                with self.subTest(suffix=suffix, grant=grant):
                    p = profile(suffix)
                    p["Entitlements"].update(grant)
                    signed = desktop.personal_entitlements(artifact, p, LEAF, TEAM, UDID, suffix, runtime_group=True)
                    self.assertEqual(artifact.runtime_entitlements(TEAM, identifier, p["Entitlements"]), signed)
        # Never more than the profile grants: an ungranted memory entitlement is still a mismatch.
        p = profile()
        signed = desktop.personal_entitlements(artifact, p, LEAF, TEAM, UDID, runtime_group=True)
        self.assertNotEqual(artifact.runtime_entitlements(TEAM, artifact.mapped_bundle(TEAM), p["Entitlements"]),
                            dict(signed, **{iml: True}))
        source = (ROOT / "scripts/zag-personal-ota.py").read_text()
        self.assertIn("expected = runtime_entitlements(team, identifier, allowed)", source)
        self.assertIn("and entitlements == expected,", source)
        self.assertIn('require(grants(entitlements, profile.get("Entitlements")), "Signed entitlements exceed the profile")', source)

    def test_extended_addressing_consent_and_result(self):
        portal = desktop.Provisioning(None, UDID, Mock(), "openssl", lambda _: TEAM, Mock(),
                                      native_helper="native", runtime_group=True,
                                      components={"": "", "PlugIns/LiveProcess.appex": ".LiveProcess"})
        portal.team, portal.identity = TEAM, Mock()
        consent = {"event": "memory_capability_consent", "capability": "EXTENDED_VIRTUAL_ADDRESSING"}
        with patch.object(desktop, "confirm_action", return_value="ADDRESSING") as confirm:
            self.assertTrue(portal.handle(consent))
            self.assertIn("Extended Virtual Addressing", confirm.call_args[0][1])
        with patch.object(desktop, "confirm_action", return_value="skip"):
            self.assertFalse(portal.handle(consent))
        self.assertTrue(portal.handle({"event": "memory_capability", "suffix": "", "status": "refused",
                                       "capability": "EXTENDED_VIRTUAL_ADDRESSING"}))
        self.assertEqual(portal.memory_capability, {"|EXTENDED_VIRTUAL_ADDRESSING": "refused"})
        with self.assertRaises(ValueError):
            portal.handle({"event": "memory_capability", "suffix": "", "status": "requested", "capability": "INCREASED_MEMORY_LIMIT_DEBUGGING"})

    def test_memory_capability_ids_are_allow_listed_in_rust(self):
        source = (ROOT / "AppleAuthCore/zag-isideload/src/dev/app_ids.rs").read_text()
        self.assertIn('matches!(capability, "INCREASED_MEMORY_LIMIT" | "EXTENDED_VIRTUAL_ADDRESSING")', source)
        desktop_rs = (ROOT / "AppleAuthCore/zag-isideload/examples/zag_desktop.rs").read_text()
        call = desktop_rs.index('add_memory_capability(&team, &component, "EXTENDED_VIRTUAL_ADDRESSING")')
        self.assertIn('Err(_) => "refused"', desktop_rs[call:call + 200])
        eva_consent = desktop_rs.index('"capability":"EXTENDED_VIRTUAL_ADDRESSING"}))? == true')
        iml_consent = desktop_rs.index('"capability":"INCREASED_MEMORY_LIMIT"}))? == true')
        self.assertLess(iml_consent, eva_consent)
        self.assertLess(eva_consent, desktop_rs.index('*stage = "development certificate inventory"', iml_consent))
        self.assertLess(eva_consent, call)

    def test_memory_consent_optional_and_results_recorded(self):
        portal = desktop.Provisioning(None, UDID, Mock(), "openssl", lambda _: TEAM, Mock(),
                                      native_helper="native", runtime_group=True,
                                      components={"": "", "PlugIns/LiveProcess.appex": ".LiveProcess"})
        portal.team, portal.identity = TEAM, Mock()
        consent = {"event": "memory_capability_consent", "capability": "INCREASED_MEMORY_LIMIT"}
        with patch.object(desktop, "confirm_action", return_value="MEMORY"):
            self.assertTrue(portal.handle(consent))
        with patch.object(desktop, "confirm_action", return_value="skip"):
            self.assertFalse(portal.handle(consent))
        with self.assertRaises(ValueError):
            portal.handle({"event": "memory_capability_consent", "capability": "OTHER"})
        self.assertTrue(portal.handle({"event": "memory_capability", "suffix": ".LiveProcess", "status": "refused"}))
        self.assertEqual(portal.memory_capability, {".LiveProcess": "refused"})
        with self.assertRaises(ValueError):
            portal.handle({"event": "memory_capability", "suffix": ".Other", "status": "requested"})
        plain = desktop.Provisioning(None, UDID, Mock(), "openssl", lambda _: TEAM, Mock(), native_helper="native")
        plain.team, plain.identity = TEAM, Mock()
        with self.assertRaises(ValueError):
            plain.handle(consent)

    def test_memory_request_is_consented_and_non_fatal(self):
        source = (ROOT / "AppleAuthCore/zag-isideload/examples/zag_desktop.rs").read_text()
        consent = source.index('"event":"memory_capability_consent"')
        request = source.index("session.add_increased_memory_limit(&team, &component)")
        self.assertLess(consent, source.index("session.ensure_app_group(&team"))
        self.assertLess(source.index("session.assign_app_group(&team"), request)
        self.assertLess(request, source.index('*stage = "Apple Personal Team profile"'))
        self.assertIn("runtime_group\n        && relay(", source)
        call = source[request - 200:request + 200]
        self.assertIn("Err(_) => \"refused\"", call)
        self.assertNotIn("add_increased_memory_limit(&team, &component).await?", source)

    def test_runtime_group_requires_native_nonimported_install(self):
        with self.assertRaises(ValueError):
            desktop.Provisioning("https://example.org", UDID, Mock(), "openssl", Mock(), Mock(),
                                 runtime_group=True, components={"": "", "PlugIns/LiveProcess.appex": ".LiveProcess"})

    def test_developer_mode_is_explicit_preparation_only(self):
        source = (ROOT / "tools/zag-loader/native-usb/src/main.rs").read_text()
        command = source.split('args[0] == "reveal-developer-mode"', 1)[1].split(
            "// Explicit read-only inspection", 1)[0]
        for required in ("target.ok_or", 'transport != "usb"', "start_session(&pairing)",
                         "verify_mobile_device", "reveal_developer_mode_option_in_ui", "timeout"):
            self.assertIn(required, command)
        for forbidden in ("enable_developer_mode(", "accept_developer_mode(", "trust_app_signer("):
            self.assertNotIn(forbidden, command)

    def test_portal_consent_and_no_replacement(self):
        source = (ROOT / "AppleAuthCore/zag-isideload/examples/zag_desktop.rs").read_text()
        self.assertIn("let replacement_allowed = !runtime_group", source)
        self.assertLess(source.index('"event":"runtime_group_consent"'), source.index("session.ensure_app_group(&team"))
        self.assertLess(source.index("session.assign_app_group(&team"), source.index('*stage = "Apple Personal Team profile"'))


if __name__ == "__main__":
    unittest.main()
