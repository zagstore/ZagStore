#!/bin/bash
# Build 85: simulator screenshots of the production workspace views, with
# the harness's sample data (ZagScreensHarness.swift). Signs, installs on
# devices and publishes nothing.
#   capture-screens.sh <output dir> "<screen> ..."   [SIMULATOR_ID, APPEARANCES, CONTENT_SIZE, ORIENTATION]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$1"; SCREENS="${2:-workspace}"
mkdir -p "$OUT"
Z="$ROOT/ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag"
SIMULATOR_ID="${SIMULATOR_ID:-$(xcrun simctl list devices available | grep -m1 'iPhone 17 Pro (' | grep -oE '[0-9A-F-]{36}')}"
WORK="${WORK:-$(mktemp -d "${TMPDIR:-/tmp/}zag-b85-screens.XXXXXX")}"
BUNDLE_ID=local.zagstore.build85-screens
APP="$WORK/Screens.app"; mkdir -p "$APP"
xcrun -sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios16.4-simulator" -parse-as-library \
	-module-cache-path "$WORK/module-cache" \
	"$ROOT/scripts/build85/ZagScreensStubs.swift" "$Z/ZagContainerStyle.swift" $(for f in $Z/ZagWorkspace*.swift; do echo "$f"; done) \
	$(ls "$ROOT"/scripts/build85/ZagScreens*Extra.swift 2>/dev/null || true) \
	"$Z/ZagContainersInfo.swift" \
	"$ROOT/scripts/build85/ZagScreensHarness.swift" -o "$APP/Screens"
# Build 86: the Store's real Containers artwork and glyph.
ASSETS="$WORK/Assets.xcassets"; rm -rf "$ASSETS"; mkdir -p "$ASSETS"
echo '{"info":{"author":"xcode","version":1}}' > "$ASSETS/Contents.json"
cp -R "$ROOT/Feather/Resources/Assets.xcassets/ZagContainers.imageset" "$ROOT/Feather/Resources/Assets.xcassets/zag.containers.symbolset" "$ASSETS/"
xcrun actool "$ASSETS" --compile "$APP" --platform iphonesimulator --minimum-deployment-target 16.4 --output-partial-info-plist "$WORK/assets.plist" >/dev/null
cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleExecutable</key><string>Screens</string>
<key>CFBundleName</key><string>Screens</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>16.4</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
<key>UISupportedInterfaceOrientations~ipad</key><array><string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1
xcrun simctl boot "$SIMULATOR_ID" 2>/dev/null || true
xcrun simctl bootstatus "$SIMULATOR_ID" >/dev/null
xcrun simctl status_bar "$SIMULATOR_ID" override --time 9:41 --batteryLevel 100 --cellularBars 4 >/dev/null 2>&1 || true
xcrun simctl ui "$SIMULATOR_ID" content_size "${CONTENT_SIZE:-large}"
# A launch straight after a text-size change can draw a blank first frame.
sleep 2
xcrun simctl install "$SIMULATOR_ID" "$APP"
# Build 86: THEME=#RRGGBB sets the Store's custom tint (Feather.userTintColor).
if [ -n "${THEME:-}" ]; then xcrun simctl spawn "$SIMULATOR_ID" defaults write "$BUNDLE_ID" Feather.userTintColor "$THEME"
else xcrun simctl spawn "$SIMULATOR_ID" defaults delete "$BUNDLE_ID" Feather.userTintColor >/dev/null 2>&1 || true; fi
for appearance in ${APPEARANCES:-dark}; do
	xcrun simctl ui "$SIMULATOR_ID" appearance "$appearance"
	sleep 1
	for screen in $SCREENS; do
		shot="$OUT/$screen-$appearance${SUFFIX:-}.png"
		# A first launch after a text-size change can stay blank; relaunch then.
		for attempt in 1 2 3; do
			SIMCTL_CHILD_ZAG_ORIENTATION="${ORIENTATION:-portrait}" SIMCTL_CHILD_ZAG_SCREEN=$screen xcrun simctl launch --terminate-running-process "$SIMULATOR_ID" "$BUNDLE_ID" >/dev/null
			sleep "${SETTLE:-3}"
			xcrun simctl io "$SIMULATOR_ID" screenshot "$shot" >/dev/null 2>&1
			(( $(stat -f%z "$shot") > 200000 )) && break
			echo "blank frame for $screen-$appearance (attempt $attempt), relaunching" >&2
		done
	done
done
xcrun simctl terminate "$SIMULATOR_ID" "$BUNDLE_ID" >/dev/null 2>&1 || true
ls "$OUT"
