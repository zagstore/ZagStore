#!/bin/bash
# Foldable display support (iPhone Duo): renders the production modifiers
# (Feather/Views/TabView/ZagFoldableDisplay.swift) in a throwaway simulator app
# on each requested simulator, records what each scene reports, and saves a
# screenshot. The iOS 27.1 APIs are compiled in when
# the simulator SDK is 27.1 or later; otherwise the portable fallback is used.
# Signs, installs on devices and publishes nothing.
#
#   SIMULATOR_IDS="<udid> ..."   default: iPhone 17 Pro and an iPad Pro 11-inch
#   DUO_POSTURES="closed ..."    postures to inject on a foldable (default: all
#                                three; empty for the real reading only)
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
# Each simctl call gets a time limit (seconds), so a stuck simulator fails
# that call instead of hanging the run. macOS has no timeout(1).
simctl() { local limit=$1; shift; perl -e 'alarm shift; exec @ARGV' "$limit" xcrun simctl "$@"; }
screens() { simctl 60 io "$1" enumerate 2>/dev/null | awk '/Screen ID:/{id=$3} /Name: LCD/{print id}' | sort -u; }
shoot() {
	if simctl 60 io "$1" screenshot "$OUT/$2.png" >/dev/null 2>"$WORK/shot.err"; then
		echo "screenshot: $OUT/$2.png"; return
	fi
	echo "default screenshot failed: $(tr '\n' ' ' < "$WORK/shot.err")"
	for id in $(screens "$1"); do
		simctl 60 io "$1" screenshot --display="$id" "$OUT/$2-screen$id.png" >/dev/null 2>"$WORK/shot.err" \
			&& echo "screenshot: $OUT/$2-screen$id.png" \
			|| echo "screen $id screenshot failed: $(tr '\n' ' ' < "$WORK/shot.err")"
	done
}
failures=0
for SIM in $SIMULATOR_IDS; do
	name=$(xcrun simctl list devices | grep "$SIM" | head -1 | sed -E 's/^ *//; s/ \([0-9A-F-]{36}\).*//')
	slug=$(echo "$name" | tr -c 'A-Za-z0-9\n' '-')
	# A first boot can take several minutes on a hosted runner.
	simctl 600 boot "$SIM" 2>/dev/null || true
	simctl 600 bootstatus "$SIM" >/dev/null || { echo "FAIL: $name did not finish booting"; failures=$((failures + 1)); continue; }
	simctl 300 install "$SIM" "$APP" || { echo "FAIL: could not install on $name"; failures=$((failures + 1)); continue; }
	postures=("")
	case "$name" in *Duo*|*Fold*) read -ra extra <<<"${DUO_POSTURES-closed partiallyOpen fullyOpen}"; postures=("" ${extra[@]+"${extra[@]}"}) ;; esac
	for posture in "${postures[@]}"; do
		tag="$slug${posture:+-$posture}"
		LOG="$(simctl 60 get_app_container "$SIM" "$BUNDLE_ID" data)/tmp/foldable.log" \
			|| { echo "FAIL: no app container on $name"; failures=$((failures + 1)); continue; }
		rm -f "$LOG"
		simctl 120 launch --terminate-running-process "$SIM" "$BUNDLE_ID" ${posture:+-ZagPosture "$posture"} >/dev/null \
			|| { echo "FAIL: launch failed on $name"; failures=$((failures + 1)); continue; }
		# Wait for the first page to appear, not just for launch.
		# Wait for the first page, then briefly for READY (4 s after launch;
		# the Duo has not always logged it), so the screenshot shows the app
		# rather than a launch or boot screen.
		for _ in $(seq 1 120); do grep -q "^PAGE" "$LOG" 2>/dev/null && break; sleep 0.5; done
		for _ in $(seq 1 20); do grep -q READY "$LOG" 2>/dev/null && break; sleep 0.5; done
		sleep 2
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
		simctl 60 terminate "$SIM" "$BUNDLE_ID" 2>/dev/null || true
	done
	simctl 120 uninstall "$SIM" "$BUNDLE_ID" || true
done
[ "$failures" -eq 0 ] && echo "SUCCESS: foldable display harness ran" || { echo "FAILED: foldable display"; exit 1; }
