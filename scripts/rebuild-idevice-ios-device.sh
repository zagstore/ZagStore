#!/usr/bin/env bash
set -Eeuo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
D="$ROOT/IDeviceKitten"
DEST="$D/swift/IDevice.xcframework"
[[ ! -e "$DEST" && ! -L "$DEST" ]] || { echo 'Existing XCFramework preserved; use a fresh checkout for regeneration.'; exit 1; }
[[ "$(git -C "$D" rev-parse HEAD)" == "$(git -C "$ROOT" ls-tree HEAD IDeviceKitten | awk '{print $3}')" ]]
git -C "$D" diff --quiet
export IPHONEOS_DEPLOYMENT_TARGET=16.4
export BINDGEN_EXTRA_CLANG_ARGS="--sysroot=$(xcrun --sdk iphoneos --show-sdk-path)"
export CARGO_TARGET_DIR="$D/target"
cd "$D"
cargo build --locked -p idevice-ffi --release --target aarch64-apple-ios --features obfuscate
W=$(mktemp -d "${TMPDIR:-/tmp}/zag-idevice.XXXXXXXX")
trap 'rm -rf "$W"' EXIT
mkdir "$W/headers"
cp ffi/idevice.h swift/include/module.modulemap "$W/headers/"
xcodebuild -create-xcframework -library target/aarch64-apple-ios/release/libidevice_ffi.a -headers "$W/headers" -output "$W/IDevice.xcframework"
/usr/bin/ditto "$W/IDevice.xcframework" "$DEST"
shasum -a 256 target/aarch64-apple-ios/release/libidevice_ffi.a
