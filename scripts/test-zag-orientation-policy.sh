#!/bin/bash
# Orientation policy: ordinary iPhone displays (and iPhone Duo's outer display)
# stay portrait; a near-square iPhone display may rotate; iPad keeps all.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-orientation-policy.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
SIM="${SIMULATOR_ID:-$(xcrun simctl list devices booted | grep -m1 -oE '[0-9A-F-]{36}')}"
xcrun -sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios16.4-simulator" -parse-as-library \
	-module-cache-path "$WORK/module-cache" \
	"$ROOT/Feather/Utilities/ZagOrientationPolicy.swift" "$ROOT/scripts/ZagOrientationPolicyTests.swift" -o "$WORK/tests"
codesign --force --sign - "$WORK/tests" >/dev/null 2>&1
xcrun simctl spawn "$SIM" "$WORK/tests"
grep -q 'supportedInterfaceOrientationsFor window' "$ROOT/Feather/FeatherApp.swift"
grep -q 'ZagOrientationPolicy.sceneGeometryDidChange' "$ROOT/Feather/Utilities/ZagBatchActions.swift"
echo "PASS: app delegate and scene delegate use the policy"
