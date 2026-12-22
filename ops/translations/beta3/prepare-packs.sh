#!/bin/bash
# Beta 3 (Build 16) signed translation packs for every bundled language.
# Input = the Build 16 bundled defaults (which carry the official Bulgarian
# translations unchanged). Signs with the existing production key
# (passphrase prompt); writes a new directory; publishes nothing.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
PY=~/.venvs/zagstore-release/bin/python
OUT="${1:-$HOME/Documents/ZagRecovery/translations-beta3-$(date -u +%Y%m%d-%H%M%S)}"
IN=$(mktemp -d); trap 'rm -rf "$IN"' EXIT
for f in "$ROOT"/Feather/Resources/TranslationDefaults/ZagTranslationDefaults-*.json; do
  lang=${f##*/ZagTranslationDefaults-}; cp "$f" "$IN/$lang"
done
"$PY" "$ROOT/scripts/zag-publish-translation-packs.py" --translations "$IN" \
  --private-key "$HOME/ZagStore-Keys/zag-v2-2026-b/zag-v2-2026-b.private.pem" --output "$OUT"
"$PY" "$(dirname "$0")/stage-validate.py" "$OUT"
