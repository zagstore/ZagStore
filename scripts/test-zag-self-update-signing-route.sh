#!/bin/bash
# Unit tests for ZagSelfUpdateSigningRoute: which pipeline signs a
# self-update for each kind of installation. Compiles the production file
# with the test on this Mac; no device, network or Apple service is used.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
cp "$ROOT/scripts/ZagSelfUpdateSigningRouteTests.swift" "$WORK/main.swift"
swiftc -O -o "$WORK/route" "$ROOT/Feather/Utilities/ZagSelfUpdateSigningRoute.swift" "$WORK/main.swift"
"$WORK/route"
