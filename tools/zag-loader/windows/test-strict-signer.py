"""Offline acceptance fixture for the pinned strict signing adapter."""

import datetime as dt
import os
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile


TEAM = "ZAGTEST001"
SOURCE = "app.zag.fixture"
DESTINATION = f"app.zag.signed.{TEAM}"


def command(*args, **kwargs):
    checked = kwargs.pop("check", True)
    completed = subprocess.run([str(arg) for arg in args], capture_output=True,
                               timeout=120, check=False, **kwargs)
    if checked and completed.returncode:
        raise RuntimeError(completed.stderr.decode(errors="replace"))
    return completed


def write_macho(path):
    """Make an offline arm64 Mach-O with load-command room and a link-edit segment."""
    text_size = 0x8000
    file_size = text_size + 16
    text_section = struct.pack("<16s16sQQ8I", b"__text", b"__TEXT", 0x4000, 4,
                               0x4000, 2, 0, 0, 0x80000400, 0, 0, 0)
    text = struct.pack("<II16sQQQQIIII", 0x19, 72 + len(text_section), b"__TEXT",
                       0, text_size, 0, text_size, 5, 5, 1, 0) + text_section
    linkedit = struct.pack("<II16sQQQQIIII", 0x19, 72, b"__LINKEDIT",
                           text_size, 0x4000, text_size, 16, 1, 1, 0, 0)
    ios = struct.pack("<6I", 0x32, 24, 2, 0x00100400, 0x00100400, 0)
    commands = text + linkedit + ios
    header = struct.pack("<8I", 0xFEEDFACF, 0x0100000C, 0, 2, 3, len(commands), 0, 0)
    data = bytearray(file_size)
    data[:len(header + commands)] = header + commands
    data[0x4000:0x4004] = b"\xc0\x03\x5f\xd6"
    path.write_bytes(data)


def make_identity(openssl, directory):
    # The redistributable CLI has no machine-wide openssl.cnf on clean PCs.
    # All fixture subjects and extensions are specified explicitly.
    config = directory / "openssl.cnf"
    config.write_text("[req]\ndistinguished_name = dn\n[dn]\n", encoding="ascii")
    ca_key, ca = directory / "ca.key", directory / "ca.pem"
    leaf_key, leaf_csr = directory / "leaf.key", directory / "leaf.csr"
    leaf = directory / "leaf.pem"
    command(openssl, "req", "-config", config, "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", ca_key, "-out", ca,
            "-days", "2", "-subj", "/CN=Zag Windows Fixture CA",
            "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign")
    command(openssl, "req", "-config", config, "-newkey", "rsa:2048", "-nodes", "-keyout", leaf_key, "-out", leaf_csr,
            "-subj", f"/CN=Zag Windows Fixture/OU={TEAM}/C=US")
    extensions = directory / "leaf.ext"
    extensions.write_text("basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n"
                          "extendedKeyUsage=codeSigning\n1.2.840.113635.100.6.1.2=DER:05:00\n",
                          encoding="ascii")
    command(openssl, "x509", "-req", "-in", leaf_csr, "-CA", ca, "-CAkey", ca_key,
            "-CAcreateserial", "-days", "1", "-extfile", extensions, "-out", leaf)
    for pem in (ca, leaf):
        command(openssl, "x509", "-in", pem, "-outform", "DER", "-out", pem.with_suffix(".der"))
    return leaf_key, leaf, leaf.with_suffix(".der"), ca.with_suffix(".der")


def make_manifest(directory, app, openssl, leaf_key, leaf, certificate):
    manifest = {}
    for index, (relative, suffix) in enumerate((("", ""), ("PlugIns/Widget.appex", ".widget"))):
        bundle = app / relative
        bundle.mkdir(parents=True)
        (bundle / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": SOURCE + suffix,
            "CFBundleExecutable": "Bin",
            "CFBundleVersion": "1",
        }))
        (bundle / "resource.txt").write_text("Original signed resource\n", encoding="ascii")
        write_macho(bundle / "Bin")
        entitlements = {
            "application-identifier": f"{TEAM}.{DESTINATION}{suffix}",
            "com.apple.developer.team-identifier": TEAM,
            "get-task-allow": True,
        }
        profile_xml = directory / f"profile{index}.plist"
        profile = directory / f"profile{index}.der"
        now = dt.datetime.now(dt.timezone.utc).replace(microsecond=0, tzinfo=None)
        profile_xml.write_bytes(plistlib.dumps({
            "TeamIdentifier": [TEAM], "Name": "Local Windows fixture",
            "Entitlements": entitlements,
            "DeveloperCertificates": [certificate.read_bytes()],
            "CreationDate": now, "ExpirationDate": now + dt.timedelta(days=1),
        }))
        command(openssl, "cms", "-sign", "-nodetach", "-binary", "-outform", "DER", "-in", profile_xml,
                "-signer", leaf, "-inkey", leaf_key, "-out", profile)
        manifest[relative] = {"provision": profile.read_bytes(),
                              "entitlements": plistlib.dumps(entitlements)}
    path = directory / "components.plist"
    path.write_bytes(plistlib.dumps(manifest))
    return path


def main():
    production, fixture, openssl = map(Path, sys.argv[1:])
    with tempfile.TemporaryDirectory(prefix="zag-signer-") as temp:
        directory = Path(temp)
        app = directory / "Fixture.app"
        key, leaf, certificate, authority = make_identity(openssl, directory)
        csr = command(production, "csr", input=key.read_bytes()).stdout
        command(openssl, "req", "-config", directory / "openssl.cnf", "-verify", "-noout", input=csr)
        requested_public = command(openssl, "req", "-config", directory / "openssl.cnf", "-pubkey", "-noout", input=csr).stdout
        if requested_public != command(openssl, "pkey", "-pubout", input=key.read_bytes()).stdout:
            raise RuntimeError("CSR did not use the existing private key")
        password = b"offline-fixture-password"
        exported = command(production, "export-pkcs12", certificate, input=password + b"\0" + key.read_bytes()).stdout
        p12 = directory / "identity.p12"
        p12.write_bytes(exported)
        command(openssl, "pkcs12", "-in", p12, "-noout", "-passin", "stdin", input=password + b"\n")
        if command(openssl, "pkcs12", "-in", p12, "-noout", "-passin", "stdin",
                   input=b"incorrect\n", check=False).returncode == 0:
            raise RuntimeError("Exported identity opened with an incorrect password")
        if command(production, "export-pkcs12", certificate,
                   input=password + b"\0" + (directory / "ca.key").read_bytes(), check=False).returncode == 0:
            raise RuntimeError("Export accepted a mismatched key")
        manifest = make_manifest(directory, app, openssl, key, leaf, certificate)
        environment = {**os.environ, "ZAG_SIGNER_FIXTURE_CA": str(authority)}
        if command(production, "certificate", certificate, env=environment, check=False).returncode == 0:
            raise RuntimeError("The production helper trusted a local fixture certificate")
        command(fixture, "sign", app, DESTINATION, certificate, manifest, env=environment, input=key.read_bytes())
        command(fixture, "verify", app, certificate, manifest, env=environment)
        resource = app / "PlugIns/Widget.appex/resource.txt"
        resource.write_text("Changed signed resource\n", encoding="ascii")
        if command(fixture, "verify", app, certificate, manifest, env=environment, check=False).returncode == 0:
            raise RuntimeError("Modified extension resource passed verification")
    print("Strict production trust and offline main app, extension and resource verification passed")


if __name__ == "__main__":
    main()
