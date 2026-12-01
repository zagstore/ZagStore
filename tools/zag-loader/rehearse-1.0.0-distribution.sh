#!/usr/bin/env bash
# Local private rehearsal only: no publishing, certificate changes, device writes
# or replacement of existing applications. Run after a successful candidate build.
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
[[ "$(uname -s)" == Darwin && $# == 2 ]] || {
    echo "Usage: $0 VERIFIED_RC_APP NEW_PRIVATE_OUTPUT_DIRECTORY" >&2; exit 1
}
APP="$1"; OUT="$2"
[[ "$APP" == /*.app && -d "$APP" && ! -L "$APP" ]]
[[ "$OUT" == /* && ! -e "$OUT" && ! -L "$OUT" ]]
PB=/usr/libexec/PlistBuddy
PLIST="$APP/Contents/Info.plist"
[[ "$("$PB" -c 'Print :CFBundleShortVersionString' "$PLIST")" == 1.0.0 ]]
[[ "$("$PB" -c 'Print :CFBundleVersion' "$PLIST")" == 1 ]]
[[ "$("$PB" -c 'Print :ZagLaunchPreview' "$PLIST")" == true ]]
codesign --verify --deep --strict "$APP"
ARCH="$(uname -m)"
[[ "$ARCH" == arm64 || "$ARCH" == x86_64 ]]
[[ "$(sysctl -n sysctl.proc_translated 2>/dev/null || true)" != 1 ]]
python3 "$ROOT/audit-desktop-architectures.py" "$APP" --require "$ARCH" --deployment 13.0 --strict-deployment
mkdir -m 700 "$OUT"
NOTES="$OUT/REHEARSAL-NOTES.txt"
cat > "$NOTES" <<'NOTES'
zLoader 1.0.0 (1) — private launch candidate
iPhone and iPad support on macOS 13 or later.
This is an internal packaging rehearsal, not a public release.
Physical acceptance and distribution signing remain separate.
NOTES
echo "=== SIGNED PRIVATE LAUNCH ARCHIVE ==="
bash "$ROOT/package-desktop-release.sh" private private-launch "$APP" "$NOTES" "$OUT/update"
echo "=== TAMPER PROTECTION ==="
bash "$ROOT/verify-desktop-release-tamper.sh" "$OUT/update"
echo "=== PRIVATE LAUNCH DISK IMAGE ==="
DMG="$OUT/zLoader-1.0.0-build.1-$ARCH-private.dmg"
bash "$ROOT/build-desktop-dmg.sh" --private-launch "$APP" "$DMG"
echo "=== ARTIFACT CHECKSUMS ==="
(
    cd "$OUT"
    /usr/bin/shasum -a 256 "$(basename "$DMG")" update/*.zip update/*.html update/launch-appcast.xml update/release-manifest.json > SHA256SUMS
    /usr/bin/shasum -a 256 -c SHA256SUMS
)
echo "PASS: local private archive, appcast, tamper checks and DMG verified."
echo "No physical acceptance, notarization or publication was performed."
echo "$OUT"
