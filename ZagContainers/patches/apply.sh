#!/bin/bash
# Prepares the pinned LiveContainer submodule for the Zag Containers host
# (idempotent): applies the Zag patches to upstream files, then copies the
# Zag-owned sources (../Host/Zag) into LiveContainerSwiftUI/Zag, a folder
# Xcode compiles as part of the LiveContainerSwiftUI target.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; LC="$HERE/../LiveContainer"
for p in "$HERE"/*.patch; do
    if git -C "$LC" apply --reverse --check "$p" 2>/dev/null; then echo "already applied: $(basename "$p")"
    else git -C "$LC" apply "$p" && echo "applied: $(basename "$p")"; fi
done
rm -rf "$LC/LiveContainerSwiftUI/Zag"
mkdir -p "$LC/LiveContainerSwiftUI/Zag"
cp "$HERE"/../Host/Zag/*.swift "$LC/LiveContainerSwiftUI/Zag/"
echo "copied: Host/Zag ($(ls "$HERE"/../Host/Zag/*.swift | wc -l | tr -d ' ') files)"
cp "$HERE/../../Feather/Utilities/ZagContainers/ZagContainerSecurity.swift" "$LC/LiveContainerSwiftUI/Zag/"
cp "$HERE/../Host/ZagPasswordScope.h" "$LC/LiveContainer/Tweaks/"
