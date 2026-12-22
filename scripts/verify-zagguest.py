#!/usr/bin/env python3
"""Read-only verification of a signed .zagguest package (format v2).

Checks the container format, manifest, per-file size/SHA-256, absence of
credential material, every Mach-O's code signature (team, signer, leaf
certificate) and the RSA PKCS#1 v1.5 SHA-256 manifest seal against the leaf
certificate that signed the guest code. Nothing is installed or modified.

Usage: python3 -I verify-zagguest.py <package.zagguest> [--expect-team TEAM]
       [--expect-host HOST_ID] [--expect-sha256 AA:BB:...]
"""
import argparse, hashlib, json, os, posixpath, struct, subprocess, sys, tempfile

MAGIC = b"ZAGGUEST"
SEAL_PREFIX = b"ZAGGUEST/v2/manifest\0"
MAX_MANIFEST = 8 << 20
CREDENTIAL_SUFFIXES = (".p12", ".pfx", ".pem", ".key", ".mobileprovision", ".cer", ".der")
failures = []

def check(ok, label, detail=""):
    print(("PASS " if ok else "FAIL ") + label + (f": {detail}" if detail else ""))
    if not ok:
        failures.append(label)
    return ok

def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True)

def safe(path):
    norm = posixpath.normpath(path)
    return bool(path) and not path.startswith("/") and norm == path and not norm.startswith("..") and "\0" not in path

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("package")
    ap.add_argument("--expect-team", default="FTB8PRW638")
    ap.add_argument("--expect-host", default=None, help="expected manifest hostIdentifier")
    ap.add_argument("--expect-sha256", default=None, help="expected signer certificate SHA-256 (colon hex)")
    a = ap.parse_args()

    with open(a.package, "rb") as f:
        header = f.read(16)
        check(len(header) == 16 and header[:8] == MAGIC, "format.magic")
        version, zero = header[8], header[9]
        sig_len, = struct.unpack("<H", header[10:12])
        man_len, = struct.unpack("<I", header[12:16])
        check(version == 2 and zero == 0, "format.version", f"v{version}")
        check(1 <= sig_len <= 1024 and 0 < man_len <= MAX_MANIFEST, "format.lengths", f"signature {sig_len} B, manifest {man_len} B")
        raw = f.read(man_len)
        signature = f.read(sig_len)
        try:
            m = json.loads(raw)
        except Exception as e:
            check(False, "manifest.json", str(e)); return finish()
        check(m.get("format") == 2, "manifest.format")
        bid, name = m.get("bundleIdentifier", ""), m.get("bundleName", "")
        check(name == bid + ".app", "manifest.bundle_name", f"{bid} / {name}")
        print(f"INFO manifest: bundle {bid}, version {m.get('version')} ({m.get('build')}), executable {m.get('executable')}, display {m.get('displayName')}")
        check(m.get("teamIdentifier") == a.expect_team, "manifest.team", m.get("teamIdentifier", ""))
        host = m.get("hostIdentifier", "")
        if a.expect_host:
            check(host == a.expect_host, "manifest.host_identifier", host)
        else:
            print(f"INFO manifest.host_identifier: {host}")

        files = m.get("files", [])
        dirs = m.get("directories", [])
        paths = [x.get("path", "") for x in files]
        check(all(safe(p) for p in paths + dirs) and len(set(paths)) == len(paths), "manifest.paths_safe_unique", f"{len(paths)} files")
        cred = [p for p in paths if p.lower().endswith(CREDENTIAL_SUFFIXES)]
        check(not cred, "package.no_credential_files", ", ".join(cred))

        work = tempfile.mkdtemp(prefix="zagguest-verify-")
        app = os.path.join(work, name or "Guest.app")
        integrity = True
        for d in dirs:
            os.makedirs(os.path.join(app, d), exist_ok=True)
        for entry in files:
            p, size, digest = entry["path"], int(entry["size"]), entry["sha256"]
            data = f.read(size)
            if len(data) != size or hashlib.sha256(data).hexdigest() != digest:
                integrity = False; print(f"     mismatch: {p}")
            if b"PRIVATE KEY-----" in data:
                check(False, "package.no_private_key_text", p)
            out = os.path.join(app, p)
            os.makedirs(os.path.dirname(out), exist_ok=True)
            with open(out, "wb") as o:
                o.write(data)
            if entry.get("executable"):
                os.chmod(out, 0o755)
        check(integrity, "files.size_and_sha256")
        check(f.read(1) == b"", "format.no_trailing_bytes")

    # Code signatures of every Mach-O in the guest.
    leaf = None
    for p in paths:
        full = os.path.join(app, p)
        with open(full, "rb") as fh:
            magic = fh.read(4)
        if magic not in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe"):
            continue
        info = run(["codesign", "-dvv", full]).stderr
        team = next((l.split("=", 1)[1] for l in info.splitlines() if l.startswith("TeamIdentifier=")), None)
        auth = next((l.split("=", 1)[1] for l in info.splitlines() if l.startswith("Authority=")), None)
        ident = next((l.split("=", 1)[1] for l in info.splitlines() if l.startswith("Identifier=")), None)
        check(team == a.expect_team, f"macho.team {p}", f"{team}; signer {auth}; identifier {ident}")
        prefix = os.path.join(work, "cert-" + hashlib.sha1(p.encode()).hexdigest())
        run(["codesign", "-d", f"--extract-certificates={prefix}", full])
        if os.path.exists(prefix + "0"):
            der = open(prefix + "0", "rb").read()
            if leaf is None:
                leaf = der
            check(der == leaf, f"macho.same_signer_certificate {p}")
        else:
            check(False, f"macho.certificate_present {p}")
    if leaf is None:
        check(False, "macho.any_signed_executable"); return finish()
    fp = ":".join(f"{b:02X}" for b in hashlib.sha256(leaf).digest())
    print(f"INFO signer certificate SHA-256: {fp}")
    subj = run(["openssl", "x509", "-inform", "DER", "-noout", "-subject", "-enddate", "-in", prefix + "0"]).stdout.strip()
    print("INFO " + subj.replace("\n", "; "))
    if a.expect_sha256:
        check(fp == a.expect_sha256.upper(), "certificate.matches_expected_host_signer")

    # Manifest seal, verified with the public key of the code-signing leaf.
    pub = os.path.join(work, "leaf.pub.pem")
    leaf_path = os.path.join(work, "leaf.der")
    open(leaf_path, "wb").write(leaf)
    # LibreSSL ignores -out with -noout: take the key from stdout.
    pem = run(["openssl", "x509", "-inform", "DER", "-in", leaf_path, "-pubkey", "-noout"]).stdout
    if not check("BEGIN PUBLIC KEY" in pem, "certificate.public_key_extracted"):
        return finish()
    open(pub, "w").write(pem)
    msg, sig = os.path.join(work, "msg.bin"), os.path.join(work, "sig.bin")
    open(msg, "wb").write(SEAL_PREFIX + raw); open(sig, "wb").write(signature)
    r = run(["openssl", "dgst", "-sha256", "-verify", pub, "-signature", sig, msg])
    check(r.returncode == 0 and "Verified OK" in r.stdout, "manifest.seal_verifies_with_signer_certificate")
    print(f"INFO extracted copy (for inspection only): {app}")
    return finish()

def finish():
    print("RESULT " + ("PASS" if not failures else "FAIL (" + ", ".join(failures) + ")"))
    return 0 if not failures else 1

if __name__ == "__main__":
    sys.exit(main())
