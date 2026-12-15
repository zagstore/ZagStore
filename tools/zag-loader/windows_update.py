"""Signed Windows Zag Loader updates: feed check, verified download and the
manual installer verifier. Installation and relaunch are done by the app."""

import datetime as dt
import hashlib
import json
from pathlib import Path
import os
import re
import sys
from urllib.parse import urlsplit

from windows_release import (
    _base64, _canonical, _encode, _timestamp, _verify_signature,
    _history_lock, _record_accepted,
)
from windows_credentials import WindowsCredentials

# Installer authorization is intentionally independent of the iOS IPA keyring
# and of Sparkle. Production key generated 2026-12-14 in the release Mac's
# login Keychain (account zag-loader-windows-release-v1); public part only.
# SHA-256 of the raw public key: 2571e55c8e90e39c63f5c032035b8c1264259dadfe2ab40b2d702a43c676a3cb
_TRUSTED = {"zlw-2571e55c8e90": bytes.fromhex("48ff81b374b205a91709914d7b551603e77e7a083106d280cb17cc3b3f243b41")}
_DOMAIN = b"ZAG-LOADER-WINDOWS-UPDATE-V1\n"
_FIELDS = {
    "schema", "appId", "platform", "architecture", "sequence", "version", "build",
    "publishedAt", "expiresAt", "installerName", "sha256",
}
_MAX_INSTALLER = 512 * 1024**2
_MAX_ENVELOPE = 64 * 1024

# Automatic updates. The production feed is fixed here, served only over
# HTTPS from one host, and trusted only through _TRUSTED. It stays disabled
# until the reviewed production public key is pinned (see
# windows/UPDATE-SIGNING.md). Packages are fetched from the same directory.
_FEED_URL = "https://zagloader.zagstore.app/updates/stable/windows-x64/release.json"
_FEED_HOST = "zagloader.zagstore.app"
_FEED_DIRECTORY = "/updates/stable/windows-x64/"
# Isolated end-to-end rehearsal. Always None in the repository. A rehearsal
# build replaces it in its own staged copy with a loopback feed and a test
# key; production keys are then never consulted, and the reverse holds too.
_REHEARSAL = None
_FEED_FIELDS = {
    "schema", "appId", "platform", "architecture", "channel", "sequence", "version", "build",
    "publishedAt", "expiresAt", "minimumWindowsBuild", "releaseNotes", "packages",
}
_PACKAGE_FIELDS = {"name", "url", "sha256", "size"}
_MAX_NOTES = 16 * 1024
_MAX_PORTABLE = 768 * 1024**2


def _feed_configuration():
    """(feed URL, trusted keys, history channel, rehearsal) or None when disabled."""
    if _REHEARSAL is not None:
        return _REHEARSAL["feed"], _REHEARSAL["keys"], "windows-loader-rehearsal", True
    if not _TRUSTED:
        return None
    return _FEED_URL, _TRUSTED, "windows-loader-update", False


def _package_url_allowed(url, name, rehearsal):
    if not isinstance(url, str) or not url.isascii() or any(ord(c) < 33 or ord(c) == 127 for c in url):
        return False
    try:
        parts = urlsplit(url)
    except ValueError:
        return False
    if parts.query or parts.fragment or "?" in url or "#" in url:
        return False
    if rehearsal:
        feed = urlsplit(_REHEARSAL["feed"])
        directory = feed.path.rsplit("/", 1)[0] + "/"
        return (parts.scheme == feed.scheme and parts.netloc == feed.netloc
                and parts.path == directory + name)
    return parts.scheme == "https" and parts.netloc == _FEED_HOST and parts.path == _FEED_DIRECTORY + name


def _notes(value):
    if (not isinstance(value, str) or len(value) > _MAX_NOTES
            or any((ord(c) < 32 and c not in "\n\t") or 0x7f <= ord(c) < 0xa0 or 0x202a <= ord(c) <= 0x202e
                   or 0x2066 <= ord(c) <= 0x2069 for c in value)):
        raise ValueError("Windows update release notes are invalid")
    return value


def verify_feed(raw, openssl, trusted_keys, now=None, rehearsal=False):
    """Strictly verify one signed feed document. Version comparison is separate."""
    if len(raw) > _MAX_ENVELOPE or not raw.isascii():
        raise ValueError("Invalid Windows update feed")
    envelope = _canonical(raw, {"schema", "keyId", "payload", "signature"})
    key_id = envelope["keyId"]
    key = trusted_keys.get(key_id) if isinstance(key_id, str) else None
    if type(envelope["schema"]) is not int or envelope["schema"] != 2 or key is None or len(key) != 32:
        raise ValueError("Windows update signing key or schema is not trusted")
    contents = _base64(envelope["payload"], 48 * 1024)
    signature = _base64(envelope["signature"], 128)
    if len(signature) != 64 or not _verify_signature(openssl, key, signature, _DOMAIN + contents):
        raise ValueError("Windows update signature is invalid")
    payload = _canonical(contents, _FEED_FIELDS)
    if (type(payload["schema"]) is not int or payload["schema"] != 2
            or payload["appId"] != "app.zagstore.loader"
            or payload["platform"] != "windows" or payload["architecture"] != "x64"
            or payload["channel"] != ("rehearsal" if rehearsal else "release")
            or type(payload["sequence"]) is not int or not 0 < payload["sequence"] < 2**53
            or type(payload["build"]) is not int or not 0 < payload["build"] <= 65534
            or type(payload["minimumWindowsBuild"]) is not int or not 7600 <= payload["minimumWindowsBuild"] < 10**6
            or any(not isinstance(payload[field], str) for field in ("publishedAt", "expiresAt"))
            or type(payload["packages"]) is not dict or set(payload["packages"]) != {"installer", "portable"}):
        raise ValueError("Windows update feed metadata is invalid")
    _version(payload["version"])
    _notes(payload["releaseNotes"])
    stem = f"ZagLoader-{payload['version']}-build.{payload['build']}-windows-x64"
    names = {"installer": (stem + ".exe", stem + "-unsigned.exe"), "portable": (stem + ".zip",)}
    for kind, package in payload["packages"].items():
        if (type(package) is not dict or set(package) != _PACKAGE_FIELDS
                or package["name"] not in names[kind]
                or not isinstance(package["sha256"], str) or not re.fullmatch(r"[0-9a-f]{64}", package["sha256"])
                or type(package["size"]) is not int
                or not 0 < package["size"] <= (_MAX_INSTALLER if kind == "installer" else _MAX_PORTABLE)
                or not _package_url_allowed(package["url"], package["name"], rehearsal)):
            raise ValueError("Windows update package metadata is invalid")
    now = now or dt.datetime.now(dt.timezone.utc)
    published, expires = (_timestamp(payload[field]) for field in ("publishedAt", "expiresAt"))
    if not published <= now < expires or expires - published > dt.timedelta(days=7):
        raise ValueError("Windows update metadata is expired or is not valid yet")
    return payload, contents


def evaluate(payload, current_version, current_build, mode, windows_build):
    """'current' only when the verified feed names nothing newer."""
    if mode not in ("installed", "portable"):
        raise ValueError("Unknown Zag Loader installation mode")
    newer = (_version(payload["version"]), payload["build"]) > (_version(current_version), current_build)
    if not newer:
        return {"status": "current", "version": current_version, "build": current_build}
    if windows_build < payload["minimumWindowsBuild"]:
        return {"status": "unsupported", "version": payload["version"], "build": payload["build"],
                "minimumWindowsBuild": payload["minimumWindowsBuild"]}
    package = payload["packages"]["installer" if mode == "installed" else "portable"]
    return {"status": "available", "version": payload["version"], "build": payload["build"],
            "notes": payload["releaseNotes"], "kind": "installer" if mode == "installed" else "portable",
            "name": package["name"], "size": package["size"], "sha256": package["sha256"]}


def _fetch(url, limit, output, timeout, rehearsal):
    """HTTPS with certificate verification; plain HTTP only to the rehearsal loopback."""
    if rehearsal:
        import http.client
        parts = urlsplit(url)
        if parts.scheme != "http" or parts.hostname != "127.0.0.1":
            raise ValueError("Rehearsal feeds are loopback only")
        connection = http.client.HTTPConnection(parts.netloc, timeout=timeout)
        try:
            connection.request("GET", parts.path, headers={"User-Agent": "Zag Loader rehearsal"})
            with connection.getresponse() as response:
                if response.status != 200:
                    raise ValueError(f"Update server returned HTTP {response.status}")
                received = 0
                while chunk := response.read1(256 * 1024):
                    received += len(chunk)
                    if received > limit:
                        raise ValueError("Update response exceeds the size limit")
                    output.write(chunk)
                if not received:
                    raise ValueError("Incomplete update transfer")
        finally:
            connection.close()
        return
    from windows_release import _transfer
    # No redirect is followed: release_path stays None.
    _transfer(url, output, limit, timeout)


def check(openssl, current_version, current_build, mode, *, windows_build=None, now=None, store=None):
    from io import BytesIO
    from windows_credentials import WindowsCredentials

    configuration = _feed_configuration()
    if configuration is None:
        return {"status": "disabled"}
    url, keys, channel, rehearsal = configuration
    feed = BytesIO()
    _fetch(url, _MAX_ENVELOPE, feed, 30, rehearsal)
    payload, contents = verify_feed(feed.getvalue(), openssl, keys, now, rehearsal)
    store = store or WindowsCredentials()
    # Anti-rollback across launches: an older signed feed is refused even
    # while its signature and expiry are still valid.
    with _history_lock(store.directory):
        _record_accepted(store, channel, payload["sequence"], contents)
    if windows_build is None:
        windows_build = sys.getwindowsversion().build if os.name == "nt" else 0
    return evaluate(payload, current_version, current_build, mode, windows_build), payload, rehearsal


def updates_directory():
    base = Path(os.environ["LOCALAPPDATA"]) / "Zag Loader" / "Updates"
    base.mkdir(parents=True, exist_ok=True)
    for path in (base.parent, base):
        if path.is_symlink() or os.path.isjunction(path):
            raise ValueError("The update folder could not be verified")
    return base


def download(openssl, current_version, current_build, mode, progress=None, directory=None, **options):
    """Re-verify the feed, then fetch the package for this mode. Resumes nothing
    unverified: an interrupted .part is discarded and fetched again."""
    result = check(openssl, current_version, current_build, mode, **options)
    if not isinstance(result, tuple):
        raise ValueError("Zag Loader updates are not configured")
    evaluation, payload, rehearsal = result
    if evaluation["status"] != "available":
        return evaluation
    package = payload["packages"][evaluation["kind"]]
    directory = directory or updates_directory()
    suffix = ".exe" if evaluation["kind"] == "installer" else ".zip"
    final = directory / (package["sha256"] + suffix)
    partial = directory / (package["sha256"] + suffix + ".part")

    def digest(path):
        hasher = hashlib.sha256()
        with path.open("rb") as stream:
            while chunk := stream.read(1024 * 1024):
                hasher.update(chunk)
        return hasher.hexdigest()

    if final.is_file() and not final.is_symlink() and final.stat().st_size == package["size"] \
            and digest(final) == package["sha256"]:
        return {**evaluation, "status": "ready", "path": str(final), "reused": True}
    final.unlink(missing_ok=True)

    class Counted:
        def __init__(self, stream):
            self.stream, self.received, self.reported = stream, 0, -1

        def write(self, chunk):
            self.stream.write(chunk)
            self.received += len(chunk)
            if progress and (self.received - self.reported >= 512 * 1024 or self.received == package["size"]):
                self.reported = self.received
                progress(self.received, package["size"])

    try:
        with partial.open("wb") as stream:
            _fetch(package["url"], package["size"], Counted(stream), 900, rehearsal)
        if partial.stat().st_size != package["size"] or digest(partial) != package["sha256"]:
            raise ValueError("The downloaded update differs from the signed release")
        with partial.open("rb") as stream:
            magic = stream.read(4)
        if magic[:2 if suffix == ".exe" else 4] != (b"MZ" if suffix == ".exe" else b"PK\x03\x04"):
            raise ValueError("The downloaded update is not the expected package type")
        os.replace(partial, final)
    finally:
        partial.unlink(missing_ok=True)
    return {**evaluation, "status": "ready", "path": str(final), "reused": False}


def _version(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]{1,7}(?:\.[0-9]{1,7}){2}", value):
        raise ValueError("Invalid Windows update version")
    return tuple(map(int, value.split(".")))


def verify(raw, openssl, current_version, current_build, *, trusted_keys=None, now=None):
    if len(raw) > _MAX_ENVELOPE or not raw.isascii():
        raise ValueError("Invalid Windows update envelope")
    envelope = _canonical(raw, {"schema", "keyId", "payload", "signature"})
    key_id = envelope["keyId"]
    keys = _TRUSTED if trusted_keys is None else trusted_keys
    key = keys.get(key_id) if isinstance(key_id, str) else None
    if type(envelope["schema"]) is not int or envelope["schema"] != 1 or key is None or len(key) != 32:
        raise ValueError("Windows update signing key or schema is not trusted")
    contents = _base64(envelope["payload"], 48 * 1024)
    signature = _base64(envelope["signature"], 128)
    if len(signature) != 64 or not _verify_signature(openssl, key, signature, _DOMAIN + contents):
        raise ValueError("Windows update signature is invalid")
    payload = _canonical(contents, _FIELDS)
    if (type(payload["schema"]) is not int or payload["schema"] != 1
            or payload["appId"] != "app.zagstore.loader"
            or payload["platform"] != "windows" or payload["architecture"] != "x64"
            or type(payload["sequence"]) is not int or not 0 < payload["sequence"] < 2**53
            or type(payload["build"]) is not int or not 0 < payload["build"] <= 65534
            or any(not isinstance(payload[field], str) for field in
                   ("installerName", "sha256", "publishedAt", "expiresAt"))
            or not re.fullmatch(r"ZagLoader-[0-9.]+-build\.[0-9]+-windows-x64(?:-unsigned)?\.exe", payload["installerName"])
            or not re.fullmatch(r"[0-9a-f]{64}", payload["sha256"])):
        raise ValueError("Windows update installer metadata is invalid")
    version = _version(payload["version"])
    if (version, payload["build"]) <= (_version(current_version), current_build):
        raise ValueError("The installer is not newer than your version of Zag Loader")
    expected = f"ZagLoader-{payload['version']}-build.{payload['build']}-windows-x64"
    if payload["installerName"] not in (expected + ".exe", expected + "-unsigned.exe"):
        raise ValueError("Windows update installer identity does not match its version")
    now = now or dt.datetime.now(dt.timezone.utc)
    published, expires = (_timestamp(payload[field]) for field in ("publishedAt", "expiresAt"))
    if not published <= now < expires or expires - published > dt.timedelta(days=7):
        raise ValueError("Windows update metadata is expired or is not valid yet")
    return payload, contents


def verify_installer(manifest, installer, openssl, current_version, current_build):
    with manifest.open("rb") as stream:
        payload, contents = verify(stream.read(_MAX_ENVELOPE + 1), openssl, current_version, current_build)
    if installer.name != payload["installerName"]:
        raise ValueError("Choose the installer named in the Windows update manifest")
    digest = hashlib.sha256()
    with installer.open("rb") as stream:
        if stream.read(2) != b"MZ":
            raise ValueError("Windows update is not a Windows executable")
        stream.seek(0)
        remaining = _MAX_INSTALLER
        while chunk := stream.read(min(remaining + 1, 1024 * 1024)):
            remaining -= len(chunk)
            if remaining < 0:
                raise ValueError("Windows update installer is too large")
            digest.update(chunk)
    if digest.hexdigest() != payload["sha256"]:
        raise ValueError("Windows update installer differs from the signed digest")
    store = WindowsCredentials()
    with _history_lock(store.directory):
        _record_accepted(store, "windows-installer", payload["sequence"], contents)
    return payload


def _feed_main(arguments):
    import argparse

    parser = argparse.ArgumentParser(prog="windows_update.py")
    parser.add_argument("command", choices=("check", "download"))
    parser.add_argument("--openssl", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True, type=int)
    parser.add_argument("--mode", required=True, choices=("installed", "portable"))
    options = parser.parse_args(arguments)
    try:
        if options.command == "check":
            result = check(options.openssl, options.version, options.build, options.mode)
            print(json.dumps(result if isinstance(result, dict) else result[0]))
        else:
            def progress(received, total):
                print(json.dumps({"progress": received, "total": total}), flush=True)
            print(json.dumps(download(options.openssl, options.version, options.build, options.mode, progress)))
    except (ValueError, OSError) as error:
        # Never "current" on a failure: the app shows this as a failed check.
        message = str(error) if type(error) is ValueError else "Could not reach the Zag Loader update service"
        print(json.dumps({"status": "error", "error": message}))


def main():
    try:
        if sys.argv[1:] == ["--capabilities"]:
            print(json.dumps({"signed_installer_updates": bool(_TRUSTED), "automatic_updates": _feed_configuration() is not None,
                              "rehearsal": _REHEARSAL is not None}))
            return
        if sys.argv[1:2] in (["check"], ["download"]):
            _feed_main(sys.argv[1:])
            return
        if len(sys.argv) != 6:
            raise ValueError("Expected manifest, installer, bundled OpenSSL, version and build")
        manifest, installer, openssl = map(Path, sys.argv[1:4])
        payload = verify_installer(manifest, installer, openssl, sys.argv[4], int(sys.argv[5]))
        print(json.dumps(payload))
    except (ValueError, OSError) as error:
        print(json.dumps({"error": str(error) if type(error) is ValueError else "Could not verify the Windows update files"}))


if __name__ == "__main__":
    main()
