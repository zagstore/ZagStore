#!/bin/bash
# Foldable display support (iPhone Duo): renders the production modifiers
# (Feather/Views/TabView/ZagFoldableDisplay.swift) in a throwaway simulator app
# on each requested simulator, records what each scene reports, and saves a
# screenshot. The iOS 27.1 APIs are compiled in when
# the simulator SDK is 27.1 or later; otherwise the portable fallback is used.
# Signs, installs on devices and publishes nothing.
#
#   SIMULATOR_IDS="<udid> ..."   default: iPhone 17 Pro and an iPad Pro 11-inch
#
# On a foldable (Duo) simulator it also renders each posture: simctl cannot
# fold the simulator, so the harness injects closed, partially open and fully
# open into the production modifiers and logs the real reading beside it.
#   OUT=<dir>                    screenshots and logs (default: a temp folder)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
first_sim() { xcrun simctl list devices available | grep -m1 "$1" | grep -oE '[0-9A-F-]{36}' || true; }
SIMULATOR_IDS="${SIMULATOR_IDS:-$(first_sim 'iPhone 17 Pro (') $(first_sim 'iPad Pro 11-inch')}"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-foldable-display.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
OUT="${OUT:-$WORK/out}"
mkdir -p "$OUT"
SDK_VERSION=$(xcrun --sdk iphonesimulator --show-sdk-version)
FLAGS=()
if [ "$(printf '%s\n27.1\n' "$SDK_VERSION" | sort -V | head -1)" = "27.1" ]; then FLAGS=(-D ZAG_FOLDABLE_SDK); fi
echo "Simulator SDK $SDK_VERSION; foldable APIs compiled: $([ ${#FLAGS[@]} -gt 0 ] && echo yes || echo no)"
BUNDLE_ID=local.zagstore.foldable-display
APP="$WORK/FoldableDisplay.app"
mkdir -p "$APP"
xcrun -sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios16.4-simulator" -parse-as-library ${FLAGS[@]+"${FLAGS[@]}"} \
	-module-cache-path "$WORK/module-cache" \
	"$ROOT/Feather/Views/TabView/ZagFoldableDisplay.swift" \
	"$ROOT/scripts/ZagFoldableDisplayHarness.swift" -o "$APP/FoldableDisplay"
cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleExecutable</key><string>FoldableDisplay</string>
<key>CFBundleName</key><string>FoldableDisplay</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>16.4</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><true/></dict>
<key>UISupportedInterfaceOrientations</key><array>
	<string>UIInterfaceOrientationPortrait</string>
	<string>UIInterfaceOrientationLandscapeLeft</string>
	<string>UIInterfaceOrientationLandscapeRight</string>
</array>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1
# A foldable simulator has more than one screen; when the default capture
# fails, capture each screen simctl enumerates, and keep simctl's error.
screens() { xcrun simctl io "$1" enumerate 2>/dev/null | grep -oiE 'screen id:? *[0-9]+|^ *id:? *[0-9]+' | grep -oE '[0-9]+' | sort -u; }
shoot() {
	if xcrun simctl io "$1" screenshot "$OUT/$2.png" >/dev/null 2>"$WORK/shot.err"; then
		echo "screenshot: $OUT/$2.png"; return
	fi
	echo "default screenshot failed: $(tr '\n' ' ' < "$WORK/shot.err")"
	for id in $(screens "$1"); do
		xcrun simctl io "$1" screenshot --display="$id" "$OUT/$2-screen$id.png" >/dev/null 2>"$WORK/shot.err" \
			&& echo "screenshot: $OUT/$2-screen$id.png" \
			|| echo "screen $id screenshot failed: $(tr '\n' ' ' < "$WORK/shot.err")"
	done
}
failures=0
for SIM in $SIMULATOR_IDS; do
	name=$(xcrun simctl list devices | grep "$SIM" | head -1 | sed -E 's/^ *//; s/ \([0-9A-F-]{36}\).*//')
	slug=$(echo "$name" | tr -c 'A-Za-z0-9\n' '-')
	xcrun simctl boot "$SIM" 2>/dev/null || true
	xcrun simctl bootstatus "$SIM" >/dev/null
	xcrun simctl install "$SIM" "$APP"
	postures=("")
	case "$name" in *Duo*|*Fold*) postures=("" closed partiallyOpen fullyOpen) ;; esac
	for posture in "${postures[@]}"; do
		tag="$slug${posture:+-$posture}"
		LOG="$(xcrun simctl get_app_container "$SIM" "$BUNDLE_ID" data)/tmp/foldable.log"
		rm -f "$LOG"
		xcrun simctl launch --terminate-running-process "$SIM" "$BUNDLE_ID" ${posture:+-ZagPosture "$posture"} >/dev/null
		# Wait for the first page to appear, not just for launch.
		for _ in $(seq 1 120); do grep -q "^PAGE" "$LOG" 2>/dev/null && break; sleep 0.5; done
		sleep 1
		echo "== $name${posture:+ (posture injected: $posture)}"
		if grep -q "^PAGE" "$LOG" 2>/dev/null; then
			grep -vE '^READY' "$LOG" | sort -u
			shoot "$SIM" "$tag"
			if [ ${#FLAGS[@]} -gt 0 ] && ! grep -q "compiled=true" "$LOG"; then
				echo "FAIL: built with SDK $SDK_VERSION but the foldable APIs were not compiled in"; failures=$((failures + 1))
			fi
			if [ -n "$posture" ] && ! grep -q "hinge=$posture" "$LOG"; then
				echo "FAIL: the injected posture $posture did not reach the page"; failures=$((failures + 1))
			fi
			cp "$LOG" "$OUT/$tag.log"
		else
			echo "FAIL: the first page did not appear"; failures=$((failures + 1))
		fi
		xcrun simctl terminate "$SIM" "$BUNDLE_ID" 2>/dev/null || true
	done
	# Exploratory, never fails the run: list the screens and try powering each
	# on, in case that is how the simulator unfolds, then record what the real
	# hinge reading and screen size become.
	if [ "${#postures[@]}" -gt 1 ]; then
		xcrun simctl io "$SIM" enumerate > "$OUT/$slug-screens.txt" 2>&1 || true
		echo "-- screens of $name"; cat "$OUT/$slug-screens.txt"
		for id in $(screens "$SIM"); do
			echo "-- power on screen $id: $(xcrun simctl io "$SIM" screenConfig --display="$id" power on 2>&1 || true)"
		done
		LOG="$(xcrun simctl get_app_container "$SIM" "$BUNDLE_ID" data)/tmp/foldable.log"
		rm -f "$LOG"
		xcrun simctl launch --terminate-running-process "$SIM" "$BUNDLE_ID" >/dev/null || true
		for _ in $(seq 1 60); do grep -q "^PAGE" "$LOG" 2>/dev/null && break; sleep 0.5; done
		sleep 2
		echo "== $name (after powering screens on)"
		grep -vE '^READY' "$LOG" 2>/dev/null | sort -u || true
		cp "$LOG" "$OUT/$slug-screens-on.log" 2>/dev/null || true
		shoot "$SIM" "$slug-screens-on"
		xcrun simctl terminate "$SIM" "$BUNDLE_ID" 2>/dev/null || true
	fi
	xcrun simctl uninstall "$SIM" "$BUNDLE_ID" || true
done
[ "$failures" -eq 0 ] && echo "SUCCESS: foldable display harness ran" || { echo "FAILED: foldable display"; exit 1; }
