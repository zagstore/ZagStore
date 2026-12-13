#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
xcrun swiftc -parse-as-library "$ROOT/Feather/Utilities/ZagTranslationManifest.swift" "$ROOT/Feather/Utilities/ZagPersonalTranslations.swift" "$ROOT/Feather/Utilities/ZagUpdateTrustStore.swift" "$ROOT/scripts/ZagTranslationManifestTests.swift" -o "$WORK/tests"
"$WORK/tests"
