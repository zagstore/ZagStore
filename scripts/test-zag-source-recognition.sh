#!/bin/bash
# Add Source recognition on the iOS simulator: parsing, debounce, obsolete
# requests, duplicates, tint contrast, and live decoding of the official and
# featured repositories with the production fetch (ZAG_SKIP_NETWORK=1 skips).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-source-recognition.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
SIMULATOR_ID="${SIMULATOR_ID:-$(xcrun simctl list devices booted | grep -oE '[0-9A-F-]{36}' | head -1)}"
[ -n "$SIMULATOR_ID" ] || { echo "SKIP: no booted simulator"; exit 0; }
FEATURED=$(sed -n '/zagFeaturedSourceURLs: \[URL\] = \[/,/\]/p' "$ROOT/Feather/Views/Sources/SourcesAddView.swift" | grep -oE '"https?://[^"]+"' | tr -d '"' | tr '\n' ' ')
TARGET="$(uname -m)-apple-ios17.0-simulator"
SWIFTC=(xcrun -sdk iphonesimulator swiftc -target "$TARGET" -module-cache-path "$WORK/mc")
# The app's own package modules, as the app links them.
"${SWIFTC[@]}" -parse-as-library -emit-library -static -emit-module -module-name AltSourceKit -emit-module-path "$WORK/AltSourceKit.swiftmodule" \
	$(find "$ROOT/AltSourceKit/Sources/AltSourceKit" -name '*.swift') -o "$WORK/libAltSourceKit.a" 2>"$WORK/build.log" || { cat "$WORK/build.log"; exit 1; }
"${SWIFTC[@]}" -parse-as-library -emit-library -static -emit-module -module-name NimbleJSON -emit-module-path "$WORK/NimbleJSON.swiftmodule" \
	"$ROOT/NimbleKit/Sources/NimbleJSON/NBFetchService.swift" -o "$WORK/libNimbleJSON.a" 2>"$WORK/build.log" || { cat "$WORK/build.log"; exit 1; }
"${SWIFTC[@]}" -parse-as-library -I "$WORK" -L "$WORK" -lAltSourceKit -lNimbleJSON \
	"$ROOT/Feather/Views/Sources/ZagSourceRecognizer.swift" "$ROOT/scripts/ZagSourceRecognizerTests.swift" -o "$WORK/tests" 2>"$WORK/build.log" || { cat "$WORK/build.log"; exit 1; }
codesign -f -s - "$WORK/tests" >/dev/null 2>&1
SIMCTL_CHILD_ZAG_FEATURED="$FEATURED" SIMCTL_CHILD_ZAG_SKIP_NETWORK="${ZAG_SKIP_NETWORK:-0}" xcrun simctl spawn "$SIMULATOR_ID" "$WORK/tests"
