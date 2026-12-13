#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
xcrun swiftc -parse-as-library \
    "$ROOT/Feather/Utilities/ZagPersonalTranslations.swift" \
    "$ROOT/scripts/ZagPersonalTranslationsTests.swift" \
    -o "$WORK/tests"
"$WORK/tests"
