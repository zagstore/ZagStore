import unittest
from unittest.mock import patch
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


if __name__ == "__main__":
    unittest.main()
