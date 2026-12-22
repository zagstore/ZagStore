#!/usr/bin/env python3
"""Production gate: no laboratory import or security-test code in a release.

Scans every file of a built Zag Store app (executables, frameworks, the
LiveProcess extension, resources) for markers that only laboratory builds
(ZAG_RUNTIME_LAB_LEGACY_IMPORT, ZAG_RUNTIME_SECURITY_LAB) compile in. Any
match fails the gate. Usage: zag-check-production-exclusions.py <Feather.app>
"""
import sys
from pathlib import Path

# Each marker exists only inside a laboratory #if. Generic prefixes such as
# com.cwd43.gu29 are used by production code too, so the gate names the lab
# identity exactly.
MARKERS = [
    b"Import Signed Lab Package",
    b"LABORATORY IMPORT",
    b"ZagRuntimeLabLegacyImport",
    b"ZagLab.",
    b"zaglab-",
    b"Security Lab",
    b"ZagSecurityLab",
    b"com.cwd43.gu29.FTB8PRW638",
    b"ZagLab-synthetic",
    b"enableLaboratoryPresentation",
]


def scan(app):
    found = []
    files = [p for p in Path(app).rglob("*") if p.is_file() and not p.is_symlink()]
    if not files:
        raise SystemExit(f"FAIL: {app} has no files")
    for path in files:
        data = path.read_bytes()
        for marker in MARKERS:
            # UTF-8 (Swift, C strings) and UTF-16LE (Objective-C non-ASCII literals).
            if marker in data or marker.decode().encode("utf-16-le") in data:
                found.append((str(path.relative_to(app)), marker.decode()))
    return files, found


def main(argv):
    if len(argv) != 2 or not Path(argv[1]).is_dir():
        print(__doc__.strip().splitlines()[-1], file=sys.stderr)
        return 64
    files, found = scan(argv[1])
    for path, marker in found:
        print(f"FAIL: laboratory marker {marker!r} in {path}")
    if found:
        return 1
    print(f"PASS: no laboratory import or security-test markers in {len(files)} files")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
