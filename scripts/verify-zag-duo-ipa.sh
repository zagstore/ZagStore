#!/bin/bash
set -euo pipefail
[[ $# == 2 ]] || { echo "Usage: $0 <public-unsigned.ipa> <build.log>" >&2; exit 2; }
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

# Validate the actual compilation, not just SDK metadata.
python3 - "$2" <<'CHECK'
import re
import sys
from pathlib import Path

log = Path(sys.argv[1]).read_text(errors="replace")
lines = log.splitlines()

assert "** BUILD SUCCEEDED **" in log, "Build did not succeed"

commands = [
    line for line in lines
    if "builtin-Swift-Compilation --" in line
    and "-module-name Feather " in line
]

assert commands, "Missing Feather compiler invocation"

for flag in ("ZAG_FOLDABLE_SDK", "ZAG_BYOC_HANDOFF"):
    assert all(
        re.search(r"(?:^|\s)-D\s*" + flag + r"\b", line)
        for line in commands
    ), f"Missing compiler flag: {flag}"
    print("PASS: Actual Feather compiler flag:", flag)

assert any(
    line.startswith("SwiftCompile normal arm64")
    and "ZagFoldableDisplay.swift" in line
    for line in lines
), "Foldable implementation not compiled"

print("PASS: Native foldable implementation compiled for ARM64")
CHECK

# Symbols provide supplementary evidence. Optimised Swift
# does not guarantee preservation of individual API names.
xcrun nm -u "$WORK/executable" > "$WORK/symbols" 2>/dev/null || true
xcrun swift-demangle < "$WORK/symbols" > "$WORK/demangled" 2>/dev/null || true

for marker in onHingeChange toolbarVerticalBehavior; do
    if grep -qi "$marker" "$WORK/demangled"; then
        echo "PASS: Linked symbol evidence: $marker"
    else
        echo "NOTE: No literal $marker symbol in optimised executable"
    fi
done

echo "PASS: Native SDK and compilation verified"
echo "NOTE: Physical Duo layout verification remains required"
