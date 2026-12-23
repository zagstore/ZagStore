#!/usr/bin/env python3
"""The four configurations of one Zag Store release, from one compiled app.

  Standard          no extensions                      ZagStore-<v>-beta.N.ipa
  Zag VPN           + PlugIns/ZagTunnel.appex          ...-vpn.ipa
  Containers        + PlugIns/LiveProcess.appex        ...-containers.ipa
  Containers + VPN  + both                             ...-containers-vpn.ipa

Every file of the Standard archive is byte-identical (same permissions) in
the other three; each adds exactly its extension(s). The Standard/VPN pair is
still checked by the established zag_vpn_release_pair.py rules.

Usage:
  create STANDARD.ipa VPN.ipa LIVEPROCESS.appex OUT-CONTAINERS.ipa OUT-CONTAINERS-VPN.ipa
  verify STANDARD.ipa VPN.ipa CONTAINERS.ipa CONTAINERS-VPN.ipa
No certificate, profile or key is read or written.
"""
import importlib.util
import os
import plistlib
import stat
import subprocess
import sys
import tempfile
import shutil
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("zag_vpn_release_pair", HERE / "zag_vpn_release_pair.py")
pair = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pair)
require, entries, digest_entry = pair.require, pair.entries, pair.digest_entry

APP = pair.APP
PLUGINS = APP + "PlugIns/"
LP = PLUGINS + "LiveProcess.appex/"
TUNNEL = pair.EXT
FORBIDDEN = ("/embedded.mobileprovision", ".p12", ".p8", ".pem", ".key")


def under(names, prefix):
    return {n for n in names if n.startswith(prefix)}


def add_tree(archive, source, prefix):
    """Add a bundle directory (real files and directories only)."""
    source = Path(source)
    require(source.is_dir() and not source.is_symlink(), "Extension directory missing")
    names = entries(archive)
    for dirname in (PLUGINS, prefix):
        if dirname not in names:
            info = zipfile.ZipInfo(dirname)
            info.create_system = 3
            info.external_attr = (0o40755 << 16) | 0x10
            archive.writestr(info, b"")
    for path in sorted(source.rglob("*")):
        require(not path.is_symlink(), f"Symbolic link in extension: {path}")
        rel = prefix + path.relative_to(source).as_posix()
        if path.is_dir():
            info = zipfile.ZipInfo(rel + "/")
            info.create_system = 3
            info.external_attr = (0o40755 << 16) | 0x10
            archive.writestr(info, b"")
        else:
            require(path.is_file(), f"Unexpected file type: {path}")
            archive.write(path, rel)


def copy_entries(src, dst, prefix):
    for info in src.infolist():
        if info.filename.startswith(prefix):
            dst.writestr(info, src.read(info.filename))


def create(standard, vpn, liveprocess, out_containers, out_both):
    standard, vpn, liveprocess = Path(standard).resolve(), Path(vpn).resolve(), Path(liveprocess).resolve()
    out_containers, out_both = Path(out_containers).resolve(), Path(out_both).resolve()
    for out in (out_containers, out_both):
        require(not out.exists(), f"Output already exists: {out}")
    pair.verify_pair(standard, vpn)
    with tempfile.TemporaryDirectory(prefix=".zag-configurations-", dir=out_containers.parent) as folder:
        c = Path(folder) / "containers.ipa"
        both = Path(folder) / "containers-vpn.ipa"
        shutil.copyfile(standard, c)
        with zipfile.ZipFile(c, "a", compression=zipfile.ZIP_DEFLATED) as archive:
            add_tree(archive, liveprocess, LP)
        shutil.copyfile(c, both)
        with zipfile.ZipFile(vpn) as source, zipfile.ZipFile(both, "a", compression=zipfile.ZIP_DEFLATED) as archive:
            copy_entries(source, archive, TUNNEL)
        verify(standard, vpn, c, both)
        os.link(c, out_containers)
        os.link(both, out_both)
    print("PASS: Containers and Containers + VPN configurations created")


def bundle_info(archive, prefix):
    return plistlib.loads(archive.read(prefix + "Info.plist"))


def verify(standard, vpn, containers, both):
    subprocess.run([sys.executable, str(HERE / "zag-check-windows-ipa.py"),
                    *map(str, (standard, vpn, containers, both))], check=True)
    pair.verify_pair(standard, vpn)
    with zipfile.ZipFile(standard) as s, zipfile.ZipFile(vpn) as v, \
         zipfile.ZipFile(containers) as c, zipfile.ZipFile(both) as b:
        names = {k: entries(z) for k, z in (("s", s), ("v", v), ("c", c), ("b", b))}
        for key, z in (("c", c), ("b", b)):
            require(z.testzip() is None, f"{key} archive damaged")
            require(names["s"] <= names[key], f"Files removed in {key}")
            for name in names[key]:
                require(not name.lower().endswith(FORBIDDEN), f"Forbidden signing material: {name}")
            for name in names["s"]:
                if name.endswith("/"):
                    continue
                require(digest_entry(s, name) == digest_entry(z, name), f"Shared file differs in {key}: {name}")
                require(s.getinfo(name).external_attr == z.getinfo(name).external_attr,
                        f"Shared permissions differ in {key}: {name}")

        added_c = names["c"] - names["s"]
        require(added_c and all(n == PLUGINS or n.startswith(LP) for n in added_c),
                f"Unexpected Containers additions: {sorted(n for n in added_c if not n.startswith(LP))}")
        require({LP + "Info.plist", LP + "LiveProcess"} <= added_c, "LiveProcess extension incomplete")
        require(not under(names["c"], TUNNEL), "Containers configuration contains Zag VPN")

        added_b = names["b"] - names["s"]
        tunnel = under(names["v"], TUNNEL)
        require(added_b == added_c | tunnel | ({PLUGINS} & (names["v"] - names["s"])),
                "Containers + VPN must add exactly LiveProcess and ZagTunnel")
        for name in added_b:
            if name.endswith("/"):
                continue
            origin = c if name.startswith(LP) else v
            require(digest_entry(origin, name) == digest_entry(b, name), f"Extension file differs: {name}")
            require(origin.getinfo(name).external_attr == b.getinfo(name).external_attr,
                    f"Extension permissions differ: {name}")

        host = bundle_info(s, APP)
        for key, z in (("c", c), ("b", b)):
            ext = bundle_info(z, LP)
            require(ext.get("CFBundleIdentifier") == host["CFBundleIdentifier"] + ".LiveProcess",
                    "LiveProcess identifier mismatch")
            require(ext.get("CFBundleExecutable") == "LiveProcess", "Unexpected LiveProcess executable")
            require(isinstance(ext.get("NSExtension"), dict), "LiveProcess is not an extension")
            for field in ("CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion"):
                require(ext.get(field) == host[field], f"LiveProcess {field} mismatch")
            mode = z.getinfo(LP + "LiveProcess").external_attr >> 16
            require(stat.S_ISREG(mode) and mode & 0o111, "LiveProcess is not an executable regular file")
        require(bundle_info(b, TUNNEL) == bundle_info(v, TUNNEL), "Zag VPN extension differs")
    print("PASS: Standard files byte-identical in all four configurations")
    print("PASS: Containers adds exactly LiveProcess; Containers + VPN adds exactly LiveProcess and ZagTunnel")
    print("PASS: Matching extension versions; no embedded profiles or private keys")


if __name__ == "__main__":
    if len(sys.argv) == 7 and sys.argv[1] == "create":
        create(*sys.argv[2:])
    elif len(sys.argv) == 6 and sys.argv[1] == "verify":
        verify(*sys.argv[2:])
    else:
        raise SystemExit(__doc__)
