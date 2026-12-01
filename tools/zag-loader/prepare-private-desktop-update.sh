#!/usr/bin/env bash
# Explicit private functional preview; never writes existing app or publishes.
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
[[ "$(uname -s)" == Darwin && $# == 3 ]] || { echo "Usage: $0 PYTHON_STAGE USB_HELPER NEW_WORK_DIRECTORY" >&2; exit 1; }
WORK="$3"
[[ "$WORK" == /* && ! -e "$WORK" && ! -L "$WORK" ]]
mkdir -p "$WORK/next"
SPARKLE="$HOME/Library/Caches/app.zagstore.desktop-installer-ui/sparkle/2.10.1/bin"
# Explicit initial provisioning; reuse the same local signing key on subsequent runs.
"$SPARKLE/generate_keys" --account zloader-private-installer-v1 >/dev/null
APP="$WORK/zLoader.app"
NEXT="$WORK/next/zLoader.app"
ZAG_PRIVATE_DESKTOP_UPDATES=1 bash "$ROOT/build-native-candidate.sh" "$1" "$2" "$APP"
/usr/bin/ditto "$APP" "$NEXT"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion 10" "$NEXT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 0.2.2" "$NEXT/Contents/Info.plist"
codesign --force --sign - "$NEXT"
codesign --verify --deep --strict "$NEXT"
cat > "$WORK/notes.txt" <<'NOTES'
Private Beta — functional desktop updater validation.
This build verifies the signed HTTPS update path with the normal zLoader identity and bundled installation engine.
The executable and engine are unchanged from the preceding private candidate.
NOTES
bash "$ROOT/package-desktop-release.sh" private private-test "$NEXT" "$WORK/notes.txt" "$WORK/serve"
echo "PASS: functional private candidate and signed build 10 assets ready."
echo "Candidate: $APP"
echo "Assets: $WORK/serve"
echo "No existing application replaced; no server publication performed."
