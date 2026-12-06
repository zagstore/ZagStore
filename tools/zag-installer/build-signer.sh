#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
out="$1"
bash "$root/scripts/zag-build-zsign-macos.sh" "$out"
target=()
if [[ -n "${MACOSX_DEPLOYMENT_TARGET:-}" ]]; then
    target=(-target "$(uname -m)-apple-macosx${MACOSX_DEPLOYMENT_TARGET}")
fi
swiftc ${target[@]+"${target[@]}"} -module-cache-path "$out/module-cache" -I "$out/include" "$root/tools/zag-installer/DesktopSigner.swift" \
    -Xlinker "$out/libzsign.a" -lc++ -framework Security -o "$out/zag-desktop-signer.pending"
mv -f "$out/zag-desktop-signer.pending" "$out/zag-desktop-signer"
