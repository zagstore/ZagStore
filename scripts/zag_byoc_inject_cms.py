"""Test helper: copy a thin 64-bit Mach-O and put a CMS blob in slot 0x10000
of its code signature superblob, appended at the end of the file.
    python3 -I zag_byoc_inject_cms.py BINARY CMS OUT"""
import struct, sys

binary, cms_path, out = sys.argv[1:4]
data = bytearray(open(binary, "rb").read())
cms = open(cms_path, "rb").read()
assert struct.unpack_from("<I", data, 0)[0] == 0xFEEDFACF
ncmds = struct.unpack_from("<I", data, 16)[0]
at = 32
for _ in range(ncmds):
    cmd, size = struct.unpack_from("<II", data, at)
    if cmd == 0x1D:
        offset, length = struct.unpack_from("<II", data, at + 8)
        blob = bytes(data[offset:offset + length])
        magic, total, count = struct.unpack_from(">III", blob, 0)
        assert magic == 0xFADE0CC0
        # An ad-hoc signature already has an empty CMS slot; replace it.
        index = [e for e in (struct.unpack_from(">II", blob, 12 + 8 * i) for i in range(count)) if e[0] != 0x10000]
        body = blob[12 + 8 * count:total]
        header = 12 + 8 * (len(index) + 1)
        entries = [(t, o + 8) for t, o in index] + [(0x10000, header + len(body))]
        wrapper = struct.pack(">II", 0xFADE0B01, 8 + len(cms)) + cms
        new = struct.pack(">III", 0xFADE0CC0, header + len(body) + len(wrapper), len(index) + 1)
        new += b"".join(struct.pack(">II", t, o) for t, o in entries) + body + wrapper
        start = (len(data) + 15) & ~15
        data += bytes(start - len(data)) + new
        struct.pack_into("<II", data, at + 8, start, len(new))
        break
    at += size
else:
    sys.exit("no LC_CODE_SIGNATURE")
open(out, "wb").write(data)
