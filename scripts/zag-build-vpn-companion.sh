#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PRIMARY="${1:?Supply the verified universal IPA}"
OUTPUT="${2:?Supply the new VPN edition IPA}"

[[ -f "$PRIMARY" ]]
[[ ! -e "$OUTPUT" ]]

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

EXT="$WORK/ZagTunnel.appex"
mkdir -p "$EXT"

python3 - "$PRIMARY" "$EXT/Info.plist" <<'PY'
import plistlib
import sys
import zipfile
from pathlib import Path

with zipfile.ZipFile(sys.argv[1]) as z:
    host = plistlib.loads(
        z.read("Payload/Feather.app/Info.plist")
    )

assert host["CFBundleIdentifier"] == "app.zagstore.ios"

template = Path("ZagTunnel/Info.plist").read_text()

for key, value in {
    "PARENT": host["CFBundleIdentifier"],
    "VERSION": host["CFBundleShortVersionString"],
    "BUILD": host["CFBundleVersion"]
}.items():
    template = template.replace("$(" + key + ")", str(value))

ext = plistlib.loads(template.encode())

assert ext["MinimumOSVersion"] == host["MinimumOSVersion"]
assert ext["UIDeviceFamily"] == host["UIDeviceFamily"]

Path(sys.argv[2]).write_bytes(
    plistlib.dumps(ext, fmt=plistlib.FMT_BINARY)
)
PY

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"

xcrun -sdk iphoneos swiftc \
    -O \
    -parse-as-library \
    -emit-executable \
    -application-extension \
    -target arm64-apple-ios16.4 \
    -sdk "$SDK" \
    -module-name ZagTunnel \
    Feather/Utilities/ZagVPNConfiguration.swift \
    ZagTunnel/PacketTunnelProvider.swift \
    -framework Foundation \
    -framework NetworkExtension \
    -Xlinker -e \
    -Xlinker _NSExtensionMain \
    -o "$EXT/ZagTunnel"

chmod 755 "$EXT/ZagTunnel"
chmod 644 "$EXT/Info.plist"

[[ "$(xcrun lipo -archs "$EXT/ZagTunnel")" == arm64 ]]

xcrun vtool -show-build "$EXT/ZagTunnel"

python3 scripts/zag_vpn_release_pair.py \
    create "$PRIMARY" "$EXT" "$OUTPUT"

unzip -tq "$OUTPUT"
bash scripts/zag-check-bundle-contents.sh "$OUTPUT"

echo "PASS: Unsigned VPN companion packaged"
echo "No certificate or provisioning profile used."
