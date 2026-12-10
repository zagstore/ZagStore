#!/bin/zsh
# Builds two unsigned research IPAs (no Xcode project, no device access):
#   build/ZagTransportLab-unsigned.ipa  and  build/ZagBenchPayload-unsigned.ipa
# Usage: ./build.sh <path to ZagStore-1.0.1.ipa>   (source of the bench payload's
# realistic resource mix; the payload never contains executable Zag Store code)
set -euo pipefail
cd "$(dirname "$0")"
REF_IPA=${1:?reference IPA path}
export IPHONEOS_DEPLOYMENT_TARGET=16.0
export RUSTFLAGS="--remap-path-prefix=$HOME=/build --remap-path-prefix=$PWD=/src"
(cd rust && cargo build --release --target aarch64-apple-ios)
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
SWIFT=(xcrun -sdk iphoneos swiftc -O -parse-as-library -target arm64-apple-ios16.0 -sdk "$SDK" -debug-prefix-map "$PWD=/src" -file-prefix-map "$PWD=/src")
rm -rf build; mkdir -p build

LAB=build/lab/Payload/ZagTransportLab.app; mkdir -p $LAB
"${SWIFT[@]}" -import-objc-header app/ZagTransportLab-Bridging.h app/LabApp.swift \
  -L rust/target/aarch64-apple-ios/release -lzag_transport_lab -lc++ -lresolv -lz \
  -framework Security -framework SystemConfiguration -framework CoreImage \
  -Xlinker -dead_strip -o $LAB/ZagTransportLab
xcrun strip -x $LAB/ZagTransportLab
plutil -convert binary1 -o $LAB/Info.plist app/Info.plist; printf 'APPL????' > $LAB/PkgInfo
(cd build/lab && /usr/bin/zip -qry -X ../ZagTransportLab-unsigned.ipa Payload)

PAY=build/payload/Payload/ZagBenchPayload.app; mkdir -p $PAY/BenchData
"${SWIFT[@]}" bench-payload/PayloadApp.swift -o $PAY/ZagBenchPayload
xcrun strip -x $PAY/ZagBenchPayload
plutil -convert binary1 -o $PAY/Info.plist bench-payload/Info.plist; printf 'APPL????' > $PAY/PkgInfo
# Realistic data mix taken from the reference IPA. Mach-O files get their
# first 16 bytes zeroed so they are inert data (never treated as code), with
# the same size and compressibility.
REF=build/ref; mkdir -p $REF; unzip -q "$REF_IPA" -d $REF
APP=$(find $REF/Payload -maxdepth 1 -name '*.app' | head -1)
python3 -I - "$APP" "$PAY/BenchData" <<'PY'
import os, sys, shutil
src, dst = sys.argv[1], sys.argv[2]
picks = {"Assets.car": "assets.bin", "ZagSplashCinematic.mp4": "media.bin", "Frameworks/OpenSSL.framework/OpenSSL": "library.bin"}
exe = __import__("plistlib").load(open(os.path.join(src, "Info.plist"), "rb"))["CFBundleExecutable"]
picks[exe] = "code.bin"
for rel, name in picks.items():
    data = bytearray(open(os.path.join(src, rel), "rb").read())
    if data[:4] in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xce\xfa\xed\xfe"):
        data[:16] = bytes(16)
    open(os.path.join(dst, name), "wb").write(data)
PY
rm -rf $REF
(cd build/payload && /usr/bin/zip -qry -X ../ZagBenchPayload-unsigned.ipa Payload)
shasum -a 256 build/*.ipa
