"""Build 16: the Containers companions use the same signed-pair rules as Zag VPN."""
import importlib.util
import pathlib
import sys
import types
import unittest

path = pathlib.Path(__file__).with_name("zag-release-unified.py")
spec = importlib.util.spec_from_file_location("unified", path)
u = importlib.util.module_from_spec(spec)
sys.modules["unified"] = u
spec.loader.exec_module(u)
policy = importlib.util.module_from_spec(s := importlib.util.spec_from_file_location(
    "policy", pathlib.Path(__file__).with_name("zag-public-release-policy.py")))
s.loader.exec_module(policy)

BASE = "https://github.com/zagorskey/zag-store-releases/releases/download/v1.1.0-beta.3/ZagStore-1.1.0-beta.3"


def primary():
    return {"schema": 2, "appId": "app.zagstore.ios", "channel": "beta", "sequence": 24, "version": "1.1.0",
            "build": "16", "minimumIOSVersion": "16.4", "ipaURL": BASE + ".ipa", "sha256": "a" * 64,
            "releaseNotes": "Zag Store 1.1.0 Beta 3", "publishedAt": "2026-12-22T00:00:00Z",
            "expiresAt": "2026-12-29T00:00:00Z"}


class ConfigurationPublication(unittest.TestCase):
    def test_every_companion_binds_to_the_primary(self):
        p = primary()
        for suffix, sha in (("-vpn", "b"), ("-containers", "c"), ("-containers-vpn", "d")):
            c = u.make_companion_payload(p, sha * 64, suffix)
            u.verify_companion_payload(p, c, suffix)
            self.assertEqual(c["ipaURL"], BASE + suffix + ".ipa")
            self.assertEqual({k: v for k, v in c.items() if k not in ("ipaURL", "sha256")},
                             {k: v for k, v in p.items() if k not in ("ipaURL", "sha256")})

    def test_cross_configuration_and_tampering_refused(self):
        p = primary()
        c = u.make_companion_payload(p, "c" * 64, "-containers")
        with self.assertRaises(Exception):
            u.verify_companion_payload(p, c, "-containers-vpn")
        with self.assertRaises(Exception):
            u.verify_companion_payload(p, {**c, "sequence": 25}, "-containers")
        with self.assertRaises(Exception):
            u.make_companion_payload(p, "a" * 64, "-containers")
        with self.assertRaises(Exception):
            u.make_companion_payload(p, "c" * 64, "-beta")

    def test_asset_names(self):
        r = types.SimpleNamespace(asset="ZagStore-1.1.0-beta.3.ipa")
        self.assertEqual(u.companion_asset_name(r, "-containers-vpn"), "ZagStore-1.1.0-beta.3-containers-vpn.ipa")
        self.assertEqual(u.vpn_asset_name(r), "ZagStore-1.1.0-beta.3-vpn.ipa")

    def test_only_vpn_or_the_full_set(self):
        for bad in ({"-containers": "x"}, {"-vpn": "x", "-containers": "y"}):
            with self.assertRaises(Exception):
                u.verify_release_set("p", bad)

    def test_numbering_gate_knows_build_16(self):
        info = {"CFBundleIdentifier": "app.zagstore.ios", "CFBundleShortVersionString": "1.1.0",
                "CFBundleVersion": "16", "ZagReleaseChannel": "beta", "MinimumOSVersion": "16.4"}
        failures, _, _ = policy.evaluate(3, info, "e" * 64, "ZagStore-1.1.0-beta.3.ipa", primary(),
                                         exceptions=(), release="beta")
        self.assertFalse([f for f in failures if "build" in f.lower()], failures)


if __name__ == "__main__":
    unittest.main()
