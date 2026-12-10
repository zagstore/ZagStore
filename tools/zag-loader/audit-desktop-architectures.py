#!/usr/bin/env python3
"""Audit actual Mach-O slices throughout the complete bundle, including helpers."""
import argparse
import collections
import os
import re
from pathlib import Path
import subprocess
import sys

def minimum_versions(path, arch):
    result = subprocess.run(["/usr/bin/otool", "-arch", arch, "-l", str(path)], capture_output=True, text=True)
    if result.returncode:
        return []
    # LC_BUILD_VERSION and legacy LC_VERSION_MIN_MACOSX.
    versions = []
    for block in re.split(r"(?m)^Load command \d+\s*$", result.stdout):
        if re.search(r"(?m)^\s*cmd LC_BUILD_VERSION\s*$", block):
            if not re.search(r"(?m)^\s*platform (?:1|MACOS|macos)\s*$", block):
                continue
            field = "minos"
        elif re.search(r"(?m)^\s*cmd LC_VERSION_MIN_MACOSX\s*$", block):
            field = "version"
        else:
            continue
        match = re.search(r"(?m)^\s*" + field + r" ([0-9]+(?:\.[0-9]+){0,2})\s*$", block)
        if match:
            versions.append(tuple(int(part) for part in match[1].split(".")))
    return versions


# Strings only the test-only `pairing-fault-injection` helper build contains.
TEST_ONLY_MARKERS = (b"ZAG_PAIRING_FAULT", b"reject-after-save", b"stall-after-save")


def audit(app, required=(), deployment=None, strict_deployment=False):
    groups = collections.Counter()
    test_only = []
    missing = {"arm64": [], "x86_64": []}
    failures = []
    newer = []
    unknown = []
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
            content = path.read_bytes()
            if any(marker in content for marker in TEST_ONLY_MARKERS):
                test_only.append(str(path.relative_to(app)))
            if deployment:
                for arch in sorted(slices):
                    versions = minimum_versions(path, arch)
                    if not versions:
                        unknown.append((str(path.relative_to(app)), arch))
                    elif max(v + (0,) * (3 - len(v)) for v in versions) > deployment + (0,) * (3 - len(deployment)):
                        newer.append((str(path.relative_to(app)), arch, ".".join(map(str, max(versions)))))
            for arch in missing:
                if arch not in slices:
                    missing[arch].append(str(path.relative_to(app)))
    if failures or not groups:
        print("FAIL: architecture audit incomplete.")
        return 1
    if test_only:
        print("FAIL: test-only pairing fault injection is present in: " + ", ".join(test_only))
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
    for arch in required:
        if missing[arch]:
            print(f"FAIL: {len(missing[arch])} Mach-O files lack required {arch} slice.")
            return 1
    if required:
        print("PASS: every inspected Mach-O contains required slices: " + ", ".join(required))
    if deployment:
        print("=== MACH-O MINIMUM MACOS VERSIONS ===")
        for path, arch, version in newer:
            print(f"ABOVE TARGET {version} [{arch}] {path}")
        for path, arch in unknown:
            print(f"UNKNOWN TARGET [{arch}] {path}")
        if newer or unknown:
            print("NOTE: Ventura compatibility is not established for this bundle.")
            if strict_deployment:
                return 1
        else:
            print("PASS: all inspected Mach-O deployment targets are at or below the requested minimum.")
    return 0

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--require", choices=("arm64", "x86_64", "universal"))
    parser.add_argument("--deployment", choices=("13.0",))
    parser.add_argument("--strict-deployment", action="store_true")
    args = parser.parse_args()
    if sys.platform != "darwin" or not args.app.is_dir():
        parser.error("Run on macOS with an existing application directory")
    required = ("arm64", "x86_64") if args.require == "universal" else ((args.require,) if args.require else ())
    deployment = tuple(map(int, args.deployment.split("."))) if args.deployment else None
    raise SystemExit(audit(args.app, required, deployment, args.strict_deployment))
