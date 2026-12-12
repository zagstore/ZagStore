#!/usr/bin/env python3

import hashlib
import os
import plistlib
import shutil
import stat
import sys
import tempfile
import zipfile
from pathlib import Path

APP = "Payload/Feather.app/"
EXT = APP + "PlugIns/ZagTunnel.appex/"
EXT_FILES = {EXT + "Info.plist", EXT + "ZagTunnel"}
EXT_DIRS = {APP + "PlugIns/", EXT}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def entries(archive):
    names = archive.namelist()
    require(len(names) == len(set(names)), "Duplicate ZIP entries")
    return set(names)


def digest_entry(archive, name):
    with archive.open(name) as stream:
        h = hashlib.sha256()
        while True:
            data = stream.read(1024 * 1024)
            if not data:
                return h.hexdigest()
            h.update(data)


def verify_pair(primary, companion):
    with zipfile.ZipFile(primary) as base, \
         zipfile.ZipFile(companion) as vpn:

        original = entries(base)
        candidate = entries(vpn)

        require(
            not any(".appex" in n.split("/")[-1]
                    or ".appex/" in n for n in original),
            "Universal edition contains an extension"
        )

        require(original <= candidate,
                "Files removed from VPN edition")

        added = candidate - original

        require(EXT_FILES <= added,
                "VPN extension files missing")
        require(added <= EXT_FILES | EXT_DIRS,
                f"Unexpected VPN additions: {added - EXT_FILES - EXT_DIRS}")

        for name in candidate:
            lower = name.lower()
            require(
                not lower.endswith((
                    "/embedded.mobileprovision",
                    ".p12", ".p8", ".pem", ".key"
                )),
                f"Forbidden signing material: {name}"
            )

        for name in original:
            if name.endswith("/"):
                continue

            require(
                digest_entry(base, name) == digest_entry(vpn, name),
                f"Shared application file differs: {name}"
            )

            require(
                base.getinfo(name).external_attr ==
                vpn.getinfo(name).external_attr,
                f"Shared application permissions differ: {name}"
            )

        host = plistlib.loads(base.read(APP + "Info.plist"))
        ext = plistlib.loads(vpn.read(EXT + "Info.plist"))

        require(host["CFBundleIdentifier"] == "app.zagstore.ios",
                "Unexpected application identity")

        require(
            ext["CFBundleIdentifier"] ==
            host["CFBundleIdentifier"] + ".Tunnel",
            "VPN extension identifier mismatch"
        )

        for field in (
            "CFBundleShortVersionString",
            "CFBundleVersion",
            "MinimumOSVersion",
            "UIDeviceFamily"
        ):
            require(ext[field] == host[field],
                    f"VPN extension {field} mismatch")

        require(ext["CFBundleExecutable"] == "ZagTunnel",
                "Unexpected VPN executable")

        require(ext["CFBundlePackageType"] == "XPC!",
                "Unexpected extension package type")

        require(
            ext["NSExtension"]["NSExtensionPointIdentifier"] ==
            "com.apple.networkextension.packet-tunnel",
            "Incorrect extension point"
        )

        require(
            ext["NSExtension"]["NSExtensionPrincipalClass"] ==
            "ZagTunnel.PacketTunnelProvider",
            "Incorrect principal class"
        )

        mode = vpn.getinfo(EXT + "ZagTunnel").external_attr >> 16

        require(stat.S_ISREG(mode) and mode & 0o111,
                "VPN binary is not an executable regular file")

        require(base.testzip() is None, "Universal ZIP damaged")
        require(vpn.testzip() is None, "VPN ZIP damaged")

        print("PASS: All shared application files are byte-identical")
        print("PASS: Matching app and extension versions")
        print("PASS: Exact native VPN extension layout")
        print("PASS: No embedded profiles or private signing keys")
        print("PASS: Universal and VPN edition archives verified")


def create_pair(primary, extension, output):
    primary = Path(primary).resolve()
    extension = Path(extension).resolve()
    output = Path(output).resolve()

    require(not output.exists(), "Output already exists")
    require(primary != output, "Cannot overwrite original IPA")
    require(extension.is_dir(), "Extension directory missing")

    require(
        {p.name for p in extension.iterdir()} ==
        {"Info.plist", "ZagTunnel"},
        "Unexpected extension files"
    )

    for path in extension.iterdir():
        require(path.is_file() and not path.is_symlink(),
                "Unexpected extension file type")

    with tempfile.TemporaryDirectory(
        prefix=".zag-vpn-pair-", dir=output.parent
    ) as folder:

        staged = Path(folder) / "candidate.ipa"
        shutil.copyfile(primary, staged)

        with zipfile.ZipFile(
            staged, "a",
            compression=zipfile.ZIP_DEFLATED
        ) as archive:

            names = entries(archive)

            for dirname in (APP + "PlugIns/", EXT):
                if dirname not in names:
                    info = zipfile.ZipInfo(dirname)
                    info.create_system = 3
                    info.external_attr = (0o40755 << 16) | 0x10
                    archive.writestr(info, b"")

            archive.write(extension / "Info.plist", EXT + "Info.plist")
            archive.write(extension / "ZagTunnel", EXT + "ZagTunnel")

        verify_pair(primary, staged)

        # Never replace an existing candidate.
        os.link(staged, output)

    print("PASS: VPN companion created:", output)


if __name__ == "__main__":
    if len(sys.argv) == 5 and sys.argv[1] == "create":
        create_pair(*sys.argv[2:])
    elif len(sys.argv) == 4 and sys.argv[1] == "verify":
        verify_pair(*sys.argv[2:])
    else:
        raise SystemExit(
            "Usage: create PRIMARY EXTENSION OUTPUT "
            "or verify PRIMARY COMPANION"
        )
