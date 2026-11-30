#!/usr/bin/env bash
# Package and verify locally. Never publish, enable updates or export private keys.
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
[[ "$(uname -s)" == Darwin && $# == 5 ]] || {
    echo "Usage: $0 rehearsal|release beta|stable APP NOTES_TEXT NEW_OUTPUT_DIRECTORY (or private private-test APP NOTES_TEXT NEW_OUTPUT_DIRECTORY)" >&2; exit 1;
}
MODE="$1"; CHANNEL="$2"; APP="$3"; NOTES="$4"; OUT="$5"
if [[ "$MODE" == private ]]; then
    [[ "$CHANNEL" == private-test || "$CHANNEL" == private-launch ]]
else
    [[ "$MODE" == rehearsal || "$MODE" == release ]]
    [[ "$CHANNEL" == beta || "$CHANNEL" == stable ]]
fi
FEED=appcast.xml
if [[ "$MODE" == private ]]; then
    FEED=installer-appcast.xml
    if [[ "$CHANNEL" == private-launch ]]; then FEED=launch-appcast.xml; fi
fi
[[ "$APP" == /*.app && -d "$APP" && ! -L "$APP" ]]
[[ -f "$NOTES" && ! -L "$NOTES" && -s "$NOTES" ]]
[[ "$OUT" == /* && ! -e "$OUT" && ! -L "$OUT" ]]
SPARKLE="$HOME/Library/Caches/app.zagstore.desktop-installer-ui/sparkle/2.10.1/bin"
PB=/usr/libexec/PlistBuddy
PLIST="$APP/Contents/Info.plist"
[[ "$("$PB" -c 'Print :CFBundleIdentifier' "$PLIST")" == app.zagstore.installer ]]
[[ "$("$PB" -c 'Print :ZagEngineBundled' "$PLIST")" == true ]]
VERSION="$("$PB" -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD="$("$PB" -c 'Print :CFBundleVersion' "$PLIST")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$BUILD" =~ ^[1-9][0-9]*$ ]]
[[ "$("$PB" -c 'Print :LSMinimumSystemVersion' "$PLIST")" == 13.0 ]] || {
    echo "Refusing to advertise macOS 13 support for a candidate with different bundle metadata." >&2; exit 1
}
codesign --verify --deep --strict "$APP"
for tool in generate_keys sign_update; do test -x "$SPARKLE/$tool"; done
if [[ "$MODE" == rehearsal ]]; then
    ACCOUNT=zloader-staging-v1
    [[ "$("$PB" -c 'Print :ZagUpdatesReady' "$PLIST")" == false ]]
    "$SPARKLE/generate_keys" --account "$ACCOUNT" >/dev/null
    PUBLIC="$("$SPARKLE/generate_keys" --account "$ACCOUNT" -p)"
    [[ "$PUBLIC" != "$("$PB" -c 'Print :SUPublicEDKey' "$PLIST")" ]]
elif [[ "$MODE" == private ]]; then
    ACCOUNT=zloader-private-installer-v1
    PREVIEW_FLAG=ZagPrivateDesktopUpdates
    if [[ "$CHANNEL" == private-launch ]]; then
        ACCOUNT=zloader-launch-preview-v1
        PREVIEW_FLAG=ZagLaunchPreview
    fi
    PUBLIC="$("$SPARKLE/generate_keys" --account "$ACCOUNT" -p)"
    [[ "$PUBLIC" == "$("$PB" -c 'Print :SUPublicEDKey' "$PLIST")" ]]
    for flag in ZagUpdatesReady "$PREVIEW_FLAG" ZagNativeInstallDevelopment SURequireSignedFeed SUVerifyUpdateBeforeExtraction; do
        [[ "$("$PB" -c "Print :$flag" "$PLIST")" == true ]]
    done
    [[ "$("$PB" -c 'Print :SUFeedURL' "$PLIST")" == "https://zloader.zagstore.app/updates/private-test/$FEED" ]]
    python3 "$ROOT/audit-desktop-architectures.py" "$APP" --require "$(uname -m)" --deployment 13.0 --strict-deployment
else
    ACCOUNT=zloader-release-v1
    # The shared beta/stable appcasts do not distinguish CPU architectures.
    # Never offer an architecture-specific archive to both architectures.
    python3 "$ROOT/audit-desktop-architectures.py" "$APP" --require universal --deployment 13.0 --strict-deployment
    # Never generate or rotate a release key implicitly.
    PUBLIC="$("$SPARKLE/generate_keys" --account "$ACCOUNT" -p)"
    [[ "$PUBLIC" == "$("$PB" -c 'Print :SUPublicEDKey' "$PLIST")" ]]
    [[ "$("$PB" -c 'Print :ZagUpdatesReady' "$PLIST")" == true ]]
    [[ "$("$PB" -c 'Print :SURequireSignedFeed' "$PLIST")" == true ]]
    [[ "$("$PB" -c 'Print :SUVerifyUpdateBeforeExtraction' "$PLIST")" == true ]]
    [[ "$("$PB" -c 'Print :SUFeedURL' "$PLIST")" == "https://zloader.zagstore.app/updates/$CHANNEL/appcast.xml" ]]
    if [[ "$("$PB" -c 'Print :ZagNativeInstallDevelopment' "$PLIST" 2>/dev/null || true)" == true ]]; then
        echo "Refusing development-only installer in release mode." >&2; exit 1
    fi
    codesign --display --verbose=4 "$APP" 2>&1 | grep -q '^Authority=Developer ID Application:'
    /usr/sbin/spctl --assess --type execute "$APP"
    xcrun stapler validate "$APP"
fi
mkdir -m 700 "$OUT"
WORK="$(mktemp -d /tmp/zloader-release.XXXXXXXX)"
trap 'rm -rf "$WORK"' EXIT
/usr/bin/ditto "$APP" "$WORK/zLoader.app"
codesign --verify --deep --strict "$WORK/zLoader.app"
if [[ "$MODE" == release ]]; then xcrun stapler validate "$WORK/zLoader.app"; fi
STEM="zLoader-$VERSION-build.$BUILD-$CHANNEL"
ARCHIVE="$OUT/$STEM.zip"
HTML="$OUT/$STEM.html"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$WORK/zLoader.app" "$ARCHIVE"
python3 - "$NOTES" "$HTML" "$VERSION" "$BUILD" "$CHANNEL" "$MODE" <<'PY'
from pathlib import Path
from html import escape
import sys
source, dest, version, build, channel, mode = sys.argv[1:]
text = Path(source).read_text(encoding="utf-8")
if not text.strip() or len(text.encode()) > 32768:
    raise SystemExit("Release notes must be nonempty and at most 32 KiB.")
body = "".join("<p>" + escape(p).replace("\n", "<br>") + "</p>" for p in text.strip().split("\n\n"))
title = escape(f"zLoader {version} ({build}) · {channel.capitalize()}")
warning = "<p><strong>Private rehearsal only — not a release.</strong></p>" if mode in ("rehearsal", "private") else ""
Path(dest).write_text('<!doctype html><html lang="en"><meta charset="utf-8"><title>' + title +
    '</title><style>body{font:15px -apple-system,sans-serif;line-height:1.6;padding:12px}h1{font-size:21px}</style><h1>' +
    title + '</h1>' + warning + body + '</html>', encoding="utf-8")
PY
ASIG="$("$SPARKLE/sign_update" --account "$ACCOUNT" -p "$ARCHIVE")"
NSIG="$("$SPARKLE/sign_update" --account "$ACCOUNT" -p "$HTML")"
"$SPARKLE/sign_update" --account "$ACCOUNT" --verify "$ARCHIVE" "$ASIG"
"$SPARKLE/sign_update" --account "$ACCOUNT" --verify "$HTML" "$NSIG"
if [[ "$MODE" == private ]]; then
    python3 "$ROOT/desktop_release_feed.py" "$MODE" "$CHANNEL" "$VERSION" "$BUILD" "$ARCHIVE" "$ASIG" "$HTML" "$NSIG" "$NOTES"
else
    python3 "$ROOT/desktop_release_feed.py" "$MODE" "$CHANNEL" "$VERSION" "$BUILD" "$ARCHIVE" "$ASIG" "$HTML" "$NSIG"
fi
"$SPARKLE/sign_update" --account "$ACCOUNT" "$OUT/$FEED"
"$SPARKLE/sign_update" --account "$ACCOUNT" --verify "$OUT/$FEED"
(cd "$OUT" && /usr/bin/shasum -a 256 "$STEM.zip" "$STEM.html" "$FEED" release-manifest.json > SHA256SUMS && /usr/bin/shasum -a 256 -c SHA256SUMS)
echo "PASS: $MODE $CHANNEL archive, release notes and appcast signed and verified."
echo "Output: $OUT"
echo "No publication or feed activation performed."
