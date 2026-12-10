#!/usr/bin/env python3
"""Verifies a translation publication tree with the pinned production key, independently of SHA256SUMS.

Usage: verify-publication.py <root> [--app-version 1.2.0] [--languages 40] [--sequence N] [--live]
<root> contains translations/loader/v1.json (an uploaded bundle or /var/www/zagstore-translations).
Needs only the Python standard library and translation-feed.py (for its RFC 8032 verifier), found
next to this file or in the repository. Exits non-zero on any mismatch; prints the sequence.
"""
import argparse
import base64
import datetime as dt
import hashlib
import importlib.util
import json
import re
import sys
from pathlib import Path

KEY_ID = "zag-loader-translations-v1"
PUBLIC_KEY = "YggNRk5tO+SGFDH/cDhfBEzSN9JA/9lL3dxlG/W+zJM="
SPKI_SHA256 = "17859c4eba1b3536b44adf86979a29216d6823a34a91b69c5ac52cebb605ec4d"
SPKI_PREFIX = bytes.fromhex("302a300506032b6570032100")
DOMAIN = b"zag-loader-translation-manifest/v1\n"
ARTIFACT = re.compile(r"catalogs/[A-Za-z0-9-]{2,35}-[0-9]{1,6}\.json")


def fail(message):
    sys.exit("FAIL: " + message)


def feed_tool():
    here = Path(__file__).resolve().parent
    for candidate in (here / "translation-feed.py", here.parent.parent / "translation-feed.py"):
        if candidate.is_file():
            spec = importlib.util.spec_from_file_location("translation_feed", candidate)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            return module
    fail("translation-feed.py not found")


def version(text):
    return tuple(int(part) for part in text.split("."))


def utc(text):
    return dt.datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("root")
    parser.add_argument("--app-version", default="1.2.0")
    parser.add_argument("--languages", type=int, default=40)
    parser.add_argument("--sequence", type=int)
    parser.add_argument("--live", action="store_true", help="allow retained artifacts of earlier sequences")
    args = parser.parse_args()
    public = base64.b64decode(PUBLIC_KEY, validate=True)
    if hashlib.sha256(SPKI_PREFIX + public).hexdigest() != SPKI_SHA256:
        fail("pinned key does not match its fingerprint")

    loader = Path(args.root) / "translations" / "loader"
    envelope_path = loader / "v1.json"
    if not envelope_path.is_file() or envelope_path.is_symlink():
        fail("missing manifest")
    envelope = json.loads(envelope_path.read_bytes())
    if set(envelope) != {"format", "keyId", "manifest", "signature"} or envelope["format"] != "zag-loader-translation-feed":
        fail("invalid envelope")
    if envelope["keyId"] != KEY_ID:
        fail("unexpected key id " + str(envelope["keyId"]))
    manifest_bytes = base64.b64decode(envelope["manifest"], validate=True)
    signature = base64.b64decode(envelope["signature"], validate=True)
    if not feed_tool().verify(public, DOMAIN + manifest_bytes, signature):
        fail("signature verification failed")
    manifest = json.loads(manifest_bytes)

    if manifest.get("feed") != "zag-loader-translations" or manifest.get("schemaVersion") != 2:
        fail("unexpected feed or schema")
    if args.sequence is not None and manifest["sequence"] != args.sequence:
        fail("sequence %d, expected %d" % (manifest["sequence"], args.sequence))
    now = dt.datetime.now(dt.timezone.utc)
    if not utc(manifest["published"]) <= now < utc(manifest["expires"]):
        fail("manifest not current (%s to %s)" % (manifest["published"], manifest["expires"]))
    application = manifest["application"]
    if not version(application["minimumVersion"]) <= version(args.app_version) < version(application["maximumVersionExclusive"]):
        fail("not compatible with Zag Loader " + args.app_version)
    languages = manifest["languages"]
    if len(languages) != args.languages or len({entry["id"] for entry in languages}) != args.languages:
        fail("%d languages, expected %d" % (len(languages), args.languages))

    listed = set()
    for entry in languages:
        path = entry["path"]
        if not ARTIFACT.fullmatch(path) or entry["sourceCatalog"] not in manifest["sourceCatalogs"]:
            fail("unexpected entry " + path)
        file = loader / "v1" / path
        if not file.is_file() or file.is_symlink():
            fail("missing artifact " + path)
        data = file.read_bytes()
        if len(data) != entry["size"] or hashlib.sha256(data).hexdigest() != entry["sha256"]:
            fail("artifact mismatch " + path)
        listed.add(path)
    present = {str(p.relative_to(loader / "v1")) for p in (loader / "v1").rglob("*") if not p.is_dir()}
    if present - listed and not args.live:
        fail("unlisted files: " + ", ".join(sorted(present - listed)[:5]))
    print("PASS: signature %s (SPKI %s...), sequence %d, %d artifacts, expires %s"
          % (KEY_ID, SPKI_SHA256[:16], manifest["sequence"], len(listed), manifest["expires"]))


if __name__ == "__main__":
    main()
