#!/usr/bin/env bash
# No production app, device, credentials, publishing or system trust changes.
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
[[ "$(uname -s)" == Darwin && ( $# == 1 || $# == 3 ) ]] || {
    echo "Usage: $0 NEW_ABSOLUTE_TEST_DIRECTORY [PRIVATE_PYTHON_STAGE NATIVE_USB_HELPER]" >&2; exit 1;
}
WORK="$1"
FULL=0
if [[ $# == 3 ]]; then FULL=1; fi
FAULT_TEST="${ZAG_UPDATE_FAULT_TEST:-0}"
[[ "$FAULT_TEST" == 0 || "$FAULT_TEST" == 1 ]]
HTTPS_TEST="${ZAG_HTTPS_UPDATE_TEST:-0}"
if [[ "$FAULT_TEST" == 1 ]]; then
    [[ "$FULL" == 0 && "$HTTPS_TEST" == 0 ]] || { echo "Fault tests use the isolated loopback harness only." >&2; exit 1; }
fi
[[ "$HTTPS_TEST" == 0 || "$HTTPS_TEST" == 1 ]]
if [[ "$HTTPS_TEST" == 1 && "$FULL" != 1 ]]; then
    echo "HTTPS rehearsal requires the isolated full-app build." >&2; exit 1
fi
[[ "$WORK" == /* && ! -e "$WORK" && ! -L "$WORK" ]] || { echo "Choose a fresh directory." >&2; exit 1; }
SPARKLE="$HOME/Library/Caches/app.zagstore.desktop-installer-ui/sparkle/2.10.1"
ACCOUNT="zloader-update-harness-v1"
DOMAIN="app.zagstore.zloader.update-harness"
APP_NAME="zLoader Update Test"
if [[ "$FAULT_TEST" == 1 ]]; then
    ACCOUNT="zloader-recovery-harness-v1"
    DOMAIN="app.zagstore.zloader.recovery-harness"
    APP_NAME="zLoader Recovery Test"
fi
if [[ "$FULL" == 1 ]]; then
    ACCOUNT="zloader-full-update-test-v1"
    DOMAIN="app.zagstore.zloader.full-update-test"
    APP_NAME="zLoader Full Update Test"
fi
for tool in generate_keys sign_update; do
    test -x "$SPARKLE/bin/$tool"
done
mkdir -p "$WORK/serve" "$WORK/next"
"$SPARKLE/bin/generate_keys" --account "$ACCOUNT" >/dev/null
PUBLIC="$("$SPARKLE/bin/generate_keys" --account "$ACCOUNT" -p)"
if [[ "$HTTPS_TEST" == 1 ]]; then
    BASE="https://zloader.zagstore.app/updates/private-test"
else
    if [[ "$FAULT_TEST" == 1 ]]; then
        echo normal > "$WORK/mode"
        : > "$WORK/events"
        python3 "$ROOT/desktop_update_loopback.py" "$WORK/serve" "$WORK/port" "$WORK/mode" "$WORK/events" &
    else
        python3 "$ROOT/desktop_update_loopback.py" "$WORK/serve" "$WORK/port" &
    fi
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
fi
if [[ "$FULL" == 1 ]]; then
    ZAG_FULL_UPDATE_TEST=1 bash "$ROOT/build-native-candidate.sh" "$2" "$3" "$WORK/base.app"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$WORK/base.app/Contents/Info.plist")" == "$DOMAIN" ]]
else
xcrun swiftc -D ZLOADER_UPDATE_HARNESS -parse-as-library -O \
    -framework SwiftUI -F "$SPARKLE" -framework Sparkle \
    -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" \
    "$ROOT/InstallerUpdates.swift" "$ROOT/DesktopUpdateHarness.swift" -o "$WORK/Harness"
fi
build_app() {
    local app="$1" build="$2" version="$3"
    if [[ "$FULL" == 1 ]]; then
        /usr/bin/ditto "$WORK/base.app" "$app"
    else
        mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
        /usr/bin/ditto "$SPARKLE/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
        install -m 755 "$WORK/Harness" "$app/Contents/MacOS/Harness"
    fi
    python3 - "$app/Contents/Info.plist" "$build" "$version" "$BASE" "$PUBLIC" "$DOMAIN" "$APP_NAME" "$FULL" <<'PY'
import plistlib, sys, base64, pathlib
path, build, version, base, public, domain, name, full = sys.argv[1:]
assert len(base64.b64decode(public, validate=True)) == 32
info = {}
if full == "1":
    info = plistlib.loads(pathlib.Path(path).read_bytes())
    assert info["CFBundleIdentifier"] == domain and info["ZagUpdatesReady"] is False
    assert "SUFeedURL" not in info
info.update({
        "CFBundleIdentifier": domain,
        "CFBundleName": name,
        "CFBundleDisplayName": name,
        "CFBundleExecutable": "ZagInstaller" if full == "1" else "Harness",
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
    })
if base.startswith("http://127.0.0.1:"):
    info["NSAppTransportSecurity"] = {"NSAllowsLocalNetworking": True}
else:
    info.pop("NSAppTransportSecurity", None)
with open(path, "wb") as f:
    plistlib.dump(info, f)
PY
    codesign --force --sign - "$app"
    codesign --verify --deep --strict "$app"
}
APP="$WORK/$APP_NAME.app"
NEXT="$WORK/next/$APP_NAME.app"
build_app "$APP" 8 0.2.0
build_app "$NEXT" 9 0.2.1
ARCHIVE="$WORK/serve/zLoader-update-test-9.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$NEXT" "$ARCHIVE"
SIG="$("$SPARKLE/bin/sign_update" --account "$ACCOUNT" -p "$ARCHIVE")"
"$SPARKLE/bin/sign_update" --account "$ACCOUNT" --verify "$ARCHIVE" "$SIG"
NOTES_SIG=""
if [[ "$HTTPS_TEST" == 1 ]]; then
    cat > "$WORK/serve/zLoader-update-test-9.html" <<'HTML'
<!doctype html><html lang="en"><meta charset="utf-8"><title>zLoader private HTTPS test</title><h2>zLoader 0.2.1 (9)</h2><p>Private update rehearsal. This update verifies signed release notes, archive delivery and full application replacement over HTTPS.</p><p>No device operations or real Apple ID access are enabled.</p></html>
HTML
    NOTES_SIG="$("$SPARKLE/bin/sign_update" --account "$ACCOUNT" -p "$WORK/serve/zLoader-update-test-9.html")"
    "$SPARKLE/bin/sign_update" --account "$ACCOUNT" --verify "$WORK/serve/zLoader-update-test-9.html" "$NOTES_SIG"
fi
python3 - "$ARCHIVE" "$BASE" "$SIG" "$NOTES_SIG" <<'PY'
import base64, sys, pathlib, xml.etree.ElementTree as ET
archive, base, sig, notes_sig = sys.argv[1:]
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
if notes_sig:
    notes = archive.parent / "zLoader-update-test-9.html"
    assert len(base64.b64decode(notes_sig, validate=True)) == 64
    ET.SubElement(item, f"{{{ns}}}releaseNotesLink", {
        f"{{{ns}}}edSignature": notes_sig, f"{{{ns}}}length": str(notes.stat().st_size)
    }).text = base + "/" + notes.name
ET.ElementTree(rss).write(archive.parent / "appcast.xml", encoding="utf-8", xml_declaration=True)
PY
"$SPARKLE/bin/sign_update" --account "$ACCOUNT" "$WORK/serve/appcast.xml"
"$SPARKLE/bin/sign_update" --account "$ACCOUNT" --verify "$WORK/serve/appcast.xml"
if [[ "$HTTPS_TEST" == 1 ]]; then
    echo "PASS: isolated HTTPS rehearsal assets signed."
    echo "Upload ONLY these three files to the IP-restricted private-test location:"
    echo "$WORK/serve"
    echo "No upload has been performed. Do not publish to beta or stable."
    read -r -p "After private HTTPS deployment, press Return to verify delivery: " </dev/tty
    for FILE in appcast.xml zLoader-update-test-9.zip zLoader-update-test-9.html; do
        curl --proto '=https' --fail --silent --show-error --connect-timeout 15 --max-time 180 \
            --output "$WORK/readback-$FILE" "$BASE/$FILE"
        cmp "$WORK/readback-$FILE" "$WORK/serve/$FILE"
    done
    "$SPARKLE/bin/sign_update" --account "$ACCOUNT" --verify "$WORK/readback-appcast.xml"
    "$SPARKLE/bin/sign_update" --account "$ACCOUNT" --verify "$WORK/readback-zLoader-update-test-9.zip" "$SIG"
    "$SPARKLE/bin/sign_update" --account "$ACCOUNT" --verify "$WORK/readback-zLoader-update-test-9.html" "$NOTES_SIG"
    echo "PASS: HTTPS feed, archive and release notes match signed local assets."
else
    curl --noproxy '*' --fail --silent --output "$WORK/feed-readback.xml" "$BASE/appcast.xml"
    cmp "$WORK/feed-readback.xml" "$WORK/serve/appcast.xml"
    echo "PASS: signed loopback feed and archive ready"
fi
if [[ "$FULL" == 1 ]]; then
    # Only the isolated test app's preferences domain is written.
    # Never call the genuine account Keychain or seed real credentials.
    MARKER="$(uuidgen)"
    PREFS='["update-test@example.invalid"]'
    defaults write "$DOMAIN" updateTestMarker -string "$MARKER"
    defaults write "$DOMAIN" rememberedAppleIDs -string "$PREFS"
    defaults write "$DOMAIN" rememberedAppleID -string ""
fi
if [[ "$FAULT_TEST" == 1 ]]; then
    # Fault bytes are served only on 127.0.0.1 from the separate credential-free harness.
    # Verify original app before each stage; never touch the private functional app.
    BASE_HASH="$(shasum -a 256 "$APP/Contents/MacOS/Harness" | awk '{print $1}')"
    verify_baseline() {
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")" == 8 ]]
        codesign --verify --deep --strict "$APP"
        [[ "$(shasum -a 256 "$APP/Contents/MacOS/Harness" | awk '{print $1}')" == "$BASE_HASH" ]]
    }
    for MODE in bad-feed bad-archive interrupted; do
        echo "$MODE" > "$WORK/mode"
        open -n "$APP"
        case "$MODE" in
            bad-feed)
                echo "TEST 1: Check for Updates. Expect a feed/signature error. Do NOT install."
                EXPECTED="bad-feed appcast.xml" ;;
            bad-archive)
                echo "TEST 2: Check for Updates, choose Install Update. Expect an invalid update error."
                EXPECTED="bad-archive zLoader-update-test-9.zip" ;;
            interrupted)
                echo "TEST 3: Check for Updates, choose Install Update. Expect download failure."
                EXPECTED="interrupted zLoader-update-test-9.zip" ;;
        esac
        echo "Dismiss the error, quit the Recovery Test app (Command-Q), then return here."
        read -r -p "Press Return only after the error and app quit: " </dev/tty
        grep -Fxq "$EXPECTED" "$WORK/events"
        verify_baseline
        echo "PASS: $MODE request observed; original signed build 8 remains intact."
    done
    echo normal > "$WORK/mode"
    echo "TEST 4: Retry with the unmodified feed and archive."
fi
open -n "$APP"
echo "Click Check for Updates, install, and verify the relaunched test window says Build 9."
echo "Keep this Terminal open throughout the test."
read -r -p "After the test app relaunches, press Return to verify: " </dev/tty
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
[[ "$BUILD" == 9 ]] || { echo "FAIL: expected build 9, found $BUILD" >&2; exit 1; }
codesign --verify --deep --strict "$APP"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")" == "$DOMAIN" ]]
if [[ "$FULL" == 1 ]]; then
    [[ "$(defaults read "$DOMAIN" updateTestMarker)" == "$MARKER" ]]
    [[ "$(defaults read "$DOMAIN" rememberedAppleIDs)" == "$PREFS" ]]
    ENGINE="$APP/Contents/Resources/DesktopEngine"
    EXPECTED="$NEXT/Contents/Resources/DesktopEngine"
    # Compare the full bundled payload, then run only offline capability/help probes.
    diff -qr "$EXPECTED" "$ENGINE"
    env -i HOME="$WORK" PATH=/usr/bin:/bin "$ENGINE/python/bin/python3" -I -B -c 'import sys, ssl, hashlib; assert sys.version_info[:3] == (3,14,10)'
    [[ "$("$ENGINE/helpers/zag-usb" capabilities)" == '{"native_install_dev":true}' ]]
    env -i HOME="$WORK" PATH="$ENGINE/helpers:/usr/bin:/bin" PYTHONDONTWRITEBYTECODE=1 "$ENGINE/python/bin/python3" -B "$ENGINE/tools/zag-installer/zag_installer.py" --help >/dev/null
    echo "PASS: isolated preferences and synthetic remembered Apple ID survived"
    echo "PASS: complete bundled engine matches build 9; offline runtime checks passed"
fi
if [[ "$FAULT_TEST" == 1 ]]; then
    grep -Fxq "normal zLoader-update-test-9.zip" "$WORK/events"
    echo "PASS: normal archive request observed after fault tests."
fi
echo "PASS: Sparkle replacement reached build 9 and bundle signature verifies."
