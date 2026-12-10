#!/usr/bin/env bash
# Verifies the live translation feed from outside, exactly as a client sees it.
# Usage: verify-live.sh <expected publication directory>   (run on a Mac with the repository)
set -Eeuo pipefail
PUBLICATION="$(cd "${1:?publication directory}" && pwd -P)"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
KEY=YggNRk5tO+SGFDH/cDhfBEzSN9JA/9lL3dxlG/W+zJM=
BASE=https://zagstore.app/translations/loader
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/v1/catalogs"

headers() { curl -sS --max-time 30 -o "$2" -D - "$1" | tr -d '\r'; }
expect() { grep -qiE "$2" <<<"$1" || { echo "FAIL: $3" >&2; exit 1; }; }

h="$(headers "$BASE/v1.json" "$WORK/v1.json")"
expect "$h" '^HTTP/[0-9.]+ 200' "manifest status"
expect "$h" '^content-type: application/json' "manifest content type"
expect "$h" '^cache-control: public, max-age=300, must-revalidate' "manifest cache policy"
cmp -s "$WORK/v1.json" "$PUBLICATION/translations/loader/v1.json" || { echo "FAIL: live manifest differs from the publication" >&2; exit 1; }

for file in "$PUBLICATION"/translations/loader/v1/catalogs/*.json; do
    name="$(basename "$file")"
    h="$(headers "$BASE/v1/catalogs/$name" "$WORK/v1/catalogs/$name")"
    expect "$h" '^HTTP/[0-9.]+ 200' "$name status"
    expect "$h" '^content-type: application/json' "$name content type"
    expect "$h" 'immutable' "$name cache policy"
    cmp -s "$file" "$WORK/v1/catalogs/$name" || { echo "FAIL: $name differs" >&2; exit 1; }
done

expect "$(curl -sS -o /dev/null -D - -X POST "$BASE/v1.json" | tr -d '\r')" '^HTTP/[0-9.]+ (403|405)' "POST refused"
expect "$(curl -sS -o /dev/null -D - "$BASE/v1/catalogs/" | tr -d '\r')" '^HTTP/[0-9.]+ 404' "no directory listing"
expect "$(curl -sS -o /dev/null -D - "$BASE/other.json" | tr -d '\r')" '^HTTP/[0-9.]+ 404' "plain 404 under the prefix"
expect "$(curl -sS -o /dev/null -D - "https://zagstore.app/" | tr -d '\r')" '^HTTP/[0-9.]+ 200' "website unaffected"

python3 "$HERE/translation-feed.py" verify --envelope "$WORK/v1.json" --public-key "$KEY" --key-id zag-loader-translations-v1 --artifacts "$WORK/v1"
python3 "$HERE/translation-feed.py" interop --envelope "$WORK/v1.json" --public-key "$KEY" --key-id zag-loader-translations-v1 --artifacts "$WORK/v1"
echo "PASS: live translation feed verified"
