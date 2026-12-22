"""Loader 1.2.2 for Windows: a configuration manifest must belong to the exact release."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import windows_release as w  # noqa: E402

URL = "https://github.com/zagorskey/zag-store-releases/releases/download/v1.1.0-beta.3/ZagStore-1.1.0-beta.3"


def primary():
    return {"schema": 2, "appId": "app.zagstore.ios", "channel": "beta", "sequence": 24, "version": "1.1.0",
            "build": "16", "minimumIOSVersion": "16.4", "ipaURL": URL + ".ipa", "sha256": "a" * 64,
            "releaseNotes": "n", "publishedAt": "2026-12-22T00:00:00Z", "expiresAt": "2026-12-29T00:00:00Z"}


class Editions(unittest.TestCase):
    def test_companion(self):
        p = primary()
        c = {**p, "ipaURL": URL + "-containers.ipa", "sha256": "c" * 64}
        self.assertTrue(w.companion_matches(c, p, "-containers"))
        self.assertFalse(w.companion_matches(c, p, "-containers-vpn"))
        self.assertFalse(w.companion_matches({**c, "sequence": 25}, p, "-containers"))
        self.assertFalse(w.companion_matches({**c, "sha256": p["sha256"]}, p, "-containers"))
        self.assertFalse(w.companion_matches({**c, "build": "17"}, p, "-containers"))
        self.assertFalse(w.companion_matches(c, p, "-beta"))


if __name__ == "__main__":
    unittest.main()
