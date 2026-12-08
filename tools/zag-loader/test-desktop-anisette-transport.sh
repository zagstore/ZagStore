#!/bin/bash
# Offline test of the desktop ADI provisioning transport's connection use.
# Needs a built apple-auth macOS library: pass the build-anisette.sh output
# directory, or the newest one in the Loader's cache is used.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
lib="${1:-$(ls -t "$HOME"/Library/Caches/app.zagstore.desktop-installer/*/libZagAppleAuth.a 2>/dev/null | head -1 | xargs dirname)}"
[[ -f "$lib/libZagAppleAuth.a" ]] || { echo "FAIL: no apple-auth macOS build (run build-anisette.sh <dir>)"; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp/}zag-desktop-anisette-tests.XXXXXX")
trap 'rm -rf "$work"' EXIT
# The helper's entry point is its trailing top-level `do` block; drop it.
sed '/^do {$/,$d' "$root/tools/zag-loader/DesktopAnisette.swift" > "$work/DesktopAnisette.swift"
grep -q '^final class ProvisioningTransport' "$work/DesktopAnisette.swift"
swiftc -warnings-as-errors -parse-as-library -module-cache-path "$work/module-cache" -I "$lib/include" \
    "$work/DesktopAnisette.swift" "$root/tools/zag-loader/DesktopNetwork.swift" \
    "$root/tools/zag-loader/tests/DesktopAnisetteTransportTests.swift" \
    -Xlinker "$lib/libZagAppleAuth.a" -lc++ -o "$work/tests"
"$work/tests"
