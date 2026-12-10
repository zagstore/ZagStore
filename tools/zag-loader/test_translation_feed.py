import base64
import contextlib
import importlib.util
import io
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("translation_feed", HERE / "translation-feed.py")
feed = importlib.util.module_from_spec(spec)
spec.loader.exec_module(feed)


def run(*arguments):
    output, errors = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
        code = feed.main(list(arguments))
    return code, output.getvalue() + errors.getvalue()


class Ed25519Tests(unittest.TestCase):
    # RFC 8032 section 7.1, tests 1-3.
    VECTORS = [
        ("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
         "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "",
         "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"),
        ("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
         "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72",
         "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"),
        ("c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7",
         "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025", "af82",
         "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"),
    ]

    def test_rfc8032_vectors(self):
        for seed, public, message, signature in self.VECTORS:
            seed, public, message, signature = map(bytes.fromhex, (seed, public, message, signature))
            self.assertEqual(feed.public_key(seed), public)
            self.assertEqual(feed.sign(seed, message), signature)
            self.assertTrue(feed.verify(public, message, signature))

    def test_rejects_tampering_and_malleability(self):
        seed, public, _, signature = map(bytes.fromhex, self.VECTORS[1])
        self.assertFalse(feed.verify(public, b"\x73", signature))
        self.assertFalse(feed.verify(public, b"\x72", signature[:63] + bytes([signature[63] ^ 1])))
        # s + L must be rejected (non-canonical scalar).
        s = int.from_bytes(signature[32:], "little") + feed._L
        self.assertFalse(feed.verify(public, b"\x72", signature[:32] + s.to_bytes(32, "little")))
        self.assertFalse(feed.verify(public[:31], b"\x72", signature))


class FeedToolTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.root = Path(tempfile.mkdtemp(prefix="zag-feed-tests-"))
        cls.keys = cls.root / "keys"
        code, output = run("keygen", "--key-id", "zl-dev-unit", "--out", str(cls.keys))
        assert code == 0, output
        cls.key = cls.keys / "zl-dev-unit.pem"
        cls.public = base64.b64encode(feed.public_key(feed.read_private_key(cls.key))).decode()
        cls.artifacts = cls.root / "artifacts"
        code, output = run("build", "--out", str(cls.artifacts), "--catalog-version", "2", "--languages", "de", "fa")
        assert code == 0, output
        cls.envelope = cls.publish(1, "2026-12-09T00:00:00Z")

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.root)

    @classmethod
    def publish(cls, sequence, published, artifacts=None, name=None):
        manifest = cls.root / ("manifest-%d.json" % sequence)
        envelope = cls.root / (name or "v1-%d.json" % sequence)
        code, output = run("manifest", "--artifacts", str(artifacts or cls.artifacts), "--sequence", str(sequence),
                           "--published", published, "--expires", "2027-03-01T00:00:00Z", "--out", str(manifest))
        assert code == 0, output
        code, output = run("sign", "--manifest", str(manifest), "--key", str(cls.key), "--key-id", "zl-dev-unit", "--out", str(envelope))
        assert code == 0, output
        return envelope

    def test_private_key_permissions_and_location(self):
        self.assertEqual(self.key.stat().st_mode & 0o777, 0o600)
        code, output = run("keygen", "--key-id", "zl-dev-repo", "--out", str(HERE / "keys-should-not-exist"))
        self.assertEqual(code, 1)
        self.assertIn("inside the git working tree", output)
        self.assertFalse((HERE / "keys-should-not-exist").exists())
        code, output = run("keygen", "--key-id", "zagloader-2027-a", "--out", str(self.root / "prod"))
        self.assertEqual(code, 1)
        loose = self.root / "loose.pem"
        shutil.copy(self.key, loose)
        os.chmod(loose, 0o644)
        with self.assertRaises(feed.FeedError):
            feed.read_private_key(loose)

    def test_manifest_is_canonical_and_deterministic(self):
        first = (self.root / "manifest-1.json").read_bytes()
        again = self.root / "again.json"
        run("manifest", "--artifacts", str(self.artifacts), "--sequence", "1", "--published", "2026-12-09T00:00:00Z",
            "--expires", "2027-03-01T00:00:00Z", "--out", str(again))
        self.assertEqual(first, again.read_bytes())
        self.assertEqual(first, feed.canonical_json(json.loads(first)))
        pretty = self.root / "pretty.json"
        pretty.write_text(json.dumps(json.loads(first), indent=2))
        code, output = run("sign", "--manifest", str(pretty), "--key", str(self.key), "--key-id", "zl-dev-unit", "--out", str(self.root / "x.json"))
        self.assertEqual(code, 1)
        self.assertIn("canonical", output)

    def test_verify_round_trip_and_tampering(self):
        code, output = run("verify", "--envelope", str(self.envelope), "--public-key", self.public, "--artifacts", str(self.artifacts))
        self.assertEqual(code, 0, output)
        envelope = json.loads(self.envelope.read_bytes())
        manifest = json.loads(base64.b64decode(envelope["manifest"]))
        manifest["languages"][0]["catalogVersion"] = 3
        envelope["manifest"] = base64.b64encode(feed.canonical_json(manifest)).decode()
        tampered = self.root / "tampered.json"
        tampered.write_bytes(feed.canonical_json(envelope))
        code, output = run("verify", "--envelope", str(tampered), "--public-key", self.public)
        self.assertEqual(code, 1)
        self.assertIn("Signature verification failed", output)
        other = base64.b64encode(feed.public_key(b"\x01" * 32)).decode()
        self.assertEqual(run("verify", "--envelope", str(self.envelope), "--public-key", other)[0], 1)
        self.assertEqual(run("verify", "--envelope", str(self.envelope), "--public-key", self.public, "--key-id", "zl-dev-other")[0], 1)

    def test_artifact_substitution_detected(self):
        copy = self.root / "substituted"
        shutil.copytree(self.artifacts, copy)
        target = copy / "catalogs" / "de-2.json"
        data = bytearray(target.read_bytes())
        index = data.index(b"Installieren")
        data[index] = ord("J")
        target.write_bytes(bytes(data))
        code, output = run("check-artifacts", "--manifest", str(self.envelope), "--artifacts", str(copy))
        self.assertEqual(code, 1)
        self.assertIn("Artifact mismatch", output)

    def test_sequence_audit(self):
        newer = self.publish(2, "2026-12-10T00:00:00Z")
        self.assertEqual(run("audit-sequence", "--previous", str(self.envelope), "--current", str(newer))[0], 0)
        code, output = run("audit-sequence", "--previous", str(newer), "--current", str(self.envelope))
        self.assertEqual(code, 1)
        self.assertIn("Sequence must increase", output)
        # Same catalogue version with different content is equivocation.
        changed = self.root / "changed"
        shutil.copytree(self.artifacts, changed)
        package = json.loads((changed / "catalogs" / "de-2.json").read_text())
        package["translations"]["Install"] = "Installation"
        (changed / "catalogs" / "de-2.json").write_bytes(feed.package_json(package))
        entries = json.loads((changed / "entries.json").read_text())
        for entry in entries["languages"]:
            if entry["id"] == "de":
                data = (changed / entry["path"]).read_bytes()
                entry["sha256"], entry["size"] = feed.sha256(data), len(data)
        (changed / "entries.json").write_bytes(feed.package_json(entries))
        equivocal = self.publish(3, "2026-12-11T00:00:00Z", artifacts=changed)
        code, output = run("audit-sequence", "--previous", str(newer), "--current", str(equivocal))
        self.assertEqual(code, 1)
        self.assertIn("Equivocation", output)
        # Downgrade.
        older = self.root / "older"
        code, _ = run("build", "--out", str(older), "--catalog-version", "1", "--languages", "de")
        self.assertEqual(code, 0)
        downgrade = self.publish(4, "2026-12-12T00:00:00Z", artifacts=older)
        code, output = run("audit-sequence", "--previous", str(newer), "--current", str(downgrade))
        self.assertEqual(code, 1)
        self.assertIn("Downgrade", output)

    def test_prepare_refuses_development_key_and_never_uploads(self):
        code, output = run("prepare", "--envelope", str(self.envelope), "--public-key", self.public,
                           "--artifacts", str(self.artifacts), "--out", str(self.root / "publication"))
        self.assertEqual(code, 1)
        self.assertIn("development key", output)
        code, output = run("prepare", "--envelope", str(self.envelope), "--public-key", self.public, "--artifacts", str(self.artifacts),
                           "--out", str(self.root / "rehearsal"), "--allow-development-key")
        self.assertEqual(code, 0, output)
        root = self.root / "rehearsal" / "translations" / "loader"
        self.assertEqual((root / "v1.json").read_bytes(), self.envelope.read_bytes())
        self.assertTrue((root / "v1" / "catalogs" / "fa-2.json").is_file())
        self.assertIn("translations/loader/v1.json", (self.root / "rehearsal" / "SHA256SUMS").read_text())

    def test_manifest_validation_limits(self):
        manifest = json.loads((self.root / "manifest-1.json").read_bytes())
        def rejects(mutate):
            candidate = json.loads(json.dumps(manifest))
            mutate(candidate)
            with self.assertRaises(feed.FeedError):
                feed.validate_manifest(feed.canonical_json(candidate))
        rejects(lambda m: m["languages"][0].__setitem__("path", "../v1.json"))
        rejects(lambda m: m["languages"][0].__setitem__("path", "catalogs/DE.json"))
        rejects(lambda m: m["languages"][0].__setitem__("size", feed.ARTIFACT_LIMIT + 1))
        rejects(lambda m: m["languages"][0].__setitem__("direction", "rtl"))
        rejects(lambda m: m["languages"].append(dict(m["languages"][0])))
        rejects(lambda m: m.__setitem__("expires", "2028-12-09T00:00:00Z"))
        rejects(lambda m: m.__setitem__("published", "2026-12-09T00:00:00.5Z"))
        rejects(lambda m: m.__setitem__("unknown", 1))
        rejects(lambda m: m["application"].__setitem__("maximumVersionExclusive", "1.1"))
        with self.assertRaises(feed.FeedError):
            feed.validate_manifest(b'{"feed":"zag-loader-translations","feed":"x"}')
        with self.assertRaises(feed.FeedError):
            feed.strict_json(b'{"sequence":1.0}', 100)

    def test_package_validation(self):
        catalogs = feed._catalogs()
        keys = feed.english_keys(catalogs)
        base = {"format": "zag-loader-translation", "schemaVersion": 2, "catalogVersion": 1, "sourceCatalog": feed.source_catalog(keys),
                "language": {"id": "fa-AF", "nativeName": "دری", "region": "AF", "direction": "rtl"},
                "translations": {"Updates": "به‌روزرسانی‌ها"}}
        feed.validate_package(feed.package_json(base), keys, catalogs)
        def rejects(mutate):
            candidate = json.loads(json.dumps(base))
            mutate(candidate)
            with self.assertRaises(feed.FeedError):
                feed.validate_package(feed.package_json(candidate), keys, catalogs)
        rejects(lambda p: p["translations"].__setitem__("Updates", "به‍روزرسانی"))      # ZWJ not allowed for Persian
        rejects(lambda p: p["translations"].__setitem__("Updates", "‮abc"))             # bidi override
        rejects(lambda p: p["translations"].__setitem__("Not a key", "x"))
        rejects(lambda p: p["language"].__setitem__("id", "FA-af"))
        rejects(lambda p: p["language"].__setitem__("id", "qaa"))
        rejects(lambda p: p["language"].__setitem__("direction", "ltr"))
        rejects(lambda p: p["language"].__setitem__("region", "IR"))
        rejects(lambda p: p.__setitem__("script", "x"))
        rejects(lambda p: p.__setitem__("contributors", [{"name": "a@b.example"}]))

    def test_source_catalog_matches_swift_definition(self):
        self.assertEqual(feed.source_catalog(["b", "a", "é"]), "sha256:" + feed.sha256(b"a\nb\n\xc3\xa9\n"))

    @unittest.skipUnless(shutil.which("xcrun") and os.environ.get("ZAG_FEED_INTEROP") == "1", "set ZAG_FEED_INTEROP=1 to compile the Swift verifier")
    def test_swift_interop(self):
        code, output = run("interop", "--envelope", str(self.envelope), "--public-key", self.public, "--key-id", "zl-dev-unit",
                           "--artifacts", str(self.artifacts))
        self.assertEqual(code, 0, output)


if __name__ == "__main__":
    unittest.main()
