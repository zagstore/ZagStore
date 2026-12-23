#!/usr/bin/env python3
"""Reject archives that the Windows Zag Loader cannot safely stage."""
import re
import stat
import sys
import zipfile
from pathlib import PurePosixPath


def check_component(name):
    stem = name.split('.', 1)[0].rstrip(' ').upper()
    return (not name.endswith((' ', '.'))
            and not any(c in '<>:"|?*' or ord(c) < 32 for c in name)
            and stem not in {'CON', 'PRN', 'AUX', 'NUL', 'CONIN$', 'CONOUT$'}
            and not re.fullmatch(r'(?:COM|LPT)[0-9¹²³]', stem)
            and len(name.encode('utf-16-le')) // 2 <= 255)


def verify_windows_archive(path):
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        if len(entries) > 100_000 or sum(e.file_size for e in entries) > 2 * 1024**3:
            raise ValueError(f'{path}: archive exceeds Loader staging bounds')
        seen = set()
        tree = {}
        for item in entries:
            raw = item.filename
            relative = PurePosixPath(raw)
            parts = raw.rstrip('/').split('/')
            kind = stat.S_IFMT(item.external_attr >> 16)
            if not (raw and raw == item.orig_filename and '\\' not in raw
                    and not relative.is_absolute() and all(p not in ('', '.', '..') for p in parts)
                    and kind in (0, stat.S_IFREG, stat.S_IFDIR)
                    and all(check_component(p) for p in parts)):
                raise ValueError(f'{path}: unsafe Windows IPA entry {raw!r}')
            key = str(relative).casefold()
            if key in seen:
                raise ValueError(f'{path}: duplicate IPA entry {raw!r}')
            seen.add(key)
            for i in range(1, len(parts) + 1):
                spelling = '/'.join(parts[:i])
                node = spelling.casefold()
                is_dir = i < len(parts) or item.is_dir()
                value = (spelling, is_dir)
                if node in tree and tree[node] != value:
                    raise ValueError(f'{path}: conflicting Windows path {spelling!r}')
                tree[node] = value
    print(f'PASS: Windows archive compatibility: {path}', flush=True)


if __name__ == '__main__':
    if len(sys.argv) < 2:
        raise SystemExit('Usage: zag-check-windows-ipa.py IPA [IPA ...]')
    for path in sys.argv[1:]:
        verify_windows_archive(path)
