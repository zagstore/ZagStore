#!/bin/bash
# Free Apple Account signing end to end, with no Apple service: on-device
# keys and certificate requests (Security framework), a throwaway local test
# authority issuing certificates and signed profiles to the simulated portal,
# Zag Store's profile parser, the app's own Zsign sources (built for macOS)
# signing a real arm64 iOS executable, and the 7-day install and refresh
# lifecycle on a stand-in device.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-free-account-signing.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
SSL="${ZAG_OPENSSL_PREFIX:-$(brew --prefix openssl@3 2>/dev/null || true)}"
[ -x "$SSL/bin/openssl" ] || { echo "FAIL: Homebrew openssl@3 is required (set ZAG_OPENSSL_PREFIX)" >&2; exit 1; }

# Keep the existing AppTesters signing handlers and reviewed Zsign dependency.
BASE=$(git -C "$ROOT" merge-base HEAD "${ZAG_BASE_REF:-public/main}")
# The signing handlers (the AppTesters path) never change here. The Zsign
# pointer may move only along this exact chain from the reviewed,
# device-tested commit of Zsign-Zag #1: the approved certificate status fix
# (2026-12-01), then the Base64 and OCSP verification hardening, then the
# Beta 8 PKCS#12 acceptance policy (candidate, pending review). Each link
# has exactly this parent and changes exactly these files. RPPairing
# retains the reviewed dependency pins.
ZSIGN_REVIEWED=f34e51a06e803b4aeb2df2c5763c5f1ddfe46cb1
ZSIGN_CHAIN=(
	"3872344d872e81c43c7389e71356bccc9a8b422a|src/zsign.mm test/zag/ZagOCSPStatusTests.swift test/zag/ocsp-status-tests.sh"
	"a614796910ce73be516b39b3d89dadfcec4678bd|src/common/base64.cpp test/zag/base64-check.cpp test/zag/base64-tests.sh"
	"21694825d0df537c1af8963fee71cc74df175989|Package.swift src/zag_ocsp.cpp src/zag_ocsp.h src/zsign.mm test/zag/ZagOCSPStatusTests.swift test/zag/ocsp-status-tests.sh test/zag/ocsp-verify-check.cpp test/zag/run-tests.sh test/zag/zag_ocsp_testing.h"
	"2174a554ea8f16f8d1cf1133887bd13d8558ca93|test/zag/ocsp-real-apple.sh"
	"74225793b81d1d27cb01ec4890bd44ab45ebffe0|Package.swift Sources/zsign.swift src/openssl.cpp src/openssl_tools.hpp src/openssl_tools.mm src/zag_pkcs12.cpp src/zag_pkcs12.h test/zag/ZagStrictSigningTests.swift test/zag/pkcs12/expected.tsv test/zag/pkcs12/fixture-pbes2.c test/zag/pkcs12/fixture-shapes.c test/zag/pkcs12/generate-fixtures.sh test/zag/pkcs12/pkcs12-matrix.cpp test/zag/pkcs12/run-pkcs12-tests.sh test/zag/run-tests.sh tools/zag-pkcs12-tool.cpp"
	"2b0c04fa277308fd0a95704fb3e007cce0c121a7|test/zag/ocsp-real-apple.sh test/zag/ocsp-status-tests.sh"
)
RPPAIRING_REVIEWED=25cdc49a
# The only accepted handler change is the archive check before extraction
# (cc68e598): exactly one added line, nothing removed. CertificateFileHandler
# stores imported certificates and signs nothing; Beta 8 changed it to store
# exactly the validated bytes and to clean up a failed import, so it is
# outside this check (scripts/test-zag-certificate-import.sh covers it).
HANDLER_DIFF=$(git -C "$ROOT" diff -U0 "$BASE" -- Feather/Utilities/Handlers ':!Feather/Utilities/Handlers/CertificateFileHandler.swift' | grep -E '^[-+][^-+]' || true)
[ -z "$HANDLER_DIFF" ] || [ "$HANDLER_DIFF" = $'+\t\t\t\t\ttry ZagIPAArchiveSafety.validate(self._ipa)' ] \
	|| { echo "FAIL: the signing handlers differ from the base branch" >&2; exit 1; }
ZSIGN_NOW=$(git -C "$ROOT" ls-tree HEAD Zsign | awk '{print $3}')
if ! git -C "$ROOT" diff --quiet "$BASE" -- Zsign && [ "$ZSIGN_NOW" != "$ZSIGN_REVIEWED" ]; then
	parent=$ZSIGN_REVIEWED accepted=
	for link in "${ZSIGN_CHAIN[@]}"; do
		commit=${link%%|*} files=${link#*|}
		[ "$(git -C "$ROOT/Zsign" rev-parse "$commit^@" 2>/dev/null)" = "$parent" ] \
			&& [ "$(git -C "$ROOT/Zsign" diff --name-only "$parent" "$commit" | tr '\n' ' ')" = "$files " ] \
			|| { echo "FAIL: Zsign ${commit:0:7} is not exactly the reviewed change on ${parent:0:7}" >&2; exit 1; }
		[ "$ZSIGN_NOW" = "$commit" ] && { accepted=1; break; }
		parent=$commit
	done
	[ -n "$accepted" ] || { echo "FAIL: the Zsign pointer differs from the base branch and is not on the reviewed chain" >&2; exit 1; }
fi
git -C "$ROOT" diff --quiet "$RPPAIRING_REVIEWED" HEAD -- RPPairingCore/rust-core/Cargo.toml RPPairingCore/rust-core/Cargo.lock \
	|| { echo "FAIL: the RPPairing dependency pins differ from the reviewed build" >&2; exit 1; }
echo "PASS: AppTesters handlers, Zsign provenance and RPPairing dependency pins are preserved"

python3 - "$ROOT" <<'PY2'
import re, sys
from pathlib import Path
root = Path(sys.argv[1]) / "Feather/Utilities/FreeAccount"
key = (root / "ZagSigningKey.swift").read_text()
adapter = (root / "ZagFreeAccountSigningAdapter.swift").read_text()
portal = (root / "ZagDeveloperPortal.swift").read_text()
provisioner = (root / "ZagFreeAccountProvisioner.swift").read_text()
# ZagSigningIdentity (and its key-free description) live in ZagSigningModels.swift
# since the ZagDeveloperPortal split (03293945); assert them at their real home.
models = (root / "ZagSigningModels.swift").read_text()
for name, text in [("key", key), ("adapter", adapter), ("provisioner", provisioner)]:
    for forbidden in ["print(", "Logger", "NSLog", "os_log", "debugPrint", "dump("]:
        assert forbidden not in text, (name, forbidden)
assert "kSecAttrIsPermanent: false" in key and "SecItemAdd" not in key
print("PASS: the key factory keeps keys out of the Keychain itself and nothing near key material logs")
assert not re.search(r"func\s+\w*[Rr]evoke", portal + provisioner)
print("PASS: the portal interface has no revoke operation, so nothing can revoke a certificate automatically")
assert "struct ZagSigningIdentity" in models and '"[signing identity \\(serialNumber)]"' in models
print("PASS: a signing identity describes itself without its key")
keychain_key = (root / "ZagKeychainSigningKey.swift").read_text()
for forbidden in ["print(", "Logger", "NSLog", "os_log", "debugPrint", "dump(", "SecKeyCopyExternalRepresentation", "SecItemCopyMatching(query", "kSecReturnData"]:
    assert forbidden not in keychain_key, ("keychain key", forbidden)
assert "kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly" in keychain_key and "kSecAttrSynchronizable: false" in keychain_key
print("PASS: Keychain-held signing keys are only referenced, never exported or logged; this device only, never synchronised")
PY2

bash "$ROOT/scripts/zag-build-zsign-macos.sh" "$WORK/zsign" >/dev/null

# Two throwaway local authorities, deleted with $WORK. Zsign builds the CMS
# signature only for certificates issued under Apple's WWDR intermediates,
# chosen by issuer-name hash; the first authority uses that subject name so
# Zsign takes its normal path. It is self-generated and trusted by nothing.
# The second has an ordinary name, to show what Zsign does otherwise.
mkdir -p "$WORK/authority" "$WORK/other-authority"
"$SSL/bin/openssl" req -x509 -newkey rsa:2048 -nodes -days 30 \
	-subj "/CN=Apple Worldwide Developer Relations Certification Authority/OU=G3/O=Apple Inc./C=US" \
	-keyout "$WORK/authority/ca.key" -out "$WORK/authority/ca.pem" 2>/dev/null
[ "$("$SSL/bin/openssl" x509 -in "$WORK/authority/ca.pem" -noout -subject_hash)" = 9b16b75c ] \
	|| { echo "FAIL: the test authority's name does not take Zsign's normal signing path" >&2; exit 1; }
"$SSL/bin/openssl" req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=Zag Store Test Authority (not Apple)" \
	-keyout "$WORK/other-authority/ca.key" -out "$WORK/other-authority/ca.pem" 2>/dev/null
printf 'int main(void) { return 0; }\n' | xcrun -sdk iphoneos clang -arch arm64 -mios-version-min=16.4 -x c - -o "$WORK/Notes"

swiftc -parse-as-library -D DEBUG -D ZAG_ZSIGN_TESTS -target "$(uname -m)-apple-macos$(sw_vers -productVersion | cut -d. -f1)" "$ROOT/Feather/Utilities/ZagDeviceWording.swift" "$ROOT/Feather/Utilities/ZagDeviceFamilyPolicy.swift" \
	-I "$WORK/zsign/include" \
	"$ROOT"/Feather/Utilities/FreeAccount/*.swift \
	"$ROOT/Feather/Utilities/ZagEntitlementCompatibility.swift" \
	"$ROOT/Feather/Utilities/CertificateReader/Models/CertificateModel.swift" \
	"$ROOT/Feather/Utilities/AnyCodable.swift" \
	"$ROOT/Zsign/Sources/zsign.swift" \
	"$ROOT/scripts/ZagFreeAccountTestSupport.swift" "$ROOT/scripts/ZagFreeAccountSigningTests.swift" \
	-Xlinker "$WORK/zsign/libzsign.a" -lc++ -framework Security -o "$WORK/tests"

cd "$WORK" # Zsign writes its cache to the current directory
ZAG_TEST_OPENSSL="$SSL/bin/openssl" ZAG_TEST_AUTHORITY="$WORK/authority" ZAG_TEST_OTHER_AUTHORITY="$WORK/other-authority" ZAG_TEST_EXECUTABLE="$WORK/Notes" ZAG_TEST_WORK="$WORK" \
	"$WORK/tests" > "$WORK/output.log" 2>&1 || { grep -v '^>>>' "$WORK/output.log" | tail -30; exit 1; }
grep -E '^(PASS|SUCCESS)' "$WORK/output.log"
