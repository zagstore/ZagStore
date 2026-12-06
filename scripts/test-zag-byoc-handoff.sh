#!/bin/zsh
# Targeted tests for the BYOC certificate handoff (preview): App protocol and
# crypto against the website's handoff.js (Node) and an independent Python
# transcript, the executable-signer check on binaries signed with a throwaway
# identity, and a loopback end-to-end run through the website's gateway.
# Synthetic identities only; no keychain is used and nothing leaves loopback.
#   ZAG_WEBSITE_DIR (default ~/Documents/ZagStore-Website)
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1  # leave no caches in the website checkout
ROOT=${0:A:h:h}
WEBSITE=${ZAG_WEBSITE_DIR:-$HOME/Documents/ZagStore-Website}
HANDOFF_JS=$WEBSITE/wp-content/plugins/zagstore-byoc-installer/assets/handoff.js
WORK=$(mktemp -d "${TMPDIR:-/tmp}/zag-byoc-handoff.XXXXXX")
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT
[ -f "$HANDOFF_JS" ] || { echo "handoff.js not found under $WEBSITE"; exit 2; }

echo "== Build harness"
B=$ROOT/Feather/Utilities/BYOC
xcrun swiftc -O -D ZAG_BYOC_HANDOFF -parse-as-library -o "$WORK/harness" \
	"$B/ZagCertificateHandoff.swift" "$B/ZagCertificateHandoffFlow.swift" "$B/ZagCodeSignatureSigner.swift" \
	"$ROOT/scripts/ZagCertificateHandoffTests.swift" 2>&1 | grep -v "^$" || true
[ -x "$WORK/harness" ] || exit 1

echo "== Unit (link, frame, limits, transcript, fresh-install rules, saved transaction)"
"$WORK/harness" unit

echo "== Cross-implementation vectors (Node page ↔ Swift App ↔ Python)"
"$WORK/harness" keygen > "$WORK/keys.json"
node "$ROOT/scripts/zag_byoc_handoff_page.mjs" vectors "$HANDOFF_JS" "$WORK/keys.json" "$WORK/vectors.json"
python3 -I - "$WORK/vectors.json" <<'EOF'
import hashlib, json, sys
v = json.load(open(sys.argv[1])); f = v["fields"]
text = json.dumps({"app_nonce": f["app_nonce"], "expires_at": f["expires_at"], "id": f["id"], "job_id": f["job_id"],
                   "origin": f["origin"], "protocol": "zag-byoc-cert-handoff-v1", "recipient_key": f["recipient_key"]},
                  separators=(",", ":"), sort_keys=True)
v["transcript_python"] = hashlib.sha256(text.encode()).hexdigest()
json.dump(v, open(sys.argv[1], "w"))
EOF
"$WORK/harness" open "$WORK/vectors.json"

echo "== Executable signer (throwaway identities)"
cd "$WORK"
for name in signer other; do
	cat > $name.cnf <<EOF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=Zag Handoff Test $name $RANDOM
[ext]
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
basicConstraints=critical,CA:false
EOF
	/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 -config $name.cnf -keyout $name.key -out $name.pem 2>/dev/null
	/usr/bin/openssl x509 -in $name.pem -outform DER -out $name.der
done
# codesign will not use an untrusted identity without changing the user's
# keychain search list, so the CMS is made with openssl (DER, and BER with
# indefinite lengths as codesign writes it) and placed in the signature slot
# of an ad-hoc signed binary.
print 'int main(void){return 0;}' > main.c
for arch in arm64 x86_64; do clang -arch $arch -o adhoc-$arch main.c && codesign -f -s - adhoc-$arch 2>/dev/null; done
print -n "synthetic code directory" > cd.bin
/usr/bin/openssl cms -sign -binary -nodetach -noattr -md sha256 -signer signer.pem -inkey signer.key -certfile other.pem \
	-in cd.bin -outform DER -out der.cms
/usr/bin/openssl cms -sign -binary -stream -md sha256 -signer signer.pem -inkey signer.key -certfile other.pem \
	-in cd.bin -outform DER -out ber.cms
python3 -I "$ROOT/scripts/zag_byoc_inject_cms.py" adhoc-arm64 der.cms thin-der
python3 -I "$ROOT/scripts/zag_byoc_inject_cms.py" adhoc-arm64 ber.cms thin-ber
python3 -I "$ROOT/scripts/zag_byoc_inject_cms.py" adhoc-x86_64 ber.cms x86-ber
lipo -create -output fat-ber thin-ber x86-ber
python3 -I - ber.cms der.cms <<'PY'
import sys
ber, der = (open(p, "rb").read() for p in sys.argv[1:])
assert ber[1] == 0x80 and der[1] != 0x80, "expected indefinite BER and definite DER"
PY
for bin in thin-der thin-ber fat-ber; do
	"$WORK/harness" signer "$WORK/$bin" "$WORK/signer.der" "$WORK/other.der"
done
ADHOC=$("$WORK/harness" signer "$WORK/adhoc-arm64" "$WORK/signer.der" "$WORK/other.der" || true)
if [[ $ADHOC == *"FAIL signer: extracted"* ]]; then
	echo "PASS signer: ad-hoc signature has no signer certificate"
else
	echo "FAIL signer: ad-hoc signature"; exit 1
fi
cd "$ROOT"

echo "== Loopback end to end, both website lanes (gateway + page + each receiving App, App terminated while Safari is in front)"
# Each lane pairs its own page and backend with the app versions that read its
# links (release: zagstore://, zagstore.app; Safari test edition: zagstore-test://,
# preview.zagstore.app). Pairing a preview page with a release app cannot work.
bash "$ROOT/scripts/test-zag-byoc-handoff-lanes.sh"

echo "== Gateway store and routes"
(cd "$WEBSITE/ops/production-signing/tests" && python3 -s -W ignore -m unittest test_cert_handoff 2>&1 | tail -3)
echo "BYOC handoff targeted tests passed."
