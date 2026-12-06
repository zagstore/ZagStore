#!/bin/bash
# Physical-device harness for the PKCS#12 acceptance policy. Builds an
# unsigned diagnostics IPA (-DZAG_PKCS12_DIAGNOSTICS, which adds Settings >
# Certificates > Certificate Health & Tools > PKCS#12 Diagnostics) and a
# folder of synthetic fixtures. It never signs, installs or publishes.
#   1. Install it with Zag Loader (Install custom IPA, free Apple ID). Its
#      identity is its own (app.zagstore.pkcs12-diagnostics, "Zag PKCS12 Test")
#      and it registers no URL schemes or document types, so it installs beside
#      any Zag Store and can never receive a zagstore:// or zagstore-test://
#      handoff.
#   2. Copy the fixtures folder to the device (Files > On My iPhone).
#   3. Run PKCS#12 Diagnostics, choose the folder, and share the report. Every
#      case must pass with no concurrent disagreements.
#   4. Optionally import pairs through the normal UI (Add Certificate, Files),
#      e.g. pbmac1-empty.p12 or pbmac1-unicode.p12 with profile-leaf1.mobileprovision,
#      with the passwords listed in passwords.txt.
#   usage: zag-build-pkcs12-device-harness.sh <output directory>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?output directory}"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
[ ! -e "$OUT/ZagStore-PKCS12-Diagnostics.ipa" ] || { echo "The output directory already holds a harness" >&2; exit 1; }
git -C "$ROOT" diff --quiet HEAD -- || { echo "Tracked files differ from HEAD; commit first" >&2; exit 1; }
SSL="${ZAG_OPENSSL_PREFIX:-$(brew --prefix openssl@3)}"

F="$OUT/ZagPKCS12Fixtures"; mkdir "$F"
OPENSSL_PREFIX="$SSL" "$ROOT/Zsign/test/zag/pkcs12/generate-fixtures.sh" "$F" >/dev/null
cp "$ROOT/Zsign/test/zag/pkcs12/expected.tsv" "$F/"
# Profiles for importing through the normal UI (the app does not verify a
# profile's CMS signature at import; installation would refuse them).
X="$SSL/bin/openssl"; WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-p12-harness.XXXXXX"); trap 'rm -rf "$WORK"' EXIT
"$X" req -x509 -newkey rsa:2048 -nodes -keyout "$WORK/k" -out "$WORK/c" -days 2 -subj "/CN=Synthetic Profile Signer" >/dev/null 2>&1
python3 -I - "$F" <<'PY'
import datetime, plistlib, sys, uuid
from pathlib import Path
d = Path(sys.argv[1]); now = datetime.datetime.now(datetime.timezone.utc); team = "SYNTH00001"
for name, cert in (("profile-leaf1", "leaf1.der"), ("profile-ec", "ecleaf.der")):
    (d / (name + ".plist")).write_bytes(plistlib.dumps({
        "AppIDName": "Synthetic", "ApplicationIdentifierPrefix": [team], "CreationDate": now, "Platform": ["iOS"],
        "DeveloperCertificates": [(d / cert).read_bytes()], "DER-Encoded-Profile": b"\x30\x00",
        "Entitlements": {"application-identifier": team + ".*", "com.apple.developer.team-identifier": team},
        "ExpirationDate": now + datetime.timedelta(days=30), "Name": "Synthetic " + name, "TeamIdentifier": [team],
        "TeamName": "Synthetic", "TimeToLive": 30, "UUID": str(uuid.uuid4()).upper(), "Version": 1}))
PY
for p in profile-leaf1 profile-ec; do
	"$X" cms -sign -nodetach -binary -outform DER -in "$F/$p.plist" -signer "$WORK/c" -inkey "$WORK/k" -out "$F/$p.mobileprovision"
	rm "$F/$p.plist"
done
cat > "$F/passwords.txt" <<'EOF'
Synthetic fixtures only. Passwords for importing through the normal UI:
  most archives            test-only
  pbmac1-empty.p12         (empty: leave the field blank)
  empty-password.p12       (empty)
  null-password.p12        (empty)
  pbmac1-unicode.p12       Päss-тест-密碼
Expected refusals: no-mac.p12, two-identities.p12, key-mismatch.p12, trailing-payload.p12.
EOF

cd "$ROOT"
DD="$WORK/DerivedData"
make clean > /dev/null
touch "$WORK/build-started"
xcodebuild -project Feather.xcodeproj -scheme Feather -configuration Release -destination generic/platform=iOS \
	-derivedDataPath "$DD" -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES=NO \
	FEATHER_PRODUCT_BUNDLE_IDENTIFIER=app.zagstore.pkcs12-diagnostics 'INFOPLIST_KEY_CFBundleDisplayName=Zag PKCS12 Test' \
	CURRENT_PROJECT_VERSION=80001 \
	OTHER_SWIFT_FLAGS="-DZAG_BYOC_HANDOFF -DZAG_PKCS12_DIAGNOSTICS" > "$OUT/build.log" 2>&1 \
	|| { tail -30 "$OUT/build.log"; exit 1; }
mkdir -p "$WORK/ipa/Payload"
# Xcode installs the app in _build/Applications (Build/Products holds only a
# link): copy that app, and only if this build wrote it.
built=("$ROOT"/_build/Applications/*.app)
[ ${#built[@]} -eq 1 ] && [ "${built[0]}/Feather" -nt "$WORK/build-started" ] || { echo "Expected one app from this build" >&2; exit 1; }
ditto "${built[0]}" "$WORK/ipa/Payload/Feather.app"
[ -d "$WORK/ipa/Payload/Feather.app" ] && [ ! -L "$WORK/ipa/Payload/Feather.app" ] || { echo "The packaged app is not a directory" >&2; exit 1; }
rm -f "$WORK/ipa/Payload/Feather.app/server.crt" "$WORK/ipa/Payload/Feather.app/server.pem" "$WORK/ipa/Payload/Feather.app/commonName.txt"
bash scripts/zag-check-bundle-contents.sh "$WORK/ipa/Payload/Feather.app"
# No URL schemes or document types: it must not take links or files meant for Zag Store.
PLIST="$WORK/ipa/Payload/Feather.app/Info.plist"
for key in CFBundleURLTypes CFBundleDocumentTypes; do /usr/libexec/PlistBuddy -c "Delete :$key" "$PLIST" 2>/dev/null || true; done
python3 -I - "$PLIST" <<'PY'
import plistlib, sys
info = plistlib.load(open(sys.argv[1], "rb"))
assert info["CFBundleIdentifier"] == "app.zagstore.pkcs12-diagnostics", info["CFBundleIdentifier"]
assert info["CFBundleDisplayName"] == "Zag PKCS12 Test" and info["CFBundleVersion"] == "80001"
assert "CFBundleURLTypes" not in info and "CFBundleDocumentTypes" not in info
print("identity:", info["CFBundleIdentifier"], info["CFBundleShortVersionString"], info["CFBundleVersion"])
PY
[ ! -e "$WORK/ipa/Payload/Feather.app/embedded.mobileprovision" ]
grep -aq 'PKCS#12 Diagnostics' "$WORK/ipa/Payload/Feather.app/Feather" || { echo "The diagnostics screen is missing" >&2; exit 1; }
(cd "$WORK/ipa" && ditto -c -k --sequesterRsrc --keepParent Payload "$OUT/ZagStore-PKCS12-Diagnostics.ipa")
python3 -I - "$OUT/ZagStore-PKCS12-Diagnostics.ipa" <<'PY'
import plistlib, re, sys, zipfile
names = zipfile.ZipFile(sys.argv[1]).namelist()
plist = [n for n in names if re.fullmatch(r"Payload/Feather\.app/Info\.plist", n)]
assert plist and "Payload/Feather.app/Feather" in names and len(names) > 50, "The IPA does not contain the app"
info = plistlib.loads(zipfile.ZipFile(sys.argv[1]).read(plist[0]))
assert info["CFBundleIdentifier"] == "app.zagstore.pkcs12-diagnostics" and "CFBundleURLTypes" not in info
print("IPA contents:", len(names), "entries")
PY
shasum -a 256 "$OUT/ZagStore-PKCS12-Diagnostics.ipa" | tee "$OUT/ZagStore-PKCS12-Diagnostics.ipa.sha256"
{
	echo "Zag PKCS12 Test (app.zagstore.pkcs12-diagnostics) 1.0.0 (80001), diagnostics harness, never released"
	echo "$(git rev-parse --abbrev-ref HEAD) $(git rev-parse HEAD), Zsign $(git rev-parse HEAD:Zsign)"
	echo "Executable UUID: $(dwarfdump --uuid "$WORK/ipa/Payload/Feather.app/Feather" | awk '/arm64/ { print $2 }')"
	echo "OpenSSL for fixtures: $("$X" version)"
	echo "Fixtures: $(ls "$F" | wc -l | tr -d ' ') files; expected.tsv $(grep -cv '^#' "$F/expected.tsv") cases"
} | tee "$OUT/MANIFEST.txt"
echo "Fixtures: $F"
