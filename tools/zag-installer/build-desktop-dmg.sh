#!/usr/bin/env bash
# Private rehearsal only; optional native Finder layout, no publication or trust overrides.
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PREMIUM=0
MANUAL=0
PRIVATE_LAUNCH=0
if [[ "${1:-}" == --private-launch ]]; then
    PRIVATE_LAUNCH=1; shift
fi
case "${1:-}" in
    --premium) PREMIUM=1; shift ;;
    --premium-manual) PREMIUM=1; MANUAL=1; shift ;;
esac
[[ "$(uname -s)" == Darwin && $# == 2 ]] || { echo "Usage: $0 [--private-launch] [--premium|--premium-manual] CANDIDATE_APP NEW_DMG_PATH" >&2; exit 1; }
bounded() {
    python3 "$ROOT/run-dmg-step.py" "$@"
}
APP="$1"; OUT="$2"
[[ "$APP" == /*.app && -d "$APP" && ! -L "$APP" ]]
[[ "$OUT" == /*.dmg && ! -e "$OUT" && ! -L "$OUT" ]]
PB=/usr/libexec/PlistBuddy
[[ "$("$PB" -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")" == app.zagstore.installer ]]
PLIST="$APP/Contents/Info.plist"
if [[ "$PRIVATE_LAUNCH" == 1 ]]; then
    # Only the existing isolated launch-preview identity is eligible.
    # Never change the embedded updater trust root or the source app.
    for flag in ZagLaunchPreview ZagUpdatesReady ZagEngineBundled ZagNativeInstallDevelopment SURequireSignedFeed SUVerifyUpdateBeforeExtraction; do
        [[ "$("$PB" -c "Print :$flag" "$PLIST")" == true ]]
    done
    [[ "$("$PB" -c 'Print :SUFeedURL' "$PLIST")" == https://zloader.zagstore.app/updates/private-test/launch-appcast.xml ]]
    [[ "$("$PB" -c 'Print :LSMinimumSystemVersion' "$PLIST")" == 13.0 ]]
    [[ "$("$PB" -c 'Print :ZagPrivateDesktopUpdates' "$PLIST" 2>/dev/null || true)" != true ]]
    SPARKLE="$HOME/Library/Caches/app.zagstore.desktop-installer-ui/sparkle/2.10.1/bin"
    test -x "$SPARKLE/generate_keys"
    PUBLIC="$("$SPARKLE/generate_keys" --account zloader-launch-preview-v1 -p)"
    [[ -n "$PUBLIC" && "$PUBLIC" == "$("$PB" -c 'Print :SUPublicEDKey' "$PLIST")" ]]
    python3 "$ROOT/audit-desktop-architectures.py" "$APP" --require "$(uname -m)" --deployment 13.0 --strict-deployment
else
    [[ "$("$PB" -c 'Print :ZagUpdatesReady' "$PLIST")" == false ]]
fi
codesign --verify --deep --strict "$APP"
WORK="$(mktemp -d /tmp/zloader-dmg.XXXXXXXX)"
MOUNT="$WORK/mount"
ATTACHED=0
cleanup() {
    if [[ "$ATTACHED" == 1 ]]; then
        if ! bounded 20 hdiutil detach "$MOUNT" -quiet >/dev/null 2>&1; then
            echo "Could not detach rehearsal image at $MOUNT; preserving $WORK for safe cleanup." >&2
            return
        fi
    elif [[ "$ATTACHED" == pending ]]; then
        echo "Could not resolve the attached image; preserving $WORK for safe cleanup." >&2
        return
    fi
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

This image contains a private rehearsal candidate, not a production release.
Do not replace your existing installation. Copy to a separate test location.
README
if [[ "$PREMIUM" == 1 ]]; then
    # Finder layout will be scoped to the actual mount path returned by hdiutil.
    mkdir "$WORK/payload/.background"
    mv "$WORK/payload/Read Me.txt" "$WORK/payload/.background/Read Me.txt"
    xcrun swift "$ROOT/render-dmg-background.swift" "$WORK/payload/.background/install.png"
    test -s "$WORK/payload/.background/install.png"
fi
hdiutil create -volname "zLoader" -fs HFS+ -srcfolder "$WORK/payload" -format UDRW -ov "$WORK/layout.dmg" >/dev/null
if [[ "$PREMIUM" == 1 ]]; then
    # Use the normal Finder-visible /Volumes mount, not a temporary directory
    # which Finder may not recognise as a disk. Read the actual mount point
    # from hdiutil rather than guessing the volume name or a numeric suffix.
    hdiutil attach "$WORK/layout.dmg" -noautoopen -plist > "$WORK/attach.plist"
    ATTACHED=pending
    MOUNT="$(python3 - "$WORK/attach.plist" <<'PY'
import pathlib, plistlib, sys
with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)
paths = [entity["mount-point"] for entity in data["system-entities"] if "mount-point" in entity]
if len(paths) != 1 or pathlib.Path(paths[0]).parent != pathlib.Path("/Volumes"):
    raise SystemExit("Unexpected rehearsal mount points: " + repr(paths))
print(paths[0])
PY
)"
    ATTACHED=1
    test -d "$MOUNT/zLoader.app"
    test -s "$MOUNT/.background/install.png"
    [[ "$(readlink "$MOUNT/Applications")" == /Applications ]]
    echo "=== FINDER LAYOUT: $MOUNT ==="
else
    hdiutil attach "$WORK/layout.dmg" -nobrowse -mountpoint "$MOUNT" -quiet
    ATTACHED=1
fi
echo "=== VOLUME ICON ==="
if bounded 15 xcrun --find SetFile >/dev/null 2>&1; then
    bounded 15 xcrun SetFile -a C "$MOUNT"
    bounded 15 xcrun SetFile -a V "$MOUNT/.VolumeIcon.icns"
fi
if [[ "$PREMIUM" == 1 ]]; then
    echo "=== CONFIGURE FINDER WINDOW ==="
    if [[ "$MANUAL" == 1 ]]; then
        open "$MOUNT"
        echo "Set icon view, icon size 104, and background Picture using $MOUNT/.background/install.png."
        echo "Position zLoader on the left, Applications on the right, then close that window."
        read -r -p "Press Return after saving the layout: " </dev/tty
    else
        if ! bounded 60 /usr/bin/osascript "$ROOT/layout-desktop-dmg.applescript" "$(cd "$MOUNT" && pwd -P)"; then
            echo "Finder automation failed or timed out. Close the rehearsal Finder window and retry with --premium-manual if needed." >&2
            exit 1
        fi
    fi
    echo "=== SAVE FINDER METADATA ==="
    # Finder persists window geometry and positions asynchronously on close.
    for i in {1..30}; do
        [[ -s "$MOUNT/.DS_Store" ]] && break
        sleep 1
    done
    test -s "$MOUNT/.DS_Store"
    sync
fi
bounded 25 hdiutil detach "$MOUNT" -quiet
ATTACHED=0
# Read-only verification must not reuse the Finder-visible mount.
MOUNT="$WORK/mount"
mkdir -p "$MOUNT"
echo "=== COMPRESS DISK IMAGE ==="
hdiutil convert "$WORK/layout.dmg" -format UDZO -imagekey zlib-level=9 -o "$OUT" >/dev/null
hdiutil verify "$OUT"
hdiutil attach "$OUT" -readonly -nobrowse -mountpoint "$MOUNT" -quiet
ATTACHED=1
codesign --verify --deep --strict "$MOUNT/zLoader.app"
cmp "$PLIST" "$MOUNT/zLoader.app/Contents/Info.plist"
[[ "$(readlink "$MOUNT/Applications")" == /Applications ]]
if [[ "$PREMIUM" == 1 ]]; then
    test -s "$MOUNT/.DS_Store"
    test -s "$MOUNT/.background/install.png"
    cmp "$WORK/payload/.background/install.png" "$MOUNT/.background/install.png"
    echo "PASS: Finder layout metadata and branded artwork preserved."
fi
bounded 25 hdiutil detach "$MOUNT" -quiet
ATTACHED=0
echo "PASS: compressed rehearsal DMG verified; app signature and Applications link intact."
echo "$OUT"
