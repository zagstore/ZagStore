import importlib.util
import pathlib
import sys
import unittest

path = pathlib.Path(__file__).with_name("zag-release-unified.py")
spec = importlib.util.spec_from_file_location("unified", path)
u = importlib.util.module_from_spec(spec)
sys.modules["unified"] = u
spec.loader.exec_module(u)


def primary():
    return {
        "schema": 2,
        "appId": "app.zagstore.ios",
        "channel": "beta",
        "sequence": 19,
        "version": "1.1.0",
        "build": "11",
        "minimumIOSVersion": "16.4",
        "ipaURL": "https://github.com/zagorskey/zag-store-releases/releases/download/v1.1.0-beta.1/ZagStore-1.1.0-beta.1.ipa",
        "sha256": "a" * 64,
        "releaseNotes": "Zag Store 1.1.0 Beta 1",
        "publishedAt": "2026-12-12T00:00:00Z",
        "expiresAt": "2026-12-18T00:00:00Z"
    }


class PairedPublication(unittest.TestCase):
    def test_matching_companion(self):
        p = primary()
        v = u.make_vpn_payload(p, "b" * 64)
        u.verify_vpn_payload(p, v)
        self.assertTrue(v["ipaURL"].endswith("-vpn.ipa"))

    def test_mismatched_metadata(self):
        p = primary()
        v = u.make_vpn_payload(p, "b" * 64)

        for key, value in [
            ("build", "12"),
            ("sequence", 20),
            ("channel", "stable"),
            ("releaseNotes", "Different notes"),
            ("expiresAt", "2026-12-17T00:00:00Z"),
            ("sha256", p["sha256"]),
            ("ipaURL", p["ipaURL"])
        ]:
            with self.subTest(key=key):
                with self.assertRaises(RuntimeError):
                    u.verify_vpn_payload(p, {**v, key: value})

    def test_concurrent_snapshot_change(self):
        with self.assertRaises(RuntimeError):
            u.require_snapshot("new", b"new", "old", "old-digest")

    def test_atomic_commit(self):
        calls = []
        original = u.api_json

        def fake(method, path, data=None):
            calls.append((method, path, data))

            if method == "GET":
                return {"tree": {"sha": "base-tree"}}

            if path.endswith("/git/blobs"):
                return {"sha": f"blob-{len(calls)}"}

            if path.endswith("/git/trees"):
                return {"sha": "paired-tree"}

            if path.endswith("/git/commits"):
                return {"sha": "paired-commit"}

            if method == "PATCH":
                return {"object": {"sha": "paired-commit"}}

            raise AssertionError(path)

        try:
            u.api_json = fake
            result = u.publish_atomic_pair(
                "original-head", "beta", b"primary", b"companion"
            )
        finally:
            u.api_json = original

        self.assertEqual(result, "paired-commit")

        trees = [c[2] for c in calls if c[1].endswith("/git/trees")]
        self.assertEqual(len(trees), 1)

        self.assertEqual(
            {item["path"] for item in trees[0]["tree"]},
            {"releases/v2/beta.json", "releases/v2/beta-vpn.json"}
        )

        commits = [
            c[2] for c in calls
            if c[0] == "POST" and c[1].endswith("/git/commits")
        ]
        self.assertEqual(commits[0]["parents"], ["original-head"])

        updates = [c for c in calls if c[0] == "PATCH"]
        self.assertEqual(len(updates), 1)
        self.assertFalse(updates[0][2]["force"])

    def test_renewal_preserves_binary_hashes(self):
        p = primary()
        v = u.make_vpn_payload(p, "b" * 64)

        renewed = {
            **p,
            "sequence": 20,
            "publishedAt": "2026-12-13T00:00:00Z",
            "expiresAt": "2026-12-19T00:00:00Z"
        }

        companion = u.make_vpn_payload(renewed, v["sha256"])

        u.verify_vpn_payload(renewed, companion)

        self.assertEqual(renewed["sha256"], p["sha256"])
        self.assertEqual(companion["sha256"], v["sha256"])
        self.assertEqual(companion["sequence"], 20)


if __name__ == "__main__":
    unittest.main(verbosity=2)
