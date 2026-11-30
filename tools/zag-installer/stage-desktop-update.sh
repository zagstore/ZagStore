#!/usr/bin/env bash
# Offline rehearsal only. Never publish or configure a running updater.
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
[[ "$(uname -s)" == Darwin && $# == 2 ]] || {
    echo "Usage: $0 DEVELOPMENT_APP NEW_PRIVATE_OUTPUT_DIRECTORY" >&2; exit 1;
}
APP="$1"
OUT="$2"
[[ "$APP" == /*.app && -d "$APP" && ! -L "$APP" ]] || { echo "Choose a local candidate .app." >&2; exit 1; }
[[ "$OUT" == /* && ! -e "$OUT" && ! -L "$OUT" ]] || { echo "Choose a new absolute output directory." >&2; exit 1; }
SPARKLE="$HOME/Library/Caches/app.zagstore.desktop-installer-ui/sparkle/2.10.1/bin"
ACCOUNT="zloader-staging-v1"
for tool in generate_keys sign_update; do
    [[ -x "$SPARKLE/$tool" ]] || { echo "Missing pinned Sparkle tool: $tool" >&2; exit 1; }
done
PLIST="$APP/Contents/Info.plist"
PB=/usr/libexec/PlistBuddy
[[ "$("$PB" -c "Print :CFBundleIdentifier" "$PLIST")" == app.zagstore.installer ]]
[[ "$("$PB" -c "Print :ZagUpdatesReady" "$PLIST")" == false ]]
[[ "$("$PB" -c "Print :ZagNativeInstallDevelopment" "$PLIST")" == true ]]
if "$PB" -c "Print :SUFeedURL" "$PLIST" >/dev/null 2>&1; then
    echo "Candidate must not have an enabled feed." >&2; exit 1
fi
[[ "$("$PB" -c 'Print :LSMinimumSystemVersion' "$PLIST")" == 13.0 ]] || {
    echo "Refusing to advertise macOS 13 support for a candidate with different bundle metadata." >&2; exit 1
}
codesign --verify --deep --strict "$APP"
VERSION="$("$PB" -c "Print :CFBundleShortVersionString" "$PLIST")"
BUILD="$("$PB" -c "Print :CFBundleVersion" "$PLIST")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$BUILD" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid bundle version." >&2; exit 1; }
# Key creation is explicit, idempotent, and uses a dedicated Keychain account.
# No private key is exported, printed, or committed.
"$SPARKLE/generate_keys" --account "$ACCOUNT" >/dev/null
PUBLIC="$("$SPARKLE/generate_keys" --account "$ACCOUNT" -p)"
[[ "$PUBLIC" != "$("$PB" -c "Print :SUPublicEDKey" "$PLIST")" ]] || {
    echo "Staging key unexpectedly matches the installed candidate trust key." >&2; exit 1;
}
mkdir -m 700 "$OUT"
WORK="$(mktemp -d /tmp/zloader-stage.XXXXXXXX)"
trap 'rm -rf "$WORK"' EXIT
/usr/bin/ditto "$APP" "$WORK/zLoader.app"
codesign --verify --deep --strict "$WORK/zLoader.app"
ARCHIVE="$OUT/zLoader-$VERSION-build.$BUILD-staging.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$WORK/zLoader.app" "$ARCHIVE"
SIGNATURE="$("$SPARKLE/sign_update" --account "$ACCOUNT" -p "$ARCHIVE")"
"$SPARKLE/sign_update" --account "$ACCOUNT" --verify "$ARCHIVE" "$SIGNATURE"
python3 "$ROOT/tools/zag-installer/desktop_update_fixture.py" "$ARCHIVE" "$VERSION" "$BUILD" "$PUBLIC" "$SIGNATURE"
"$SPARKLE/sign_update" --account "$ACCOUNT" "$OUT/appcast.xml"
"$SPARKLE/sign_update" --account "$ACCOUNT" --verify "$OUT/appcast.xml"
echo "PASS: private staging archive and signed appcast verified with isolated Keychain key."
echo "Output: $OUT"
echo "This fixture is not installable through the updater: its URL is deliberately non-routable."
echo "No upload, notarization, release publication or updater activation was performed."
