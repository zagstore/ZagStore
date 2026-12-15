#!/usr/bin/env python3 -I
"""Rebuild the Zag Loader 1.2.1 (6) Windows packages with the consent correction.

Only the application layer changes. Starting from the approved portable ZIP,
this script replaces ZagLoader.dll and ZagLoader.pdb with the corrected build
and adds licence notices. Every other file must stay byte-identical; the script
checks each one against portable-files-approved-570.sha256. It then writes the portable ZIP
with '/' entry names and compiles the installer with Inno Setup 7.1.1 under
Wine.

    python3 -I rebuild-consent-correction.py --approved-zip Z --dll D --pdb P \
        --licenses DIR --iss ZagLoader.iss --wine WINE --iscc 'C:\\Inno7\\ISCC.exe' --output NEW_DIR

Nothing is published.
"""
import argparse, hashlib, os, shutil, subprocess, sys, zipfile
from pathlib import Path, PurePosixPath

HERE = Path(__file__).resolve().parent
ZIP = 'ZagLoader-1.2.1-build.6-windows-x64.zip'
EXE = 'ZagLoader-1.2.1-build.6-windows-x64-unsigned.exe'
APPROVED_ZIP = 'affeb6e58fc53a3fb44b6a7daf7410bb2cf62ea15992da37662f1b520b507b55'
MARKERS = ['ZAG_LAYOUT_121_R2_20261215', 'ZAG_TITLE_TV_NOTICES_121_20261215',
           'ZAG_TRANSLATION_COLD_START_121_20261215', 'ZAG_ANALYTICS_CONSENT_121_20261215']
REPLACED = ('ZagLoader.dll', 'ZagLoader.pdb')
STAMP = (2026, 12, 15, 12, 0, 0)  # entry time for new and replaced files

sha = lambda b: hashlib.sha256(b).hexdigest()
fsha = lambda p: sha(Path(p).read_bytes())
def die(message): sys.exit('FAIL: ' + message)

a = argparse.ArgumentParser()
for name in ('approved-zip', 'dll', 'pdb', 'licenses', 'iss', 'wine', 'iscc', 'output'):
    a.add_argument('--' + name, required=True)
o = a.parse_args()
out = Path(o.output)
if out.exists(): die('choose a new output folder')

# 1. Approved package, file by file.
if fsha(o.approved_zip) != APPROVED_ZIP: die('approved ZIP checksum mismatch')
approved = dict(reversed(l.split('  ', 1)) for l in (HERE / 'portable-files-approved-570.sha256').read_text().splitlines() if l)
payload = out / 'payload'
infos = {}
with zipfile.ZipFile(o.approved_zip) as z:
    for i in z.infolist():
        n = i.filename
        pp = PurePosixPath(n)
        if '\\' in n or pp.is_absolute() or '..' in pp.parts or ':' in n: die(f'unsafe entry {n!r}')
        if n.endswith('/'): continue
        data = z.read(i)
        if approved.get(n) != sha(data): die(f'approved file differs: {n}')
        dest = payload / n
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
        infos[n] = i
if set(infos) != set(approved): die('approved inventory incomplete')
print(f'PASS: approved ZIP, {len(infos)} files match portable-files-approved-570.sha256')

# 2. Overlay: two replaced files and new licence notices only.
for name, src in zip(REPLACED, (o.dll, o.pdb)):
    shutil.copyfile(src, payload / name)
added = []
for f in sorted(Path(o.licenses).rglob('*')):
    if f.is_file():
        rel = 'licenses/' + f.relative_to(o.licenses).as_posix()
        if rel in approved: die(f'licence overlay would replace an approved file: {rel}')
        (payload / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(f, payload / rel)
        added.append(rel)
dll = (payload / 'ZagLoader.dll').read_bytes()
for m in MARKERS:
    if m.encode() not in dll and m.encode('utf-16-le') not in dll: die(f'missing revision marker {m}')
final = {p.relative_to(payload).as_posix(): fsha(p) for p in payload.rglob('*') if p.is_file()}
changed = sorted(n for n in approved if final[n] != approved[n])
if changed != sorted(REPLACED): die(f'unexpected changes: {changed}')
print('PASS: overlay changes only', ', '.join(REPLACED), 'and adds', len(added), 'licence files')

# 3. Portable ZIP with '/' names; approved entries keep their timestamps and attributes.
with zipfile.ZipFile(o.approved_zip) as z:
    dirs = sorted(i.filename for i in z.infolist() if i.filename.endswith('/'))
portable = out / ZIP
with zipfile.ZipFile(portable, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for d in dirs:
        zi = zipfile.ZipInfo(d); zi.external_attr = 0x10; z.writestr(zi, b'')
    for n in sorted(final):
        old = infos.get(n)
        zi = zipfile.ZipInfo(n, date_time=STAMP if old is None or n in REPLACED else old.date_time)
        zi.compress_type = zipfile.ZIP_DEFLATED
        if old is not None:
            zi.create_system, zi.external_attr = old.create_system, old.external_attr
        z.writestr(zi, (payload / n).read_bytes(), compresslevel=9)
with zipfile.ZipFile(portable) as z:
    if z.testzip() is not None: die('CRC error')
    names = [i.filename for i in z.infolist() if not i.filename.endswith('/')]
    if any('\\' in n for n in names) or len(names) != len(set(names)): die('bad ZIP entry names')
    if {n: sha(z.read(n)) for n in names} != final: die('ZIP contents differ from payload')
print(f'PASS: portable ZIP, {len(final)} files, "/" separators, contents equal the payload')

# 4. Installer, Inno Setup 7.1.1.
env = dict(os.environ, WINEDEBUG='-all')
def winpath(p): return 'Z:' + str(Path(p).resolve()).replace('/', '\\')
r = subprocess.run([o.wine, o.iscc, '/Q', f'/DPayload={winpath(payload)}', f'/DOutput={winpath(out)}', winpath(o.iss)],
                   env=env, capture_output=True, text=True)
if r.returncode != 0 or not (out / EXE).is_file(): die('Inno Setup failed\n' + r.stdout[-2000:] + r.stderr[-2000:])
print('PASS: installer compiled')
(out / 'SHA256SUMS.txt').write_text(f'{fsha(portable)}  {ZIP}\n{fsha(out / EXE)}  {EXE}\n')
(out / 'portable-files.sha256').write_text(''.join(f'{final[n]}  {n}\n' for n in sorted(final)))
print((out / 'SHA256SUMS.txt').read_text(), end='')
