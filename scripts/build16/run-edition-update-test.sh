#!/bin/bash
# Build 16: configuration-aware updater rules, from the shipping sources.
set -euo pipefail
ROOT="$(cd "${1:-$(dirname "$0")/../..}" && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
echo 'enum ZagAppLanguage { static func localized(_ s: String) -> String { s } }' > "$WORK/stub.swift"
# Top-level test code: compile it as the main file.
cp "$ROOT/scripts/build16/ZagEditionUpdateTests.swift" "$WORK/main.swift"
xcrun swiftc "$ROOT/Feather/Utilities/ZagUpdateMetadataV2.swift" "$ROOT/Feather/Utilities/ZagInstalledEdition.swift" "$WORK/stub.swift" "$WORK/main.swift" -o "$WORK/t"
"$WORK/t"
