#!/bin/bash
# Build 88 (from Build 87): runs the real DecoratedAppSceneViewController.m in a simulator app
# (window_sim_test.m). Optional first argument: another revision of the .m
# (negative control, e.g. Build 85 must abort).
#   run-window-sim-test.sh [controller.m]   [SIMULATOR_ID]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LC="$ROOT/ZagContainers/LiveContainer"
SRC="${1:-$LC/LiveContainerSwiftUI/MultitaskSupport/DecoratedAppSceneViewController.m}"
SIM="${SIMULATOR_ID:-$(xcrun simctl list devices available | grep -m1 'iPhone 17 Pro (' | grep -oE '[0-9A-F-]{36}')}"
W="$(mktemp -d "${TMPDIR:-/tmp/}zag-window-test.XXXXXX")"
M="$W/LiveContainerSwiftUI/MultitaskSupport"; mkdir -p "$M" "$W/LiveContainer"
for h in AppSceneViewController.h DecoratedAppSceneViewController.h PiPManager.h ResizeHandleView.h ResizeHandleView.m VirtualWindowsHostView.h UIKitPrivate+MultitaskSupport.h; do
  cp "$LC/LiveContainerSwiftUI/MultitaskSupport/$h" "$M/"
done
cp "$LC"/LiveContainer/*.h "$W/LiveContainer/"
cp "$SRC" "$M/DecoratedAppSceneViewController.m"
cp "$ROOT/scripts/build88/window_sim_swift_header.h" "$M/LiveContainerSwiftUI-Swift.h"
cp "$ROOT/scripts/build88/window_sim_stubs.m" "$ROOT/scripts/build88/window_sim_test.m" "$M/"
# The one real helper the controller needs from UIKitHooks.m (not its hooks).
{ echo '#import <UIKit/UIKit.h>'; awk '/^UIEdgeInsets LCUIEdgeInsetsRotateToOrientation/,/^}/' "$LC/LiveContainerSwiftUI/MultitaskSupport/UIKitHooks.m"; } > "$M/window_sim_insets.m"
SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"; ARCH="$(uname -m)"
APP="$W/WindowTest.app"; mkdir -p "$APP"
xcrun --sdk iphonesimulator clang -target "$ARCH-apple-ios17.0-simulator" -isysroot "$SDK" -fobjc-arc -fmodules -w \
  -I "$M" -I "$W/LiveContainer" -framework UIKit -framework AVKit \
  "$M/DecoratedAppSceneViewController.m" "$M/ResizeHandleView.m" "$M/window_sim_stubs.m" "$M/window_sim_test.m" "$M/window_sim_insets.m" -o "$APP/WindowTest"
cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.zagstore.build88-window-test</string>
<key>CFBundleExecutable</key><string>WindowTest</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string>
<key>MinimumOSVersion</key><string>17.0</string><key>UILaunchScreen</key><dict/></dict></plist>
PLIST
# The Store's asset catalogue, so the controller finds zag.sliders as on device.
xcrun actool --compile "$APP" --platform iphonesimulator --minimum-deployment-target 17.0 --output-partial-info-plist "$W/assets.plist" \
  "$ROOT/Feather/Resources/Assets.xcassets" >/dev/null 2>&1 || echo "note: asset catalogue not compiled"
codesign --force --sign - "$APP" >/dev/null 2>&1
xcrun simctl boot "$SIM" 2>/dev/null || true; xcrun simctl bootstatus "$SIM" >/dev/null
xcrun simctl install "$SIM" "$APP"
DATA="$(xcrun simctl get_app_container "$SIM" local.zagstore.build88-window-test data)"
rm -f "$DATA/tmp/window-test.txt"
xcrun simctl launch --terminate-running-process "$SIM" local.zagstore.build88-window-test >/dev/null
# Wait for the result line; an abort ends the process without one.
for i in $(seq 1 120); do
  sleep 1
  grep -q "^RESULT" "$DATA/tmp/window-test.txt" 2>/dev/null && break
  if [ "$i" -gt 5 ] && ! xcrun simctl spawn "$SIM" launchctl list 2>/dev/null | grep "build88-window-test" | grep -qv "^-"; then
    sleep 2; break
  fi
done
cat "$DATA/tmp/window-test.txt" 2>/dev/null || echo "(no report)"
grep -q "^RESULT PASS" "$DATA/tmp/window-test.txt" 2>/dev/null || { echo "RESULT FAIL (aborted or incomplete)"; exit 1; }
