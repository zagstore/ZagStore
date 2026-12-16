#!/bin/bash
# Phase 1 preparation tests: real test guest, ad-hoc signature, refusal cases. No device, no network.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
"$HERE/patcher/build.sh" "$HERE/patcher/build" >/dev/null
IPA="$("$HERE/../TestGuest/build.sh" "$WORK/guest")"
python3 - "$HERE" "$IPA" "$WORK" <<'PY'
import importlib.util, json, plistlib, struct, subprocess, sys, zipfile
from pathlib import Path
here, ipa, work = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
spec = importlib.util.spec_from_file_location('zc', here / 'zag-containers.py'); zc = importlib.util.module_from_spec(spec); spec.loader.exec_module(zc)
def check(ok, name):
    print(('PASS: ' if ok else 'FAIL: ') + name)
    if not ok: sys.exit(1)
m = zc.prepare(ipa, '-', work / 'out', 'app.zagstore.containers.test')
app = work / 'out/Applications' / m['bundleName']
exe = app / m['executable']
magic, cpu, sub, filetype = struct.unpack('<IiiI', exe.read_bytes()[:16])
check(filetype == 6, 'Guest executable converted to a dylib by LiveContainer\'s patcher')
info = plistlib.loads((app / 'LCAppInfo.plist').read_bytes())
check(info['ZagPresigned'] and info['dontSign'] and info['LCPatchRevision'] == 7 and info['LCContainers'][0]['folderName'] == info['LCDataUUID'], 'LiveContainer metadata written')
sig = subprocess.run(['codesign', '-dv', str(app / m['executable'])], capture_output=True, text=True)
check(sig.returncode == 0 and 'Identifier=app.zagstore.containers.test' in sig.stderr and not (app / '_CodeSignature').exists(), 'Guest executable signed under the host identifier')
check((work / 'out/Data/Application' / m['dataUUID'] / 'Documents').is_dir(), 'Persistent data folder seeded')
src = zipfile.ZipFile(ipa)
def variant(name, mutate):
    p = work / (name + '.ipa')
    with zipfile.ZipFile(p, 'w') as z: mutate(z, src)
    return p
def copy(z, s, skip=()):
    for i in s.infolist():
        if i.filename in skip: continue
        zi = zipfile.ZipInfo(i.filename, i.date_time); zi.external_attr = i.external_attr; zi.compress_type = zipfile.ZIP_DEFLATED
        z.writestr(zi, s.read(i.filename))
def slip(z, s): copy(z, s); z.writestr('Payload/ZagGuestProbe.app/../../evil', 'x')
def link(z, s):
    copy(z, s); i = zipfile.ZipInfo('Payload/ZagGuestProbe.app/link'); i.external_attr = (0o120777 << 16); z.writestr(i, '/etc/passwd')
def two(z, s): copy(z, s); z.writestr('Payload/Other.app/Info.plist', 'x')
def notmacho(z, s): copy(z, s, ('Payload/ZagGuestProbe.app/ZagGuestProbe',)); z.writestr('Payload/ZagGuestProbe.app/ZagGuestProbe', '#!/bin/sh\n')
def badexe(z, s):
    copy(z, s, ('Payload/ZagGuestProbe.app/Info.plist',))
    info = plistlib.loads(s.read('Payload/ZagGuestProbe.app/Info.plist')); info['CFBundleExecutable'] = '../../x'
    z.writestr('Payload/ZagGuestProbe.app/Info.plist', plistlib.dumps(info))
for name, mutate in [('Path traversal', slip), ('Symbolic link', link), ('Two apps', two), ('Non-Mach-O executable', notmacho), ('Executable outside bundle', badexe)]:
    out = work / ('o-' + name.replace(' ', ''))
    try: zc.prepare(variant(name.replace(' ', ''), mutate), '-', out, 'app.zagstore.containers.test'); check(False, name + ' refused')
    except zc.Refused as e: check(not out.exists(), name + ' refused: ' + str(e))
PY
