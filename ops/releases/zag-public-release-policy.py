#!/usr/bin/env python3
"""Public release numbering and consistency gate for Zag Store.

Run before anything is published (GitHub release, signed manifest, website,
official source). It never contacts the network and never signs anything.
Signature verification stays with zag-release-unified.py; this gate checks
the release policy and that every public record names the same artifact.

Policy:
  - Public builds are numbered sequentially across releases: Beta N is
    build N, and 1.0.1, the first stable release, is build 10 (owner
    decision, 9 December 2026). Pass --beta N or --stable --build N.
  - A stable release may also be named by the beta channel's signed
    manifest, so beta subscribers receive it; the payload's channel is
    then "beta" while the IPA's ZagReleaseChannel is "stable".
  - Internal candidates (for example 900xx) are never public build numbers.
    Candidate identity belongs in filenames, Git revisions and provenance.
  - Each new release must be strictly newer than the last public release
    under the same comparison installed apps use, so the in-app updater
    offers it. A regression needs an explicit exception record.
  - Signed manifest sequences strictly increase. A renewal (same version,
    build and SHA-256 with a higher sequence) is allowed; replacing the
    binary behind a published version/build needs an exception record.

Usage:
  python3 ops/releases/zag-public-release-policy.py \
      --beta 10 --ipa ZagStore-1.0.1-beta.10.ipa --payload payload.json \
      --previous-payload previous-payload.json \
      [--website current.json] [--source source.json] [--github-release release.json] \
      [--exceptions ops/releases/zag-release-exceptions.json]

  python3 ops/releases/zag-public-release-policy.py \
      --stable --build 10 --ipa ZagStore-1.0.1.ipa --payload beta-or-stable-payload.json ...

  --payload and --previous-payload accept either a decoded payload or a
  signed envelope (whose payload is decoded, not verified, here).

Exit status 0 means every check passed; 1 means at least one failed.
"""

import argparse
import base64
import hashlib
import json
import pathlib
import plistlib
import re
import sys
import zipfile

APP_ID = "app.zagstore.ios"
# Any public build at or above this is an internal candidate number.
INTERNAL_BUILD_FLOOR = 1000
ASSET_PREFIX = "https://github.com/zagorskey/zag-store-releases/releases/download/"
DEFAULT_EXCEPTIONS = pathlib.Path(__file__).with_name("zag-release-exceptions.json")

# Public Beta history as published. Used to report which installed releases
# the in-app updater will offer the candidate to.
PUBLISHED_BETAS = [
    ("Beta 5", "1.0.0", "5"),
    ("Beta 6", "1.0.0", "6"),
    ("Beta 7", "1.0.0", "7"),
    ("Beta 8", "1.0.0", "8"),
    ("Beta 9", "1.0.0", "90010"),
]


class PolicyError(Exception):
    pass


def numeric_compare(lhs, rhs):
    """Foundation's String.compare(_:options: .numeric) for the ASCII
    version and build strings Zag Store uses: runs of digits compare by
    value, everything else character by character."""
    tokens = re.compile(r"\d+|\D")
    a, b = tokens.findall(lhs), tokens.findall(rhs)
    for x, y in zip(a, b):
        if x.isdigit() and y.isdigit():
            if int(x) != int(y):
                return -1 if int(x) < int(y) else 1
        elif x != y:
            return -1 if x < y else 1
    return (len(a) > len(b)) - (len(a) < len(b))


def client_offers(installed_version, installed_build, version, build):
    """The installed app's rule (ZagSelfUpdateCoordinator and
    ZagPostUpdateMessage.isReleaseAdvance, identical in Beta 9 and Beta 10):
    a newer marketing version, or the same one with a higher build."""
    order = numeric_compare(installed_version, version)
    return order < 0 or (order == 0 and numeric_compare(installed_build, build) < 0)


def decode_payload(document):
    if isinstance(document, dict) and set(document) == {"schema", "keyId", "payload", "signature"}:
        raw = base64.b64decode(document["payload"], validate=True)
        return json.loads(raw)
    return document


def load_json(path):
    return json.loads(pathlib.Path(path).read_bytes())


def read_ipa(path):
    data = pathlib.Path(path).read_bytes()
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        plists = [n for n in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
        if len(plists) != 1:
            raise PolicyError("IPA must contain exactly one application Info.plist")
        info = plistlib.loads(archive.read(plists[0]))
    return info, hashlib.sha256(data).hexdigest(), pathlib.Path(path).name


def load_exceptions(path):
    if path is None or not pathlib.Path(path).exists():
        return []
    document = load_json(path)
    entries = document.get("exceptions", [])
    required = {"id", "kind", "channel", "beta", "version", "build", "sha256",
                "approvedBy", "approvedOn", "reason", "documentation"}
    for entry in entries:
        missing = required - set(entry)
        if missing:
            raise PolicyError(f"Exception {entry.get('id', '?')} is missing {sorted(missing)}")
    return entries


def find_exception(exceptions, kind, beta, version, build, sha256, release="beta"):
    for entry in exceptions:
        if (entry["kind"] == kind and entry["channel"] == release and entry["beta"] == beta
                and entry["version"] == version and entry["build"] == build
                and entry["sha256"] == sha256):
            return entry
    return None


def evaluate(beta, info, ipa_sha, ipa_name, payload, previous=None, website=None, source=None,
             github_release=None, exceptions=(), release="beta"):
    """Return (failures, warnings, notes). Pure; used by the tests.

    `release` is "beta" (beta = the beta number) or "stable" (beta = the
    sequential public build number of the stable release)."""
    failures, warnings, notes = [], [], []
    if release not in ("beta", "stable"):
        return [f"Unsupported release kind {release!r}"], warnings, notes
    stable = release == "stable"
    label = "the stable release" if stable else f"Beta {beta}"

    def require(condition, message):
        if not condition:
            failures.append(message)

    version = str(info.get("CFBundleShortVersionString", ""))
    build = str(info.get("CFBundleVersion", ""))
    # Public builds continue sequentially across marketing versions.
    # The prerelease number starts again for the new version.
    approved_builds = {("1.1.0", 1): "11", ("1.1.0", 2): "15", ("1.1.0", 3): "16", ("1.1.0", 4): "17"}
    expected_build = str(beta) if stable else approved_builds.get(
        (version, beta), str(beta))

    # 1. The IPA itself.
    require(info.get("CFBundleIdentifier") == APP_ID, "IPA bundle identifier is not app.zagstore.ios")
    require(re.fullmatch(r"\d+\.\d+\.\d+", version) is not None, f"IPA marketing version {version!r} is not N.N.N")
    require(re.fullmatch(r"[1-9]\d*", build) is not None, f"IPA build {build!r} is not a plain decimal number")
    require(info.get("ZagReleaseChannel") == release, f"IPA ZagReleaseChannel is not {release}")
    build_exception = find_exception(exceptions, "build-number", beta, version, build, ipa_sha, release)
    if build.isdigit() and int(build) >= INTERNAL_BUILD_FLOOR and not build_exception:
        failures.append(f"IPA build {build} is an internal candidate number; {label} must be build {expected_build}")
    elif build != expected_build and not build_exception:
        failures.append(f"IPA build {build} does not match {label}; the public build must be {expected_build}")
    if build_exception:
        warnings.append(f"Build number exception {build_exception['id']} applied ({build_exception['reason']})")

    # 2. The signed manifest payload describes exactly this IPA.
    tag = f"v{version}" if stable else f"v{version}-beta.{beta}"
    asset = f"ZagStore-{version}.ipa" if stable else f"ZagStore-{version}-beta.{beta}.ipa"
    require(payload.get("appId") == APP_ID, "Manifest appId mismatch")
    # Beta subscribers receive stable releases through the beta manifest;
    # a beta build is never offered on the stable channel.
    allowed_channels = ("stable", "beta") if stable else ("beta",)
    require(payload.get("channel") in allowed_channels,
            f"Manifest channel must be one of {', '.join(allowed_channels)}")
    require(payload.get("version") == version, "Manifest version does not match the IPA")
    require(payload.get("build") == build, "Manifest build does not match the IPA")
    require(payload.get("sha256") == ipa_sha, "Manifest SHA-256 does not match the IPA")
    require(payload.get("minimumIOSVersion") == info.get("MinimumOSVersion"), "Manifest minimum iOS does not match the IPA")
    require(payload.get("ipaURL") == f"{ASSET_PREFIX}{tag}/{asset}",
            f"Manifest ipaURL must be {ASSET_PREFIX}{tag}/{asset}")
    require(ipa_name == asset, f"Public IPA must be named {asset}, not {ipa_name} (candidate names stay internal)")
    require(isinstance(payload.get("sequence"), int) and payload.get("sequence", 0) > 0, "Manifest sequence is invalid")
    notes_text = payload.get("releaseNotes", "")
    if stable:
        require(re.search(r"\bBeta\b", notes_text) is None, "Stable release notes must not call it a beta")
        require(version in notes_text, f"Release notes do not name {version}")
    else:
        require(f"Beta {beta}" in notes_text, f"Release notes do not name Beta {beta}")
    require("internal build" not in notes_text.lower(), "Release notes mention an internal build")

    # 3. Ordering against the previous public release.
    if previous is not None:
        prev_version, prev_build = previous.get("version", ""), previous.get("build", "")
        prev_sequence, prev_sha = previous.get("sequence", 0), previous.get("sha256", "")
        require(isinstance(payload.get("sequence"), int) and payload.get("sequence", 0) > prev_sequence,
                f"Manifest sequence {payload.get('sequence')} does not increase past {prev_sequence}")
        same_release = prev_version == version and prev_build == build
        if same_release and prev_sha == ipa_sha:
            notes.append("Renewal of the published release (same version, build and SHA-256)")
        elif same_release:
            replacement = find_exception(exceptions, "binary-replacement", beta, version, build, ipa_sha, release)
            if replacement:
                warnings.append(f"Binary replacement exception {replacement['id']} applied")
            else:
                failures.append(f"{version} ({build}) is already published with a different binary")
        elif not client_offers(prev_version, prev_build, version, build):
            regression = find_exception(exceptions, "ordering-regression", beta, version, build, ipa_sha, release)
            if regression:
                warnings.append(f"Ordering exception {regression['id']} applied: installed {prev_version} ({prev_build}) "
                                f"will NOT be offered {version} ({build}) in the app")
            else:
                failures.append(f"{version} ({build}) is not newer than the published {prev_version} ({prev_build}); "
                                "installed apps would not offer it")

    # 4. Every public record names the same release.
    if website is not None:
        require(str(website.get("version")) == version, "Website version mismatch")
        require(str(website.get("build")) == build, "Website build mismatch")
        if stable:
            require(website.get("beta") in (None, "", 0), "Website names a beta number for the stable release")
        else:
            require(str(website.get("beta")) == str(beta), "Website beta number mismatch")
        require(website.get("sha256") == ipa_sha, "Website SHA-256 mismatch")
        minimum = website.get("minimum_ios", website.get("minimumIOSVersion"))
        require(minimum == info.get("MinimumOSVersion"), "Website minimum iOS mismatch")
    if source is not None:
        apps = [a for a in source.get("apps", []) if a.get("bundleIdentifier") == APP_ID]
        require(len(apps) == 1, "Official source must list Zag Store exactly once")
        if apps:
            entry = (apps[0].get("versions") or [apps[0]])[0]
            require(str(entry.get("version")) == version, "Official source version mismatch")
            require(str(entry.get("buildVersion", entry.get("build"))) == build, "Official source build mismatch")
            url = entry.get("downloadURL", "")
            require(url.endswith("/" + asset), "Official source download URL does not name the public IPA")
            if entry.get("sha256"):
                require(entry["sha256"] == ipa_sha, "Official source SHA-256 mismatch")
    if github_release is not None:
        require(github_release.get("tag_name") == tag, f"GitHub release tag must be {tag}")
        if stable:
            require("Beta" not in github_release.get("name", ""), "GitHub stable release name mentions a beta")
            require(github_release.get("prerelease") is False, "GitHub stable release must not be a prerelease")
        else:
            require(f"Beta {beta}" in github_release.get("name", ""), "GitHub release name does not name the beta")
            require(github_release.get("prerelease") is True, "GitHub beta release must be a prerelease")
        assets = [a for a in github_release.get("assets", []) if a.get("name") == asset]
        require(len(assets) == 1, f"GitHub release must carry exactly one {asset}")
        if assets and assets[0].get("digest"):
            require(assets[0]["digest"] == f"sha256:{ipa_sha}", "GitHub asset digest mismatch")

    # 5. Who the in-app updater will offer it to.
    for label, installed_version, installed_build in PUBLISHED_BETAS:
        offered = client_offers(installed_version, installed_build, version, build)
        notes.append(f"{label} {installed_version} ({installed_build}) -> {version} ({build}): "
                     f"{'offered in the app' if offered else 'NOT offered in the app'}")
    return failures, warnings, notes


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    kind = parser.add_mutually_exclusive_group(required=True)
    kind.add_argument("--beta", type=int, help="beta number (its public build number)")
    kind.add_argument("--stable", action="store_true", help="stable release; give its public build with --build")
    parser.add_argument("--build", type=int, help="public build number of a stable release")
    parser.add_argument("--ipa", required=True)
    parser.add_argument("--payload", required=True)
    parser.add_argument("--previous-payload")
    parser.add_argument("--website")
    parser.add_argument("--source")
    parser.add_argument("--github-release")
    parser.add_argument("--exceptions", default=str(DEFAULT_EXCEPTIONS))
    args = parser.parse_args(argv)
    if args.stable and args.build is None:
        parser.error("--stable needs --build")
    number, release = (args.build, "stable") if args.stable else (args.beta, "beta")
    try:
        info, sha, name = read_ipa(args.ipa)
        failures, warnings, notes = evaluate(
            number, info, sha, name,
            decode_payload(load_json(args.payload)),
            previous=decode_payload(load_json(args.previous_payload)) if args.previous_payload else None,
            website=load_json(args.website) if args.website else None,
            source=load_json(args.source) if args.source else None,
            github_release=load_json(args.github_release) if args.github_release else None,
            exceptions=load_exceptions(args.exceptions),
            release=release,
        )
    except (PolicyError, OSError, ValueError, zipfile.BadZipFile) as error:
        print(f"FAIL: {error}")
        return 1
    for line in notes:
        print(f"NOTE: {line}")
    for line in warnings:
        print(f"WARN: {line}")
    for line in failures:
        print(f"FAIL: {line}")
    print("FAIL: public release policy" if failures else "PASS: public release policy")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
