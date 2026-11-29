#!/usr/bin/env bash
# Private rehearsal only; no Finder automation, publication, or trust overrides.
set -Eeuo pipefail
umask 077
[[ "$(uname -s)" == Darwin && $# == 2 ]] || { echo "Usage: $0 CANDIDATE_APP NEW_DMG_PATH" >&2; exit 1; }
APP="$1"; OUT="$2"
[[ "$APP" == /*.app && -d "$APP" && ! -L "$APP" ]]
[[ "$OUT" == /*.dmg && ! -e "$OUT" && ! -L "$OUT" ]]
PB=/usr/libexec/PlistBuddy
[[ "$("$PB" -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")" == app.zagstore.installer ]]
[[ "$("$PB" -c 'Print :ZagUpdatesReady' "$APP/Contents/Info.plist")" == false ]]
codesign --verify --deep --strict "$APP"
WORK="$(mktemp -d /tmp/zloader-dmg.XXXXXXXX)"
MOUNT="$WORK/mount"
cleanup() {
    if [[ -d "$MOUNT" ]]; then hdiutil detach "$MOUNT" -quiet >/dev/null 2>&1 || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT
mkdir "$WORK/payload" "$MOUNT"
/usr/bin/ditto "$APP" "$WORK/payload/zLoader.app"
ln -s /Applications "$WORK/payload/Applications"
cp "$APP/Contents/Resources/ZagInstaller.icns" "$WORK/payload/.VolumeIcon.icns"
cat > "$WORK/payload/Read Me.txt" <<'README'
zLoader — Your Device. Your Apps.

Private development candidate. Not notarised; not for public distribution.

Drag zLoader.app into Applications to install a release build.
For this rehearsal, do not replace your existing installation.
README
hdiutil create -volname "zLoader" -fs HFS+ -srcfolder "$WORK/payload" -format UDRW -ov "$WORK/layout.dmg" >/dev/null
hdiutil attach "$WORK/layout.dmg" -nobrowse -mountpoint "$MOUNT" -quiet
if xcrun --find SetFile >/dev/null 2>&1; then
    xcrun SetFile -a C "$MOUNT"
    xcrun SetFile -a V "$MOUNT/.VolumeIcon.icns"
fi
hdiutil detach "$MOUNT" -quiet
hdiutil convert "$WORK/layout.dmg" -format UDZO -imagekey zlib-level=9 -o "$OUT" >/dev/null
hdiutil verify "$OUT"
hdiutil attach "$OUT" -readonly -nobrowse -mountpoint "$MOUNT" -quiet
codesign --verify --deep --strict "$MOUNT/zLoader.app"
[[ "$(readlink "$MOUNT/Applications")" == /Applications ]]
hdiutil detach "$MOUNT" -quiet
echo "PASS: compressed rehearsal DMG verified; app signature and Applications link intact."
echo "$OUT"
