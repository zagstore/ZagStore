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

# Beta 1 candidate provenance.
# The Beta 8 publication consolidated the previous development
# history. Pin the inspected source checkpoint and exact native
# commits rather than accepting arbitrary handler changes.

HANDLERS_REVIEWED=9bb13f1cead6997f171ea0e162fa0eaac73b6e3c
ZSIGN_REVIEWED=c2833e5c4499c8ef81754b8f865622004e923157
RPPAIRING_REVIEWED=25cdc49a

fail_provenance() {
    echo "FAIL: $*" >&2
    exit 1
}

git -C "$ROOT" diff --quiet "$HANDLERS_REVIEWED" -- \
    Feather/Utilities/Handlers \
    || fail_provenance "Signing handlers differ from Beta 1 checkpoint"

[ -z "$(git -C "$ROOT" ls-files --others --exclude-standard -- Feather/Utilities/Handlers)" ] \
    || fail_provenance "Unexpected untracked signing handler"

ZSIGN_NOW=$(git -C "$ROOT" rev-parse HEAD:Zsign)

[ "$ZSIGN_NOW" = "$ZSIGN_REVIEWED" ] \
    || fail_provenance "Unexpected Zsign repository pin"

[ "$(git -C "$ROOT/Zsign" rev-parse HEAD)" = "$ZSIGN_REVIEWED" ] \
    || fail_provenance "Zsign checkout does not match reviewed pin"

git -C "$ROOT" diff --quiet HEAD -- Zsign \
    || fail_provenance "Zsign submodule changed"

git -C "$ROOT/Zsign" diff --quiet HEAD \
    || fail_provenance "Modified native signing source"

git -C "$ROOT/Zsign" diff --cached --quiet \
    || fail_provenance "Staged native signing changes"

ZSIGN_CHAIN=(
    "c2833e5c4499c8ef81754b8f865622004e923157|e393e1b07450968402c40693dcf9ae29634a8ad6"
    "e393e1b07450968402c40693dcf9ae29634a8ad6|b1fe76fd813b1f6293f83f772f0d4072a090800c"
    "b1fe76fd813b1f6293f83f772f0d4072a090800c|ac93b7b3071e5c5979428192f5140fd8b30f41e3"
    "ac93b7b3071e5c5979428192f5140fd8b30f41e3|ab5791658466abc5ebf43fa329dec308acecb922 f34e51a06e803b4aeb2df2c5763c5f1ddfe46cb1"
)

for link in "${ZSIGN_CHAIN[@]}"; do
    commit=${link%%|*}
    parents=${link#*|}

    [ "$(git -C "$ROOT/Zsign" show -s --format=%P "$commit")" = "$parents" ] \
        || fail_provenance "Unexpected native commit ancestry: $commit"
done

git -C "$ROOT" diff --quiet "$RPPAIRING_REVIEWED" -- \
    RPPairingCore/rust-core/Cargo.toml \
    RPPairingCore/rust-core/Cargo.lock \
    || fail_provenance "RPPairing dependency pins changed"

echo "PASS: Exact Beta 1 signing handlers preserved"
echo "PASS: Zsign pin and native ancestry verified"
echo "PASS: RPPairing dependency pins preserved"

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
