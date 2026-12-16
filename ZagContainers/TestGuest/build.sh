#!/bin/bash
# Builds the unsigned test guest IPA (arm64, iOS 16.4+). No signing, no network.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; OUT="${1:-$HERE/build}"
rm -rf "$OUT/Payload"; mkdir -p "$OUT/Payload/ZagGuestProbe.app"
APP="$OUT/Payload/ZagGuestProbe.app"
xcrun -sdk iphoneos swiftc -parse-as-library -O -target arm64-apple-ios16.4 "$HERE/ZagGuestProbe.swift" -o "$APP/ZagGuestProbe"
cp "$HERE/Info.plist" "$APP/Info.plist"; plutil -convert binary1 "$APP/Info.plist"
(cd "$OUT" && rm -f ZagGuestProbe.ipa && zip -qry ZagGuestProbe.ipa Payload)
echo "$OUT/ZagGuestProbe.ipa"
