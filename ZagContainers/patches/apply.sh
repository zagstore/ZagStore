#!/bin/bash
# Prepares the pinned LiveContainer submodule for the Zag Containers host
# (idempotent): applies the Zag patches to upstream files, then copies the
# Zag-owned sources (../Host/Zag) into LiveContainerSwiftUI/Zag, a folder
# Xcode compiles as part of the LiveContainerSwiftUI target.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; LC="$HERE/../LiveContainer"
# The interface patch builds on the Phase 2 tab and document declarations.
# On subsequent runs those two files are already at the later revision.
for p in "$HERE"/*.patch; do
    options=(--whitespace=warn)
    if [[ "$p" == */0002-* ]] && git -C "$LC" apply --reverse --check "$HERE/0004-zag-interface.patch" 2>/dev/null; then
        options+=(--exclude=LiveContainer/Info.plist --exclude=LiveContainerSwiftUI/Views/LCTabView.swift)
    fi
    if git -C "$LC" apply "${options[@]}" --reverse --check "$p" 2>/dev/null; then
        echo "already applied: $(basename "$p")"
    else
        git -C "$LC" apply "${options[@]}" "$p"
        echo "applied: $(basename "$p")"
    fi
done
rm -rf "$LC/LiveContainerSwiftUI/Zag"
mkdir -p "$LC/LiveContainerSwiftUI/Zag"
cp "$HERE"/../Host/Zag/*.swift "$LC/LiveContainerSwiftUI/Zag/"
echo "copied: Host/Zag ($(ls "$HERE"/../Host/Zag/*.swift | wc -l | tr -d ' ') files)"
cp "$HERE/../../Feather/Utilities/ZagContainers/ZagContainerSecurity.swift" "$LC/LiveContainerSwiftUI/Zag/"
cp "$HERE/../Host/ZagPasswordScope.h" "$LC/LiveContainer/Tweaks/"
cp "$HERE/../../Feather/Utilities/ZagContainers/ZagContainerStyle.swift" "$LC/LiveContainerSwiftUI/Zag/"

resources="$LC/Resources"
art="$HERE/../Host/Artwork"
icons="$resources/Assets.xcassets/AppIcon.appiconset"
cp "$art/ContainersLight.png" "$icons/AppIcon1024.png"
cp "$art/ContainersDark.png" "$icons/AppIconDark1024.png"
cp "$art/ContainersTinted.png" "$icons/AppIconDark1024 1.png"
for strings in "$resources"/*.lproj/InfoPlist.strings; do
    plutil -replace CFBundleName -string "Zag Containers" "$strings"
done
{
    printf 'Zag Containers · Modified LiveContainer runtime\nLiveContainer contributors · AGPL v3\n\n'
    cat "$LC/LICENSE"
    printf '\n\nlitehook\n\n'
    cat "$LC/litehook/LICENSE"
    printf '\n\nCydiaSubstrate compatibility framework\n\n'
    cat "$resources/Frameworks/CydiaSubstrate.framework/LICENSE"
} > "$resources/ZagLicences.txt"
