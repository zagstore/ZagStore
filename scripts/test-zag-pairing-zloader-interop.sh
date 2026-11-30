#!/bin/bash
# Desktop pairing delivery: zLoader's real sender (handoff.py and the
# DesktopHandoff sealing helper, from a zLoader revision) against Zag Store's
# real receiver protocol code. Simulated device; nothing is written to one.
#
# Usage: scripts/test-zag-pairing-zloader-interop.sh [ZLOADER_REVISION]
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
REVISION=${1:-a55666393cd02ec88d919fa5265cdf2ca7ff4b42}
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-pairing-interop.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/zloader" "$WORK/run"
if ! git -C "$ROOT" archive "$REVISION" tools/zag-installer Feather/Utilities/ZagIdentityHandoffEnvelope.swift \
	| tar -x -C "$WORK/zloader"; then
	echo "FAIL  zLoader revision $REVISION is not available"
	exit 1
fi
grep -q 'def pairing_exchange' "$WORK/zloader/tools/zag-installer/handoff.py" || {
	echo "FAIL  zLoader revision $REVISION has no pairing sender"
	exit 1
}
if ! xcrun swiftc -parse-as-library \
	"$ROOT/Feather/Utilities/ZagIdentityHandoffEnvelope.swift" \
	"$ROOT/Feather/Utilities/ZagPairingHandoff.swift" \
	"$ROOT/Feather/Utilities/ZagLegacyPairing.swift" \
	"$ROOT/scripts/ZagPairingInteropPeer.swift" \
	-o "$WORK/peer" 2>"$WORK/swiftc.log"; then
	cat "$WORK/swiftc.log"
	echo "FAIL  the Zag Store peer did not compile"
	exit 1
fi
echo "zLoader revision: $(git -C "$ROOT" rev-parse "$REVISION")"
perl -e 'alarm 600; exec @ARGV' python3 -I "$ROOT/scripts/zag_pairing_zloader_interop.py" \
	"$WORK/zloader" "$ROOT" "$WORK/peer" "$WORK/run"
