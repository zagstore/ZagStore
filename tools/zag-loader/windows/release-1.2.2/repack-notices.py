#!/usr/bin/env python3 -I
"""Zag Loader 1.2.2 (7) for Windows: add the missing licence notices to the approved r4 packages.

The r4 packages (CI run 51205407520, source 7941ee7b) were accepted on devices but lack five
licence files that 1.2.1 shipped. Nothing is rebuilt: every one of the 570 r4 files must stay
byte-identical (portable-files-r4-570.sha256). This script only adds

  licenses/README.txt, licenses/libplist-LGPL-NOTICE.txt, licenses/Rust-crates-NOTICES.txt,
  licenses/Rust-crates.tsv (this folder) and licenses/InnoSetup-LICENSE.txt (the licence of the
  Inno Setup 6.7.3 that compiles the installer, as for r4)

and writes the portable ZIP with '/' entry names. The workflow then compiles the installer from
the payload with the same ZagLoader.iss and Inno Setup 6.7.3 as r4.

    python -I repack-notices.py --r4 DIR --inno-license FILE --payload NEW_DIR --output NEW_DIR
"""
import argparse, hashlib, sys, zipfile
from pathlib import Path, PurePosixPath

HERE = Path(__file__).resolve().parent
ZIP = 'ZagLoader-1.2.2-build.7-windows-x64.zip'
EXE = 'ZagLoader-1.2.2-build.7-windows-x64-unsigned.exe'
R4 = {ZIP: '0a5ea00afd2b080b24ec15b4d6bc81d6bc3d92ec9ae46102d8e2395d8754baf9',
      EXE: 'ea8d6b948dfbbb7964bb89cc9e31ac496db845712ad8c6ede696c481fb31f99a'}
ADDED = ['licenses/README.txt', 'licenses/libplist-LGPL-NOTICE.txt', 'licenses/Rust-crates-NOTICES.txt',
         'licenses/Rust-crates.tsv', 'licenses/InnoSetup-LICENSE.txt']
STAMP = (2026, 12, 23, 12, 0, 0)

sha = lambda b: hashlib.sha256(b).hexdigest()
def die(message): sys.exit('FAIL: ' + message)

a = argparse.ArgumentParser()
for name in ('r4', 'inno-license', 'payload', 'output'):
    a.add_argument('--' + name, required=True, type=Path)
o = a.parse_args()

for name, want in R4.items():
    if sha((o.r4 / name).read_bytes()) != want: die(f'{name} is not the approved r4 package')
approved = {l[66:]: l[:64] for l in (HERE / 'portable-files-r4-570.sha256').read_text().splitlines() if l.strip()}
if len(approved) != 570: die('approved inventory must list 570 files')

o.payload.mkdir(parents=True, exist_ok=False); o.output.mkdir(parents=True, exist_ok=False)
with zipfile.ZipFile(o.r4 / ZIP) as z:
    if z.testzip() is not None: die('CRC error in the r4 ZIP')
    infos = [i for i in z.infolist()]
    files = {i.filename: i for i in infos if not i.filename.endswith('/')}
    dirs = [i.filename for i in infos if i.filename.endswith('/')]
    if set(files) != set(approved): die('r4 ZIP entries differ from the approved inventory')
    for n, i in files.items():
        pp = PurePosixPath(n)
        if '\\' in n or pp.is_absolute() or '..' in pp.parts or ':' in n: die(f'unsafe entry {n!r}')
        data = z.read(i)
        if sha(data) != approved[n]: die(f'r4 file differs from the approved inventory: {n}')
        (o.payload / n).parent.mkdir(parents=True, exist_ok=True); (o.payload / n).write_bytes(data)
print(f'PASS: r4 ZIP and installer are the approved packages; {len(files)} files match the inventory')

sources = {n: HERE / 'licenses' / n.removeprefix('licenses/') for n in ADDED[:-1]} | {ADDED[-1]: o.inno_license}
for n, src in sources.items():
    if n in approved or (o.payload / n).exists(): die(f'would replace an existing file: {n}')
    data = src.read_bytes()
    if not data.strip(): die(f'empty licence file {src}')
    (o.payload / n).write_bytes(data)
final = {p.relative_to(o.payload).as_posix(): sha(p.read_bytes()) for p in o.payload.rglob('*') if p.is_file()}
if set(final) != set(approved) | set(ADDED) or any(final[n] != approved[n] for n in approved):
    die('payload is not exactly r4 plus the five licence files')
print('PASS: payload = the 570 r4 files unchanged + ' + ', '.join(ADDED))

portable = o.output / ZIP
with zipfile.ZipFile(portable, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for d in dirs:
        zi = zipfile.ZipInfo(d); zi.external_attr = 0x10; z.writestr(zi, b'')
    for n in sorted(final):
        old = files.get(n)
        zi = zipfile.ZipInfo(n, date_time=old.date_time if old else STAMP)
        zi.compress_type = zipfile.ZIP_DEFLATED
        if old is not None: zi.create_system, zi.external_attr = old.create_system, old.external_attr
        z.writestr(zi, (o.payload / n).read_bytes(), compresslevel=9)
with zipfile.ZipFile(portable) as z:
    if z.testzip() is not None: die('CRC error')
    names = [i.filename for i in z.infolist() if not i.filename.endswith('/')]
    if any('\\' in n for n in names) or len(names) != len(set(names)): die('bad ZIP entry names')
    if {n: sha(z.read(n)) for n in names} != final: die('ZIP contents differ from the payload')
(o.output / 'portable-files.sha256').write_text(''.join(f'{final[n]}  {n}\n' for n in sorted(final)))
print(f'PASS: portable ZIP, {len(final)} files, "/" separators, contents equal the payload')
