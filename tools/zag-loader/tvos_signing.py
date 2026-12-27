#!/usr/bin/env python3
"""tvOS test-app validation, Personal Team provisioning and signing.

Development only. The source must be a genuine tvOS app (iOS-only apps are
refused before any Apple account work), provisioning reuses the account's
native anisette, saved Apple ID session and existing development certificate
(never replacing or revoking one), and the signed IPA is validated again
against the exact Apple TV UDID and tvOS version. Nothing is installed here:
the native tvOS transport (`zag-tvos install`, a gated development build)
validates the signed IPA independently before installing it.
"""

import argparse
import datetime as dt
import hashlib
import json
import os
import plistlib
import re
import struct
import sys
import tempfile
import zipfile
from pathlib import Path

import desktop
from desktop import require
from ui_protocol import AppleFailure, APPLE_GUIDANCE, NETWORK_GUIDANCE

ROOT = Path(__file__).resolve().parents[2]
PREFIX = "app.zagstore.tvos"
PLATFORM_TVOS = 3
LC_REQ_DYLD = 0x80000000
LC_CODE_SIGNATURE = 0x1D
LC_VERSION_MIN_TVOS = 0x2F
LC_BUILD_VERSION = 0x32
CPU_ARM64 = 0x0100000C
MAX_INFO = 1024 * 1024
MAX_BINARY = 256 * 1024 * 1024
SUFFIX = re.compile(r"(?:\.[A-Za-z0-9-]+){0,4}")
UDID = re.compile(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40}")
BUNDLE = re.compile(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+")

_artifact = None


def artifact():
    """The shared artifact validator (profile, grants, safe extraction)."""
    global _artifact
    if _artifact is None:
        import importlib.util
        spec = importlib.util.spec_from_file_location("artifact_validation", ROOT / "scripts/zag-personal-ota.py")
        _artifact = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(_artifact)
    return _artifact


def version(text):
    require(isinstance(text, str) and re.fullmatch(r"[0-9]{1,4}(?:\.[0-9]{1,4}){0,2}", text), "Invalid OS version")
    parts = [int(p) for p in text.split(".")]
    return tuple(parts + [0] * (3 - len(parts)))


def _encoded_version(value):
    return f"{value >> 16}.{(value >> 8) & 0xFF}.{value & 0xFF}"


def macho_slices(data):
    """Per-architecture platform, minimum OS and signature of a Mach-O file."""
    magic = data[:4]
    if magic == bytes.fromhex("cffaedfe"):
        return [_thin(data)]
    fat = {bytes.fromhex("cafebabe"): False, bytes.fromhex("cafebabf"): True}
    require(magic in fat and len(data) >= 8, "Not a 64-bit Mach-O executable")
    wide = fat[magic]
    count, = struct.unpack(">I", data[4:8])
    require(1 <= count <= 16, "Invalid universal binary")
    layout = ">IIQQII" if wide else ">IIIII"
    width = struct.calcsize(layout)
    require(len(data) >= 8 + count * width, "Truncated universal binary")
    slices = []
    for i in range(count):
        _, _, offset, size, *_ = struct.unpack_from(layout, data, 8 + i * width)
        require(offset >= 8 + count * width and size >= 32 and offset + size <= len(data), "Invalid universal slice")
        slices.append(_thin(data[offset:offset + size]))
    return slices


def _thin(data):
    require(len(data) >= 32 and data[:4] == bytes.fromhex("cffaedfe"), "Not a 64-bit little-endian Mach-O slice")
    _, cpu, _, _, ncmds, sizeofcmds, _, _ = struct.unpack_from("<IiiIIIII", data, 0)
    require(ncmds <= 4096 and 32 + sizeofcmds <= len(data), "Invalid Mach-O load commands")
    platforms, minimum, signed, offset = set(), None, False, 32
    for _ in range(ncmds):
        require(offset + 8 <= 32 + sizeofcmds, "Truncated Mach-O load command")
        cmd, size = struct.unpack_from("<II", data, offset)
        require(size >= 8 and offset + size <= 32 + sizeofcmds, "Invalid Mach-O load command size")
        cmd &= ~LC_REQ_DYLD
        if cmd == LC_BUILD_VERSION:
            require(size >= 24, "Invalid build version command")
            platform, minos = struct.unpack_from("<II", data, offset + 8)
            platforms.add(platform)
            minimum = _encoded_version(minos)
        elif cmd == LC_VERSION_MIN_TVOS:
            platforms.add(PLATFORM_TVOS)
            minimum = _encoded_version(struct.unpack_from("<I", data, offset + 8)[0])
        elif cmd in (0x24, 0x25, 0x30):  # LC_VERSION_MIN_MACOSX / IPHONEOS / WATCHOS
            platforms.add({0x24: 1, 0x25: 2, 0x30: 4}[cmd])
        elif cmd == LC_CODE_SIGNATURE:
            signed = True
        offset += size
    return {"cpu": cpu & 0xFFFFFFFF, "platforms": platforms, "minimum": minimum, "signed": signed}


def check_tvos_bundle(app, *, device_os=None, signed=False, allow_extensions=False):
    """Validates an extracted tvOS app bundle. Refuses iOS-only apps."""
    info_path = app / "Info.plist"
    require(info_path.is_file() and not info_path.is_symlink() and info_path.stat().st_size <= MAX_INFO, "Missing app Info.plist")
    info = plistlib.loads(info_path.read_bytes())
    platforms = info.get("CFBundleSupportedPlatforms")
    require(isinstance(platforms, list), "The app does not declare its supported platforms")
    require("AppleTVOS" in platforms, "This is not a tvOS app; iOS-only apps cannot be installed on Apple TV")
    require(platforms == ["AppleTVOS"], "The app declares platforms other than tvOS")
    require(info.get("UIDeviceFamily") == [3], "The app is not built for the Apple TV device family")
    require(info.get("DTPlatformName") == "appletvos", "The app was not built with the tvOS device SDK")
    bundle = info.get("CFBundleIdentifier")
    require(isinstance(bundle, str) and len(bundle) <= 155 and BUNDLE.fullmatch(bundle), "Invalid bundle identifier")
    minimum = info.get("MinimumOSVersion")
    version(minimum)
    if device_os is not None:
        require(version(minimum) <= version(device_os), f"The app needs tvOS {minimum}; the Apple TV runs {device_os}")
    executable = info.get("CFBundleExecutable")
    require(isinstance(executable, str) and re.fullmatch(r"[A-Za-z0-9._-]{1,64}", executable), "Invalid executable name")
    for path in sorted(app.rglob("*")):
        require(not path.is_symlink(), "Symbolic links are not supported in tvOS test apps")
        if path.is_dir():
            if path.suffix in (".app", ".appex", ".xpc"):
                relative = path.relative_to(app)
                require(allow_extensions and path.suffix == ".appex"
                        and len(relative.parts) == 2 and relative.parts[0] == "PlugIns",
                        "Unsupported nested tvOS application or extension layout")
    main = app / executable
    require(main.is_file() and 0 < main.stat().st_size <= MAX_BINARY, "Missing app executable")
    architectures = []
    for path in sorted(p for p in app.rglob("*") if p.is_file() and p.stat().st_size <= MAX_BINARY):
        with path.open("rb") as stream:
            head = stream.read(4)
        if head not in (bytes.fromhex("cffaedfe"), bytes.fromhex("cafebabe"), bytes.fromhex("cafebabf"),
                        bytes.fromhex("feedface"), bytes.fromhex("cefaedfe")):
            continue
        name = path.relative_to(app)
        slices = macho_slices(path.read_bytes())
        for item in slices:
            require(item["platforms"] == {PLATFORM_TVOS}, f"{name} is not built for tvOS devices")
            if signed:
                require(item["signed"], f"{name} is not signed")
        if path == main:
            arm64 = [item for item in slices if item["cpu"] == CPU_ARM64]
            require(arm64, "The executable has no arm64 slice for Apple TV")
            architectures = sorted({"arm64" if item["cpu"] == CPU_ARM64 else hex(item["cpu"]) for item in slices})
            if device_os is not None and arm64[0]["minimum"]:
                require(version(".".join(arm64[0]["minimum"].split(".")[:3])) <= version(device_os),
                        "The executable needs a newer tvOS than the Apple TV runs")
    require(architectures, "The app executable is not a valid tvOS Mach-O")
    if signed:
        require((app / "_CodeSignature/CodeResources").is_file(), "The app has no sealed resources")
        require((app / "embedded.mobileprovision").is_file(), "The app has no embedded profile")
    return {"bundle": bundle, "version": info.get("CFBundleShortVersionString"), "build": info.get("CFBundleVersion"),
            "minimum_os": minimum, "architectures": architectures}


def extract_ipa(ipa, scratch, *, expected_sha256=None):
    if sys.platform == "win32":
        from windows_files import open_regular_input
        source = open_regular_input(ipa)
    else:
        require(ipa.is_file() and not ipa.is_symlink(), "Invalid IPA")
        source = ipa.open("rb")
    with source:
        require(0 < os.fstat(source.fileno()).st_size <= 512 * 1024 * 1024, "Invalid IPA")
        if expected_sha256 is not None:
            require(hashlib.file_digest(source, "sha256").hexdigest() == expected_sha256,
                    "The selected IPA changed after import")
            source.seek(0)
        with zipfile.ZipFile(source) as archive:
            relative, _ = artifact().main_bundle(archive)
            artifact().extract(archive, scratch)
    return scratch / relative, relative


def profile_entitlements(profile, certificate, team, identifier, udid, now=None):
    """Entitlements for a tvOS Personal Team profile covering exactly this Apple TV."""
    marker = profile.get("LocalProvision")
    created = profile.get("CreationDate")
    expires = profile.get("ExpirationDate")

    def utc(value):
        if not isinstance(value, dt.datetime):
            return None
        if value.tzinfo is None:
            return value.replace(tzinfo=dt.timezone.utc)
        return value.astimezone(dt.timezone.utc)

    created = utc(created)
    expires = utc(expires)

    lifetime = (
        (expires - created).total_seconds()
        if created is not None and expires is not None
        else None
    )

    devices = profile.get("ProvisionedDevices")
    certificates = profile.get("DeveloperCertificates")
    grants = profile.get("Entitlements")
    grants = grants if isinstance(grants, dict) else {}

    print("Apple-signed profile diagnostics: " + json.dumps({
        "local_provision": (
            marker if type(marker) is bool
            else "absent" if "LocalProvision" not in profile
            else "unexpected_type"
        ),
        "platform_tvos": "tvOS" in (profile.get("Platform") or []),
        "platform_ios": "iOS" in (profile.get("Platform") or []),
        "lifetime_days": round(lifetime / 86400, 3) if lifetime is not None else None,
        "team_matches": profile.get("TeamIdentifier") == [team],
        "device_matches": isinstance(devices, list) and any(
            isinstance(d, str) and d.casefold() == udid.casefold()
            for d in devices
        ),
        "certificate_matches": isinstance(certificates, list)
            and certificate in certificates,
        "development": grants.get("get-task-allow") is True,
        "enterprise": profile.get("ProvisionsAllDevices") is True,
        "application_identifier_matches": grants.get(
            "application-identifier") == f"{team}.{identifier}",
    }), file=sys.stderr, flush=True)

    if marker is not True:
        require(
            "LocalProvision" not in profile
            and created is not None
            and expires is not None
            and 0 < lifetime <= 7 * 86400
            and created <= dt.datetime.now(dt.timezone.utc)
            and expires > dt.datetime.now(dt.timezone.utc),
            "Apple profile lacks verified Personal Team characteristics"
        )
        print(
            "Personal Team metadata absent; checking all remaining profile requirements.",
            file=sys.stderr, flush=True
        )
    require("tvOS" in (profile.get("Platform") or []), "The profile is not a tvOS profile")
    qualified = f"{team}.{identifier}"
    entitlements = {
        "application-identifier": qualified,
        "com.apple.developer.team-identifier": team,
        "get-task-allow": True,
        "keychain-access-groups": [qualified],
    }
    artifact().validate_profile(profile, entitlements, certificate, team, identifier, udid,
                                now or dt.datetime.now(dt.timezone.utc))
    return entitlements


def verified_profile(raw, root, scratch, name="profile.mobileprovision"):
    path = scratch / name
    path.write_bytes(raw)
    return plistlib.loads(artifact().command("openssl", "smime", "-verify", "-inform", "DER", "-purpose", "any",
                                             "-CAfile", str(root), "-no-CApath", "-no-CAstore", "-in", str(path)))


def sign(app, relative, team, udid, identity, profile, suffix, root, helper, scratch):
    require(artifact().TEAM.fullmatch(team) and SUFFIX.fullmatch(suffix), "Invalid tvOS signing scope")
    destination = f"{PREFIX}.{team}{suffix}"
    trusted = verified_profile(profile, root, scratch)
    entitlements = profile_entitlements(trusted, identity.certificate, team, destination, udid)
    leaf = scratch / "leaf.der"
    leaf.write_bytes(identity.certificate)
    manifest = scratch / "components.plist"
    manifest.write_bytes(plistlib.dumps({"": {"provision": profile, "entitlements": plistlib.dumps(entitlements)}}))
    desktop.command([helper, "sign", app, destination, leaf, manifest], identity.key, "Strict desktop Zsign signing")
    require(plistlib.loads((app / "Info.plist").read_bytes()).get("CFBundleIdentifier") == destination,
            "Signed bundle identifier mismatch")
    signed = scratch / "signed.ipa"
    with zipfile.ZipFile(signed, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=3) as archive:
        for path in sorted(app.rglob("*")):
            require(not path.is_symlink(), "Unexpected symbolic link after signing")
            archive.write(path, relative.joinpath(*path.relative_to(app).parts).as_posix())
    return signed, destination


def verify_windows_signed_bundle(app, certificate, components, scratch):
    signer = artifact().windows_signer
    require(signer is not None, "Bundled strict Zsign verifier is unavailable")
    leaf = scratch / "verify-leaf.der"
    leaf.write_bytes(certificate)
    manifest = scratch / "verify-components.plist"
    manifest.write_bytes(plistlib.dumps(components))
    desktop.command([signer, "verify", app, leaf, manifest], stage="Verify signed tvOS bundle")


def validate_signed(ipa, team, udid, certificate, device_os, root, expected_bundle):
    """Re-extracts and checks the signed IPA against the exact Apple TV."""
    with tempfile.TemporaryDirectory(prefix="zag-tvos-validate-") as scratch:
        scratch = Path(scratch)
        app, relative = extract_ipa(ipa, scratch / "x")
        summary = check_tvos_bundle(app, device_os=device_os, signed=True)
        require(summary["bundle"] == expected_bundle, "Signed bundle identifier mismatch")
        raw_profile = (app / "embedded.mobileprovision").read_bytes()
        profile = verified_profile(raw_profile, root, scratch, "embedded.mobileprovision")
        expected = profile_entitlements(profile, certificate, team, expected_bundle, udid)
        if sys.platform == "win32":
            verify_windows_signed_bundle(app, certificate, {
                "": {"provision": raw_profile, "entitlements": plistlib.dumps(expected)},
            }, scratch)
        else:
            artifact().command("codesign", "--verify", "--deep", "--strict", str(app),
                               stage="Verify signed bundle", component=relative)
            signed = artifact().read_signed_entitlements(app, relative)
            require(signed.get("application-identifier") == expected["application-identifier"]
                    and artifact().grants(signed, profile.get("Entitlements")), "Signed entitlements exceed the profile")
    return summary


class ReuseOnlyProvisioning(desktop.Provisioning):
    """Never authorize certificate creation or replacement."""

    def handle(self, message):
        event = message.get("event")

        if event == "failure":
            status = message.get("http_status")
            operation = message.get("operation")
            diagnostic = {}

            if type(status) is int and 100 <= status <= 599:
                diagnostic["http_status"] = status

            if operation in (
                "tvos/listDevices", "tvos/addDevice",
                "ios/listDevices", "ios/addDevice",
                "listDevices", "addDevice"
            ):
                diagnostic["operation"] = operation

            if diagnostic:
                print(
                    "Apple HTTP diagnostic: " + json.dumps(diagnostic),
                    file=sys.stderr, flush=True
                )


        if event == "certificate":
            certificates = message["certificates"]

            require(isinstance(certificates, list)
                    and len(certificates) <= 64,
                    "Invalid certificate inventory")

            print(
                f"Apple certificate inventory: {len(certificates)} listed.",
                file=sys.stderr, flush=True
            )

            result = self.identity.existing(certificates)

            require(
                isinstance(result, dict)
                and set(result) == {"index"}
                and type(result["index"]) is int
                and 0 <= result["index"] < len(certificates),
                "No matching existing signing identity. "
                "Certificate creation and replacement are disabled."
            )

            print(
                "PASS: Matching existing signing identity found.",
                file=sys.stderr, flush=True
            )
            return result

        if isinstance(event, str) and event.startswith("certificate_"):
            require(
                event == "certificate_selected",
                "Certificate mutation or recovery request refused "
                "by tvOS reuse-only policy."
            )

            result = super().handle(message)

            print(
                "PASS: Existing development certificate bound.",
                file=sys.stderr, flush=True
            )
            return result

        return super().handle(message)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--source", type=Path, required=True, help="tvOS app IPA to sign")
    parser.add_argument("--udid", required=True, help="Apple TV UDID from `zag-tvos inspect`")
    parser.add_argument("--device-os", required=True, help="Apple TV tvOS version from `zag-tvos inspect`")
    parser.add_argument("--suffix", default=".fixture", help="App ID suffix under app.zagstore.tvos.<TEAM>")
    parser.add_argument("--output", type=Path, help="signed IPA destination (must not exist)")
    parser.add_argument("--validate-only", action="store_true", help="only check the source IPA; no Apple account use")
    parser.add_argument("--precompiled", type=Path)
    args = parser.parse_args()
    try:
        require(UDID.fullmatch(args.udid), "Invalid Apple TV UDID")
        version(args.device_os)
        require(SUFFIX.fullmatch(args.suffix), "Invalid App ID suffix")
        with tempfile.TemporaryDirectory(prefix="zag-tvos-sign-") as scratch:
            scratch = Path(scratch)
            app, relative = extract_ipa(args.source, scratch / "source")
            source = check_tvos_bundle(app, device_os=args.device_os)
            if args.validate_only:
                print(json.dumps({"ok": True, "source": source}, indent=2))
                return 0
            require(args.output is not None and not args.output.exists(), "Pass a new --output path")
            answer = input(f"Provision {PREFIX}.<TEAM>{args.suffix} for this Apple TV with your Personal Team? "
                           "Existing certificates are reused, never revoked. Type PROVISION: ").strip()
            require(answer == "PROVISION", "Apple provisioning cancelled")

            def choose_team(teams):
                teams = [row for row in teams if isinstance(row.get("id"), str) and artifact().TEAM.fullmatch(row["id"])]
                require(teams, "Apple returned no eligible Personal Team")
                if len(teams) == 1:
                    return teams[0]["id"]
                choices = "\n".join(f"{i}. {json.dumps(row['name'])} ({row['id']})" for i, row in enumerate(teams, 1))
                choice = input("Select Personal Team by number:\n" + choices + "\n").strip()
                require(re.fullmatch(r"[0-9]{1,5}", choice) and 1 <= int(choice) <= len(teams), "Team selection cancelled")
                return teams[int(choice) - 1]["id"]

            with desktop.locked_cache(args.precompiled) as cache:
                auth, helper, openssl, anisette = cache.installer_tools(ROOT, native=True)
                store = desktop.credential_store(helper)
                portal = ReuseOnlyProvisioning(None, args.udid, store, openssl, choose_team, input, anisette,
                                              False, {"": args.suffix}, platform="tvos")
                team, identity, profiles = portal.run(auth)
                root = scratch / "apple-root.pem"
                desktop.prepare_profile_root(artifact(), ROOT, root)
                signed, bundle = sign(app, relative, team, args.udid, identity, profiles[args.suffix],
                                      args.suffix, root, helper, scratch)
                summary = validate_signed(signed, team, args.udid, identity.certificate, args.device_os, root, bundle)
            digest = hashlib.sha256(signed.read_bytes()).hexdigest()
            with args.output.open("xb") as output:
                output.write(signed.read_bytes())
        print(json.dumps({"ok": True, "team": team, "signed": summary, "output": str(args.output), "sha256": digest}, indent=2))
        return 0
    except AppleFailure as error:
        stage = error.stage if isinstance(error.stage, str) and error.stage in APPLE_GUIDANCE else "Unknown Apple stage"
        result = {
            "ok": False,
            "stage": stage,
            "error": APPLE_GUIDANCE.get(stage, "Apple operation failed.")
        }

        if type(error.code) is int and -(2**31) <= error.code < 2**31:
            result["apple_code"] = error.code

        if isinstance(error.hint, str) and error.hint in NETWORK_GUIDANCE:
            result["network_hint"] = error.hint

        print(json.dumps(result, indent=2))
        return 1

    except (ValueError, OSError, KeyError, TypeError, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
        print(json.dumps({"ok": False, "error": str(error) if isinstance(error, ValueError) else type(error).__name__}))
        return 1


if __name__ == "__main__":
    sys.exit(main())
