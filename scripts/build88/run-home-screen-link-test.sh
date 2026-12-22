#!/bin/bash
# Build 88: compiles ZagHomeScreenLink (the shipping source, cut at its public
# bridge) with stubs on the Mac and runs the link validation checks.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
W="$(mktemp -d "${TMPDIR:-/tmp/}zag-home-link.XXXXXX")"
SRC="$ROOT/ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag/ZagHomeScreen.swift"
awk '/^\/\/ MARK: - Public bridge/{exit} {print}' "$SRC" | grep -v '^import SwiftUI$\|^import UIKit$' > "$W/link.swift"
grep -q "enum ZagHomeScreenLink" "$W/link.swift"
xcrun swiftc -swift-version 5 -o "$W/test" "$ROOT/scripts/build88/home-screen/stubs.swift" "$W/link.swift" "$ROOT/scripts/build88/home-screen/main.swift" 2>&1 | grep -E "error" || true
"$W/test"
