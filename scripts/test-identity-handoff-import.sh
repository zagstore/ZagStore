#!/bin/bash
# Desktop signing identity import: conflict reasons, consent-gated supersede
# of a proven-inactive identity, ambiguous inventories, archiving, paging
# detection and idempotence. Offline and synthetic.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-identity-import.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
FA="$ROOT/Feather/Utilities/FreeAccount"
# Extract only the declarations the import needs from their larger files.
{
	echo 'import Foundation'
	sed -n '/^struct ZagSigningScope: /,/^}$/p' "$FA/ZagAppleAccounts.swift"
	sed -n '/^struct ZagPendingSigningKey: /,/^}$/p' "$FA/ZagFreeAccountProvisioner.swift"
	sed -n '/^struct ZagSigningIdentity: /,/^}$/p' "$FA/ZagSigningModels.swift"
	sed -n '/^struct ZagDeveloperTeam: /,/^}$/p' "$FA/ZagFreeAccountState.swift"
	sed -n '/^struct ZagDevelopmentCertificate: /,/^}$/p' "$FA/ZagFreeAccountProvisioning.swift"
	# The paging check only, from the larger protocol file.
	echo 'enum ZagDeveloperServicesV1 {'
	sed -n '/static func isPaged(/,/^	}$/p' "$FA/ZagDeveloperServicesProtocol.swift"
	echo '}'
} > "$WORK/Models.swift"
grep -q "static func isPaged(" "$WORK/Models.swift"
for declaration in ZagSigningScope ZagPendingSigningKey ZagSigningIdentity ZagDeveloperTeam ZagDevelopmentCertificate; do
	grep -q "^struct $declaration: " "$WORK/Models.swift"
done
swiftc -warnings-as-errors -parse-as-library -target "$(uname -m)-apple-macos13" \
	"$WORK/Models.swift" "$FA/ZagFreeAccountSecretStore.swift" "$FA/ZagSigningIdentityHandoffImport.swift" \
	"$ROOT/scripts/ZagIdentityHandoffImportTests.swift" -o "$WORK/tests"
"$WORK/tests"
