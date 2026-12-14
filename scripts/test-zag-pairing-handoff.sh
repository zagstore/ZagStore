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

if xcrun swiftc "$(dirname "$0")/ZagLocalizationStub.swift" -parse-as-library "$ROOT/Feather/Utilities/ZagDeviceWording.swift" "$ROOT/Feather/Utilities/ZagDeviceFamilyPolicy.swift" \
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

check "nothing is requested before the user agrees" bash -c "! grep -q 'pairingReceiver.accept' '$SETUP' && [ \$(grep -c 'await receiver.accept()' '$RECEIVER') -eq 2 ] && grep -q 'receiver.host.localized(mac: \"Use Pairing from This Mac\",' '$RECEIVER'"
check "a different pairing needs a second explicit confirmation" grep -q 'Button(ZagAppLanguage.localized("Replace"), role: .destructive) { Task { await receiver.confirmReplacement(true) } }' "$RECEIVER"
check "closing setup during the replacement question keeps the current pairing" grep -q 'case .confirmReplace:' "$RECEIVER"
check "each response is consumed once" grep -q 'One response per request' "$RECEIVER"
check "a replacement is kept only after the device confirms it" grep -q 'Self.legacyPairingStore.commitReplacement()' "$CORE"
check "an unconfirmed replacement is rolled back at launch" grep -q 'rollBackReplacement()) == true' "$CORE"
check "the device identity comes from the session and must be the bootstrap device" grep -q 'verifyLegacyPairing(expectedUDID: expectedUDID)' "$CORE"
check "Try Again is offered only when no request reached the Mac" grep -q 'return transaction == nil && (try? bootstrap.validate()) != nil' "$RECEIVER"
check "the one-time key is dropped once a response is consumed and on every failure" bash -c "[ \$(grep -c 'discardKey()' '$RECEIVER') -ge 5 ] && grep -B2 -A2 'private func fail' '$RECEIVER' | grep -q discardKey"
check "pairing-failure-v1 is advertised only through the receiver's own accepted list" bash -c "grep -q 'accepts: Handoff.accepted(transport: modern ? .rppairing : .lockdown),' '$RECEIVER' && ! grep -q 'pairingFailureV1' '$RECEIVER' && grep -q ': \[.lockdownPairRecordV1, .pairingFailureV1\]$' '$ROOT/Feather/Utilities/ZagPairingHandoff.swift'"
check "the receiver reads the failure label on the response path" grep -q 'bootstrap.unwrap(wire, label: Handoff.failureLabel' "$RECEIVER"
check "a failure notice is verified against the pending request before it ends the setup" grep -q 'if let requestBytes, key != nil, (try? Handoff.verifyFailure(notice, request: requestBytes)) != nil {' "$RECEIVER"
check "a verified failure discards the key and request and is never a verified installation" bash -c "sed -n '/private func preparationFailed/,/^	}/p' '$RECEIVER' | grep -q discardKey && sed -n '/private func preparationFailed/,/^	}/p' '$RECEIVER' | grep -q 'installationVerified = false' && ! sed -n '/private func preparationFailed/,/^	}/p' '$RECEIVER' | grep -q 'acknowledge('"
check "a failure is terminal: Try Again needs a setup where no request reached the Mac" bash -c "sed -n '/private func preparationFailed/,/^	}/p' '$RECEIVER' | grep -q 'phase = .failed' && grep -q 'return transaction == nil' '$RECEIVER'"
check "the failure message offers manual pairing" grep -q 'or import a pairing file in Settings › Installation.")' "$RECEIVER"
check "an installed pairing is checked before anything is offered" bash -c "sed -n '/func start()/,/^	}/p' '$RECEIVER' | grep -q 'phase = .checkingExisting' && grep -q 'Task { await checkExisting() }' '$RECEIVER'"
check "a working pairing can be kept without any request (request-less declined)" bash -c "sed -n '/func keepCurrent/,/^	}/p' '$RECEIVER' | grep -q 'acknowledge(.declined, reason: nil, outcome: .retained' && ! sed -n '/func keepCurrent/,/^	}/p' '$RECEIVER' | grep -q 'accept('"
check "with a pairing installed, a request needs explicit replacement consent" bash -c "grep -q 'guard modern || ZagRPPairingCore.shared.legacyRecord == nil || consented else { return }' '$RECEIVER' && grep -q 'Button(ZagAppLanguage.localized(\"Request New Pairing\"), role: .destructive) { Task { await receiver.accept(replacingCurrent: true) } }' '$RECEIVER'"
check "cleanup evidence is compiled only with ZAG_PAIRING_CLEANUP_DEV, which no committed configuration sets" bash -c "! grep -rq 'ZAG_PAIRING_CLEANUP_DEV' '$ROOT/Feather.xcodeproj' '$ROOT/Makefile' && ! ls '$ROOT'/*.xcconfig '$ROOT'/Feather/*.xcconfig 2>/dev/null | xargs grep -l ZAG_PAIRING_CLEANUP_DEV 2>/dev/null | grep -q . && grep -q '#if ZAG_PAIRING_CLEANUP_DEV' '$ROOT/Feather/Utilities/ZagPairingHandoff.swift'"
check "no suspension point between reading the pairing store and writing the evidence" bash -c "sed -n '/let verifiedSession = await confirmInstalledPairing/,/acknowledge(status, reason: reason?.rawValue, disposition: evidence)/p' '$RECEIVER' | tail -n +2 | grep -q legacyStorageState && ! sed -n '/let verifiedSession = await confirmInstalledPairing/,/acknowledge(status, reason: reason?.rawValue, disposition: evidence)/p' '$RECEIVER' | tail -n +2 | grep -q await"
check "evidence only when this request advertised it" grep -q 'let evidence = offersDisposition' "$RECEIVER"
check "the outcome extension only without a request and only when the bootstrap lists it" grep -q 'let extended = transaction == nil && status == .declined && offersRetainedOutcome' "$RECEIVER"
check "the retained digest is read after the confirming session with no suspension point" bash -c "sed -n '/func keepCurrent/,/^	}/p' '$RECEIVER' | sed -n '/await core.verifyLegacyPairing/,\$p' | tail -n +2 | grep -q 'legacyStorageState' && [ \$(sed -n '/func keepCurrent/,/^	}/p' '$RECEIVER' | grep -c await) -eq 1 ]"
check "pairing runs only after the identity step" grep -q 'if offersPairing && identityStepFinished' "$SETUP"
check "manual pairing import stays available" grep -q 'NavigationLink(ZagAppLanguage.localized("Set Up Installation Pairing")) { InstallationView() }' "$SETUP"
check "pairing credentials are never logged" bash -c "! grep -nE 'ZagLogger.*(record|payload|hostID)' '$RECEIVER'"

if [ "$FAILURES" -gt 0 ]; then echo "$FAILURES pairing handoff check(s) failed"; exit 1; fi
echo "All pairing handoff checks passed"

# Negotiated identity-independent continuation must not masquerade as success.
grep -q 'bootstrap.wrap(Data(), label: "pairing-only")' "$SETUP"
grep -q 'bootstrap.pairingCapabilities?.contains(ZagPairingHandoff.independentCapability) == true' "$SETUP"
grep -q 'verifiedExisting || handoff.setupAcknowledged || pairingOnly' "$SETUP"
echo "PASS: negotiated pairing-only continuation source guards"
