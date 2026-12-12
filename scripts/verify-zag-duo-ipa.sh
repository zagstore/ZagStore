#!/bin/bash
set -euo pipefail
[[ $# == 1 ]] || { echo "Usage: $0 <public-unsigned.ipa>" >&2; exit 2; }
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
python3 - "$1" "$WORK/executable" <<'CHECK'
import sys, zipfile, plistlib, re
from pathlib import Path
with zipfile.ZipFile(sys.argv[1]) as z:
    names=[n for n in z.namelist() if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist',n)]
    assert len(names)==1, 'Expected one main app'
    p=plistlib.loads(z.read(names[0])); root=names[0].rsplit('/',1)[0]
    assert p['CFBundleIdentifier']=='app.zagstore.ios', 'Not the public app identity'
    assert p['MinimumOSVersion']=='16.4', 'Minimum OS changed'
    sdk=re.fullmatch(r'iphoneos(\d+)\.(\d+)(?:\.\d+)?',p.get('DTSDKName',''))
    assert sdk and tuple(map(int,sdk.groups())) >= (27,1), 'FAIL: native Duo SDK not present'
    assert not any('/ZagTunnel.appex/' in n for n in z.namelist()), 'Universal public IPA unexpectedly contains ZagTunnel'
    Path(sys.argv[2]).write_bytes(z.read(root+'/'+p['CFBundleExecutable']))
    print('PASS: public bundle, minimum iOS, SDK metadata, extension-free packaging')
CHECK
xcrun vtool -show-build "$WORK/executable" > "$WORK/build"
cat "$WORK/build"
python3 - "$WORK/build" <<'CHECK'
import re,sys
s=open(sys.argv[1]).read(); versions=re.findall(r'^\s*sdk\s+(\d+)\.(\d+)',s,re.M)
assert versions and all(tuple(map(int,v)) >= (27,1) for v in versions), 'FAIL: Mach-O SDK older than 27.1'
CHECK
xcrun nm -u "$WORK/executable" > "$WORK/symbols" 2>/dev/null || true
strings "$WORK/executable" >> "$WORK/symbols"
grep -qi 'onHingeChange' "$WORK/symbols" || { echo 'STOP: no native hinge API marker; inspect CI compiler/linker output'; exit 1; }
grep -qi 'toolbarVerticalBehavior' "$WORK/symbols" || { echo 'STOP: no vertical toolbar API marker; inspect CI compiler/linker output'; exit 1; }
echo 'PASS: native hinge and vertical toolbar markers in actual IPA (physical layout still requires testing)'
