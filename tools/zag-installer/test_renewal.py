import datetime as dt
import unittest
from unittest.mock import Mock, patch
import renewal


class LiveEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.bundle = "app.example"
        self.team = "ABCDEFGHIJ"
        self.hash = "a" * 40
        self.profile = "b" * 64
        self.receipt = {"bundle": self.bundle, "team": self.team, "version": "1", "build": "2",
                        "components": [{"identifier": self.bundle, "cdhash": self.hash,
                                        "profile_sha256": self.profile}]}
        self.apps = {self.bundle: {"version": "1", "build": "2", "reported_signing_team": self.team,
                                   "reported_cdhash": self.hash}}
        self.profiles = {self.profile: b"original"}

    def test_exact_identity_and_profile(self):
        renewal.check_live(self.receipt, self.apps, self.profiles)

    def test_missing_or_changed_code_identity(self):
        for value in (None, "c" * 40):
            self.apps[self.bundle]["reported_cdhash"] = value
            with self.assertRaises(ValueError):
                renewal.check_live(self.receipt, self.apps, self.profiles)

    def test_missing_profile(self):
        with self.assertRaises(ValueError):
            renewal.check_live(self.receipt, self.apps, {})

    def test_missing_extension(self):
        self.receipt["components"].append({"identifier": self.bundle + ".Share",
                                          "cdhash": self.hash, "profile_sha256": self.profile})
        with self.assertRaises(ValueError):
            renewal.check_live(self.receipt, self.apps, self.profiles)

    def test_changed_version_or_team(self):
        self.apps[self.bundle]["version"] = "3"
        with self.assertRaises(ValueError):
            renewal.check_live(self.receipt, self.apps, self.profiles)
        self.apps[self.bundle]["version"] = "1"
        self.apps[self.bundle]["reported_signing_team"] = "1234567890"
        with self.assertRaises(ValueError):
            renewal.check_live(self.receipt, self.apps, self.profiles)


class PortalProtocolTests(unittest.TestCase):
    def portal(self):
        portal = renewal.Portal.__new__(renewal.Portal)
        portal.receipt = {"account": "example@example.com", "account_id": "owner", "team": "ABCDEFGHIJ",
                          "device": "a" * 40, "components": [{"identifier": "app.example"}]}
        portal.team_checked = False
        portal.authenticated = False
        portal.session = {"account": "example@example.com", "accountID": "owner", "token": "test", "expires": 2000000000}
        portal.certificate = None
        portal.downloaded = {}
        return portal

    def test_never_falls_back_to_credentials(self):
        for event in ("password", "two_factor", "session_rejected"):
            with self.assertRaises(ValueError):
                self.portal().handle({"event": event})

    def test_original_owner_and_team_required(self):
        portal = self.portal()
        with self.assertRaises(ValueError):
            portal.handle({"event": "team", "account": "different", "teams": [{"id": "ABCDEFGHIJ"}]})
        with self.assertRaises(ValueError):
            portal.handle({"event": "team", "account": "owner", "teams": [{"id": "1234567890"}]})
        self.assertEqual(portal.handle({"event": "team", "account": "owner", "teams": [{"id": "ABCDEFGHIJ"}]}),
                         "ABCDEFGHIJ")
        self.assertTrue(portal.handle({"event": "session_validated", "session": portal.session}))

    def test_no_profile_before_original_certificate(self):
        with self.assertRaises(ValueError):
            self.portal().handle({"event": "refresh_profile", "identifier": "app.example", "data": "YQ=="})


class AutomaticRefreshPolicyTests(unittest.TestCase):
    def test_earliest_profile_or_certificate_controls_expiry(self):
        receipt = {"components": [
            {"profile_expires": "2030-01-03T00:00:00+00:00", "certificate_expires": "2030-01-02T00:00:00+00:00"},
            {"profile_expires": "2030-01-04T00:00:00+00:00", "certificate_expires": "2030-02-01T00:00:00+00:00"},
        ]}
        at = dt.datetime(2030, 1, 1, tzinfo=dt.timezone.utc)
        self.assertEqual(renewal.effective_expiry(receipt), at + dt.timedelta(days=1))
        self.assertFalse(renewal.due_for_refresh(receipt, 12, at))
        self.assertFalse(renewal.due_for_refresh(receipt, 24, at))
        self.assertFalse(renewal.due_for_refresh(receipt, 48, at + dt.timedelta(days=1)))
        receipt["components"][0]["certificate_expires"] = "2030-02-01T00:00:00+00:00"
        self.assertFalse(renewal.due_for_refresh(receipt, 24, at))
        self.assertTrue(renewal.due_for_refresh(receipt, 48, at))

    def test_only_managed_namespaces(self):
        self.assertTrue(renewal.managed_bundle("app.zagstore.ios.ABCDEFGHIJ"))
        self.assertTrue(renewal.managed_bundle("app.zloader.imported." + "a" * 32 + ".ABCDEFGHIJ"))
        self.assertFalse(renewal.managed_bundle("com.cwd43.gu29"))
        self.assertFalse(renewal.managed_bundle("app.zagstore.ios.ABCDEFGHIJ.Share"))


class InspectionPrivacyTests(unittest.TestCase):
    def test_owner_only_on_explicit_verified_foreground_request(self):
        bundle = "app.zagstore.ios.ABCDEFGHIJ"
        account = "test@example.invalid"
        receipt = {"account": account, "account_id": "123", "components": [
            {"profile_expires": "2030-01-02T00:00:00+00:00",
             "certificate_expires": "2030-02-01T00:00:00+00:00"}]}
        cache = Mock()
        cache.signer_tools.return_value = ("signer", "openssl")
        store = Mock()
        store.read_session.return_value = b"{}"
        with patch.object(renewal.desktop, "Keychain", return_value=store), \
             patch.object(renewal, "inventory", return_value={bundle: {}}), \
             patch.object(renewal, "profiles", return_value={}), \
             patch.object(renewal, "read_receipt", return_value=receipt), \
             patch.object(renewal, "check_live") as live, \
             patch.object(renewal.desktop, "validate_saved_session", return_value={"accountID": "123"}), \
             patch.object(renewal, "now", return_value=dt.datetime(2030, 1, 1, tzinfo=dt.timezone.utc)):
            automatic = renewal.inspect_expirations(cache, "device", "usb")["apps"][0]
            self.assertTrue(automatic["verified"])
            self.assertTrue(automatic["can_refresh"])
            self.assertNotIn("owner", automatic)
            foreground = renewal.inspect_expirations(cache, "device", "usb", include_owner=True)["apps"][0]
            self.assertEqual(foreground["owner"], account)
            live.side_effect = ValueError("Code identity changed")
            invalid = renewal.inspect_expirations(cache, "device", "usb", include_owner=True)["apps"][0]
            self.assertFalse(invalid["verified"])
            self.assertFalse(invalid["can_refresh"])
            self.assertNotIn("owner", invalid)


if __name__ == "__main__":
    unittest.main()
