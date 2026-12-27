#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
out="$1"
# Reuse a library already built for this architecture and pinned revision.
if [[ ! -f "$out/libZagAppleAuth.a" || "$(lipo -archs "$out/libZagAppleAuth.a")" != "${ZAG_ARCH:-$(uname -m)}" ]]; then
    ZAG_ARCH="${ZAG_ARCH:-$(uname -m)}" zsh "$root/AppleAuthCore/apple-auth/build-apple-auth.sh" --macos-library "$out"
fi
cp "$root/tools/zag-loader/DesktopAnisette.swift" "$out/main.swift"
# ZAG_ARCH (x86_64 | arm64) builds one architecture; default: this Mac's.
arch="${ZAG_ARCH:-$(uname -m)}"
target=(-target "$arch-apple-macosx${MACOSX_DEPLOYMENT_TARGET:-13.0}")
swiftc ${target[@]+"${target[@]}"} -module-cache-path "$out/module-cache" -I "$out/include" "$out/main.swift" "$root/tools/zag-loader/DesktopNetwork.swift" \
    "$root/tools/zag-loader/DesktopAppleAuthLogin.swift" \
    -Xlinker "$out/libZagAppleAuth.a" -framework IOKit -lc++ -o "$out/zag-desktop-anisette.pending"
mv -f "$out/zag-desktop-anisette.pending" "$out/zag-desktop-anisette"
