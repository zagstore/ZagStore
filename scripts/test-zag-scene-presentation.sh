#!/bin/bash
# Native document picker presentation and per-scene appearance, driven in a
# throwaway simulator app built from the production sources
# (scripts/ZagScenePresentationHarness.swift): one picker per request, in the
# requesting scene, above sheets; picks, cancel and swipe-to-dismiss reported
# exactly once; style and tint applied to every window (second window on iPad).
# Signs, installs on devices and publishes nothing.
#
#   SIMULATOR_IDS="<udid> <udid>"   default: iPhone 17 Pro and an iPad Pro 11-inch
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
first_sim() { xcrun simctl list devices available | grep -m1 "$1" | grep -oE '[0-9A-F-]{36}'; }
SIMULATOR_IDS="${SIMULATOR_IDS:-$(first_sim 'iPhone 17 Pro (') $(first_sim 'iPad Pro 11-inch')}"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-scene-presentation.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
BUNDLE_ID=local.zagstore.scene-presentation
APP="$WORK/ScenePresentation.app"
mkdir -p "$APP"
xcrun -sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios16.4-simulator" -parse-as-library \
	-module-cache-path "$WORK/module-cache" \
	"$ROOT/NimbleKit/Sources/NimbleViews/UIKit/DocumentPickerPresenter.swift" \
	"$ROOT/Feather/Views/ZagSceneAppearance.swift" \
	"$ROOT/scripts/ZagScenePresentationHarness.swift" -o "$APP/ScenePresentation"
cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleExecutable</key><string>ScenePresentation</string>
<key>CFBundleName</key><string>ScenePresentation</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>16.4</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict>
	<key>UIApplicationSupportsMultipleScenes</key><true/>
</dict>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1
failures=0
for SIM in $SIMULATOR_IDS; do
	name=$(xcrun simctl list devices | grep "$SIM" | sed -E 's/^ *(.*) \(.*/\1/' | sed -E 's/ \([0-9A-F-]{36}\)//' | head -1)
	xcrun simctl boot "$SIM" 2>/dev/null || true
	xcrun simctl bootstatus "$SIM" >/dev/null
	xcrun simctl install "$SIM" "$APP"
	LOG="$(xcrun simctl get_app_container "$SIM" "$BUNDLE_ID" data)/tmp/scene-presentation.log"
	rm -f "$LOG"
	xcrun simctl launch --terminate-running-process "$SIM" "$BUNDLE_ID" >/dev/null
	# Wait while the harness makes progress; give up after 30 s without a new line.
	last=-1; idle=0
	while [ "$idle" -lt 60 ] && ! grep -q DONE "$LOG" 2>/dev/null; do
		now=$(wc -l < "$LOG" 2>/dev/null || echo 0)
		if [ "$now" = "$last" ]; then idle=$((idle + 1)); else idle=0; last=$now; fi
		sleep 0.5
	done
	echo "== $name"
	if ! grep -q DONE "$LOG" 2>/dev/null; then
		cat "$LOG" 2>/dev/null || true
		echo "FAIL: harness did not finish"; failures=$((failures + 1))
	else
		grep -E "^(PASS|FAIL|SCENE-ERROR|CHAIN|WINDOW)" "$LOG"
		grep -q "^FAIL" "$LOG" && failures=$((failures + 1))
	fi
	xcrun simctl terminate "$SIM" "$BUNDLE_ID" 2>/dev/null || true
	xcrun simctl uninstall "$SIM" "$BUNDLE_ID" || true
done
[ "$failures" -eq 0 ] && echo "SUCCESS: scene presentation checks passed" || { echo "FAILED: scene presentation"; exit 1; }
