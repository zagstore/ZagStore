#!/usr/bin/env bash
# Verifies the live translation feed exactly as clients receive it.
# Usage: verify-live.sh <expected publication directory> [public|origin]
#   public (default): https://zagstore.app through Cloudflare, from this Mac.
#   origin: the same requests made on zagstore-prod-01 against its own nginx (ssh host "zagstore").
# Checks status, content type, cache and security headers, GET/HEAD/POST, query strings, unexpected
# paths and listings, byte equality with the publication, then the Ed25519 signature with the
# pinned production key, every artifact size and digest, and the app's own Swift verifier.
set -Eeuo pipefail
PUBLICATION="$(cd "${1:?publication directory}" && pwd -P)"
MODE="${2:-public}"
TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
HERE="$TOOLS/deploy/translation-feed"
KEY=YggNRk5tO+SGFDH/cDhfBEzSN9JA/9lL3dxlG/W+zJM=
BASE="${ZAG_TRANSLATIONS_BASE:-https://zagstore.app/translations/loader}"  # override only for rehearsal
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/root/translations/loader/v1/catalogs"
case "$MODE" in
    public) fetch() { curl -sS --max-time 30 "$@"; } ;;
    origin) fetch() { ssh -o BatchMode=yes zagstore curl -sS -k --max-time 30 --resolve zagstore.app:443:127.0.0.1 $(printf '%q ' "$@"); } ;;
    *) echo "mode must be public or origin" >&2; exit 2 ;;
esac
FAILED=0
check() { if grep -qiE "$2" <<<"$1"; then echo "  ok   $3"; else echo "  FAIL $3" >&2; FAILED=1; fi; }
refuse() { if grep -qiE "$2" <<<"$1"; then echo "  FAIL $3" >&2; FAILED=1; else echo "  ok   $3"; fi; }
head_of() { fetch -o /dev/null -D - "$@" | tr -d '\r'; }
get() { fetch -D /dev/stderr -o - "$1" > "$2" 2> "$WORK/headers.raw" || true; tr -d '\r' < "$WORK/headers.raw"; }
SEQUENCE="$(python3 -I -c 'import base64, json, sys; print(json.loads(base64.b64decode(json.load(open(sys.argv[1]))["manifest"]))["sequence"])' "$PUBLICATION/translations/loader/v1.json")"

echo "Feed ($MODE), expecting sequence $SEQUENCE:"
h="$(get "$BASE/v1.json" "$WORK/root/translations/loader/v1.json")"
check "$h" '^HTTP/[0-9.]+ 200' "manifest GET 200"
check "$h" '^content-type: application/json; charset=utf-8' "manifest content type"
check "$h" '^cache-control: public, max-age=300, must-revalidate' "manifest cache policy"
check "$h" '^x-content-type-options: nosniff' "manifest nosniff"
check "$h" '^referrer-policy: strict-origin-when-cross-origin' "manifest referrer policy"
if cmp -s "$WORK/root/translations/loader/v1.json" "$PUBLICATION/translations/loader/v1.json"; then echo "  ok   manifest identical to publication"; else echo "  FAIL manifest differs from publication" >&2; FAILED=1; fi
h="$(head_of -I "$BASE/v1.json")"
check "$h" '^HTTP/[0-9.]+ 200' "manifest HEAD 200"
check "$h" '^content-length: [1-9]' "manifest HEAD length"

count=0
for file in "$PUBLICATION"/translations/loader/v1/catalogs/*.json; do
    name="$(basename "$file")"
    h="$(get "$BASE/v1/catalogs/$name" "$WORK/root/translations/loader/v1/catalogs/$name")"
    if grep -qE '^HTTP/[0-9.]+ 200' <<<"$h" && grep -qi '^content-type: application/json; charset=utf-8' <<<"$h" \
        && grep -qi '^cache-control: public, max-age=31536000, immutable' <<<"$h" \
        && cmp -s "$file" "$WORK/root/translations/loader/v1/catalogs/$name"; then
        count=$((count + 1))
    else
        echo "  FAIL artifact $name" >&2; FAILED=1
    fi
done
echo "  ok   $count artifacts: 200, application/json, immutable, identical bytes"
h="$(head_of -I "$BASE/v1/catalogs/de-1.json")"; check "$h" '^HTTP/[0-9.]+ 200' "artifact HEAD 200"

h="$(head_of -X POST "$BASE/v1.json")"; check "$h" '^HTTP/[0-9.]+ (403|405)' "POST refused"
h="$(head_of "$BASE/v1.json?x=1")"; check "$h" '^HTTP/[0-9.]+ 400' "query string refused"
h="$(head_of "$BASE/v1/catalogs/de-1.json?x=1")"; check "$h" '^HTTP/[0-9.]+ 400' "artifact query string refused"
h="$(head_of "$BASE/v1/catalogs/")"; check "$h" '^HTTP/[0-9.]+ 404' "no directory listing"
h="$(head_of "$BASE/")"; check "$h" '^HTTP/[0-9.]+ 404' "no listing at prefix"
h="$(head_of "$BASE/other.json")"; check "$h" '^HTTP/[0-9.]+ 404' "unexpected path 404"
refuse "$h" 'wordpress|x-powered-by|cache-control: .*immutable' "unexpected path is not WordPress or cached"
h="$(head_of "$BASE/v1/catalogs/xx-9.json")"; check "$h" '^HTTP/[0-9.]+ 404' "missing artifact 404"
refuse "$h" '^cache-control:.*(immutable|max-age=31536000)' "missing artifact not cached as immutable"

echo "Neighbouring services ($MODE):"
for url in https://zagstore.app/ https://preview.zagstore.app/; do
    host="${url#https://}"; host="${host%%/*}"
    if [[ "$MODE" == origin ]]; then
        code="$(ssh -o BatchMode=yes zagstore curl -sk -o /dev/null -w '%{http_code}' --max-time 20 --resolve "$host:443:127.0.0.1" "$url")"
    else
        code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$url")"
    fi
    check "$code" '^200$' "$url $code"
done

echo "Signature and contents:"
python3 -I "$HERE/verify-publication.py" "$WORK/root" --sequence "$SEQUENCE" --app-version 1.2.0 || FAILED=1
python3 "$TOOLS/translation-feed.py" verify --envelope "$WORK/root/translations/loader/v1.json" --public-key "$KEY" \
    --key-id zag-loader-translations-v1 --artifacts "$WORK/root/translations/loader/v1" || FAILED=1
python3 "$TOOLS/translation-feed.py" interop --envelope "$WORK/root/translations/loader/v1.json" --public-key "$KEY" \
    --key-id zag-loader-translations-v1 --artifacts "$WORK/root/translations/loader/v1" || FAILED=1

(( FAILED == 0 )) || { echo "FAIL: live translation feed verification ($MODE)" >&2; exit 1; }
echo "PASS: live translation feed verified ($MODE)"
