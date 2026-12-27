#!/bin/bash
# Final signing of a Zag Loader app bundle (thin or universal):
#   1. the frozen credential broker is verified byte-for-byte, never re-signed;
#   2. the app is signed ad-hoc with the hardened runtime;
#   3. the Zag release key signs the app's code hashes (caller authentication).
# Usage: sign-desktop-app.sh APP [RELEASE_PRIVATE_KEY]
# Without a key the app runs, but saved credentials stay unavailable to it.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
APP="$1"; KEY="${2:-${ZAG_RELEASE_KEY:-}}"
BROKER="$APP/Contents/Resources/DesktopEngine/helpers/zag-credential-broker"
if [[ -f "$BROKER" ]]; then
    expected="$(tr -d '[:space:]' < "$here/credential-broker/frozen-broker.sha256")"
    actual="$(shasum -a 256 "$BROKER" | cut -d' ' -f1)"
    [[ "$actual" == "$expected" ]] || { echo "Credential broker is not the frozen build ($actual)" >&2; exit 1; }
fi
rm -rf "$APP/Contents/Resources/ZagRelease.lproj"
codesign --force --sign - --options runtime --entitlements "$here/ZagLoader.entitlements" "$APP"
codesign --verify --deep --strict "$APP"
if [[ -n "$KEY" ]]; then
    "${ZAG_RELEASEKEY_TOOL:-$here/credential-broker/build/releasekey}" sign-caller "$KEY" "$APP"
    codesign --verify --deep --strict "$APP"
else
    echo "WARNING: no release key: this app cannot use saved credentials" >&2
fi
[[ ! -f "$BROKER" ]] || [[ "$(shasum -a 256 "$BROKER" | cut -d' ' -f1)" == "$expected" ]]
