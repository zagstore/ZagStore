#!/usr/bin/env python3
"""Audit actual Mach-O slices throughout the complete bundle, including helpers."""
import collections
import os
from pathlib import Path
import subprocess
import sys

def audit(app):
    groups = collections.Counter()
    missing = {"arm64": [], "x86_64": []}
    failures = []
    for root, dirs, files in os.walk(app, followlinks=False):
        for name in files:
            path = Path(root) / name
            if path.is_symlink() or not path.is_file():
                continue
            result = subprocess.run(["/usr/bin/file", "-b", str(path)], capture_output=True, text=True)
            if result.returncode:
                failures.append(str(path.relative_to(app)))
                continue
            if "Mach-O" not in result.stdout:
                continue
            result = subprocess.run(["/usr/bin/lipo", "-archs", str(path)], capture_output=True, text=True)
            if result.returncode or not result.stdout.strip():
                failures.append(str(path.relative_to(app)))
                continue
            slices = set(result.stdout.split())
            groups[" ".join(sorted(slices))] += 1
            for arch in missing:
                if arch not in slices:
                    missing[arch].append(str(path.relative_to(app)))
    if failures or not groups:
        print("FAIL: architecture audit incomplete.")
        return 1
    print("=== MACH-O ARCHITECTURES ===")
    for slices, count in sorted(groups.items()):
        print(f"{slices}: {count} files")
    for arch, files in missing.items():
        print(f"{arch}: {len(files)} binaries without this slice")
        for name in files[:12]:
            print("  " + name)
        if len(files) > 12:
            print(f"  ... and {len(files) - 12} more")
    if all(not files for files in missing.values()):
        print("PASS: all inspected Mach-O binaries contain arm64 and x86_64.")
    else:
        print("NOTE: this bundle is not fully universal; do not advertise it as universal.")
    return 0

if __name__ == "__main__":
    if sys.platform != "darwin" or len(sys.argv) != 2 or not Path(sys.argv[1]).is_dir():
        raise SystemExit("Usage on macOS: audit-desktop-architectures.py APP")
    raise SystemExit(audit(Path(sys.argv[1])))
