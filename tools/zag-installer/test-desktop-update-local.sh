#!/usr/bin/env bash
# No production app, device, credentials, publishing or system trust changes.
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
[[ "$(uname -s)" == Darwin && $# == 1 ]] || { echo "Usage: $0 NEW_ABSOLUTE_TEST_DIRECTORY" >&2; exit 1; }
WORK="$1"
[[ "$WORK" == /* && ! -e "$WORK" && ! -L "$WORK" ]] || { echo "Choose a fresh directory." >&2; exit 1; }
SPARKLE="$HOME/Library/Caches/app.zagstore.desktop-installer-ui/sparkle/2.10.1"
ACCOUNT="zloader-update-harness-v1"
for tool in generate_keys sign_update; do
    test -x "$SPARKLE/bin/$tool"
done
mkdir -p "$WORK/serve" "$WORK/next"
"$SPARKLE/bin/generate_keys" --account "$ACCOUNT" >/dev/null
PUBLIC="$("$SPARKLE/bin/generate_keys" --account "$ACCOUNT" -p)"
python3 "$ROOT/desktop_update_loopback.py" "$WORK/serve" "$WORK/port" &
SERVER=$!
trap 'kill "$SERVER" 2>/dev/null || true; wait "$SERVER" 2>/dev/null || true' EXIT
for i in {1..50}; do
    [[ -s "$WORK/port" ]] && break
    kill -0 "$SERVER"
    sleep 0.1
done
PORT="$(cat "$WORK/port")"
[[ "$PORT" =~ ^[0-9]+$ ]]
BASE="http://127.0.0.1:$PORT"
xcrun swiftc -D ZLOADER_UPDATE_HARNESS -parse-as-library -O \
    -framework SwiftUI -F "$SPARKLE" -framework Sparkle \
    -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" \
    "$ROOT/InstallerUpdates.swift" "$ROOT/DesktopUpdateHarness.swift" -o "$WORK/Harness"
build_app() {
    local app="$1" build="$2" version="$3"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
    /usr/bin/ditto "$SPARKLE/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
    install -m 755 "$WORK/Harness" "$app/Contents/MacOS/Harness"
    python3 - "$app/Contents/Info.plist" "$build" "$version" "$BASE" "$PUBLIC" <<'PY'
import plistlib, sys, base64
path, build, version, base, public = sys.argv[1:]
assert len(base64.b64decode(public, validate=True)) == 32
with open(path, "wb") as f:
    plistlib.dump({
        "CFBundleIdentifier": "app.zagstore.zloader.update-harness",
        "CFBundleName": "zLoader Update Test",
        "CFBundleDisplayName": "zLoader Update Test",
        "CFBundleExecutable": "Harness",
        "CFBundlePackageType": "APPL",
        "CFBundleVersion": build,
        "CFBundleShortVersionString": version,
        "LSMinimumSystemVersion": "26.0",
        "ZagUpdatesReady": True,
        "SUFeedURL": base + "/appcast.xml",
        "SUPublicEDKey": public,
        "SURequireSignedFeed": True,
        "SUVerifyUpdateBeforeExtraction": True,
        "SUEnableAutomaticChecks": False,
        "SUAutomaticallyUpdate": False,
        "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True},
    }, f)
PY
    codesign --force --sign - "$app"
    codesign --verify --deep --strict "$app"
}
APP="$WORK/zLoader Update Test.app"
NEXT="$WORK/next/zLoader Update Test.app"
build_app "$APP" 8 0.2.0
build_app "$NEXT" 9 0.2.1
ARCHIVE="$WORK/serve/zLoader-update-test-9.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$NEXT" "$ARCHIVE"
SIG="$("$SPARKLE/bin/sign_update" --account "$ACCOUNT" -p "$ARCHIVE")"
"$SPARKLE/bin/sign_update" --account "$ACCOUNT" --verify "$ARCHIVE" "$SIG"
python3 - "$ARCHIVE" "$BASE" "$SIG" <<'PY'
import base64, sys, pathlib, xml.etree.ElementTree as ET
archive, base, sig = sys.argv[1:]
archive = pathlib.Path(archive)
assert len(base64.b64decode(sig, validate=True)) == 64
ns = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", ns)
rss = ET.Element("rss", version="2.0")
channel = ET.SubElement(rss, "channel")
ET.SubElement(channel, "title").text = "zLoader local update test"
item = ET.SubElement(channel, "item")
ET.SubElement(item, "title").text = "Build 9"
ET.SubElement(item, f"{{{ns}}}version").text = "9"
ET.SubElement(item, f"{{{ns}}}shortVersionString").text = "0.2.1"
ET.SubElement(item, f"{{{ns}}}minimumSystemVersion").text = "26.0"
ET.SubElement(item, "enclosure", {"url": base + "/" + archive.name,
    "length": str(archive.stat().st_size), "type": "application/octet-stream",
    f"{{{ns}}}edSignature": sig})
ET.ElementTree(rss).write(archive.parent / "appcast.xml", encoding="utf-8", xml_declaration=True)
PY
"$SPARKLE/bin/sign_update" --account "$ACCOUNT" "$WORK/serve/appcast.xml"
"$SPARKLE/bin/sign_update" --account "$ACCOUNT" --verify "$WORK/serve/appcast.xml"
curl --noproxy '*' --fail --silent --output "$WORK/feed-readback.xml" "$BASE/appcast.xml"
cmp "$WORK/feed-readback.xml" "$WORK/serve/appcast.xml"
echo "PASS: signed loopback feed and archive ready"
open -n "$APP"
echo "Click Check for Updates, install, and verify the relaunched test window says Build 9."
echo "Keep this Terminal open throughout the test."
read -r -p "After the test app relaunches, press Return to verify: " </dev/tty
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
[[ "$BUILD" == 9 ]] || { echo "FAIL: expected build 9, found $BUILD" >&2; exit 1; }
codesign --verify --deep --strict "$APP"
echo "PASS: local Sparkle replacement reached build 9 and bundle signature verifies."
