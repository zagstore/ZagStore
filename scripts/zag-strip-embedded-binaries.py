#!/usr/bin/env python3
"""Strip local symbols from an unsigned app's binaries, keeping matching dSYMs.

For every Mach-O in <App.app>:
  * find the dSYM in <dsym-dir> whose UUID matches it;
  * if there is one, strip local symbols (strip -x), then verify the binary's
    UUID, exported symbols and load commands are unchanged, so the dSYM still
    symbolicates it and nothing that links or looks it up by name is affected;
  * if there is none (prebuilt third-party binaries such as OpenSSL), leave it
    untouched: nothing is stripped that could not be symbolicated afterwards.
The main executable must have a matching dSYM. Matched dSYMs are copied to
<dsym-out> with UUIDS.json. Run before signing.

Usage: zag-strip-embedded-binaries.py <App.app> <dsym-dir> <dsym-out>
"""
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile

MACHO_MAGICS = {b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}


def run(*args):
    return subprocess.run(args, capture_output=True, text=True, check=True).stdout


def uuids(path):
    return sorted(line.split()[1] for line in run("dwarfdump", "--uuid", path).splitlines() if line.startswith("UUID:"))


def exported(path):
    return run("nm", "-gU", "-j", path)


def linkage(path):
    return run("otool", "-L", path).split("\n", 1)[1]


def is_macho(path):
    with open(path, "rb") as f:
        return f.read(4) in MACHO_MAGICS


def main(app, dsym_dir, out):
    dsyms = {}
    for name in os.listdir(dsym_dir):
        if name.endswith(".dSYM"):
            for u in uuids(os.path.join(dsym_dir, name)):
                dsyms[u] = os.path.join(dsym_dir, name)
    with open(os.path.join(app, "Info.plist"), "rb") as f:
        main_exe = os.path.join(app, plistlib.load(f)["CFBundleExecutable"])
    os.makedirs(out, exist_ok=False)
    manifest, failures = [], []
    for dirpath, _, files in os.walk(app):
        for name in sorted(files):
            path = os.path.join(dirpath, name)
            if os.path.islink(path) or not is_macho(path):
                continue
            rel = os.path.relpath(path, app)
            ids = uuids(path)
            match = {dsyms.get(u) for u in ids}
            entry = {"binary": rel, "uuid": ids, "bytesBefore": os.path.getsize(path)}
            if None in match or len(match) != 1:
                if os.path.samefile(path, main_exe):
                    failures.append(f"{rel}: no matching dSYM (UUID {ids})")
                entry.update(dSYM=None, stripped=False, bytesAfter=entry["bytesBefore"])
                manifest.append(entry)
                continue
            dsym = match.pop()
            before = (exported(path), linkage(path))
            with tempfile.TemporaryDirectory() as tmp:
                work = os.path.join(tmp, name)
                shutil.copy2(path, work)
                subprocess.run(["xcrun", "strip", "-x", work], check=True, capture_output=True)
                if uuids(work) != ids or (exported(work), linkage(work)) != before:
                    failures.append(f"{rel}: stripping changed its UUID, exports or load commands; left unstripped")
                    entry.update(dSYM=os.path.basename(dsym), stripped=False, bytesAfter=entry["bytesBefore"])
                else:
                    shutil.copy2(work, path)
                    entry.update(dSYM=os.path.basename(dsym), stripped=True, bytesAfter=os.path.getsize(path))
            target = os.path.join(out, os.path.basename(dsym))
            if not os.path.exists(target):
                shutil.copytree(dsym, target, symlinks=True)
            manifest.append(entry)
    with open(os.path.join(out, "UUIDS.json"), "w") as f:
        json.dump(manifest, f, indent=2)
    for e in manifest:
        state = "stripped" if e["stripped"] else ("kept (no dSYM)" if not e["dSYM"] else "kept")
        print(f"{e['binary']:64} {e['bytesBefore']:>10} -> {e['bytesAfter']:>10}  {state}")
    if failures:
        print("\n".join(failures), file=sys.stderr)
        return 1
    saved = sum(e["bytesBefore"] - e["bytesAfter"] for e in manifest)
    print(f"Stripped {sum(e['stripped'] for e in manifest)} binaries, saved {saved:,} bytes; dSYMs in {out}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 4:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    sys.exit(main(*sys.argv[1:]))
