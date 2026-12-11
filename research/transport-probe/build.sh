#!/bin/zsh
# Builds an unsigned research IPA. No Xcode project, no device interaction.
set -euo pipefail
cd "$(dirname "$0")"
export IPHONEOS_DEPLOYMENT_TARGET=16.0
# Keep local paths out of the binary.
export RUSTFLAGS="--remap-path-prefix=$HOME=/build --remap-path-prefix=$PWD=/src"
(cd rust && cargo build --release --target aarch64-apple-ios)
OUT=build; rm -rf $OUT; mkdir -p $OUT/Payload/ZagTransportProbe.app
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun -sdk iphoneos swiftc -O -parse-as-library -debug-prefix-map "$PWD=/src" -file-prefix-map "$PWD=/src" -target arm64-apple-ios16.0 -sdk "$SDK" \
  -import-objc-header app/ZagTransportProbe-Bridging.h app/ProbeEndpoints.swift app/ProbeApp.swift \
  -L rust/target/aarch64-apple-ios/release -lzag_transport_probe -lc++ -lresolv \
  -framework Security -framework SystemConfiguration \
  -Xlinker -dead_strip -o $OUT/Payload/ZagTransportProbe.app/ZagTransportProbe
xcrun strip -x $OUT/Payload/ZagTransportProbe.app/ZagTransportProbe
plutil -convert binary1 -o $OUT/Payload/ZagTransportProbe.app/Info.plist app/Info.plist
printf 'APPL????' > $OUT/Payload/ZagTransportProbe.app/PkgInfo
(cd $OUT && /usr/bin/zip -qry -X ZagTransportProbe-unsigned.ipa Payload)
shasum -a 256 $OUT/ZagTransportProbe-unsigned.ipa
