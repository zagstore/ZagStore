"""Verify a manually supplied signed Windows installer. No update network client."""

import datetime as dt
import hashlib
import json
from pathlib import Path
import re
import sys

from windows_release import (
    _base64, _canonical, _timestamp, _verify_signature,
    _history_lock, _record_accepted,
)
from windows_credentials import WindowsCredentials

# Installer authorization is intentionally independent of the iOS IPA keyring.
# A reviewed Windows release key must be pinned before enabling the path.
_TRUSTED = {}
_DOMAIN = b"ZAG-LOADER-WINDOWS-UPDATE-V1\n"
_FIELDS = {
    "schema", "appId", "platform", "architecture", "sequence", "version", "build",
    "publishedAt", "expiresAt", "installerName", "sha256",
}
_MAX_INSTALLER = 512 * 1024**2
_MAX_ENVELOPE = 64 * 1024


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


def main():
    try:
        if sys.argv[1:] == ["--capabilities"]:
            print(json.dumps({"signed_installer_updates": bool(_TRUSTED)}))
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
