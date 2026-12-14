#!/bin/bash
# Optional argument: an extracted distribution-signed .app to verify end to end.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -keyout "$work/key" -outform DER \
  -out "$work/leaf.der" -subj '/CN=Apple Distribution: Fixture/OU=TESTTEAM01' 2>/dev/null
swiftc "$(dirname "$0")/ZagLocalizationStub.swift" -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$work/modules}" \
  Feather/Utilities/FreeAccount/{ZagSigningKey,ZagCMSVerifier,ZagMobileProvision,ZagImportedIdentityProfileMatch}.swift \
  Feather/Utilities/{ZagMachOSignatureInspector,ZagMainInstallationIdentity,ZagBadgePresentations}.swift \
  scripts/ZagInstallationIdentityTests.swift -o "$work/test"
"$work/test" "$work" "$@"
