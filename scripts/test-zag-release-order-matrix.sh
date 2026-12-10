#!/bin/bash
# Self-update ordering matrix against the production comparison code.
# Usage: bash scripts/test-zag-release-order-matrix.sh [path/to/Feather]
# The optional argument points at another source tree, e.g. the published
# Beta 9 source, to prove what already installed copies will do.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:-$ROOT/Feather}"
COORDINATOR="$SOURCE/Utilities/ZagSelfUpdateCoordinator.swift"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-release-order.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# Every discovery and eligibility check is the same marketing-version-then-build
# comparison that the test reproduces verbatim.
[[ "$(grep -c 'currentVersion.compare(release.version, options: .numeric)' "$COORDINATOR")" == 3 ]]
[[ "$(grep -c 'currentBuild.compare(release.build, options: .numeric)' "$COORDINATOR")" == 3 ]]
grep -q 'ZagPostUpdateMessage.isReleaseAdvance(version: release.version, build: release.build,' "$COORDINATOR"
echo "PASS: coordinator comparisons are the tested expressions ($COORDINATOR)"

xcrun swiftc -O -parse-as-library "$SOURCE/Utilities/ZagPostUpdateMessage.swift" "$ROOT/scripts/ZagReleaseOrderMatrixTests.swift" -o "$WORK/matrix"
"$WORK/matrix"
