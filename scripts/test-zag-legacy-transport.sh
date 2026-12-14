#!/bin/bash
# iOS 16 lockdown transport. Behaviour tests compile the real selection,
# pairing, worker and classification code on the host with fake device
# operations; source checks guard the wiring that cannot run on a Mac.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-legacy-transport.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
FAILURES=0

check() {
	local label=$1; shift
	if "$@" >/dev/null 2>&1; then echo "PASS  $label"; else echo "FAIL  $label"; FAILURES=$((FAILURES + 1)); fi
}
absent() { ! grep -qE -- "$1" "$2"; }

CORE="$ROOT/Feather/RPPairing/ZagRPPairingCore.swift"
INSTALLATION="$ROOT/Feather/Views/Settings/Installation/InstallationView.swift"
LEGACY="$ROOT/Feather/Views/Settings/Installation/Legacy"
HEARTBEAT="$ROOT/IDeviceKitten/Sources/IDeviceSwift/Heartbeat"
PREVIEW="$ROOT/Feather/Views/Library/Install/InstallPreviewView.swift"
DOWNLOAD="$ROOT/Feather/Views/Sources/Apps/DownloadButtonView.swift"

if xcrun swiftc "$(dirname "$0")/ZagLocalizationStub.swift" -parse-as-library "$ROOT/Feather/Utilities/ZagDeviceWording.swift" "$ROOT/Feather/Utilities/ZagDeviceFamilyPolicy.swift" \
	"$ROOT/Feather/Utilities/ZagDeviceTransport.swift" \
	"$ROOT/Feather/Utilities/ZagLegacyPairing.swift" \
	"$ROOT/Feather/RPPairing/ZagLegacyLockdownWorker.swift" \
	"$ROOT/Feather/Views/Settings/Installation/Legacy/ZagLegacyInstallationText.swift" \
	"$ROOT/Feather/Utilities/ZagDeviceLink.swift" "$ROOT/Feather/Utilities/ZagVPNConfiguration.swift" \
	"$ROOT/Feather/Utilities/ZagLockdownProbe.swift" \
	"$ROOT/Feather/Utilities/ZagTransportTrace.swift" \
	"$ROOT/scripts/ZagLegacyTransportTests.swift" \
	-o "$WORK/tests" 2>"$WORK/swiftc.log"; then
	if perl -e 'alarm 120; exec @ARGV' "$WORK/tests"; then echo "PASS  legacy transport behaviour tests"; else FAILURES=$((FAILURES + 1)); fi
else
	cat "$WORK/swiftc.log"
	echo "FAIL  legacy transport tests did not compile"
	FAILURES=$((FAILURES + 1))
fi

# Selection is central: no view or dispatcher decides transport by OS version.
check "Installation screen follows the central transport" grep -q 'ZagDeviceTransport.current.isLegacy' "$INSTALLATION"
check "no dispatcher keeps its own iOS 17 transport rule" absent '#available\(iOS 17(\.0)?, \*\) \{ return (2|false) \}' "$PREVIEW"
check "repository installs never use the old InstallationProxy path" absent 'InstallationProxy\(' "$DOWNLOAD"
check "library installs never use the old InstallationProxy path" absent 'InstallationProxy\(' "$PREVIEW"
check "the gateway selects the lockdown worker for every native worker" test "$(grep -c 'legacyWorker\.' "$CORE")" -ge 6
check "on-device pairing is refused on iOS 16 with a reason" grep -q 'unsupportedReason(.createPairing)' "$CORE"
check "lockdown identity is bound to the pairing host" grep -q 'saveIdentity(udid: identity.udid' "$CORE"
check "a pairing that names another device is a mismatch" grep -q 'claimedUDID' "$CORE"

# Freeze regressions.
check "old Tunnel view is gone" test ! -e "$ROOT/Feather/Views/Settings/Installation/Tunnel & Pairing/TunnelView.swift"
check "heartbeat start only enqueues" grep -q 'controlQueue.async' "$HEARTBEAT/Heartbeat+start.swift"
check "heartbeat never holds its lock across device I/O" absent 'restartLock.lock\(\)[^}]*heartbeat_connect' "$HEARTBEAT/Heartbeat+start.swift"
check "superseded heartbeat loops exit" grep -q 'while _isCurrent(session)' "$HEARTBEAT/Heartbeat+start.swift"
check "heartbeat is off unless the gateway selects lockdown" grep -q 'isLegacyLockdownEnabled = true' "$CORE"
check "legacy screens have no per-frame timelines" absent 'TimelineView\(\.animation\)' "$LEGACY/ZagLegacyInstallationView.swift"
check "legacy screen never attaches presentations to a Group" absent '^[[:space:]]*Group \{' "$LEGACY/ZagLegacyInstallationView.swift"
check "legacy links never force-unwrap URLs" absent 'URL\(string: [^)]*\)!' "$LEGACY/ZagLegacyInstallationView.swift"
check "IDeviceSwift clients never borrow the heartbeat's provider" absent '_heartbeat\.provider|HeartbeatManager\.shared\.provider' "$ROOT/IDeviceKitten/Sources/IDeviceSwift/InstallationProxy/InstallationAppProxy.swift"

if [ "$FAILURES" -gt 0 ]; then echo "$FAILURES legacy transport check(s) failed"; exit 1; fi
echo "All legacy transport checks passed"
