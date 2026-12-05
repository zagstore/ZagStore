#!/usr/bin/env bash
# Synthetic fixtures only. No developer identities, device, server or network.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zag-p12-compat.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
umask 077
if [[ "$(uname)" == Darwin ]]; then
    PREFIX="${ZAG_OPENSSL_PREFIX:-$(brew --prefix openssl@3)}"
    OPENSSL="$PREFIX/bin/openssl"
    FLAGS=(-I"$PREFIX/include" -L"$PREFIX/lib" -lcrypto)
else
    OPENSSL="${ZAG_OPENSSL_BIN:-openssl}"
    read -ra FLAGS <<< "$(pkg-config --cflags --libs libcrypto)"
fi
cd "$WORK"
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -subj '/CN=Synthetic fixture only' -days 1 >/dev/null 2>&1
"$OPENSSL" x509 -in cert.pem -outform DER -out cert.der
"$OPENSSL" pkcs12 -export -inkey key.pem -in cert.pem -out modern.p12 -passout pass:test-only
"$OPENSSL" pkcs12 -export -legacy -inkey key.pem -in cert.pem -out legacy.p12 -passout pass:test-only
"$OPENSSL" pkcs12 -export -inkey key.pem -in cert.pem -out 3des.p12 -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -passout pass:test-only
"$OPENSSL" pkcs12 -export -inkey key.pem -in cert.pem -out sha1mac.p12 -macalg sha1 -passout pass:test-only
"$OPENSSL" pkcs12 -export -inkey key.pem -in cert.pem -out empty.p12 -passout pass:
"$OPENSSL" pkcs12 -export -inkey key.pem -in cert.pem -out unicode.p12 -passout 'pass:тест-密碼!#'
"$OPENSSL" pkcs12 -export -nokeys -in cert.pem -out cert-only.p12 -passout pass:test-only
"$OPENSSL" pkcs12 -export -inkey key.pem -in cert.pem -out nomac.p12 -nomac -passout pass:test-only
"${CXX:-c++}" -std=c++17 -Wall -Wextra -Werror -I"$ROOT/Zsign/src" "$ROOT/scripts/ZagPKCS12Compatibility.cpp" "${FLAGS[@]}" -o test
./test
