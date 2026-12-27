"""Download artifacts authorized by the app's production v2 verifier."""

import datetime as dt
import json
from pathlib import Path
import re
import subprocess
import sys
import time
import tempfile
from ui_protocol import ReleaseFailure
from urllib.parse import urlsplit
import zipfile

from desktop import require

MAX_IPA = 512 * 1024**2
RELEASE_PATH = r"/(?:zagorskey|zagstore)/zag-store-releases/releases/download/([A-Za-z0-9._-]+)/[A-Za-z0-9._-]+\.ipa"


def release_tag(value):
    url = urlsplit(value)
    require(url.scheme == "https" and url.netloc == "github.com" and not url.query and not url.fragment,
            "Unexpected official release URL")
    match = re.fullmatch(RELEASE_PATH, url.path)
    require(match, "Unexpected official release path")
    return match[1]


def check_fresh(release):
    expires = dt.datetime.fromisoformat(release["expires"].replace("Z", "+00:00"))
    require(dt.datetime.now(dt.timezone.utc) < expires, "Published update information has expired")


def native_failure(stage, message):
    prefix = "Official IPA download: " if stage == "download" else "Signed release discovery: "
    detail = message[len(prefix):] if isinstance(message, str) and message.startswith(prefix) else ""
    if detail in (
        "TLS verification failed.",
        "TLS verification failed. Check the Mac's date, macOS trust settings, or an intercepting proxy.",
    ):
        return ReleaseFailure(stage, "tls")
    for category, text in ReleaseFailure.GUIDANCE.items():
        if detail == text:
            return ReleaseFailure(stage, category)
    if detail == "The server could not be reached. Check connectivity and firewall settings.":
        return ReleaseFailure(stage, "connection")
    match = re.fullmatch(r"The server is temporarily unavailable \(HTTP (5[0-9]{2})\). Try again later.", detail)
    if match:
        return ReleaseFailure(stage, "server", int(match[1]))
    match = re.fullmatch(r"The server denied access \(HTTP (401|403)\). Check whether the release is public or the network is blocking it.", detail)
    if match:
        return ReleaseFailure(stage, "denied", int(match[1]))
    match = re.fullmatch(r"The network request failed \(transport code (-?[0-9]{1,6})\).", detail)
    if match:
        return ReleaseFailure(stage, "unknown", int(match[1]))
    return ReleaseFailure(stage, "verification" if stage == "discovery" else "unknown")


def run_helper(args, timeout, stage):
    kind = "download" if stage == "Official IPA download" else "discovery"
    try:
        result = subprocess.run(args, capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        raise ReleaseFailure(kind, "timeout") from error
    if result.returncode:
        message = None
        retry_after = None
        if result.returncode == 1 and len(result.stderr) <= 1024:
            try:
                diagnostic = json.loads(result.stderr)
                message = diagnostic.get("message")
                retry_after = diagnostic.get("retryAfter")
            except (ValueError, AttributeError):
                pass
        failure = native_failure(kind, message)
        if failure.category == "server":
            from windows_release import _retry_delay
            # Old helpers and discovery do not expose HTTP retry headers.
            failure.retry_delay = None if retry_after is None else _retry_delay(retry_after or None)
        raise failure
    return result.stdout


# Configurations a Personal Team (Apple ID) profile can carry. Zag VPN needs
# Packet Tunnel, which Apple grants only to paid developer profiles.
EDITIONS = {"standard": "", "containers": "-containers"}
LIVEPROCESS = "PlugIns/LiveProcess.appex/"


def edition_suffix(name):
    require(name in EDITIONS, "Zag VPN editions need a signing certificate whose profile grants Packet Tunnel; "
            "Apple ID (Personal Team) profiles can't. Choose Standard or Containers.")
    return EDITIONS[name]


def check_layout(archive, relative, edition):
    """The downloaded configuration carries exactly its extensions."""
    prefix = str(relative).replace("\\", "/").rstrip("/") + "/PlugIns/"
    plugins = {n[len(prefix):].split("/", 1)[0] for n in archive.namelist() if n.startswith(prefix) and n != prefix}
    expected = {"LiveProcess.appex"} if edition == "-containers" else set()
    require(plugins == expected, "Official IPA does not contain the selected configuration")


def discover(repo, cache, expected_tag=None, channel="beta", edition=""):
    require(channel in ("stable", "beta", "nightly"), "Unsupported release channel")
    require(edition in EDITIONS.values(), "Unsupported configuration")
    if sys.platform == "win32":
        import windows_release
        return windows_release.discover(cache.openssl_tool(), channel, expected_tag, edition), None
    sources = [Path(__file__).with_name(name) for name in ("DesktopRelease.swift", "DesktopNetwork.swift")]
    sources += [repo / "Feather/Utilities" / f"ZagUpdate{name}.swift"
                for name in ("MetadataV2", "TrustStore", "RollbackStore", "VerifiedPipeline", "V2Discovery")]
    helper = cache.build_swift("release", sources)
    command = [helper] + ([] if channel == "beta" else ["channel", channel]) + (["edition", edition] if edition else [])
    try:
        raw = run_helper(command, 40, "Signed release discovery")
    except ReleaseFailure as error:
        if not error.retryable or getattr(error, "retry_delay", 2) is None:
            raise
        time.sleep(getattr(error, "retry_delay", 2))
        raw = run_helper(command, 40, "Signed release discovery")
    release = json.loads(raw)
    require(release.get("edition", "") == edition, "Signed release is for another configuration")
    if edition:
        require(release["url"].endswith(edition + ".ipa"), "Unexpected configuration asset")
    tag = release_tag(release["url"])
    require(expected_tag is None or tag == expected_tag, f"Signed channel authorizes {tag}, expected {expected_tag}")
    check_fresh(release)
    return release, helper


def acquire(artifact, release, helper, path):
    check_fresh(release)
    release_tag(release["url"])
    # Own the destination exclusively. Each transfer uses a fresh private file.
    with path.open("xb"):
        pass
    try:
        with tempfile.TemporaryDirectory(prefix="zag-release-", dir=path.parent) as directory:
            candidate = Path(directory) / "download.ipa"
            if sys.platform == "win32":
                import windows_release
                windows_release.acquire(release["url"], candidate)
            else:
                candidate.touch(exist_ok=False)
                try:
                    run_helper([helper, "asset", release["url"], candidate], 615, "Official IPA download")
                except ReleaseFailure as error:
                    if not error.retryable or getattr(error, "retry_delay", 2) is None:
                        raise
                    # Restart from the original authorized URL, never a cached CDN URL.
                    candidate.unlink()
                    check_fresh(release)
                    time.sleep(getattr(error, "retry_delay", 2))
                    candidate.touch(exist_ok=False)
                    try:
                        run_helper([helper, "asset", release["url"], candidate], 615, "Official IPA download")
                    except ReleaseFailure as second:
                        # Only transport failures justify switching TLS implementations.
                        # Do not switch on HTTP refusals, rate limits or security errors.
                        if second.category not in ("dns", "connection", "timeout"):
                            raise
                        candidate.unlink()
                        check_fresh(release)
                        import windows_release
                        windows_release.acquire(release["url"], candidate, retry=False)
            check_fresh(release)
            candidate.replace(path)
    except BaseException:
        path.unlink(missing_ok=True)
        raise
    try:
        require(0 < path.stat().st_size <= MAX_IPA and artifact.sha(path) == release["sha256"],
                "Official IPA digest differs from the signed manifest")
        with zipfile.ZipFile(path) as archive:
            relative, info = artifact.main_bundle(archive)
            require(info.get("CFBundleIdentifier") == artifact.ORIGINAL
                    and info.get("CFBundleShortVersionString") == release["version"]
                    and info.get("CFBundleVersion") == release["build"]
                    and info.get("MinimumOSVersion") == release["minimum_os"]
                    and str(relative / "embedded.mobileprovision") not in archive.namelist(),
                    "Official IPA identity does not match the signed manifest")
            check_layout(archive, relative, release.get("edition", ""))
        check_fresh(release)
    except BaseException:
        path.unlink(missing_ok=True)
        raise
    return release


def verify_local_release(release, candidate, artifact, version, build, edition):
    """Authorize a private snapshot against the signed current release, never its filename."""
    check_fresh(release)
    require(release.get("version") == version and release.get("build") == build
            and release.get("edition", "") == edition,
            "Local candidate bundle identifier, version or build does not match")
    require(artifact.sha(candidate) == release["sha256"], "Local candidate SHA-256 does not match")
    with zipfile.ZipFile(candidate) as archive:
        relative, info = artifact.main_bundle(archive)
        require(info.get("MinimumOSVersion") == release["minimum_os"],
                "Local candidate bundle identifier, version or build does not match")
        check_layout(archive, relative, edition)
    return release
