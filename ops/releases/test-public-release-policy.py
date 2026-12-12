"""Regression tests for zag-public-release-policy.py.

Run: python3 ops/releases/test-public-release-policy.py
Set ZAG_BETA9_STAGE to the Beta 9 publication stage folder to also check the
real published Beta 9 IPA and signed payload.
"""
import hashlib
import importlib.util
import json
import os
import pathlib
import plistlib
import tempfile
import unittest
import zipfile

HERE = pathlib.Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("policy", HERE / "zag-public-release-policy.py")
policy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(policy)

BETA9_STAGE = pathlib.Path(os.environ.get(
    "ZAG_BETA9_STAGE",
    pathlib.Path.home() / "Documents/ZagStore-Beta9-Publication/stage-AjmHD3Js"))
BETA9_SHA = "9aaeeb863420b56902b6fc6b1e4265b8cf479f15fc8e74bc027ad9219081f4f1"


def info(version="1.0.1", build="10"):
    return {"CFBundleIdentifier": "app.zagstore.ios", "CFBundleShortVersionString": version,
            "CFBundleVersion": build, "MinimumOSVersion": "16.4", "ZagReleaseChannel": "beta"}


def payload(beta=10, version="1.0.1", build="10", sha="b" * 64, sequence=18, notes=None):
    return {"schema": 2, "appId": "app.zagstore.ios", "channel": "beta", "sequence": sequence,
            "version": version, "build": build, "minimumIOSVersion": "16.4",
            "ipaURL": f"{policy.ASSET_PREFIX}v{version}-beta.{beta}/ZagStore-{version}-beta.{beta}.ipa",
            "sha256": sha, "releaseNotes": notes or f"## Zag Store {version} — Beta {beta}\n",
            "publishedAt": "2026-12-10T10:00:00Z", "expiresAt": "2026-12-16T10:00:00Z"}


BETA9_PREVIOUS = {"version": "1.0.0", "build": "90010", "sequence": 17, "sha256": BETA9_SHA}


def run(beta=10, version="1.0.1", build="10", sha="b" * 64, name=None, **overrides):
    p = overrides.pop("payload", None) or payload(beta, version, build, sha)
    return policy.evaluate(beta, overrides.pop("info", None) or info(version, build), sha,
                           name or f"ZagStore-{version}-beta.{beta}.ipa", p, **overrides)


class NumberingPolicy(unittest.TestCase):
    def test_1_1_0_beta1_build11(self):
        previous = {
            "version": "1.0.1", "build": "10",
            "sequence": 18, "sha256": "a" * 64
        }
        failures, _, _ = run(
            beta=1, version="1.1.0", build="11",
            payload=payload(1, "1.1.0", "11", "b" * 64, 19),
            previous=previous
        )
        self.assertEqual(failures, [])

    def test_1_1_0_beta1_wrong_build_rejected(self):
        for build in ("1", "12", "27", "90011"):
            failures, _, _ = run(
                beta=1, version="1.1.0", build=build
            )
            self.assertTrue(failures, build)

    def test_beta10_with_marketing_bump_passes_and_reaches_beta9(self):
        failures, warnings, notes = run(previous=BETA9_PREVIOUS)
        self.assertEqual(failures, [])
        self.assertIn("Beta 9 1.0.0 (90010) -> 1.0.1 (10): offered in the app", notes)
        self.assertIn("Beta 8 1.0.0 (8) -> 1.0.1 (10): offered in the app", notes)

    def test_beta10_as_1_0_0_build_10_is_rejected_as_unreachable(self):
        failures, _, notes = run(version="1.0.0", previous=BETA9_PREVIOUS)
        self.assertTrue(any("not newer than the published 1.0.0 (90010)" in f for f in failures), failures)
        self.assertIn("Beta 9 1.0.0 (90010) -> 1.0.0 (10): NOT offered in the app", notes)
        self.assertIn("Beta 8 1.0.0 (8) -> 1.0.0 (10): offered in the app", notes)

    def test_ordering_exception_is_explicit_and_still_warns(self):
        exception = {"id": "x", "kind": "ordering-regression", "channel": "beta", "beta": 10,
                     "version": "1.0.0", "build": "10", "sha256": "b" * 64}
        failures, warnings, _ = run(version="1.0.0", previous=BETA9_PREVIOUS, exceptions=[exception])
        self.assertEqual(failures, [])
        self.assertTrue(any("will NOT be offered" in w for w in warnings))
        # An exception for a different binary does not apply.
        failures, _, _ = run(version="1.0.0", sha="c" * 64, previous=BETA9_PREVIOUS, exceptions=[exception])
        self.assertTrue(failures)

    def test_internal_candidate_build_is_rejected(self):
        failures, _, _ = run(beta=10, version="1.0.1", build="90016")
        self.assertTrue(any("internal candidate number" in f for f in failures), failures)

    def test_build_must_equal_beta_number(self):
        failures, _, _ = run(beta=10, version="1.0.1", build="11")
        self.assertTrue(any("does not match Beta 10" in f for f in failures), failures)

    def test_beta11_after_beta10(self):
        previous = {"version": "1.0.1", "build": "10", "sequence": 18, "sha256": "b" * 64}
        failures, _, _ = run(beta=11, build="11", sha="d" * 64,
                             payload=payload(11, "1.0.1", "11", "d" * 64, 19), previous=previous)
        self.assertEqual(failures, [])

    def test_genuine_downgrade_rejected(self):
        previous = {"version": "1.0.1", "build": "10", "sequence": 18, "sha256": "b" * 64}
        failures, _, _ = run(beta=8, version="1.0.0", build="8", sha="e" * 64,
                             payload=payload(8, "1.0.0", "8", "e" * 64, 19), previous=previous)
        self.assertTrue(any("not newer" in f for f in failures), failures)


class StableRelease(unittest.TestCase):
    """1.0.1 (10) is the first stable release; beta subscribers receive it
    through the signed beta manifest."""
    STABLE_URL = policy.ASSET_PREFIX + "v1.0.1/ZagStore-1.0.1.ipa"

    def stable_payload(self, channel="beta", sequence=18, sha="b" * 64, build="10",
                       notes="## Zag Store 1.0.1\n\nThe first stable release.\n"):
        p = payload(sha=sha, sequence=sequence, build=build, notes=notes)
        p.update(channel=channel, ipaURL=self.STABLE_URL)
        return p

    def evaluate(self, channel_info="stable", build="10", name="ZagStore-1.0.1.ipa", **kwargs):
        p = kwargs.pop("payload", None) or self.stable_payload(build=build)
        plist = {**info("1.0.1", build), "ZagReleaseChannel": channel_info}
        return policy.evaluate(10, plist, "b" * 64, name, p, release="stable", **kwargs)

    def test_stable_through_beta_manifest_reaches_every_published_beta(self):
        failures, _, notes = self.evaluate(previous=BETA9_PREVIOUS)
        self.assertEqual(failures, [])
        for label in ("Beta 5 1.0.0 (5)", "Beta 8 1.0.0 (8)", "Beta 9 1.0.0 (90010)"):
            self.assertIn(f"{label} -> 1.0.1 (10): offered in the app", notes)

    def test_stable_through_its_own_signed_manifest(self):
        failures, _, _ = self.evaluate(payload=self.stable_payload(channel="stable", sequence=1))
        self.assertEqual(failures, [])

    def test_stable_requires_stable_bundle_channel_and_build(self):
        failures, _, _ = self.evaluate(channel_info="beta")
        self.assertIn("IPA ZagReleaseChannel is not stable", failures)
        failures, _, _ = self.evaluate(build="11", payload=self.stable_payload(build="11"))
        self.assertTrue(any("does not match the stable release" in f for f in failures), failures)

    def test_stable_naming_and_notes(self):
        failures, _, _ = self.evaluate(name="ZagStore-1.0.1-10-candidate-20261209T150000Z-745270e0.ipa")
        self.assertTrue(any("must be named ZagStore-1.0.1.ipa" in f for f in failures), failures)
        failures, _, _ = self.evaluate(payload=self.stable_payload(notes="## Zag Store 1.0.1 Beta 10\n"))
        self.assertIn("Stable release notes must not call it a beta", failures)

    def test_beta_build_never_on_stable_manifest(self):
        p = payload()
        p["channel"] = "stable"
        failures, _, _ = run(payload=p)
        self.assertTrue(any("Manifest channel must be one of beta" in f for f in failures), failures)

    def test_stable_github_and_website_records(self):
        release = {"tag_name": "v1.0.1", "name": "Zag Store 1.0.1", "prerelease": False,
                   "assets": [{"name": "ZagStore-1.0.1.ipa", "digest": "sha256:" + "b" * 64}]}
        site = {"version": "1.0.1", "build": 10, "sha256": "b" * 64, "minimum_ios": "16.4"}
        failures, _, _ = self.evaluate(github_release=release, website=site)
        self.assertEqual(failures, [])
        failures, _, _ = self.evaluate(github_release={**release, "prerelease": True},
                                       website={**site, "beta": 10})
        self.assertIn("GitHub stable release must not be a prerelease", failures)
        self.assertIn("Website names a beta number for the stable release", failures)

    def test_command_line_requires_build_for_stable(self):
        with self.assertRaises(SystemExit):
            policy.main(["--stable", "--ipa", "x.ipa", "--payload", "p.json"])


class ManifestSequence(unittest.TestCase):
    previous = {"version": "1.0.1", "build": "10", "sequence": 18, "sha256": "b" * 64}

    def test_renewal_with_higher_sequence_allowed(self):
        failures, _, notes = run(payload=payload(sequence=19), previous=self.previous)
        self.assertEqual(failures, [])
        self.assertTrue(any("Renewal" in n for n in notes))

    def test_replayed_or_reused_sequence_rejected(self):
        for sequence in (18, 17):
            failures, _, _ = run(payload=payload(sequence=sequence), previous=self.previous)
            self.assertTrue(any("does not increase" in f for f in failures), (sequence, failures))

    def test_binary_replacement_rejected_without_exception(self):
        failures, _, _ = run(sha="f" * 64, payload=payload(sha="f" * 64, sequence=19), previous=self.previous)
        self.assertTrue(any("different binary" in f for f in failures), failures)


class Consistency(unittest.TestCase):
    def test_manifest_must_match_ipa(self):
        for field, value in (("build", "11"), ("version", "1.0.2"), ("sha256", "0" * 64), ("minimumIOSVersion", "17.0")):
            p = payload()
            p[field] = value
            failures, _, _ = run(payload=p)
            self.assertTrue(failures, field)

    def test_candidate_filename_and_internal_notes_rejected(self):
        failures, _, _ = run(name="ZagStore-Beta10-RC-745270e0-unsigned.ipa")
        self.assertTrue(any("must be named" in f for f in failures))
        failures, _, _ = run(payload=payload(notes="## Zag Store 1.0.1 — Beta 10\nInternal build: 90016."))
        self.assertTrue(any("internal build" in f for f in failures))

    def test_website_source_and_github_records(self):
        sha = "b" * 64
        good_site = {"version": "1.0.1", "build": 10, "beta": 10, "sha256": sha, "minimum_ios": "16.4"}
        good_source = {"apps": [{"bundleIdentifier": "app.zagstore.ios", "versions": [{
            "version": "1.0.1", "buildVersion": "10",
            "downloadURL": policy.ASSET_PREFIX + "v1.0.1-beta.10/ZagStore-1.0.1-beta.10.ipa"}]}]}
        good_release = {"tag_name": "v1.0.1-beta.10", "name": "Zag Store 1.0.1 - Beta 10", "prerelease": True,
                        "assets": [{"name": "ZagStore-1.0.1-beta.10.ipa", "digest": f"sha256:{sha}"}]}
        failures, _, _ = run(website=good_site, source=good_source, github_release=good_release)
        self.assertEqual(failures, [])
        failures, _, _ = run(website={**good_site, "build": 90016})
        self.assertIn("Website build mismatch", failures)
        bad_source = json.loads(json.dumps(good_source))
        bad_source["apps"][0]["versions"][0]["buildVersion"] = "90016"
        failures, _, _ = run(source=bad_source)
        self.assertIn("Official source build mismatch", failures)
        failures, _, _ = run(github_release={**good_release, "tag_name": "v1.0.1-beta.90016"})
        self.assertTrue(failures)


class FoundationNumericComparison(unittest.TestCase):
    def test_matches_numeric_ordering(self):
        cases = [("1.0.0", "1.0.1", -1), ("1.0.0", "1.0.0", 0), ("1.0.10", "1.0.9", 1),
                 ("90010", "10", 1), ("8", "90010", -1), ("10", "11", -1), ("1.0", "1.0.0", -1)]
        for lhs, rhs, expected in cases:
            self.assertEqual(policy.numeric_compare(lhs, rhs), expected, (lhs, rhs))

    def test_client_rule_matrix(self):
        offers = policy.client_offers
        self.assertTrue(offers("1.0.0", "8", "1.0.0", "90010"))   # Beta 8 -> Beta 9
        self.assertTrue(offers("1.0.0", "8", "1.0.0", "10"))      # Beta 8 -> 1.0.0 (10)
        self.assertFalse(offers("1.0.0", "90010", "1.0.0", "10"))  # Beta 9 -> 1.0.0 (10)
        self.assertTrue(offers("1.0.0", "90010", "1.0.1", "10"))   # Beta 9 -> 1.0.1 (10)
        self.assertTrue(offers("1.0.0", "10", "1.0.0", "11"))      # Beta 10 -> Beta 11
        self.assertFalse(offers("1.0.0", "10", "1.0.0", "10"))     # same version is not an update
        self.assertFalse(offers("1.0.1", "10", "1.0.0", "8"))      # genuine downgrade


@unittest.skipUnless((BETA9_STAGE / "ZagStore-1.0.0-beta.9.ipa").exists(), "Beta 9 publication stage not present")
class PublishedBeta9(unittest.TestCase):
    def test_gate_would_have_rejected_beta9(self):
        ipa = BETA9_STAGE / "ZagStore-1.0.0-beta.9.ipa"
        info_plist, sha, name = policy.read_ipa(ipa)
        self.assertEqual(sha, BETA9_SHA)
        published = json.loads((BETA9_STAGE / "manifest.q5kVxnCB/payload.json").read_bytes())
        failures, _, _ = policy.evaluate(9, info_plist, sha, name, published)
        self.assertTrue(any("internal candidate number" in f for f in failures), failures)
        self.assertTrue(any("internal build" in f for f in failures), failures)
        # The historical record only waives the build number of that exact IPA.
        exceptions = policy.load_exceptions(policy.DEFAULT_EXCEPTIONS)
        failures, warnings, _ = policy.evaluate(9, info_plist, sha, name, published, exceptions=exceptions)
        self.assertFalse(any("internal candidate number" in f for f in failures))
        self.assertTrue(any("internal build" in f for f in failures))


class CommandLine(unittest.TestCase):
    def test_end_to_end_with_files(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            ipa = root / "ZagStore-1.0.1-beta.10.ipa"
            with zipfile.ZipFile(ipa, "w") as archive:
                archive.writestr("Payload/Feather.app/Info.plist", plistlib.dumps(info()))
            sha = hashlib.sha256(ipa.read_bytes()).hexdigest()
            (root / "payload.json").write_text(json.dumps(payload(sha=sha)))
            (root / "previous.json").write_text(json.dumps(BETA9_PREVIOUS))
            code = policy.main(["--beta", "10", "--ipa", str(ipa), "--payload", str(root / "payload.json"),
                                "--previous-payload", str(root / "previous.json")])
            self.assertEqual(code, 0)
            (root / "payload.json").write_text(json.dumps(payload(version="1.0.0", sha=sha)))
            self.assertEqual(policy.main(["--beta", "10", "--ipa", str(ipa), "--payload", str(root / "payload.json")]), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
