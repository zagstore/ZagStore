#!/usr/bin/env python3 -I
"""Repackage the Windows portable ZIP with standard '/' entry paths, contents untouched.

python3 -I repack-windows-zip.py <downloads-dir> <out-dir>

<downloads-dir> must hold the original ZIP, the installer and SHA256SUMS.txt (CRLF accepted).
<out-dir> (new) receives:
  original/ZagLoader-1.2.1-build.6-windows-x64.zip   byte-identical backup
  ZagLoader-1.2.1-build.6-windows-x64.zip            repackaged
  ZagLoader-1.2.1-build.6-windows-x64-unsigned.exe   byte-identical copy
  SHA256SUMS.txt                                     updated inventory (LF)
  portable-files.sha256                              per-file digests (identical before/after)
"""
import hashlib, shutil, sys, zipfile
from pathlib import Path, PurePosixPath

ZIP = 'ZagLoader-1.2.1-build.6-windows-x64.zip'
EXE = 'ZagLoader-1.2.1-build.6-windows-x64-unsigned.exe'
src, out = Path(sys.argv[1]), Path(sys.argv[2])
sha = lambda b: hashlib.sha256(b).hexdigest()
fsha = lambda p: sha(Path(p).read_bytes())
def die(m): sys.exit('FAIL: ' + m)

sums = {l.split()[1]: l.split()[0] for l in (src / 'SHA256SUMS.txt').read_text().replace('\r', '').splitlines() if l.strip()}
for n in (ZIP, EXE):
    if fsha(src / n) != sums.get(n): die(f'{n} does not match SHA256SUMS.txt')
print('original ZIP and installer match SHA256SUMS.txt')

def inventory(path, allow_backslash):
    files, dirs = {}, set()
    with zipfile.ZipFile(path) as z:
        if z.testzip() is not None: die(f'CRC error in {path}')
        for i in z.infolist():
            if '\\' in i.filename and not allow_backslash: die(f'backslash entry {i.filename!r}')
            name = i.filename.replace('\\', '/')
            pp = PurePosixPath(name)
            if pp.is_absolute() or '..' in pp.parts or ':' in name: die(f'unsafe entry {name!r}')
            if name.endswith('/'): dirs.add(name); continue
            if name in files: die(f'duplicate entry {name!r}')
            files[name] = (sha(z.read(i)), i)
    return files, dirs

before, before_dirs = inventory(src / ZIP, True)
out.mkdir(parents=True, exist_ok=False); (out / 'original').mkdir()
shutil.copy2(src / ZIP, out / 'original' / ZIP)
if fsha(out / 'original' / ZIP) != sums[ZIP]: die('backup copy differs')

with zipfile.ZipFile(src / ZIP) as zin, zipfile.ZipFile(out / ZIP, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as zout:
    for d in sorted(before_dirs):
        zi = zipfile.ZipInfo(d); zi.external_attr = 0x10; zout.writestr(zi, b'')
    for name in sorted(before):
        o = before[name][1]
        zi = zipfile.ZipInfo(name, date_time=o.date_time)
        zi.compress_type = zipfile.ZIP_DEFLATED; zi.create_system = o.create_system; zi.external_attr = o.external_attr
        zout.writestr(zi, zin.read(o), compresslevel=9)

after, after_dirs = inventory(out / ZIP, False)
if set(before) != set(after) or before_dirs != after_dirs: die('entry set changed')
bad = [n for n in before if before[n][0] != after[n][0]]
if bad: die(f'content changed: {bad[:5]}')
shutil.copy2(src / EXE, out / EXE)
if fsha(out / EXE) != sums[EXE]: die('installer copy differs')
(out / 'portable-files.sha256').write_text(''.join(f'{before[n][0]}  {n}\n' for n in sorted(before)))
(out / 'SHA256SUMS.txt').write_text(f'{fsha(out / ZIP)}  {ZIP}\n{sums[EXE]}  {EXE}\n')
print(f'PASS: {len(after)} files, {len(after_dirs)} directories; every file digest identical before/after; no backslash paths')
print((out / 'SHA256SUMS.txt').read_text(), end='')
