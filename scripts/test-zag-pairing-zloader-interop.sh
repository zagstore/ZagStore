#!/bin/bash
# Desktop pairing delivery: zLoader's real sender (handoff.py and the
# DesktopHandoff sealing helper, from a zLoader revision) against Zag Store's
# real receiver protocol code. Simulated device; nothing is written to one.
#
# Usage: scripts/test-zag-pairing-zloader-interop.sh [ZLOADER_REVISION]
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
REVISION=${1:-d9b0fe8b3a4af51ed2d4a1719a0c947dc01eaadf}
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-pairing-interop.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/zloader" "$WORK/run"
# The desktop sources are tools/zag-loader from be9b84aa (the Zag Loader
# rename) and tools/zag-installer before it; the copy here is always named
# tools/zag-installer.
TOOL=tools/zag-installer
git -C "$ROOT" cat-file -e "$REVISION:tools/zag-loader" 2>/dev/null && TOOL=tools/zag-loader
if ! git -C "$ROOT" archive "$REVISION" "$TOOL" Feather/Utilities/ZagIdentityHandoffEnvelope.swift \
	| tar -x -C "$WORK/zloader"; then
	echo "FAIL  zLoader revision $REVISION is not available"
	exit 1
fi
[ "$TOOL" = tools/zag-installer ] || mv "$WORK/zloader/$TOOL" "$WORK/zloader/tools/zag-installer"
grep -q 'def pairing_exchange' "$WORK/zloader/tools/zag-installer/handoff.py" || {
	echo "FAIL  zLoader revision $REVISION has no pairing sender"
	exit 1
}
if ! xcrun swiftc "$(dirname "$0")/ZagLocalizationStub.swift" -parse-as-library \
	"$ROOT/Feather/Utilities/ZagIdentityHandoffEnvelope.swift" \
	"$ROOT/Feather/Utilities/ZagPairingHandoff.swift" \
	"$ROOT/Feather/Utilities/ZagLegacyPairing.swift" \
	"$ROOT/scripts/ZagPairingInteropPeer.swift" \
	-o "$WORK/peer" 2>"$WORK/swiftc.log"; then
	cat "$WORK/swiftc.log"
	echo "FAIL  the Zag Store peer did not compile"
	exit 1
fi
echo "zLoader revision: $(git -C "$ROOT" rev-parse "$REVISION") ($TOOL)"
perl -e 'alarm 600; exec @ARGV' python3 -I "$ROOT/scripts/zag_pairing_zloader_interop.py" \
	"$WORK/zloader" "$ROOT" "$WORK/peer" "$WORK/run"
