#!/usr/bin/env bash
# Private rehearsal only; optional native Finder layout, no publication or trust overrides.
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PREMIUM=0
if [[ "${1:-}" == --premium ]]; then PREMIUM=1; shift; fi
[[ "$(uname -s)" == Darwin && $# == 2 ]] || { echo "Usage: $0 [--premium] CANDIDATE_APP NEW_DMG_PATH" >&2; exit 1; }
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
if [[ "$PREMIUM" == 1 ]]; then
    # Avoid configuring another mounted copy of the same named volume.
    /usr/bin/osascript -e 'tell application "Finder" to if exists disk "zLoader" then error "Eject the existing zLoader disk image first."'
    mkdir "$WORK/payload/.background"
    mv "$WORK/payload/Read Me.txt" "$WORK/payload/.background/Read Me.txt"
    xcrun swift "$ROOT/render-dmg-background.swift" "$WORK/payload/.background/install.png"
    test -s "$WORK/payload/.background/install.png"
fi
hdiutil create -volname "zLoader" -fs HFS+ -srcfolder "$WORK/payload" -format UDRW -ov "$WORK/layout.dmg" >/dev/null
if [[ "$PREMIUM" == 1 ]]; then
    hdiutil attach "$WORK/layout.dmg" -noautoopen -mountpoint "$MOUNT" -quiet
else
    hdiutil attach "$WORK/layout.dmg" -nobrowse -mountpoint "$MOUNT" -quiet
fi
if xcrun --find SetFile >/dev/null 2>&1; then
    xcrun SetFile -a C "$MOUNT"
    xcrun SetFile -a V "$MOUNT/.VolumeIcon.icns"
fi
if [[ "$PREMIUM" == 1 ]]; then
    /usr/bin/osascript "$ROOT/layout-desktop-dmg.applescript" "$MOUNT"
    # Finder persists window geometry and positions asynchronously on close.
    for i in {1..30}; do
        [[ -s "$MOUNT/.DS_Store" ]] && break
        sleep 1
    done
    test -s "$MOUNT/.DS_Store"
    sync
fi
hdiutil detach "$MOUNT" -quiet
hdiutil convert "$WORK/layout.dmg" -format UDZO -imagekey zlib-level=9 -o "$OUT" >/dev/null
hdiutil verify "$OUT"
hdiutil attach "$OUT" -readonly -nobrowse -mountpoint "$MOUNT" -quiet
codesign --verify --deep --strict "$MOUNT/zLoader.app"
[[ "$(readlink "$MOUNT/Applications")" == /Applications ]]
if [[ "$PREMIUM" == 1 ]]; then
    test -s "$MOUNT/.DS_Store"
    test -s "$MOUNT/.background/install.png"
    cmp "$WORK/payload/.background/install.png" "$MOUNT/.background/install.png"
    echo "PASS: Finder layout metadata and branded artwork preserved."
fi
hdiutil detach "$MOUNT" -quiet
echo "PASS: compressed rehearsal DMG verified; app signature and Applications link intact."
echo "$OUT"
