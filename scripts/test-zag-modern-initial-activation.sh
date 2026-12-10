#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
swiftc "$ROOT/Feather/RPPairing/ZagSavedPairing.swift" "$ROOT/scripts/ZagModernInitialActivationTests.swift" -o "$WORK/tests"
"$WORK/tests"
