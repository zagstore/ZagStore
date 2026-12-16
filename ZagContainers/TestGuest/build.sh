#!/bin/bash
# Builds the unsigned test guest IPA (arm64, iOS 16.4+). No signing, no network.
# ZAG_PROBE_ID / ZAG_PROBE_VERSION build a separate guest or a newer version;
# ZAG_PROBE_OUT sets the IPA path.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ID="${ZAG_PROBE_ID:-app.zagstore.containers.guestprobe}"; VERSION="${ZAG_PROBE_VERSION:-1.0}"
IPA="${ZAG_PROBE_OUT:-$HERE/build/ZagGuestProbe.ipa}"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Payload/ZagGuestProbe.app"; mkdir -p "$APP" "$(dirname "$IPA")"
xcrun -sdk iphoneos swiftc -parse-as-library -O -target arm64-apple-ios16.4 "$HERE/ZagGuestProbe.swift" -o "$APP/ZagGuestProbe"
cp "$HERE/Info.plist" "$APP/Info.plist"
plutil -replace CFBundleIdentifier -string "$ID" "$APP/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Info.plist"
if [ "$ID" != app.zagstore.containers.guestprobe ]; then plutil -replace CFBundleDisplayName -string "Guest Probe 2" "$APP/Info.plist"; fi
plutil -convert binary1 "$APP/Info.plist"
rm -f "$IPA"; (cd "$WORK" && zip -qry "$IPA" Payload)
echo "$IPA"
