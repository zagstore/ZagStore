#!/bin/bash
# Builds the frozen universal credential broker ONCE for a release public key.
#   build.sh <release-public-key-file> <output-directory>
# The output broker must then be shipped byte-for-byte (packaging copies it and
# never re-signs it); record its SHA-256 in frozen-broker.sha256.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
public="$(tr -d '[:space:]' < "$1")"; out="$2"
[[ "$public" =~ ^[A-Za-z0-9+/]{43}=$ ]] || { echo "Invalid release public key" >&2; exit 2; }
mkdir -p "$out"; work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
printf 'import Foundation\nlet releasePublicKey = Data(base64Encoded: "%s")!\n' "$public" > "$work/ReleaseKey.swift"
for arch in x86_64 arm64; do
    xcrun swiftc -O -target "$arch-apple-macosx13.0" "$here/Sources/main.swift" "$work/ReleaseKey.swift" \
        -o "$work/broker-$arch" 2> >(grep -v "deprecated\|^ *[0-9]* |\|^ *|\|^$\|warning: var" >&2)
done
lipo -create "$work/broker-x86_64" "$work/broker-arm64" -output "$work/zag-credential-broker"
codesign --force --sign - --options runtime --identifier app.zagstore.credential-broker "$work/zag-credential-broker"
xcrun swiftc -O "$here/Tools/releasekey.swift" -o "$out/releasekey" 2>/dev/null
mv "$work/zag-credential-broker" "$out/zag-credential-broker"
shasum -a 256 "$out/zag-credential-broker"
