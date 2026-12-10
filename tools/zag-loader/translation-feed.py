#!/usr/bin/env python3
"""Signed translation feed tooling for Zag Loader 1.2.

Builds, signs, verifies and audits the independent translation feed at
https://zagstore.app/translations/loader/v1.json. Nothing here uploads or
publishes; `prepare` only writes a local directory for a separate,
manually reviewed deployment.

Formats mirror DesktopLocalization.swift (DesktopTranslationFeed and
DesktopTranslationExchange). The app is the authority: run `verify` before
every publication, and `interop` when the formats change.
"""

import argparse
import base64
import datetime as dt
import hashlib
import importlib.util
import json
import os
import re
import secrets
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
LOCALIZATIONS = HERE / "Localizations"
FEED_URL = "https://zagstore.app/translations/loader/v1.json"
PUBLICATION_PREFIX = Path("translations/loader")

ENVELOPE_FORMAT = "zag-loader-translation-feed"
MANIFEST_FEED = "zag-loader-translations"
MANIFEST_SCHEMA = 2
SIGNATURE_DOMAIN = b"zag-loader-translation-manifest/v1\n"
PACKAGE_FORMAT = "zag-loader-translation"
PACKAGE_SCHEMA = 2
MANIFEST_LIMIT = 262_144
ARTIFACT_LIMIT = 2_097_152
TOTAL_LIMIT = 33_554_432
MAXIMUM_ENTRIES = 256
MAXIMUM_LIFETIME = dt.timedelta(days=400)
MAXIMUM_CATALOG_VERSION = 1_000_000_000
KEY_ID = re.compile(r"^[a-z0-9][a-z0-9.-]{2,47}$")
ARTIFACT_PATH = re.compile(r"^[a-z0-9][a-z0-9._-]{0,63}(/[a-z0-9][a-z0-9._-]{0,63}){0,3}\.json$")
SOURCE_CATALOG = re.compile(r"^sha256:[0-9a-f]{64}$")
DIGEST = re.compile(r"^[0-9a-f]{64}$")
ENGLISH_NAME = re.compile(r"^[A-Za-z\u00C0-\u024F][A-Za-z\u00C0-\u024F ()'.,-]{0,63}$")
CONTRIBUTOR_ROLES = {"translator", "reviewer", "maintainer"}
# Key ids of development keys. They are refused by `prepare` and can never become trust anchors.
DEVELOPMENT_KEY_PREFIX = "zl-dev-"


class FeedError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise FeedError(message)


def _catalogs():
    spec = importlib.util.spec_from_file_location("zag_catalogs", HERE / "validate-language-catalogs.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# ---------------------------------------------------------------------------
# Ed25519 (RFC 8032). Pure Python so release machines need no extra packages.
# Signing uses no secret-dependent branching beyond Python integer arithmetic;
# it runs offline on the release machine only.

_P = 2 ** 255 - 19
_L = 2 ** 252 + 27742317777372353535851937790883648493
_D = -121665 * pow(121666, _P - 2, _P) % _P
_I = pow(2, (_P - 1) // 4, _P)


def _recover_x(y, sign):
    if y >= _P:
        return None
    x2 = (y * y - 1) * pow(_D * y * y + 1, _P - 2, _P)
    if x2 == 0:
        return None if sign else 0
    x = pow(x2, (_P + 3) // 8, _P)
    if (x * x - x2) % _P != 0:
        x = x * _I % _P
    if (x * x - x2) % _P != 0:
        return None
    if (x & 1) != sign:
        x = _P - x
    return x


_GY = 4 * pow(5, _P - 2, _P) % _P
_G = (_recover_x(_GY, 0), _GY, 1, _recover_x(_GY, 0) * _GY % _P)


def _add(a, b):
    A = (a[1] - a[0]) * (b[1] - b[0]) % _P
    B = (a[1] + a[0]) * (b[1] + b[0]) % _P
    C = 2 * a[3] * b[3] * _D % _P
    Dd = 2 * a[2] * b[2] % _P
    E, F, G, H = B - A, Dd - C, Dd + C, B + A
    return (E * F % _P, G * H % _P, F * G % _P, E * H % _P)


def _multiply(s, point):
    result = (0, 1, 1, 0)
    while s > 0:
        if s & 1:
            result = _add(result, point)
        point = _add(point, point)
        s >>= 1
    return result


def _equal(a, b):
    return (a[0] * b[2] - b[0] * a[2]) % _P == 0 and (a[1] * b[2] - b[1] * a[2]) % _P == 0


def _compress(point):
    zinv = pow(point[2], _P - 2, _P)
    x, y = point[0] * zinv % _P, point[1] * zinv % _P
    return int.to_bytes(y | ((x & 1) << 255), 32, "little")


def _decompress(data):
    if len(data) != 32:
        return None
    y = int.from_bytes(data, "little")
    sign = y >> 255
    y &= (1 << 255) - 1
    x = _recover_x(y, sign)
    return None if x is None else (x, y, 1, x * y % _P)


def _expand(seed):
    require(len(seed) == 32, "Ed25519 seed must be 32 bytes")
    h = hashlib.sha512(seed).digest()
    a = int.from_bytes(h[:32], "little")
    a &= (1 << 254) - 8
    a |= 1 << 254
    return a, h[32:]


def public_key(seed):
    a, _ = _expand(seed)
    return _compress(_multiply(a, _G))


def sign(seed, message):
    a, prefix = _expand(seed)
    A = _compress(_multiply(a, _G))
    r = int.from_bytes(hashlib.sha512(prefix + message).digest(), "little") % _L
    R = _compress(_multiply(r, _G))
    h = int.from_bytes(hashlib.sha512(R + A + message).digest(), "little") % _L
    return R + int.to_bytes((r + h * a) % _L, 32, "little")


def verify(public, message, signature):
    if len(public) != 32 or len(signature) != 64:
        return False
    A = _decompress(public)
    R = _decompress(signature[:32])
    if A is None or R is None:
        return False
    s = int.from_bytes(signature[32:], "little")
    if s >= _L:
        return False
    h = int.from_bytes(hashlib.sha512(signature[:32] + public + message).digest(), "little") % _L
    return _equal(_multiply(s, _G), _add(R, _multiply(h, A)))


# PKCS#8 / SPKI wrappers so keys interoperate with OpenSSL 3.
_PKCS8_PREFIX = bytes.fromhex("302e020100300506032b657004220420")
_SPKI_PREFIX = bytes.fromhex("302a300506032b6570032100")


def _pem(label, der):
    body = base64.encodebytes(der).decode().replace("\n", "")
    lines = [body[i:i + 64] for i in range(0, len(body), 64)]
    return "-----BEGIN %s-----\n%s\n-----END %s-----\n" % (label, "\n".join(lines), label)


def _unpem(text, label):
    match = re.fullmatch(r"\s*-----BEGIN %s-----\s+([A-Za-z0-9+/=\s]+)-----END %s-----\s*" % (label, label), text)
    require(match is not None, "Not a %s PEM file" % label)
    return base64.b64decode("".join(match.group(1).split()), validate=True)


def read_private_key(path):
    path = Path(path)
    info = path.lstat()
    require(stat.S_ISREG(info.st_mode), "Private key must be a regular file")
    require(info.st_mode & 0o077 == 0, "Private key permissions must be 0600 or stricter")
    der = _unpem(path.read_text(encoding="ascii"), "PRIVATE KEY")
    require(len(der) == 48 and der.startswith(_PKCS8_PREFIX), "Unsupported private key; expected Ed25519 PKCS#8")
    return der[16:]


def public_key_pem(public):
    return _pem("PUBLIC KEY", _SPKI_PREFIX + public)


def read_public_key(value):
    """Accepts raw base64 (the app keyring format) or a SPKI PEM file path."""
    candidate = Path(value)
    if candidate.is_file():
        der = _unpem(candidate.read_text(encoding="ascii"), "PUBLIC KEY")
        require(len(der) == 44 and der.startswith(_SPKI_PREFIX), "Unsupported public key")
        return der[12:]
    raw = base64.b64decode(value, validate=True)
    require(len(raw) == 32, "Public key must be 32 bytes")
    return raw


def _inside_repository(path):
    try:
        top = subprocess.run(["git", "-C", str(HERE), "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return False
    resolved = Path(path).resolve()
    return resolved == Path(top).resolve() or Path(top).resolve() in resolved.parents


# ---------------------------------------------------------------------------
# Canonical encodings

def canonical_json(value):
    """Deterministic UTF-8 JSON: sorted keys, no insignificant whitespace."""
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False).encode("utf-8")


def package_json(value):
    return (json.dumps(value, sort_keys=True, indent=2, ensure_ascii=False, allow_nan=False) + "\n").encode("utf-8")


def strict_json(data, limit):
    require(len(data) <= limit, "File exceeds size limit")
    def pairs(items):
        result = {}
        for key, value in items:
            require(key not in result, "Duplicate JSON key: " + key)
            result[key] = value
        return result
    def no_float(text):
        raise FeedError("Floating-point numbers are not allowed")
    try:
        return json.loads(data.decode("utf-8"), object_pairs_hook=pairs, parse_float=no_float,
                          parse_constant=lambda name: no_float(name))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise FeedError("Invalid JSON: %s" % error)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def source_catalog(keys):
    ordered = sorted(keys)  # Python orders by code point, like Swift's unicodeScalars comparison.
    return "sha256:" + sha256(b"".join(key.encode("utf-8") + b"\n" for key in ordered))


def utc(text):
    require(isinstance(text, str) and re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", text) is not None,
            "Dates must be RFC 3339 UTC without fractions, e.g. 2026-12-09T12:00:00Z")
    return dt.datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)


def version_components(text):
    parts = text.split(".") if isinstance(text, str) else []
    if not 1 <= len(parts) <= 4 or not all(p.isdigit() and p.isascii() and len(p) <= 6 for p in parts):
        return None
    return [int(p) for p in parts] + [0] * (4 - len(parts))


# ---------------------------------------------------------------------------
# Language metadata (mirrors DesktopLanguageTag / validateMetadata)

RESERVED = {"und", "mul", "mis", "zxx", "root"}
DEPRECATED = {"iw", "in", "ji", "jw", "mo", "sh"}
RTL_SCRIPTS = {"Arab", "Aran", "Hebr", "Thaa", "Syrc", "Nkoo", "Adlm", "Rohg", "Samr", "Mand", "Mend", "Yezi"}
# Default scripts for languages without an explicit script subtag. The app uses ICU;
# this table only covers right-to-left defaults, which are the ones that matter here.
RTL_LANGUAGES = {"ar", "he", "fa", "ur", "ps", "sd", "ug", "ckb", "yi", "dv", "syr", "prs", "ks", "bal", "glk", "mzn", "lrc", "sdh", "arc", "nqo"}
TAG = re.compile(r"^(?P<language>[a-z]{2,3})(?:-(?P<script>[A-Z][a-z]{3}))?(?:-(?P<region>[A-Z]{2}|[0-9]{3}))?(?P<variants>(?:-(?:[a-z0-9]{5,8}|[0-9][a-z0-9]{3})){0,2})$")


def parse_tag(tag):
    if not isinstance(tag, str) or len(tag) > 35:
        return None
    match = TAG.fullmatch(tag)
    if match is None:
        return None
    language = match.group("language")
    if language in RESERVED or (len(language) == 3 and "qaa" <= language <= "qtz"):
        return None
    variants = [v for v in match.group("variants").split("-") if v]
    if len(set(variants)) != len(variants):
        return None
    return match.groupdict()


def validate_metadata(language, catalogs, new=False):
    require(isinstance(language, dict) and set(language) <= {"id", "nativeName", "englishName", "region", "direction"}, "Invalid language metadata fields")
    tag = parse_tag(language.get("id"))
    require(tag is not None, "Invalid or non-canonical language identifier")
    require(not new or tag["language"] not in DEPRECATED, "Deprecated language identifier")
    name = language.get("nativeName")
    require(isinstance(name, str) and 0 < len(name) <= 64 and name == name.strip(), "Invalid native name")
    require(catalogs.safe_translation_text(name, language["id"], 64) and "{" not in name and "%" not in name
            and not catalogs.TECHNICAL_REFERENCE.search(name), "Unsafe native name")
    if "englishName" in language:
        require(isinstance(language["englishName"], str) and ENGLISH_NAME.fullmatch(language["englishName"]), "Invalid English name")
    if "region" in language:
        region = language["region"]
        require(isinstance(region, str) and re.fullmatch(r"[A-Z]{2}", region) and region not in {"AA", "ZZ"}
                and not region.startswith("X") and not ("QM" <= region <= "QZ"), "Invalid region")
        require(tag["region"] in (None, region), "Region does not match the language identifier")
    require(language.get("direction") in ("ltr", "rtl"), "Invalid direction")
    script = tag["script"]
    expected = "rtl" if (script in RTL_SCRIPTS if script else tag["language"] in RTL_LANGUAGES) else "ltr"
    require(language["direction"] == expected, "Direction does not match the language's script")


def validate_contributors(value, language, catalogs):
    require(isinstance(value, list) and len(value) <= 64, "Invalid contributors")
    names = set()
    for item in value:
        if isinstance(item, str):
            item = {"name": item}
        require(isinstance(item, dict) and set(item) <= {"name", "role"} and isinstance(item.get("name"), str), "Invalid contributor")
        require(item.get("role", "translator") in CONTRIBUTOR_ROLES, "Invalid contributor role")
        name = item["name"]
        require(catalogs.safe_translation_text(name, language, 80) and name == name.strip()
                and not catalogs.TECHNICAL_REFERENCE.search(name) and name not in names, "Unsafe or duplicate contributor name")
        names.add(name)


def validate_package(data, source_keys, catalogs):
    """Validates a schema-2 package; returns the parsed object."""
    package = strict_json(data, ARTIFACT_LIMIT)
    require(isinstance(package, dict) and package.get("format") == PACKAGE_FORMAT, "Not a Zag Loader translation package")
    require(package.get("schemaVersion") == PACKAGE_SCHEMA, "Unsupported package schema")
    require(set(package) <= {"format", "schemaVersion", "language", "catalogVersion", "sourceCatalog", "contributors", "translations"}, "Unknown package fields")
    version = package.get("catalogVersion")
    require(type(version) is int and 1 <= version <= MAXIMUM_CATALOG_VERSION, "Invalid catalogue version")
    require(isinstance(package.get("sourceCatalog"), str) and SOURCE_CATALOG.fullmatch(package["sourceCatalog"]), "Invalid source catalogue")
    validate_metadata(package.get("language"), catalogs)
    language = package["language"]["id"]
    validate_contributors(package.get("contributors", []), language, catalogs)
    translations = package.get("translations")
    require(isinstance(translations, dict) and translations, "Empty or missing translations")
    for key, value in translations.items():
        require(key in source_keys, "Unknown interface key: " + key)
        require(isinstance(value, str) and catalogs.valid_translation(value, key, language), "Unsafe or inconsistent translation: " + key)
    return package


# ---------------------------------------------------------------------------
# Commands

def english_keys(catalogs):
    return set(catalogs.read_catalog("en"))


def cmd_keygen(args):
    require(args.key_id.startswith(DEVELOPMENT_KEY_PREFIX) or args.production,
            "Development key ids must start with %s; pass --production only on the offline release machine" % DEVELOPMENT_KEY_PREFIX)
    require(KEY_ID.fullmatch(args.key_id), "Invalid key id")
    directory = Path(args.out).expanduser()
    require(not _inside_repository(directory), "Refusing to write a private key inside the git working tree")
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    private_path = directory / (args.key_id + ".pem")
    require(not private_path.exists(), "Key already exists: %s" % private_path)
    seed = secrets.token_bytes(32)
    descriptor = os.open(private_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "w", encoding="ascii") as handle:
        handle.write(_pem("PRIVATE KEY", _PKCS8_PREFIX + seed))
    public = public_key(seed)
    (directory / (args.key_id + ".pub.pem")).write_text(public_key_pem(public), encoding="ascii")
    print("private key: %s (mode 0600, never commit)" % private_path)
    print("key id: %s" % args.key_id)
    print("public key (base64, DesktopTranslationKeyring): %s" % base64.b64encode(public).decode())


def cmd_public_key(args):
    seed = read_private_key(args.key)
    print(base64.b64encode(public_key(seed)).decode())


def _manifest_entry(package, kind, path, data):
    language = package["language"]
    entry = {key: language[key] for key in ("id", "nativeName", "englishName", "region", "direction") if key in language}
    entry.update({"kind": kind, "catalogVersion": package["catalogVersion"], "sourceCatalog": package["sourceCatalog"],
                  "path": path, "sha256": sha256(data), "size": len(data), "keyCount": len(package["translations"]),
                  "contributors": package.get("contributors", [])})
    return entry


def cmd_build(args):
    """Builds official artifacts from the reviewed bundled catalogues and optional additional packages."""
    catalogs = _catalogs()
    keys = english_keys(catalogs)
    source = source_catalog(keys)
    out = Path(args.out)
    require(not out.exists() or not any(out.iterdir()), "Output directory must be empty")
    (out / "catalogs").mkdir(parents=True, exist_ok=True)
    manifest = json.loads((LOCALIZATIONS / "manifest.json").read_text(encoding="utf-8"))
    credits = {entry["id"]: entry["contributors"] for entry in manifest["languages"]}
    table = json.loads((HERE / "docs" / "bundled-language-metadata.json").read_text(encoding="utf-8"))
    entries = []
    selected = args.languages or list(catalogs.LANGUAGES)
    for language in selected:
        require(language in catalogs.LANGUAGES, "Not a bundled language: " + language)
        translations = catalogs.read_catalog(language)
        require(set(translations) == keys, "Official updates must be complete: " + language)
        package = {"format": PACKAGE_FORMAT, "schemaVersion": PACKAGE_SCHEMA, "language": table[language],
                   "catalogVersion": args.catalog_version, "sourceCatalog": source,
                   "contributors": [{"name": name, "role": "translator"} for name in credits.get(language, [])],
                   "translations": translations}
        data = package_json(package)
        validate_package(data, keys, catalogs)
        path = "catalogs/%s-%d.json" % (language.lower(), args.catalog_version)
        (out / path).write_bytes(data)
        entries.append(_manifest_entry(package, "update", path, data))
    for file in args.additional or []:
        data = Path(file).read_bytes()
        package = validate_package(data, keys, catalogs)
        language = package["language"]["id"]
        require(language not in catalogs.LANGUAGES, "Additional languages must not be bundled languages: " + language)
        require(package["sourceCatalog"] == source, "Additional language was prepared for another interface revision")
        data = package_json(package)
        path = "catalogs/%s-%d.json" % (language.lower(), package["catalogVersion"])
        (out / path).write_bytes(data)
        entries.append(_manifest_entry(package, "additional", path, data))
    (out / "entries.json").write_bytes(package_json({"sourceCatalog": source, "languages": entries}))
    print("built %d artifacts in %s (source %s)" % (len(entries), out, source))


def build_manifest(entries, sequence, published, expires, minimum, maximum):
    require(type(sequence) is int and sequence > 0, "Sequence must be a positive integer")
    start, end = utc(published), utc(expires)
    require(start < end <= start + MAXIMUM_LIFETIME, "Expiry must follow publication by at most 400 days")
    require(version_components(minimum) is not None, "Invalid minimum application version")
    application = {"minimumVersion": minimum}
    if maximum is not None:
        require(version_components(maximum) is not None and version_components(minimum) < version_components(maximum), "Invalid maximum application version")
        application["maximumVersionExclusive"] = maximum
    languages = sorted(entries["languages"], key=lambda e: e["id"])
    return {"feed": MANIFEST_FEED, "schemaVersion": MANIFEST_SCHEMA, "sequence": sequence, "published": published,
            "expires": expires, "application": application, "sourceCatalogs": [entries["sourceCatalog"]], "languages": languages}


def cmd_manifest(args):
    entries = strict_json(Path(args.artifacts, "entries.json").read_bytes(), ARTIFACT_LIMIT)
    manifest = build_manifest(entries, args.sequence, args.published, args.expires, args.minimum_app, args.maximum_app)
    data = canonical_json(manifest)
    validate_manifest(data)
    Path(args.out).write_bytes(data)
    print("manifest sequence %d, %d languages, sha256 %s" % (args.sequence, len(manifest["languages"]), sha256(data)))


def cmd_sign(args):
    data = Path(args.manifest).read_bytes()
    require(data == canonical_json(strict_json(data, MANIFEST_LIMIT)), "Manifest is not in canonical form")
    validate_manifest(data)
    require(KEY_ID.fullmatch(args.key_id), "Invalid key id")
    seed = read_private_key(args.key)
    signature = sign(seed, SIGNATURE_DOMAIN + data)
    require(verify(public_key(seed), SIGNATURE_DOMAIN + data, signature), "Self-verification failed")
    envelope = {"format": ENVELOPE_FORMAT, "keyId": args.key_id, "manifest": base64.b64encode(data).decode(),
                "signature": base64.b64encode(signature).decode()}
    Path(args.out).write_bytes(canonical_json(envelope))
    print("signed with %s; public key %s" % (args.key_id, base64.b64encode(public_key(seed)).decode()))


def validate_manifest(data):
    require(len(data) <= MANIFEST_LIMIT, "Manifest exceeds size limit")
    manifest = strict_json(data, MANIFEST_LIMIT)
    require(isinstance(manifest, dict) and set(manifest) <= {"feed", "schemaVersion", "sequence", "published", "expires", "application", "sourceCatalogs", "languages"}, "Unknown manifest fields")
    require(manifest.get("feed") == MANIFEST_FEED and manifest.get("schemaVersion") == MANIFEST_SCHEMA, "Wrong feed or schema")
    require(type(manifest.get("sequence")) is int and manifest["sequence"] > 0, "Invalid sequence")
    start, end = utc(manifest.get("published")), utc(manifest.get("expires"))
    require(start < end <= start + MAXIMUM_LIFETIME, "Invalid validity window")
    application = manifest.get("application")
    require(isinstance(application, dict) and set(application) <= {"minimumVersion", "maximumVersionExclusive"}
            and version_components(application.get("minimumVersion")) is not None, "Invalid application range")
    if "maximumVersionExclusive" in application:
        require(version_components(application["maximumVersionExclusive"]) is not None and
                version_components(application["minimumVersion"]) < version_components(application["maximumVersionExclusive"]), "Invalid application range")
    sources = manifest.get("sourceCatalogs")
    require(isinstance(sources, list) and 1 <= len(sources) <= 16 and all(isinstance(s, str) and SOURCE_CATALOG.fullmatch(s) for s in sources), "Invalid source catalogues")
    languages = manifest.get("languages")
    require(isinstance(languages, list) and len(languages) <= MAXIMUM_ENTRIES, "Invalid languages")
    catalogs = _catalogs()
    ids, paths, total = set(), set(), 0
    for entry in languages:
        fields = {"id", "kind", "nativeName", "englishName", "region", "direction", "catalogVersion", "sourceCatalog", "path", "sha256", "size", "keyCount", "contributors"}
        require(isinstance(entry, dict) and set(entry) <= fields, "Unknown entry fields")
        require(entry.get("kind") in ("update", "additional"), "Invalid kind")
        require(type(entry.get("catalogVersion")) is int and 1 <= entry["catalogVersion"] <= MAXIMUM_CATALOG_VERSION, "Invalid catalogue version")
        require(entry.get("sourceCatalog") in sources, "Entry source catalogue is not listed")
        require(isinstance(entry.get("path"), str) and ARTIFACT_PATH.fullmatch(entry["path"]) and ".." not in entry["path"], "Unsafe artifact path")
        require(isinstance(entry.get("sha256"), str) and DIGEST.fullmatch(entry["sha256"]), "Invalid digest")
        require(type(entry.get("size")) is int and 1 <= entry["size"] <= ARTIFACT_LIMIT, "Invalid size")
        require(type(entry.get("keyCount")) is int and entry["keyCount"] > 0, "Invalid key count")
        validate_metadata({k: entry[k] for k in ("id", "nativeName", "englishName", "region", "direction") if k in entry}, catalogs)
        validate_contributors(entry.get("contributors", []), entry["id"], catalogs)
        require(entry["id"].lower() not in ids and entry["path"] not in paths, "Duplicate language or path")
        ids.add(entry["id"].lower()); paths.add(entry["path"])
        total += entry["size"]
        require(total <= TOTAL_LIMIT, "Feed exceeds total size limit")
    return manifest


def open_envelope(data, public, key_id=None):
    require(len(data) <= MANIFEST_LIMIT * 2, "Envelope exceeds size limit")
    envelope = strict_json(data, MANIFEST_LIMIT * 2)
    require(isinstance(envelope, dict) and set(envelope) == {"format", "keyId", "manifest", "signature"} and envelope["format"] == ENVELOPE_FORMAT, "Invalid envelope")
    require(isinstance(envelope["keyId"], str) and KEY_ID.fullmatch(envelope["keyId"]), "Invalid key id")
    require(key_id is None or envelope["keyId"] == key_id, "Envelope signed with unexpected key id %s" % envelope["keyId"])
    manifest = base64.b64decode(envelope["manifest"], validate=True)
    signature = base64.b64decode(envelope["signature"], validate=True)
    require(verify(public, SIGNATURE_DOMAIN + manifest, signature), "Signature verification failed")
    return envelope["keyId"], manifest, validate_manifest(manifest)


def check_artifacts(manifest, directory):
    catalogs = _catalogs()
    keys = english_keys(catalogs)
    for entry in manifest["languages"]:
        path = Path(directory) / entry["path"]
        require(path.is_file() and not path.is_symlink(), "Missing artifact: " + entry["path"])
        data = path.read_bytes()
        require(len(data) == entry["size"] and sha256(data) == entry["sha256"], "Artifact mismatch: " + entry["path"])
        package = validate_package(data, keys, catalogs)
        language = {k: entry[k] for k in ("id", "nativeName", "englishName", "region", "direction") if k in entry}
        require(package["language"] == language and package["catalogVersion"] == entry["catalogVersion"]
                and package["sourceCatalog"] == entry["sourceCatalog"] and len(package["translations"]) == entry["keyCount"], "Artifact metadata mismatch: " + entry["path"])
        if entry["kind"] == "update":
            require(set(package["translations"]) == keys, "Official update is incomplete: " + entry["id"])
    return len(manifest["languages"])


def audit_sequence(previous, current):
    """Checks that `current` may follow `previous` without replay or downgrade."""
    findings = []
    require(current["sequence"] > previous["sequence"], "Sequence must increase (%d -> %d)" % (previous["sequence"], current["sequence"]))
    require(utc(current["published"]) >= utc(previous["published"]), "Publication date moves backwards")
    before = {e["id"]: e for e in previous["languages"]}
    for entry in current["languages"]:
        old = before.pop(entry["id"], None)
        if old is None:
            findings.append("new %s language %s" % (entry["kind"], entry["id"]))
            continue
        require(entry["catalogVersion"] >= old["catalogVersion"], "Downgrade for %s (%d -> %d)" % (entry["id"], old["catalogVersion"], entry["catalogVersion"]))
        if entry["catalogVersion"] == old["catalogVersion"]:
            require(entry["sha256"] == old["sha256"], "Equivocation: %s version %d changed content" % (entry["id"], entry["catalogVersion"]))
        else:
            findings.append("%s %d -> %d" % (entry["id"], old["catalogVersion"], entry["catalogVersion"]))
    for removed in before:
        findings.append("removed from feed: %s (installed copies remain)" % removed)
    return findings


def cmd_verify(args):
    public = read_public_key(args.public_key)
    key_id, manifest_bytes, manifest = open_envelope(Path(args.envelope).read_bytes(), public, args.key_id)
    print("signature OK (%s); manifest sha256 %s; sequence %d; expires %s" % (key_id, sha256(manifest_bytes), manifest["sequence"], manifest["expires"]))
    if args.artifacts:
        print("artifacts OK: %d" % check_artifacts(manifest, args.artifacts))
    if args.previous:
        _, _, previous = open_envelope(Path(args.previous).read_bytes(), public if not args.previous_public_key else read_public_key(args.previous_public_key))
        for line in audit_sequence(previous, manifest):
            print("  " + line)
        print("sequence audit OK")


def cmd_audit(args):
    previous = validate_manifest(_manifest_bytes(args.previous))
    current = validate_manifest(_manifest_bytes(args.current))
    for line in audit_sequence(previous, current):
        print("  " + line)
    print("sequence audit OK")


def _manifest_bytes(path):
    data = Path(path).read_bytes()
    try:
        envelope = strict_json(data, MANIFEST_LIMIT * 2)
    except FeedError:
        return data
    if isinstance(envelope, dict) and envelope.get("format") == ENVELOPE_FORMAT:
        return base64.b64decode(envelope["manifest"], validate=True)
    return data


def cmd_check(args):
    manifest = validate_manifest(_manifest_bytes(args.manifest))
    print("artifacts OK: %d" % check_artifacts(manifest, args.artifacts))


def cmd_prepare(args):
    """Assembles a local publication directory. Never uploads."""
    public = read_public_key(args.public_key)
    key_id, _, manifest = open_envelope(Path(args.envelope).read_bytes(), public)
    require(args.allow_development_key or not key_id.startswith(DEVELOPMENT_KEY_PREFIX),
            "Envelope is signed with a development key; refusing to prepare a publication directory")
    check_artifacts(manifest, args.artifacts)
    out = Path(args.out)
    require(not out.exists(), "Publication directory must not exist")
    root = out / PUBLICATION_PREFIX
    (root / "v1").mkdir(parents=True)
    (root / "v1.json").write_bytes(Path(args.envelope).read_bytes())
    for entry in manifest["languages"]:
        target = root / "v1" / entry["path"]
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes((Path(args.artifacts) / entry["path"]).read_bytes())
    sums = []
    for file in sorted(p for p in out.rglob("*") if p.is_file()):
        sums.append("%s  %s" % (sha256(file.read_bytes()), file.relative_to(out)))
    (out / "SHA256SUMS").write_text("\n".join(sums) + "\n", encoding="utf-8")
    print("prepared %s (%d artifacts, key %s). Not uploaded." % (out, len(manifest["languages"]), key_id))


def cmd_interop(args):
    """Verifies a signed feed with the app's own Swift implementation."""
    require(args.artifacts, "--artifacts is required")
    source = HERE / "tests" / "TranslationFeedInterop.swift"
    with tempfile.TemporaryDirectory() as temporary:
        binary = Path(temporary) / "interop"
        subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-target", "%s-apple-macosx13.0" % os.uname().machine,
                        str(HERE / "DesktopLocalization.swift"), str(source), "-o", str(binary)], check=True)
        subprocess.run([str(binary), args.envelope, args.public_key, args.key_id, args.artifacts, str(LOCALIZATIONS)], check=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("keygen", help="generate an Ed25519 signing key outside the repository")
    p.add_argument("--key-id", required=True)
    p.add_argument("--out", default="~/Library/Application Support/Zag Loader Translation Keys")
    p.add_argument("--production", action="store_true", help="allow a non-development key id (offline release machine only)")
    p.set_defaults(func=cmd_keygen)

    p = sub.add_parser("public-key", help="print the base64 public key for a private key")
    p.add_argument("key")
    p.set_defaults(func=cmd_public_key)

    p = sub.add_parser("build", help="build artifacts from bundled catalogues and additional packages")
    p.add_argument("--out", required=True)
    p.add_argument("--catalog-version", type=int, required=True)
    p.add_argument("--languages", nargs="*")
    p.add_argument("--additional", nargs="*", help="reviewed schema-2 packages for official additional languages")
    p.set_defaults(func=cmd_build)

    p = sub.add_parser("manifest", help="write the canonical manifest")
    p.add_argument("--artifacts", required=True)
    p.add_argument("--sequence", type=int, required=True)
    p.add_argument("--published", required=True)
    p.add_argument("--expires", required=True)
    p.add_argument("--minimum-app", default="1.2.0")
    p.add_argument("--maximum-app", default="1.3.0")
    p.add_argument("--out", required=True)
    p.set_defaults(func=cmd_manifest)

    p = sub.add_parser("sign", help="sign a canonical manifest into a feed envelope")
    p.add_argument("--manifest", required=True)
    p.add_argument("--key", required=True)
    p.add_argument("--key-id", required=True)
    p.add_argument("--out", required=True)
    p.set_defaults(func=cmd_sign)

    p = sub.add_parser("verify", help="verify an envelope, its artifacts and optionally the sequence against the previous feed")
    p.add_argument("--envelope", required=True)
    p.add_argument("--public-key", required=True)
    p.add_argument("--key-id")
    p.add_argument("--artifacts")
    p.add_argument("--previous")
    p.add_argument("--previous-public-key")
    p.set_defaults(func=cmd_verify)

    p = sub.add_parser("audit-sequence", help="check that a manifest may follow the previous one")
    p.add_argument("--previous", required=True)
    p.add_argument("--current", required=True)
    p.set_defaults(func=cmd_audit)

    p = sub.add_parser("check-artifacts", help="check artifact sizes, digests and contents against a manifest")
    p.add_argument("--manifest", required=True)
    p.add_argument("--artifacts", required=True)
    p.set_defaults(func=cmd_check)

    p = sub.add_parser("prepare", help="assemble a local publication directory (no upload)")
    p.add_argument("--envelope", required=True)
    p.add_argument("--public-key", required=True)
    p.add_argument("--artifacts", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--allow-development-key", action="store_true", help="for local rehearsal only")
    p.set_defaults(func=cmd_prepare)

    p = sub.add_parser("interop", help="verify a signed feed with the app's Swift verifier")
    p.add_argument("--envelope", required=True)
    p.add_argument("--public-key", required=True, help="base64 public key")
    p.add_argument("--key-id", required=True)
    p.add_argument("--artifacts", required=True)
    p.set_defaults(func=cmd_interop)

    args = parser.parse_args(argv)
    try:
        args.func(args)
    except FeedError as error:
        print("error: %s" % error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
