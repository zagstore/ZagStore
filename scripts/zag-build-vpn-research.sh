#!/bin/bash
# Separate unsigned development artifact only; never modifies release packaging.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="${1:?Supply a new output directory}"
mkdir "$OUT"
OUT="$(cd "$OUT" && pwd)"
ID=app.zagstore.research.vpn
[[ "$(git branch --show-current)" == feature/zag-native-tunnel ]] || { echo "Use the research branch"; exit 1; }
git diff --quiet HEAD -- || { echo "Tracked changes present"; exit 1; }
for module in IDeviceKitten Zsign; do
    [ "$(git -C "$module" rev-parse HEAD)" = "$(git rev-parse "HEAD:$module")" ] || { echo "Submodule mismatch: $module"; exit 1; }
done
bash research/transport-probe/tests/check-tunnel.sh
make RPPairingCore/build/device/libzag_rppairing_core.a apple-bridge-iphoneos > "$OUT/dependencies.log" 2>&1 || { tail -40 "$OUT/dependencies.log"; exit 1; }
xcodebuild -project Feather.xcodeproj -scheme Feather -configuration Release \
    -destination generic/platform=iOS -derivedDataPath "$OUT/DerivedData" \
    -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES=NO \
    FEATHER_PRODUCT_BUNDLE_IDENTIFIER="$ID" ZAG_RELEASE_CHANNEL=nightly \
    'OTHER_SWIFT_FLAGS=$(inherited) -DZAG_VPN_RESEARCH' DSTROOT="$OUT/_build" build \
    > "$OUT/build.log" 2>&1 || { tail -60 "$OUT/build.log"; exit 1; }
APP="$OUT/Payload/Feather.app"
mkdir -p "$OUT/Payload"
apps=("$OUT"/_build/Applications/*.app)
[[ ${#apps[@]} == 1 && -d "${apps[0]}" ]] || { echo "Expected exactly one compiled app"; exit 1; }
ditto "${apps[0]}" "$APP"
[[ ! -d "$APP/PlugIns" && ! -e "$APP/embedded.mobileprovision" ]] || { echo "Unexpected extension or profile"; exit 1; }
rm -f "$APP/server.crt" "$APP/server.pem" "$APP/commonName.txt"
EXT="$APP/PlugIns/ZagTunnel.appex"
mkdir -p "$EXT"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
TUNNEL="$ROOT/research/transport-probe/tunnel"
xcrun -sdk iphoneos swiftc -O -parse-as-library -emit-executable -application-extension \
    -target arm64-apple-ios16.4 -sdk "$SDK" -module-name ZagProbeTunnel \
    "$TUNNEL/LocalPacketReflection.swift" "$TUNNEL/TunnelExperiment.swift" "$TUNNEL/PacketTunnelProvider.swift" \
    -framework Foundation -framework UIKit -framework NetworkExtension \
    -Xlinker -e -Xlinker _NSExtensionMain -o "$EXT/ZagProbeTunnel"
python3 -I scripts/zag-vpn-research-metadata.py "$APP" "$TUNNEL/Info.plist"
# This is a structural/ad-hoc development package, not a device-authorized IPA.
bash scripts/zag-check-bundle-contents.sh "$APP"
if [[ -d "$APP/Frameworks/OpenSSL.framework" ]]; then
    codesign --force --sign - --timestamp=none "$APP/Frameworks/OpenSSL.framework"
fi
codesign --force --sign - --timestamp=none "$EXT"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"
IPA="$OUT/ZagStore-VPN-Research-unsigned.ipa"
(cd "$OUT" && /usr/bin/zip -qry -X "$IPA" Payload)
unzip -tq "$IPA"
shasum -a 256 "$IPA" | tee "$IPA.sha256"
git rev-parse HEAD > "$OUT/source-commit.txt"
echo "BUILD ONLY: $IPA"
echo "Do not install or publish until separate identity and authorized provisioning are verified."
