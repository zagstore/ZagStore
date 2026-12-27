#!/bin/bash
# Test-only build: test release key, broker (v1) and a signed test successor (v2),
# universal hardened app shim, keychain/attack tools. Output: $1
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"; out="$1"; mkdir -p "$out"
xcrun swiftc -O "$here/Tools/releasekey.swift" -o "$out/releasekey" 2>/dev/null
[[ -f "$out/test-release.key" ]] || "$out/releasekey" new "$out/test-release.key" "$out/test-release.pub"
"$here/build.sh" "$out/test-release.pub" "$out/v1" >/dev/null
public="$(tr -d '[:space:]' < "$out/test-release.pub")"
printf 'import Foundation\nlet releasePublicKey = Data(base64Encoded: "%s")!\n' "$public" > "$out/ReleaseKey.swift"
for arch in x86_64 arm64; do
    xcrun swiftc -O -D ZAG_TEST_SUCCESSOR -target "$arch-apple-macosx13.0" "$here/Sources/main.swift" "$out/ReleaseKey.swift" -o "$out/v2-$arch" 2>/dev/null
    clang -O2 -arch "$arch" "$here/tests/app-shim.c" -o "$out/shim-$arch"
done
mkdir -p "$out/v2"; lipo -create "$out/v2-x86_64" "$out/v2-arm64" -output "$out/v2/zag-credential-broker"
codesign --force --sign - --options runtime --identifier app.zagstore.credential-broker "$out/v2/zag-credential-broker"
lipo -create "$out/shim-x86_64" "$out/shim-arm64" -output "$out/app-shim"
rm -f "$out"/v2-* "$out"/shim-*
clang -O2 -framework Security -framework CoreFoundation "$here/tests/mkkeychain.c" -o "$out/mkkeychain"
clang -O2 "$here/tests/attack.c" -o "$out/attack"
