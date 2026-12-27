"""Windows verification and transfer for the signed Zag Store iOS release channels."""

import base64
from contextlib import contextmanager
import datetime as dt
from email.utils import parsedate_to_datetime
import math
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
from urllib.parse import urljoin, urlsplit

if __import__("sys").platform == "win32":
    from windows_credentials import WindowsCredentials
else:
    def WindowsCredentials():
        from windows_credentials import WindowsCredentials as credentials
        return credentials()
import ssl
import socket
from ui_protocol import ReleaseFailure

_CHANNELS = {"stable", "beta", "nightly"}
_KEY = bytes.fromhex("97d3cdfae45c59280ad546bcd48f43bdb20b503cadc1d7c018b4a45893b3109b")
_TRUSTED = {"zag-v2-2026-b": _KEY}
_ENVELOPE_FIELDS = {"schema", "keyId", "payload", "signature"}
_PAYLOAD_FIELDS = {"schema", "appId", "channel", "sequence", "version", "build", "minimumIOSVersion",
                   "ipaURL", "sha256", "releaseNotes", "publishedAt", "expiresAt"}
_DOMAIN = b"ZAG-STORE-UPDATE-V2\n"
_ED25519_PUBLIC_DER_PREFIX = bytes.fromhex("302a300506032b6570032100")
_MAX_ENVELOPE = 256 * 1024
_MAX_ASSET = 512 * 1024**2
_MAX_SEQUENCE = 2**53 - 1
_ASSET_HOSTS = {"objects.githubusercontent.com", "release-assets.githubusercontent.com"}


def _canonical(raw, fields):
    try:
        document = json.loads(raw.decode("utf-8"))
        if (type(document) is not dict or set(document) != fields
                or raw != _encode(document)):
            raise ValueError
    except (ValueError, RecursionError) as error:
        raise ValueError("Release metadata is malformed or noncanonical") from error
    return document


def _encode(document):
    return json.dumps(document, ensure_ascii=False, sort_keys=True,
                      separators=(",", ":"), allow_nan=False).encode("utf-8")


def _base64(value, maximum):
    if not isinstance(value, str) or not 0 < len(value) <= maximum:
        raise ValueError("Invalid signed release encoding")
    decoded = base64.b64decode(value, validate=True)
    if base64.b64encode(decoded).decode("ascii") != value:
        raise ValueError("Invalid signed release encoding")
    return decoded


def _verify_signature(openssl, key, signature, message):
    if not Path(openssl).is_absolute():
        raise ValueError("Release verification requires bundled OpenSSL")
    with tempfile.TemporaryDirectory(prefix="zag-release-verify-") as directory:
        base = Path(directory)
        public, signed, sig = (base / name for name in ("key.der", "payload.bin", "signature.bin"))
        public.write_bytes(_ED25519_PUBLIC_DER_PREFIX + key)
        signed.write_bytes(message)
        sig.write_bytes(signature)
        checked = subprocess.run(
            [openssl, "pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", public,
             "-rawin", "-in", signed, "-sigfile", sig],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10,
        )
    return checked.returncode == 0


def _timestamp(value):
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z", value):
        raise ValueError("Invalid release timestamp")
    return dt.datetime.fromisoformat(value[:-1] + "+00:00")


def _release_path(url):
    from releases import RELEASE_PATH

    if not url.isascii() or any(ord(c) < 33 or ord(c) == 127 for c in url):
        return None
    try:
        parts = urlsplit(url)
        if (parts.scheme != "https" or parts.netloc != "github.com"
                or "?" in url or "#" in url or not re.fullmatch(RELEASE_PATH, parts.path)):
            return None
        tag, filename = parts.path.rsplit("/", 2)[-2:]
        return None if tag in (".", "..") else (tag, filename)
    except ValueError:
        return None


def _accept_payload(raw, channel, now):
    payload = _canonical(raw, _PAYLOAD_FIELDS)
    if (type(payload["schema"]) is not int or payload["schema"] != 2
            or type(payload["sequence"]) is not int or not 0 < payload["sequence"] <= _MAX_SEQUENCE
            or any(not isinstance(payload[field], str) or not payload[field]
                   for field in _PAYLOAD_FIELDS - {"schema", "sequence"})
            or payload["appId"] != "app.zagstore.ios" or payload["channel"] != channel
            or not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", payload["version"])
            or not re.fullmatch(r"[0-9]+", payload["build"])
            or not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", payload["minimumIOSVersion"])
            or not re.fullmatch(r"[0-9a-f]{64}", payload["sha256"])
            or _release_path(payload["ipaURL"]) is None):
        raise ValueError("Signed release metadata does not match this app or channel")
    published, expires = (_timestamp(payload[field]) for field in ("publishedAt", "expiresAt"))
    if not dt.timedelta(0) < expires - published <= dt.timedelta(days=7):
        raise ValueError("Invalid release lifetime")
    if now < published:
        raise ValueError("Signed release information is not valid yet")
    if now >= expires:
        raise ValueError("Published update information has expired")
    return payload


def verify_envelope(raw, openssl, channel, *, now=None, trusted_keys=None):
    if channel not in _CHANNELS or not raw.isascii() or len(raw) > _MAX_ENVELOPE:
        raise ValueError("Invalid signed release envelope")
    envelope = _canonical(raw, _ENVELOPE_FIELDS)
    if type(envelope["schema"]) is not int or envelope["schema"] != 2:
        raise ValueError("Invalid signed release schema")
    keys = _TRUSTED if trusted_keys is None else trusted_keys
    key_id = envelope["keyId"]
    key = keys.get(key_id) if isinstance(key_id, str) else None
    if key is None or len(key) != 32:
        raise ValueError("The signed release uses an untrusted signing key")
    payload = _base64(envelope["payload"], 192 * 1024)
    sig = _base64(envelope["signature"], 128)
    if len(sig) != 64 or not _verify_signature(openssl, key, sig, _DOMAIN + payload):
        raise ValueError("The update information's signature is invalid")
    return _accept_payload(payload, channel, now or dt.datetime.now(dt.timezone.utc)), payload


@contextmanager
def _history_lock(directory):
    import msvcrt

    directory.mkdir(parents=True, exist_ok=True)
    with (directory / "release-history.lock").open("a+b") as stream:
        stream.seek(0)
        msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1)
        yield


def _record_accepted(store, channel, sequence, payload):
    record_key = hashlib.sha256(("official-ios-release-v2/" + channel).encode("ascii")).hexdigest()
    raw = store.read(record_key)
    digest = hashlib.sha256(payload).hexdigest()
    if raw is not None:
        record = _canonical(raw, {"sequence", "payloadSHA256"})
        if (type(record["sequence"]) is not int or not 0 < record["sequence"] <= _MAX_SEQUENCE
                or not isinstance(record["payloadSHA256"], str)
                or not re.fullmatch(r"[0-9a-f]{64}", record["payloadSHA256"])):
            raise ValueError("Saved official release history is unreadable")
        if sequence < record["sequence"]:
            raise ValueError("Signed release metadata would roll back the accepted sequence")
        if sequence == record["sequence"]:
            if digest != record["payloadSHA256"]:
                raise ValueError("Signed release metadata conflicts with the accepted sequence")
            return
    store.write(record_key, _encode({"sequence": sequence, "payloadSHA256": digest}))


def _allow_asset(url, release_path):
    if not url.isascii() or any(ord(c) < 33 or ord(c) == 127 for c in url):
        return False
    try:
        parts = urlsplit(url)
    except ValueError:
        return False
    if parts.scheme != "https" or "#" in url:
        return False
    if parts.netloc in _ASSET_HOSTS:
        return bool(parts.path.startswith("/"))
    return release_path is not None and _release_path(url) == release_path


def _retry_delay(header, now=None):
    # None means the server did not specify a delay; invalid or excessive
    # values stop automatic recovery rather than retrying too early.
    if header is None:
        return 2
    if not isinstance(header, str) or len(header) > 128:
        return None
    if re.fullmatch(r"[0-9]{1,6}", header):
        delay = int(header)
    else:
        try:
            date = parsedate_to_datetime(header)
            if date.tzinfo is None:
                return None
            delay = math.ceil((date - (now or dt.datetime.now(dt.timezone.utc))).total_seconds())
        except (ValueError, TypeError, OverflowError):
            return None
    return max(2, delay) if delay <= 30 else None


def _transfer_once(url, output, limit, timeout, release_path=None):
    stage = "download" if release_path is not None else "discovery"
    deadline = time.monotonic() + timeout
    for _ in range(6):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise ReleaseFailure(stage, "timeout")
        parts = urlsplit(url)
        connection = http.client.HTTPSConnection(parts.netloc, timeout=min(remaining, 25))
        try:
            target = parts.path + ("?" + parts.query if parts.query else "")
            connection.request("GET", target, headers={"User-Agent": "Zag Loader/1.2.1"})
            with connection.getresponse() as response:
                if response.status in (301, 302, 303, 307, 308) and release_path is not None:
                    location = response.getheader("Location")
                    if not location or not location.isascii() or any(c.isspace() for c in location):
                        raise ReleaseFailure(stage, "redirect")
                    url = urljoin(url, location)
                    if not _allow_asset(url, release_path):
                        raise ReleaseFailure(stage, "redirect")
                    continue
                if response.status != 200:
                    failure = ReleaseFailure(stage, {401: "denied", 403: "denied", 404: "missing", 429: "rate"}.get(response.status, "server" if 500 <= response.status <= 599 else "response"), response.status)
                    failure.retry_delay = _retry_delay(response.getheader("Retry-After"))
                    raise failure
                length = response.getheader("Content-Length")
                if length is not None and (not re.fullmatch(r"[0-9]{1,12}", length) or int(length) > limit):
                    raise ReleaseFailure(stage, "size")
                received = 0
                while time.monotonic() < deadline:
                    chunk = response.read1(min(limit - received + 1, 256 * 1024))
                    if not chunk:
                        if not received or (length is not None and received != int(length)):
                            raise ReleaseFailure(stage, "connection")
                        return
                    received += len(chunk)
                    if received > limit:
                        raise ReleaseFailure(stage, "size")
                    try:
                        output.write(chunk)
                    except OSError as error:
                        raise ReleaseFailure(stage, "filesystem") from error
                raise ReleaseFailure(stage, "timeout")
        finally:
            connection.close()
    raise ReleaseFailure(stage, "redirect")


def _transfer(url, output, limit, timeout, release_path=None, *, retry=False):
    stage = "download" if release_path is not None else "discovery"
    for attempt in range(2 if retry else 1):
        try:
            _transfer_once(url, output, limit, timeout, release_path)
            return
        except (ReleaseFailure, OSError, http.client.HTTPException) as error:
            if isinstance(error, ReleaseFailure):
                failure = error
            elif isinstance(error, ssl.SSLError):
                failure = ReleaseFailure(stage, "tls")
            elif isinstance(error, socket.gaierror):
                failure = ReleaseFailure(stage, "dns")
            elif isinstance(error, TimeoutError):
                failure = ReleaseFailure(stage, "timeout")
            elif isinstance(error, (ConnectionError, http.client.IncompleteRead, http.client.RemoteDisconnected)):
                failure = ReleaseFailure(stage, "connection")
            else:
                failure = ReleaseFailure(stage, "unknown")
            delay = getattr(failure, "retry_delay", 2)
            if not retry or attempt or not failure.retryable or delay is None:
                raise failure from None
            output.seek(0)
            output.truncate()
            time.sleep(delay)


_EDITIONS = {"-vpn", "-containers", "-containers-vpn"}


def companion_matches(companion, primary, edition):
    """Another configuration of exactly this release (same rule as Zag Store)."""
    shared = ("schema", "appId", "channel", "sequence", "version", "build", "minimumIOSVersion",
              "releaseNotes", "publishedAt", "expiresAt")
    return (edition in _EDITIONS and primary["ipaURL"].endswith(".ipa")
            and all(companion.get(k) == primary.get(k) for k in shared)
            and companion.get("ipaURL") == primary["ipaURL"][:-4] + edition + ".ipa"
            and companion.get("sha256") != primary["sha256"])


def discover(openssl, channel, expected_tag, edition=""):
    from io import BytesIO

    if channel not in _CHANNELS:
        raise ValueError("Unsupported release channel")
    if edition and edition not in _EDITIONS:
        raise ValueError("Unsupported configuration")
    base = "https://raw.githubusercontent.com/zagstore/zag-store-releases/main/releases/v2/"
    destination = BytesIO()
    _transfer(f"{base}{channel}.json", destination, _MAX_ENVELOPE, 35, retry=True)
    payload, raw = verify_envelope(destination.getvalue(), openssl, channel)
    primary_raw = raw
    if edition:
        primary = payload
        destination = BytesIO()
        _transfer(f"{base}{channel}{edition}.json", destination, _MAX_ENVELOPE, 35, retry=True)
        payload, raw = verify_envelope(destination.getvalue(), openssl, channel)
        if not companion_matches(payload, primary, edition):
            raise ValueError("The configuration's release information doesn't belong to this release")
    tag, _ = _release_path(payload["ipaURL"])
    if expected_tag is not None and tag != expected_tag:
        raise ValueError(f"Signed channel authorizes {tag}, expected {expected_tag}")
    store = WindowsCredentials()
    with _history_lock(store.directory):
        if edition:
            _record_accepted(store, channel, payload["sequence"], primary_raw)
        # Same sequence as the primary: the companion has its own record.
        _record_accepted(store, channel + edition, payload["sequence"], raw)
    return {
        "edition": edition,
        "version": payload["version"],
        "build": payload["build"],
        "minimum_os": payload["minimumIOSVersion"],
        "url": payload["ipaURL"],
        "sha256": payload["sha256"],
        "expires": payload["expiresAt"],
        "sequence": str(payload["sequence"]),
    }


def _proxy_transfer(url, output, release_path):
    # urllib honors system proxy settings that the direct HTTPSConnection
    # transport does not. Redirects are checked before issuing each request.
    import urllib.request as request
    import urllib.error as errors

    class NoRedirect(request.HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None

    opener = request.build_opener(NoRedirect())
    deadline = time.monotonic() + 600
    for _ in range(6):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise ReleaseFailure("download", "timeout")
        try:
            response = opener.open(request.Request(url, headers={"User-Agent": "Zag Loader/1.2.4"}), timeout=min(25, remaining))
        except errors.HTTPError as error:
            response = error
        except errors.URLError as error:
            reason = error.reason
            category = "tls" if isinstance(reason, ssl.SSLError) else "dns" if isinstance(reason, socket.gaierror) else "timeout" if isinstance(reason, TimeoutError) else "connection"
            raise ReleaseFailure("download", category) from None
        with response:
            status = response.code
            if status in (301, 302, 303, 307, 308):
                location = response.headers.get("Location")
                if not location or not location.isascii() or any(c.isspace() for c in location):
                    raise ReleaseFailure("download", "redirect")
                url = urljoin(url, location)
                if not _allow_asset(url, release_path):
                    raise ReleaseFailure("download", "redirect")
                continue
            if status != 200:
                raise ReleaseFailure("download", {401: "denied", 403: "denied", 404: "missing", 429: "rate"}.get(status, "server" if 500 <= status <= 599 else "response"), status)
            length = response.headers.get("Content-Length")
            if length is not None and (not re.fullmatch(r"[0-9]{1,12}", length) or int(length) > _MAX_ASSET):
                raise ReleaseFailure("download", "size")
            received = 0
            while time.monotonic() < deadline:
                try:
                    chunk = response.read1(min(_MAX_ASSET - received + 1, 256 * 1024))
                except (OSError, http.client.HTTPException) as error:
                    category = "tls" if isinstance(error, ssl.SSLError) else "timeout" if isinstance(error, TimeoutError) else "connection"
                    raise ReleaseFailure("download", category) from None
                if not chunk:
                    if not received or (length is not None and received != int(length)):
                        raise ReleaseFailure("download", "connection")
                    return
                received += len(chunk)
                if received > _MAX_ASSET:
                    raise ReleaseFailure("download", "size")
                try:
                    output.write(chunk)
                except OSError:
                    raise ReleaseFailure("download", "filesystem") from None
            raise ReleaseFailure("download", "timeout")
    raise ReleaseFailure("download", "redirect")


def acquire(url, path, *, retry=True):
    release_path = _release_path(url)
    if release_path is None or not _allow_asset(url, release_path):
        raise ValueError("Unexpected official release URL")
    with path.open("xb") as output:
        try:
            _transfer(url, output, _MAX_ASSET, 600, release_path, retry=retry)
        except ReleaseFailure as error:
            if not retry or error.category not in ("dns", "connection", "timeout"):
                raise
            output.seek(0)
            output.truncate()
            _proxy_transfer(url, output, release_path)


def display_caption(openssl, channel):
    release = discover(openssl, channel, None)
    version = release["version"]
    tag, _ = _release_path(release["url"])
    label = channel.capitalize()
    if tag == "v" + version:
        label = "Stable"
    else:
        for kind in ("beta", "nightly"):
            prefix = "v" + version + "-" + kind + "."
            if tag.startswith(prefix) and re.fullmatch(r"[0-9]+", tag[len(prefix):]):
                label = kind.capitalize() + " " + tag[len(prefix):]
                break
    return {"status": "verified", "caption": f"{version} {label} (Build {release['build']})", "expires": release["expires"]}


if __name__ == "__main__":
    import sys
    if len(sys.argv) != 4 or sys.argv[1] != "--caption":
        raise SystemExit("Expected --caption OPENSSL CHANNEL")
    try:
        result = display_caption(Path(sys.argv[2]), sys.argv[3])
    except (ValueError, OSError, subprocess.SubprocessError):
        result = {"status": "unavailable"}
    print(json.dumps(result))
