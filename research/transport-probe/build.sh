#!/bin/zsh
# Builds an unsigned research IPA. No Xcode project, no device interaction.
set -euo pipefail
cd "$(dirname "$0")"
export IPHONEOS_DEPLOYMENT_TARGET=16.0
# Keep local paths out of the binary.
export RUSTFLAGS="--remap-path-prefix=$HOME=/build --remap-path-prefix=$PWD=/src"
(cd rust && cargo build --release --target aarch64-apple-ios)
OUT=build
typeset -a VPN_FLAGS
VPN_FLAGS=()
if [[ "${ZAG_PROBE_TUNNEL:-0}" == 1 ]]; then
  OUT=build-tunnel
  VPN_FLAGS=(-D ZAG_PROBE_TUNNEL app/ProbeVPN.swift tunnel/TunnelExperiment.swift -framework NetworkExtension)
fi
rm -rf "$OUT"; mkdir -p "$OUT/Payload/ZagTransportProbe.app"
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun -sdk iphoneos swiftc -O -parse-as-library -debug-prefix-map "$PWD=/src" -file-prefix-map "$PWD=/src" -target arm64-apple-ios16.0 -sdk "$SDK" \
  -import-objc-header app/ZagTransportProbe-Bridging.h app/ProbeEndpoints.swift app/ProbeApp.swift "${VPN_FLAGS[@]}" \
  -L rust/target/aarch64-apple-ios/release -lzag_transport_probe -lc++ -lresolv \
  -framework Security -framework SystemConfiguration \
  -Xlinker -dead_strip -o $OUT/Payload/ZagTransportProbe.app/ZagTransportProbe
xcrun strip -x $OUT/Payload/ZagTransportProbe.app/ZagTransportProbe
plutil -convert binary1 -o $OUT/Payload/ZagTransportProbe.app/Info.plist app/Info.plist
printf 'APPL????' > $OUT/Payload/ZagTransportProbe.app/PkgInfo
if [[ "${ZAG_PROBE_TUNNEL:-0}" == 1 ]]; then
  APP="$OUT/Payload/ZagTransportProbe.app"
  EXT="$APP/PlugIns/ZagProbeTunnel.appex"
  mkdir -p "$EXT"
  plutil -replace CFBundleShortVersionString -string 0.3.6 "$APP/Info.plist"
  plutil -replace CFBundleVersion -string 9 "$APP/Info.plist"
  xcrun -sdk iphoneos swiftc -O -parse-as-library -emit-executable -application-extension \
    -target arm64-apple-ios16.0 -sdk "$SDK" -module-name ZagProbeTunnel \
    tunnel/LocalPacketReflection.swift tunnel/TunnelExperiment.swift tunnel/PacketTunnelProvider.swift \
    -framework Foundation -framework UIKit -framework NetworkExtension \
    -Xlinker -e -Xlinker _NSExtensionMain -o "$EXT/ZagProbeTunnel"
  plutil -convert binary1 -o "$EXT/Info.plist" tunnel/Info.plist
  plutil -lint "$APP/Info.plist" "$EXT/Info.plist"
fi
(cd $OUT && /usr/bin/zip -qry -X ZagTransportProbe-unsigned.ipa Payload)
shasum -a 256 $OUT/ZagTransportProbe-unsigned.ipa
