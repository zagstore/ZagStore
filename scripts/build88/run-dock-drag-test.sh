#!/bin/bash
# Build 88: real-finger test of the floating dock and its collapsed edge tab.
# Extracts ZagDockDragController from MultitaskDockView.swift (the shipping
# source, unchanged), builds a small app that hosts dock-shaped SwiftUI content
# the way MultitaskDockManager does, and drives it with XCUITest drags that
# start on SwiftUI buttons and hold at the end. Fails unless the dock follows
# the finger on every frame while the gesture is active.
#   run-dock-drag-test.sh [MultitaskDockView.swift]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="${1:-$ROOT/ZagContainers/LiveContainer/LiveContainerSwiftUI/MultitaskSupport/MultitaskDockView.swift}"
SIM="${SIMULATOR_ID:-$(xcrun simctl list devices available | grep -m1 'iPhone 17 Pro (' | grep -oE '[0-9A-F-]{36}')}"
W="$(mktemp -d "${TMPDIR:-/tmp/}zag-dock-test.XXXXXX")"
cp -R "$ROOT/scripts/build88/dock-test/App" "$ROOT/scripts/build88/dock-test/UITests" "$W/"
{ echo "import UIKit"; awk '/^\/\/ MARK: - ZagDockDragController/,/^\/\/ END ZagDockDragController/' "$SRC"; } > "$W/App/ZagDockDragController.swift"
grep -q "final class ZagDockDragController" "$W/App/ZagDockDragController.swift" || { echo "RESULT FAIL: ZagDockDragController not found in $SRC"; exit 1; }
python3 "$ROOT/scripts/build88/dock-test/make-project.py" "$W" >/dev/null
xcrun simctl boot "$SIM" 2>/dev/null || true; xcrun simctl bootstatus "$SIM" >/dev/null
set +e
xcodebuild test -project "$W/DockDragTest.xcodeproj" -scheme DockDragTest -destination "id=$SIM" \
  -derivedDataPath "$W/dd" CODE_SIGNING_ALLOWED=NO > "$W/test.log" 2>&1
rc=$?
set -e
grep -E "DOCK-TEST|error:|XCTAssert|Test Case .* (passed|failed)|\*\* TEST" "$W/test.log" | sed 's/^.*DOCK-TEST/DOCK-TEST/' | head -40
[ $rc -eq 0 ] && echo "RESULT PASS" || { echo "RESULT FAIL (log: $W/test.log)"; exit 1; }
