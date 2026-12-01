"""Writes the IPA archive safety fixtures (scripts/test-zag-ipa-archive-safety.sh).

Usage: python3 -I zag_ipa_archive_fixtures.py OUT_DIR

Each fixture is named accept-*.ipa or reject-*.ipa. Standard library only.
The oversized fixtures declare ZIP64 sizes in the central directory without
any data: the validator reads only the directory, so no large file is made.
"""
import struct
import sys
import zipfile
from pathlib import Path

OUT = Path(sys.argv[1])
OUT.mkdir(parents=True, exist_ok=True)
APP = "Payload/App.app/"
PLIST = b"<?xml version='1.0'?><plist version='1.0'><dict/></plist>"
GIB = 1024 ** 3


def archive(name, entries):
    """entries: (path, data) files, (path, None) folders, (path, ("link", target)) links."""
    with zipfile.ZipFile(OUT / f"{name}.ipa", "w", zipfile.ZIP_DEFLATED) as z:
        for path, data in entries:
            info = zipfile.ZipInfo(path, date_time=(2026, 12, 1, 0, 0, 0))
            info.create_system = 3
            if isinstance(data, tuple):
                info.external_attr = (0o120777 << 16)
                z.writestr(info, data[1].encode())
            elif data is None:
                info.external_attr = (0o040755 << 16) | 0x10
                z.writestr(info, b"")
            else:
                info.external_attr = (0o100644 << 16)
                z.writestr(info, data)


def forged(name, sizes):
    """Stored entries whose central directory declares ZIP64 sizes."""
    local, central = bytearray(), bytearray()
    for index, size in enumerate(sizes):
        path = f"{APP}asset{index}.bin".encode()
        offset = len(local)
        local += struct.pack("<IHHHHHIIIHH", 0x04034B50, 45, 0, 0, 0, 0x5A21, 0,
                             0xFFFFFFFF, 0xFFFFFFFF, len(path), 20) + path
        local += struct.pack("<HHQQ", 0x0001, 16, size, 0)
        central += struct.pack("<IHHHHHHIIIHHHHHII", 0x02014B50, (3 << 8) | 45, 45, 0, 0, 0, 0x5A21, 0,
                               0xFFFFFFFF, 0xFFFFFFFF, len(path), 28, 0, 0, 0, 0o100644 << 16, 0xFFFFFFFF) + path
        central += struct.pack("<HHQQQ", 0x0001, 24, size, 0, offset)
    end = struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, len(sizes), len(sizes), len(central), len(local), 0)
    (OUT / f"{name}.ipa").write_bytes(bytes(local + central + end))


base = [(APP, None), (APP + "Info.plist", PLIST), (APP + "Frameworks/", None), (APP + "Frameworks/A.dylib", b"\0" * 64)]

# Accepted.
archive("accept-plain", base)
archive("accept-safe-link", base + [(APP + "Current", ("link", "Frameworks")), (APP + "Alias.plist", ("link", "./Info.plist")),
                                    (APP + "Frameworks/Up.plist", ("link", "../Info.plist"))])
archive("accept-dots-in-names", base + [(APP + "..data", b"x"), (APP + "name..plist", b"x"), (APP + ".hidden", b"x")])
forged("accept-large-entries", [7 * GIB, 7 * GIB])

# Path traversal and absolute paths.
archive("reject-parent-first", [("../evil", b"x")])
archive("reject-parent-nested", base + [("Payload/../../evil", b"x")])
archive("reject-parent-backslash", base + [("Payload\\..\\..\\evil", b"x")])
archive("reject-dot-segment", base + [("Payload/./App.app/x", b"x")])
archive("reject-absolute", base + [("/etc/evil", b"x")])
archive("reject-absolute-backslash", base + [("\\etc\\evil", b"x")])
archive("reject-drive-letter", base + [("C:/evil", b"x")])
archive("reject-drive-letter-backslash", base + [("c:\\evil", b"x")])
# zipfile cuts names at a NUL, so the byte is written into both headers.
archive("reject-nul-in-name", base + [(APP + "a_NUL_b", b"x")])
nul = OUT / "reject-nul-in-name.ipa"
assert nul.read_bytes().count(b"a_NUL_b") == 2
nul.write_bytes(nul.read_bytes().replace(b"a_NUL_b", b"a\0\0\0\0\0b"))
archive("reject-empty-name", base + [("", b"x")])

# Unsafe symbolic links.
archive("reject-link-absolute", base + [(APP + "passwd", ("link", "/etc/passwd"))])
archive("reject-link-escapes", base + [(APP + "out", ("link", "../../../etc"))])
archive("reject-link-escapes-just", base + [(APP + "out", ("link", "../../.."))])
archive("reject-link-backslash-escape", base + [(APP + "out", ("link", "..\\..\\..\\etc"))])
archive("reject-link-drive", base + [(APP + "out", ("link", "C:/Windows"))])
archive("reject-link-empty", base + [(APP + "empty", ("link", ""))])
archive("reject-link-too-long", base + [(APP + "long", ("link", "a/" * 600))])
archive("reject-through-link", base + [(APP + "Current", ("link", "Frameworks")), (APP + "Current/evil", b"x")])
archive("reject-through-link-before", base + [(APP + "Current/evil", b"x"), (APP + "Current", ("link", "Frameworks"))])
archive("reject-through-link-deep", base + [(APP + "L", ("link", "Frameworks")), (APP + "L/a/b/c", b"x")])

# Oversized entries and aggregate extraction (default limits: 8 GiB, 16 GiB).
forged("reject-entry-over-limit", [9 * GIB])
forged("reject-aggregate-over-limit", [6 * GIB, 6 * GIB, 6 * GIB])
forged("reject-aggregate-overflow", [8 * GIB] + [8 * GIB] + [1])

# Structure.
(OUT / "reject-not-a-zip.ipa").write_bytes(b"not a zip archive")
with zipfile.ZipFile(OUT / "reject-empty.ipa", "w"):
    pass
print(len(list(OUT.glob("*.ipa"))))
