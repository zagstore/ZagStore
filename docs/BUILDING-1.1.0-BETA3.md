# Building Zag Store 1.1.0 Beta 3 (build 16)

These are the exact steps used to compile the published Beta 3 IPAs from this
tag (`v1.1.0-beta.3`). The release IPAs are unsigned; each install route signs
them on the user's behalf.

## Toolchain

- macOS on Apple silicon (arm64)
- Xcode 27.2 (27B52), iOS SDK 27.2: required for native foldable-display (Duo) support
- Rust stable, with the `aarch64-apple-ios` target

## Source

```sh
git clone https://github.com/zagstore/ZagStore.git
cd ZagStore
git checkout v1.1.0-beta.3
git submodule update --init --recursive
```

The submodules are pinned to these commits:

| Path | Repository | Licence |
| --- | --- | --- |
| `Zsign` | https://github.com/zagorskey/Zsign-Zag | see `Zsign/LICENSE*` |
| `IDeviceKitten` | https://github.com/zagorskey/IDeviceKit-Zag | see the submodule |
| `ZagContainers/LiveContainer` | https://github.com/zagstore/ZagContainers-LiveContainer (modified LiveContainer; `ZAG-CHANGES.md`) | AGPL-3.0 |
| `ZagContainers/LiveContainer/litehook` | https://github.com/zagstore/ZagContainers-litehook (modified litehook; `ZAG-CHANGES.md`) | MIT |

## Native dependencies

```sh
rustup target add aarch64-apple-ios
(cd IDeviceKitten/ffi && \
  BINDGEN_EXTRA_CLANG_ARGS="--sysroot=$(xcrun --sdk iphoneos --show-sdk-path)" \
  IPHONEOS_DEPLOYMENT_TARGET=16.4 \
  cargo build --release --target aarch64-apple-ios --features obfuscate)
cp IDeviceKitten/ffi/idevice.h IDeviceKitten/swift/include/idevice.h
rm -rf IDeviceKitten/swift/IDevice.xcframework
xcodebuild -create-xcframework \
  -library IDeviceKitten/target/aarch64-apple-ios/release/libidevice_ffi.a \
  -headers IDeviceKitten/swift/include \
  -output IDeviceKitten/swift/IDevice.xcframework
bash RPPairingCore/build-rust.sh
make apple-bridge-iphoneos
```

## App (one compile for all four configurations)

```sh
OUT="$PWD/build-out"; STAGE="$PWD/build-stage"
xcodebuild -project Feather.xcodeproj -scheme Feather -configuration Release \
  -destination generic/platform=iOS -derivedDataPath "$STAGE/DerivedData" \
  -skipPackagePluginValidation -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO \
  ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES=NO CURRENT_PROJECT_VERSION=16 MARKETING_VERSION=1.1.0 \
  CONFIGURATION_BUILD_DIR="$STAGE/products" DSTROOT="$STAGE/products/dstroot" \
  DEBUG_INFORMATION_FORMAT=dwarf-with-dsym ENABLE_DEBUG_DYLIB=NO ENABLE_PREVIEWS=NO build
```

## Release gates and packaging

```sh
SRC="$STAGE/products/Feather.app"
python3 scripts/zag-check-production-exclusions.py "$SRC"
bash scripts/zag-check-bundle-contents.sh "$SRC"
mkdir -p "$STAGE/app" && ditto "$SRC" "$STAGE/app/Feather.app"
rm -f "$STAGE/app/Feather.app/server.crt" "$STAGE/app/Feather.app/server.pem" "$STAGE/app/Feather.app/commonName.txt"
python3 -I scripts/zag-strip-embedded-binaries.py "$STAGE/app/Feather.app" "$STAGE/products" "$STAGE/symbols/dSYMs"
bash scripts/zag-build-release-configurations.sh "$STAGE/app/Feather.app" "$OUT" ZagStore-1.1.0-beta.3
```

This produces the four published configurations from the same compiled app:

| File | Contents |
| --- | --- |
| `ZagStore-1.1.0-beta.3.ipa` | Standard |
| `ZagStore-1.1.0-beta.3-vpn.ipa` | Zag VPN (Packet Tunnel extension) |
| `ZagStore-1.1.0-beta.3-containers.ipa` | Zag Containers (LiveProcess extension) |
| `ZagStore-1.1.0-beta.3-containers-vpn.ipa` | Zag Containers and Zag VPN |

`scripts/verify-zag-duo-ipa.sh` checks the native SDK and the foldable-display code path.
Builds are not guaranteed to be bit-for-bit reproducible (archive timestamps differ, for example).
