#!/usr/bin/env bash
# One-time nginx configuration for the Zag Loader translation feed on zagstore-prod-01.
# Run on the server from the uploaded bundle directory: sudo bash install-server-config.sh
# Touches only: the new snippet, the new rate-limit zone, one include line in the zagstore.app
# site, and the new static root. Restores the previous site file if nginx -t fails.
set -Eeuo pipefail
[[ $EUID == 0 ]] || { echo "Run with sudo." >&2; exit 1; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SITE=/etc/nginx/sites-available/zagstore.app
SNIPPET=/etc/nginx/snippets/zag-loader-translations.conf
ZONE=/etc/nginx/conf.d/zag-loader-translations-rate-limit.conf
ROOT=/var/www/zagstore-translations
ANCHOR='    include /etc/nginx/snippets/zag-deny-source-copies.conf;'
INCLUDE='    include /etc/nginx/snippets/zag-loader-translations.conf;  # ZAG_LOADER_TRANSLATIONS_V1: signed static translation feed'
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"

[[ ! -e "$SNIPPET" && ! -e "$ZONE" ]] || { echo "Translation feed configuration already installed." >&2; exit 1; }
! grep -q ZAG_LOADER_TRANSLATIONS_V1 "$SITE" || { echo "Site already includes the translation feed." >&2; exit 1; }
[[ "$(grep -c -F -x "$ANCHOR  # ZAG_DENY_SOURCE_COPIES_V1: copies of source never served" "$SITE")" == 1 ]] || {
    echo "Anchor line not found exactly once; review the site file manually." >&2; exit 1; }

install -d -o root -g root -m 0755 "$ROOT/translations/loader/v1/catalogs" /var/www/zagstore-translations-archive
chmod 0750 /var/www/zagstore-translations-archive
install -o root -g root -m 0644 "$HERE/zag-loader-translations.conf" "$SNIPPET"
install -o root -g root -m 0644 "$HERE/zag-loader-translations-rate-limit.conf" "$ZONE"
cp -p "$SITE" "/etc/nginx/zagstore.app.before-translations-$STAMP"
python3 - "$SITE" "$ANCHOR" "$INCLUDE" <<'PY'
import sys
path, anchor, include = sys.argv[1:]
lines = open(path, encoding="utf-8").read().split("\n")
index = [i for i, line in enumerate(lines) if line.startswith(anchor)]
assert len(index) == 1
lines.insert(index[0], include)
open(path, "w", encoding="utf-8").write("\n".join(lines))
PY
if ! nginx -t; then
    echo "nginx -t failed; restoring the previous configuration." >&2
    cp -p "/etc/nginx/zagstore.app.before-translations-$STAMP" "$SITE"
    rm -f "$SNIPPET" "$ZONE"
    nginx -t
    exit 1
fi
systemctl reload nginx
echo "Installed. Site backup: /etc/nginx/zagstore.app.before-translations-$STAMP"
