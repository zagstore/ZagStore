import datetime as dt
import unittest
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


if __name__ == "__main__":
    unittest.main()
