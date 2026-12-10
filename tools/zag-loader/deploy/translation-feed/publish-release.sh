#!/usr/bin/env bash
# Publishes one prepared, signed translation release on zagstore-prod-01.
# Run on the server: sudo bash publish-release.sh <uploaded publication directory>
# The directory is the output of `translation-feed.py prepare` (SHA256SUMS + translations/...);
# verify-publication.py and translation-feed.py must sit next to this script.
#
# Order: verify checksums and the Ed25519 signature with the pinned production key -> refuse a
# sequence that is not newer -> add immutable artifacts (an existing artifact with different bytes
# aborts) -> archive the live manifest -> replace the manifest by atomic rename -> verify the live
# tree. Old artifacts are never deleted, so clients mid-update keep working. If the live tree fails
# verification, the manifest is withdrawn (404), never replaced by an older sequence.
set -Eeuo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SOURCE="$(cd "${1:?publication directory}" && pwd -P)"
# Overrides exist only for local rehearsal in a scratch directory.
ROOT="${ZAG_TRANSLATIONS_ROOT:-/var/www/zagstore-translations}"
ARCHIVE="${ZAG_TRANSLATIONS_ARCHIVE:-/var/www/zagstore-translations-archive}"
LIVE="$ROOT/translations/loader/v1.json"
OWNER=()
if [[ -z "${ZAG_TRANSLATIONS_ROOT:-}" ]]; then
    [[ $EUID == 0 ]] || { echo "Run with sudo." >&2; exit 1; }
    OWNER=(-o root -g root)
fi
[[ -d "$ROOT/translations/loader/v1/catalogs" ]] || { echo "Run install-server-config.sh first." >&2; exit 1; }
verify() { python3 -I "$HERE/verify-publication.py" "$@"; }

cd "$SOURCE"
sha256sum --quiet --strict -c SHA256SUMS
[[ -z "$(find . \( -type l -o \( -type f ! -name SHA256SUMS ! -path './translations/loader/*' \) \) -print)" ]] || { echo "Unexpected files in bundle." >&2; exit 1; }
verify "$SOURCE"

sequence() {
    python3 -I - "$1" <<'PY'
import base64, json, sys
envelope = json.load(open(sys.argv[1], encoding="utf-8"))
assert envelope["format"] == "zag-loader-translation-feed"
print(json.loads(base64.b64decode(envelope["manifest"]))["sequence"])
PY
}
NEW="$(sequence translations/loader/v1.json)"
if [[ -f "$LIVE" ]]; then
    OLD="$(sequence "$LIVE")"
    (( NEW > OLD )) || { echo "Refusing sequence $NEW: live sequence is $OLD. Publish a new, higher sequence instead." >&2; exit 1; }
else
    (( NEW >= 1 )) || { echo "Invalid sequence $NEW." >&2; exit 1; }
fi

while IFS= read -r -d '' file; do
    target="$ROOT/${file#./}"
    if [[ -e "$target" || -L "$target" ]]; then
        cmp -s "$file" "$target" || { echo "Immutable artifact differs: ${file#./}" >&2; exit 1; }
    else
        mkdir -p "$(dirname "$target")"
        install ${OWNER[@]+"${OWNER[@]}"} -m 0644 "$file" "$target.next"
        mv -f "$target.next" "$target"
        cmp -s "$file" "$target" || { echo "Artifact copy failed: ${file#./}" >&2; exit 1; }
    fi
done < <(find ./translations/loader/v1/catalogs -type f -name '*.json' -print0)

RELEASE="$ARCHIVE/seq-$(printf '%06d' "$NEW")-$(date -u +%Y%m%dT%H%M%SZ)"
install -d ${OWNER[@]+"${OWNER[@]}"} -m 0750 "$RELEASE"
cp -p SHA256SUMS translations/loader/v1.json "$RELEASE/"
[[ ! -f "$LIVE" ]] || cp -p "$LIVE" "$RELEASE/previous-v1.json"
install ${OWNER[@]+"${OWNER[@]}"} -m 0644 translations/loader/v1.json "$LIVE.next"
mv -f "$LIVE.next" "$LIVE"

if ! verify "$ROOT" --live --sequence "$NEW"; then
    mv -f "$LIVE" "$RELEASE/withdrawn-v1.json"
    echo "Live verification failed: manifest withdrawn to $RELEASE/withdrawn-v1.json (feed now 404)." >&2
    exit 1
fi
echo "Published sequence $NEW. Archive: $RELEASE"
