#!/bin/bash
# Development signing for the isolated test environment: re-signs an unsigned
# app build with a development profile and identity, keeping only the
# profile's entitlements (narrowed to the app's own keychain group), and
# removing app extensions (a free team has few app IDs).
#   dev-sign-app.sh <unsigned.app> <profile.mobileprovision> <identity SHA-1> <out dir>
set -euo pipefail
SRC="$1"; PROFILE="$2"; ID="$3"; OUT="$4"
APP="$OUT/$(basename "$SRC")"; rm -rf "${APP:?}"; mkdir -p "$OUT"; ditto "$SRC" "$APP"
rm -rf "$APP/PlugIns" "$APP/Extensions"
cp "$PROFILE" "$APP/embedded.mobileprovision"
ENT="$(mktemp)"; trap 'rm -f "$ENT"' EXIT
security cms -D -i "$PROFILE" | plutil -extract Entitlements xml1 -o "$ENT" -
APPID=$(plutil -extract application-identifier raw "$ENT"); TEAM=${APPID%%.*}; BID=$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist")
[ "$APPID" = "$TEAM.$BID" ] || { echo "profile $APPID does not match bundle $BID" >&2; exit 1; }
plutil -replace keychain-access-groups -json "[\"$TEAM.$BID\"]" "$ENT"
find "$APP" -depth \( -name '*.dylib' -o -name '*.framework' \) -not -path "$APP" | while read -r f; do codesign --force --timestamp=none --sign "$ID" "$f"; done
codesign --force --timestamp=none --generate-entitlement-der --entitlements "$ENT" --sign "$ID" "$APP"
codesign --verify --deep --strict "$APP"
echo "$APP"
