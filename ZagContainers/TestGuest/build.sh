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
sources=("$HERE/ZagGuestProbe.swift" "$HERE/CredentialCheck.swift")
if [[ "${ZAG_PROFILE_CHECK:-0}" == 1 ]]; then
  sources+=(-D ZAG_PROFILE_CHECK "$HERE/ProfilePasswords.swift")
fi
xcrun -sdk iphoneos swiftc -parse-as-library -O -target arm64-apple-ios16.4 "${sources[@]}" -o "$APP/ZagGuestProbe"
cp "$HERE/Info.plist" "$APP/Info.plist"
plutil -replace CFBundleIdentifier -string "$ID" "$APP/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Info.plist"
if [[ -n "${ZAG_SYNTHETIC_STORE_KEYCHAIN_GROUP:-}" ]]; then
  plutil -replace ZagSyntheticStoreKeychainGroup -string "$ZAG_SYNTHETIC_STORE_KEYCHAIN_GROUP" "$APP/Info.plist"
fi
if [[ -n "${ZAG_SYNTHETIC_RUNTIME_APP_GROUP:-}" ]]; then
  plutil -replace ZagSyntheticRuntimeAppGroup -string "$ZAG_SYNTHETIC_RUNTIME_APP_GROUP" "$APP/Info.plist"
fi
if [ "$ID" != app.zagstore.containers.guestprobe ]; then plutil -replace CFBundleDisplayName -string "Guest Probe 2" "$APP/Info.plist"; fi
plutil -convert binary1 "$APP/Info.plist"
cp "$HERE/ZagGuestResource.txt" "$APP/"
rm -f "$IPA"; (cd "$WORK" && zip -qry "$IPA" Payload)
echo "$IPA"
