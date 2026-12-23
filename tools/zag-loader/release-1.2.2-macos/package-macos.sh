#!/bin/bash
# Zag Loader 1.2.2 (7) for macOS: the 1.2.1 release layout, per architecture.
#   package ARCH APP OUT   verify the built app, make the DMG (app + Applications
#                          link, UDZO, volume "Zag Loader") and the Sparkle archive.
#   sign ARCH OUT          sign the archive and the appcast with the existing
#                          1.2.1 Sparkle key (Keychain account
#                          zloader-launch-preview-v1); verify. Run by the owner.
# Never generates or rotates a key, never publishes.
set -Eeuo pipefail
SP="$HOME/Library/Caches/app.zagstore.desktop-installer-ui/sparkle/2.10.1/bin"
ACCOUNT=zloader-launch-preview-v1
PUBLIC_KEY="mmrUMaubenBt8Glyy3kp0+Cku33hlZuMlXPh2ki/ij4="
VERSION=1.2.2; BUILD=7; SOURCE=ca15697d79a71244841b468f36cae598b293b46a
TOOLS="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:?package or sign}"; ARCH="${2:?x86_64 or arm64}"
[[ "$ARCH" == x86_64 || "$ARCH" == arm64 ]]
DMG_NAME="Zag-Loader-$VERSION.dmg"; [[ "$ARCH" == x86_64 ]] || DMG_NAME="Zag-Loader-$VERSION-arm64.dmg"
ZIP_NAME="Zag-Loader-$VERSION-build.$BUILD-$ARCH.zip"
FEED="https://zagloader.zagstore.app/updates/stable/$ARCH"

if [[ "$MODE" == package ]]; then
    APP="${3:?app}"; OUT="${4:?new output directory}"
    [[ -d "$APP" && ! -e "$OUT" ]]
    codesign --verify --deep --strict "$APP"
    python3 "$TOOLS/audit-desktop-architectures.py" "$APP" --require "$ARCH" --deployment 13.0 --strict-deployment
    python3 - "$APP" "$VERSION" "$BUILD" "$SOURCE" "$PUBLIC_KEY" "$FEED/appcast.xml" <<'PY'
import plistlib, sys, pathlib
app, version, build, source, key, feed = sys.argv[1:]
app = pathlib.Path(app); p = plistlib.loads((app / "Contents/Info.plist").read_bytes())
want = {"CFBundleIdentifier": "app.zagstore.installer", "CFBundleShortVersionString": version, "CFBundleVersion": build,
        "LSMinimumSystemVersion": "13.0", "SUPublicEDKey": key, "SUFeedURL": feed}
for k, v in want.items(): assert p.get(k) == v, (k, p.get(k))
# The exact 1.2.1 public release flags.
for k in ("SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction", "SUEnableAutomaticChecks", "ZagEngineBundled",
          "ZagLaunchPreview", "ZagLoaderAnalyticsEnabled", "ZagLocalCandidateDevelopment", "ZagNativeInstallDevelopment",
          "ZagPairingHandoffDevelopment", "ZagPublicUpdates", "ZagTVOSAppExtensions", "ZagTVOSDevelopment", "ZagUpdatesReady"):
    assert p.get(k) is True, k
assert p.get("SUAutomaticallyUpdate") is False and not p.get("ZagPrivateDesktopUpdates")
assert (app / "Contents/Resources/ThirdPartyNotices/SourceRevision.txt").read_text().strip() == source
print("PASS: Zag Loader", version, f"({build})", "release configuration, source", source[:8])
PY
    mkdir -p "$OUT/updates/$ARCH" "$OUT/work/stage"
    ditto "$APP" "$OUT/work/stage/Zag Loader.app"
    ln -s /Applications "$OUT/work/stage/Applications"
    hdiutil create -quiet -volname "Zag Loader" -fs HFS+ -srcfolder "$OUT/work/stage" -format UDZO -imagekey zlib-level=9 "$OUT/$DMG_NAME"
    hdiutil verify -quiet "$OUT/$DMG_NAME"
    mkdir "$OUT/work/check"; hdiutil attach -quiet -nobrowse -readonly -mountpoint "$OUT/work/check" "$OUT/$DMG_NAME"
    codesign --verify --deep --strict "$OUT/work/check/Zag Loader.app"
    [[ "$(ls -A "$OUT/work/check" | grep -v '^\.' | sort | tr '\n' ' ')" == "Applications Zag Loader.app " ]]
    hdiutil detach -quiet "$OUT/work/check"
    ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/updates/$ARCH/$ZIP_NAME"
    mkdir "$OUT/work/unzip"; ditto -x -k "$OUT/updates/$ARCH/$ZIP_NAME" "$OUT/work/unzip"
    codesign --verify --deep --strict "$OUT/work/unzip/Zag Loader.app"
    rm -rf "$OUT/work"
    (cd "$OUT" && shasum -a 256 "$DMG_NAME" "updates/$ARCH/$ZIP_NAME" > SHA256SUMS.unsigned)
    echo "PASS: $DMG_NAME and the Sparkle archive. Next (owner): $0 sign $ARCH $OUT"
elif [[ "$MODE" == sign ]]; then
    OUT="${3:?package output directory}"
    (cd "$OUT" && shasum -a 256 -c SHA256SUMS.unsigned)
    [[ "$("$SP/generate_keys" --account $ACCOUNT -p)" == "$PUBLIC_KEY" ]]
    ARCHIVE="$OUT/updates/$ARCH/$ZIP_NAME"; APPCAST="$OUT/updates/$ARCH/appcast.xml"
    [[ ! -e "$APPCAST" ]]
    SIG="$("$SP/sign_update" --account $ACCOUNT -p "$ARCHIVE")"
    "$SP/sign_update" --account $ACCOUNT --verify "$ARCHIVE" "$SIG"
    python3 - "$APPCAST" "$ARCH" "$VERSION" "$BUILD" "$FEED/$ZIP_NAME" "$(stat -f %z "$ARCHIVE")" "$SIG" "$FEED/appcast.xml" <<'PY'
import sys
from xml.sax.saxutils import quoteattr, escape
dst, arch, version, build, url, length, sig, feed = sys.argv[1:]
notes = "Install Zag Store with Zag Containers, and keep each device's configuration when updating."
x = ('<?xml version="1.0" encoding="utf-8" standalone="yes"?>'
     '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"><channel>'
     f'<title>Zag Loader {arch} updates</title><link>{escape(feed)}</link><description>Zag Loader stable updates</description>'
     f'<item><title>Zag Loader {version}</title><sparkle:version>{build}</sparkle:version>'
     f'<sparkle:shortVersionString>{version}</sparkle:shortVersionString><sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>'
     f'<description>{escape(notes)}</description>'
     f'<enclosure url={quoteattr(url)} length="{length}" type="application/octet-stream" sparkle:edSignature={quoteattr(sig)}></enclosure>'
     '</item></channel></rss>')
open(dst, "w").write(x)
PY
    "$SP/sign_update" --account $ACCOUNT "$APPCAST"
    "$SP/sign_update" --account $ACCOUNT --verify "$APPCAST"
    (cd "$OUT" && shasum -a 256 "$DMG_NAME" "updates/$ARCH/$ZIP_NAME" "updates/$ARCH/appcast.xml" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
    echo "PASS: $ARCH archive and appcast signed and verified with the existing 1.2.1 key. Nothing published."
else
    exit 1
fi
