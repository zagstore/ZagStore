#!/bin/sh
# Builds the unsigned tvOS install-test IPA. Build-time only: needs the
# appletvos SDK (Xcode or its command-line SDK), never at runtime.
# Usage: fixture/build.sh OUTPUT.ipa
set -eu
out=${1:?usage: build.sh OUTPUT.ipa}
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sdk_version=$(xcrun --sdk appletvos --show-sdk-version)
app="$work/Payload/ZagTVFixture.app"
mkdir -p "$app"
xcrun --sdk appletvos swiftc -O -parse-as-library -target arm64-apple-tvos17.0 \
    "$here/main.swift" -o "$app/ZagTVFixture"
sed -e "s/@SDK_NAME@/appletvos$sdk_version/" -e "s/@SDK_VERSION@/$sdk_version/" \
    "$here/Info.plist" > "$app/Info.plist"
plutil -convert binary1 "$app/Info.plist"
printf 'APPL????' > "$app/PkgInfo"
(cd "$work" && /usr/bin/zip -qrX "fixture.ipa" Payload)
mv "$work/fixture.ipa" "$out"
shasum -a 256 "$out"
