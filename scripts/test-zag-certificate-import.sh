#!/bin/bash
# Certificate import, end to end below the UI: the app's validation,
# stored-identity records (and their migration for entries imported by
# earlier versions), the certificate file handler and the import queue,
# compiled for macOS with the app's Zsign sources (the same PKCS#12 policy the
# app ships) against synthetic fixtures and signed synthetic profiles. Also
# runs the Zsign policy suite (signer consistency, website tool) itself.
# Nothing touches a keychain; everything is removed afterwards.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-certificate-import.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
SSL="${ZAG_OPENSSL_PREFIX:-$(brew --prefix openssl@3 2>/dev/null || true)}"
[ -x "$SSL/bin/openssl" ] || { echo "SKIP: Homebrew openssl@3 is required (set ZAG_OPENSSL_PREFIX)" >&2; exit 3; }
TARGET="$(uname -m)-apple-macos$(sw_vers -productVersion | cut -d. -f1)"

echo "== Zsign PKCS#12 policy"
OPENSSL_PREFIX="$SSL" "$ROOT/Zsign/test/zag/pkcs12/run-pkcs12-tests.sh" | grep -v '^PASS '

echo "== Fixtures and profiles"
F="$WORK/fixtures"; mkdir "$F"
OPENSSL_PREFIX="$SSL" "$ROOT/Zsign/test/zag/pkcs12/generate-fixtures.sh" "$F" >/dev/null
X="$SSL/bin/openssl"
"$X" req -x509 -newkey rsa:2048 -nodes -keyout "$WORK/signer.key" -out "$WORK/signer.pem" -days 2 \
	-subj "/CN=Synthetic Profile Signer" >/dev/null 2>&1
python3 -I - "$F" <<'PY'
import datetime, plistlib, sys, uuid
from pathlib import Path
d = Path(sys.argv[1])
now = datetime.datetime.now(datetime.timezone.utc)
for name, cert in (("profile-leaf1", "leaf1.der"), ("profile-leaf2", "leaf2.der")):
    team = "SYNTH00001"
    plist = {
        "AppIDName": "Synthetic", "ApplicationIdentifierPrefix": [team], "CreationDate": now - datetime.timedelta(hours=1),
        "Platform": ["iOS"], "DeveloperCertificates": [(d / cert).read_bytes()], "DER-Encoded-Profile": b"\x30\x00",
        "Entitlements": {"application-identifier": team + ".*", "com.apple.developer.team-identifier": team},
        "ExpirationDate": now + datetime.timedelta(days=5), "Name": "Synthetic " + name, "TeamIdentifier": [team],
        "TeamName": "Synthetic", "TimeToLive": 5, "UUID": str(uuid.uuid4()), "Version": 1,
    }
    (d / (name + ".plist")).write_bytes(plistlib.dumps(plist))
PY
for p in profile-leaf1 profile-leaf2; do
	"$X" cms -sign -nodetach -binary -outform DER -in "$F/$p.plist" -signer "$WORK/signer.pem" \
		-inkey "$WORK/signer.key" -out "$F/$p.mobileprovision"
done

echo "== Build harness"
ZAG_ZSIGN_SRC="$ROOT/Zsign/src" ZAG_OPENSSL_PREFIX="$SSL" bash "$ROOT/scripts/zag-build-zsign-macos.sh" "$WORK/zsign" >/dev/null
mkdir "$WORK/src"
# The app imports the Zsign package as ZsignSwift; here its Swift file is compiled in.
for f in Feather/Utilities/CertificateReader/ZagCertificateArchive.swift \
	Feather/Utilities/CertificateReader/ZagCertificateImportValidation.swift; do
	sed '/^import ZsignSwift$/d' "$ROOT/$f" > "$WORK/src/$(basename "$f")"
done
swiftc "$(dirname "$0")/ZagLocalizationStub.swift" -parse-as-library -target "$TARGET" -I "$WORK/zsign/include" "$ROOT/Zsign/Sources/zsign.swift" \
	"$WORK/src/ZagCertificateArchive.swift" "$WORK/src/ZagCertificateImportValidation.swift" \
	"$ROOT/Feather/Utilities/CertificateReader/ZagSigningAssetPassword.swift" \
	"$ROOT/Feather/Utilities/CertificateReader/ZagCertificateImportQueue.swift" \
	"$ROOT/Feather/Utilities/Handlers/CertificateFileHandler.swift" \
	"$ROOT/Feather/Utilities/CertificateReader/Models/CertificateModel.swift" \
	"$ROOT/Feather/Utilities/AnyCodable.swift" \
	"$ROOT/NimbleKit/Sources/NimbleExtensions/FileManager/FileManager+shortcuts.swift" \
	"$ROOT/scripts/ZagCertificateImportTests.swift" \
	-Xlinker "$WORK/zsign/libzsign.a" -lc++ -framework Security -o "$WORK/harness" 2>&1 | grep -E 'error' || true
[ -x "$WORK/harness" ] || { echo "FAIL: the import harness did not build" >&2; exit 1; }

echo "== Import"
TMPDIR="$WORK/" "$WORK/harness" "$F"
