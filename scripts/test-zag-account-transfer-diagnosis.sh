#!/bin/bash
# AT04 diagnostics for desktop Apple ID transfer: compiles the app's
# ZagAccountTransferDiagnosis with the real portal error types and the real
# ZagNativeDeveloperTeam (extracted from the portal), checks every category,
# that no message text or identifier leaks, and that the explanation agrees
# with the exact Personal Team guard. Then checks the handoff still applies
# every guard and reports through the diagnosis. Host only.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-at04.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
F="$ROOT/Feather/Utilities/FreeAccount"
{ echo "import Foundation"; awk '/^struct ZagNativeDeveloperTeam/,/^}/' "$F/ZagNativeDeveloperPortal.swift"; } > "$WORK/team.swift"
grep -q 'static func personalTeam' "$WORK/team.swift" || { echo "FAIL  ZagNativeDeveloperTeam not found"; exit 1; }
{ echo "import Foundation"; awk '/^struct ZagPortalOperationFailure/,/^}/' "$F/ZagSigningDiagnostics.swift"; } > "$WORK/failure.swift"
grep -q 'let underlying: ZagPortalError' "$WORK/failure.swift" || { echo "FAIL  ZagPortalOperationFailure not found"; exit 1; }
printf 'enum ZagASCClient { static let host = "api.appstoreconnect.apple.com" }\n' > "$WORK/shim.swift"
swiftc -parse-as-library -o "$WORK/tests" "$F/ZagAccountTransferDiagnosis.swift" "$F/ZagPortalError.swift" "$ROOT/Feather/Utilities/ZagDeviceWording.swift" "$ROOT/Feather/Utilities/ZagDeviceFamilyPolicy.swift" \
	"$F/ZagFreeAccountTransport.swift" "$WORK/failure.swift" "$F/ZagDeveloperServicesProtocol.swift" \
	"$F/ZagFreeAccountState.swift" "$WORK/team.swift" "$WORK/shim.swift" "$ROOT/scripts/ZagAccountTransferDiagnosisTests.swift"
"$WORK/tests"

H="$ROOT/Feather/Utilities/ZagIdentityHandoff.swift"
check() { grep -qF -- "$1" "$H" && echo "PASS  $2" || { echo "FAIL  $2"; exit 1; }; }
check 'guard ZagNativeDeveloperTeam.personalTeam(in: teams, expectedID: team) != nil else {' "the exact Personal Team guard is unchanged"
check 'guard certificates.contains(where: { $0.data == certificate && $0.expiresAt > .now }),' "the certificate inventory guard is unchanged"
check 'try await machine.candidateDeveloperHeaderResult(token).get()' "header failures keep their reason"
check 'diagnosis = .classify(error, lastFailure: portal.lastFailureReason)' "request failures are classified"
check 'consent: ZagDenyingMutationConsent(), maxRequests: 16)' "validation stays read-only and bounded"
! grep -nE 'accountTransferFailure = .*\\\((error|portal|token|teams|credential)' "$H" \
	&& echo "PASS  no raw error, token or team list is interpolated into the failure" || { echo "FAIL  raw values in the failure"; exit 1; }
echo "SUCCESS: AT04 diagnostics"
