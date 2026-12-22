#!/bin/bash
# Builds the unsigned conventional UIKit test IPA (arm64, iOS 16.4+). No Zag code.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
IPA="${1:-$HERE/build/PlainUIKit-unsigned.ipa}"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Payload/PlainUIKit.app"; mkdir -p "$APP" "$(dirname "$IPA")"
xcrun -sdk iphoneos swiftc -O -target arm64-apple-ios16.4 "$HERE/main.swift" -o "$APP/PlainUIKit"
plutil -convert binary1 -o "$APP/Info.plist" "$HERE/Info.plist"
cp "$HERE/PlainResource.txt" "$APP/"
rm -f "$IPA"; (cd "$WORK" && zip -qry "$IPA" Payload)
echo "$IPA"
