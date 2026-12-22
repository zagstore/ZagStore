#!/bin/bash
# Builds zcpatch from LiveContainer's unmodified LCMachOUtils.m (pinned submodule).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; LC="$HERE/../../LiveContainer"; OUT="${1:-$HERE/build}"
mkdir -p "$OUT/src"
cp "$LC/LiveContainer/LCMachOUtils.h" "$OUT/src/"
sed 's|#import "../litehook/src/litehook.h"|#import "zc_litehook_shim.h"|' "$LC/LiveContainer/LCMachOUtils.m" > "$OUT/src/LCMachOUtils.m"
grep -q zc_litehook_shim "$OUT/src/LCMachOUtils.m"
clang -fobjc-arc -fmodules -O1 -Wno-everything -I "$HERE" -I "$OUT/src" -I "$LC/litehook/external/include" \
    "$OUT/src/LCMachOUtils.m" "$HERE/zcpatch.m" -o "$OUT/zcpatch"
echo "$OUT/zcpatch"
