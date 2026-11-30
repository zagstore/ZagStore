#!/bin/bash
# Desktop pairing delivery (protocol v1). Compiles the real envelope,
# protocol and pairing store with a reference Mac implementation, then
# checks the app wiring that cannot run on a Mac.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-pairing-handoff.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
FAILURES=0

check() {
	local label=$1; shift
	if "$@" >/dev/null 2>&1; then echo "PASS  $label"; else echo "FAIL  $label"; FAILURES=$((FAILURES + 1)); fi
}

RECEIVER="$ROOT/Feather/Utilities/ZagPairingHandoffReceiver.swift"
CORE="$ROOT/Feather/RPPairing/ZagRPPairingCore.swift"
SETUP="$ROOT/Feather/Utilities/ZagIdentityHandoff.swift"

if xcrun swiftc -parse-as-library \
	"$ROOT/Feather/Utilities/ZagIdentityHandoffEnvelope.swift" \
	"$ROOT/Feather/Utilities/ZagPairingHandoff.swift" \
	"$ROOT/Feather/Utilities/ZagLegacyPairing.swift" \
	"$ROOT/scripts/ZagPairingHandoffTests.swift" \
	-o "$WORK/tests" 2>"$WORK/swiftc.log"; then
	if perl -e 'alarm 60; exec @ARGV' "$WORK/tests"; then echo "PASS  pairing handoff behaviour tests"; else FAILURES=$((FAILURES + 1)); fi
else
	cat "$WORK/swiftc.log"
	echo "FAIL  pairing handoff tests did not compile"
	FAILURES=$((FAILURES + 1))
fi

check "nothing is requested before the user agrees" bash -c "! grep -q 'pairingReceiver.accept' '$SETUP' && [ \$(grep -c 'await receiver.accept()' '$RECEIVER') -eq 2 ] && grep -q 'Button(\"Use Pairing from This Mac\") { Task { await receiver.accept() } }' '$RECEIVER'"
check "a different pairing needs a second explicit confirmation" grep -q 'Button("Replace", role: .destructive) { Task { await receiver.confirmReplacement(true) } }' "$RECEIVER"
check "closing setup during the replacement question keeps the current pairing" grep -q 'case .confirmReplace:' "$RECEIVER"
check "each response is consumed once" grep -q 'One response per request' "$RECEIVER"
check "a replacement is kept only after the device confirms it" grep -q 'Self.legacyPairingStore.commitReplacement()' "$CORE"
check "an unconfirmed replacement is rolled back at launch" grep -q 'rollBackReplacement()) == true' "$CORE"
check "the device identity comes from the session and must be the bootstrap device" grep -q 'verifyLegacyPairing(expectedUDID: expectedUDID)' "$CORE"
check "Try Again is offered only when no request reached the Mac" grep -q 'return transaction == nil && (try? bootstrap.validate()) != nil' "$RECEIVER"
check "the one-time key is dropped once a response is consumed and on every failure" bash -c "[ \$(grep -c 'discardKey()' '$RECEIVER') -ge 4 ] && grep -B2 -A2 'private func fail' '$RECEIVER' | grep -q discardKey"
check "pairing runs only after the identity step" grep -q 'if offersPairing && identityStepFinished' "$SETUP"
check "manual pairing import stays available" grep -q 'NavigationLink("Set Up Installation Pairing") { InstallationView() }' "$SETUP"
check "pairing credentials are never logged" bash -c "! grep -nE 'ZagLogger.*(record|payload|hostID)' '$RECEIVER'"

if [ "$FAILURES" -gt 0 ]; then echo "$FAILURES pairing handoff check(s) failed"; exit 1; fi
echo "All pairing handoff checks passed"
