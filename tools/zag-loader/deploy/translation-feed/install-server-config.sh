#!/usr/bin/env bash
# One-time nginx configuration for the Zag Loader translation feed on zagstore-prod-01.
# Run on the server from the uploaded bundle directory: sudo bash install-server-config.sh
# Touches only: the new snippet, the new rate-limit zone, one include line in the zagstore.app
# site, and the new static and archive directories. PHP-FPM, WordPress, preview, Zag Store,
# analytics and Sparkle configuration are not touched.
#
# Safety: refuses if nginx -t fails beforehand, if anything is already installed, or if the anchor
# line is not found exactly once. Backs up the whole of /etc/nginx first. Any failure after the
# first change (copy, edit, nginx -t, reload, or the post-reload health check) restores the
# previous configuration, reloads it, and removes the new empty directories. Rollback restores only
# the zagstore.app site file captured at the start of this run, so other sites (including the preview
# site on its own zagwp-preview PHP-FPM socket) and every PHP-FPM pool are never rewritten.
# Every file under /etc/nginx and /etc/php is fingerprinted before and after; the only permitted
# differences are the site file and the two new files.
set -Eeuo pipefail
[[ $EUID == 0 ]] || { echo "Run with sudo." >&2; exit 1; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SITE=/etc/nginx/sites-available/zagstore.app
SNIPPET=/etc/nginx/snippets/zag-loader-translations.conf
ZONE=/etc/nginx/conf.d/zag-loader-translations-rate-limit.conf
ROOT=/var/www/zagstore-translations
ARCHIVE=/var/www/zagstore-translations-archive
ANCHOR='    include /etc/nginx/snippets/zag-deny-source-copies.conf;  # ZAG_DENY_SOURCE_COPIES_V1: copies of source never served'
INCLUDE='    include /etc/nginx/snippets/zag-loader-translations.conf;  # ZAG_LOADER_TRANSLATIONS_V1: signed static translation feed'
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
BACKUP="/var/backups/zag-loader-translations/$STAMP"

health() {  # status of the main site and preview through this server's own nginx
    local code
    for host in zagstore.app preview.zagstore.app; do
        code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 20 --resolve "$host:443:127.0.0.1" "https://$host/")"
        [[ "$code" == 200 ]] || { echo "Health: https://$host/ returned $code" >&2; return 1; }
    done
}

nginx -t 2>/dev/null || { echo "nginx -t fails before any change; not proceeding." >&2; exit 1; }
health || { echo "Site unhealthy before any change; not proceeding." >&2; exit 1; }
[[ ! -e "$SNIPPET" && ! -e "$ZONE" && ! -e "$ROOT" && ! -e "$ARCHIVE" ]] || { echo "Translation feed files already exist; review manually." >&2; exit 1; }
! grep -q ZAG_LOADER_TRANSLATIONS "$SITE" || { echo "Site already includes the translation feed." >&2; exit 1; }
! grep -rq zag_loader_translations /etc/nginx/ || { echo "Rate-limit zone name already in use." >&2; exit 1; }
[[ "$(grep -c -F -x -- "$ANCHOR" "$SITE")" == 1 ]] || { echo "Anchor line not found exactly once; review the site file manually." >&2; exit 1; }

install -d -m 0700 "$BACKUP"
tar -C / -cpf "$BACKUP/etc-nginx.tar" etc/nginx
cp -p "$SITE" "$BACKUP/zagstore.app"
sha256sum "$SITE" > "$BACKUP/zagstore.app.sha256"
fingerprint() { find /etc/nginx /etc/php -type f -print0 | sort -z | xargs -0 sha256sum; }
fingerprint > "$BACKUP/config-before.sha256"

rollback() {
    trap - ERR
    echo "Rolling back the translation feed configuration." >&2
    cp -p "$BACKUP/zagstore.app" "$SITE"
    rm -f "$SNIPPET" "$ZONE"
    for dir in "$ROOT/translations/loader/v1/catalogs" "$ROOT/translations/loader/v1" "$ROOT/translations/loader" "$ROOT/translations" "$ROOT" "$ARCHIVE"; do
        rmdir "$dir" 2>/dev/null || true
    done
    if nginx -t; then systemctl reload nginx; else echo "nginx -t still failing; restore $BACKUP/etc-nginx.tar manually." >&2; fi
    sha256sum -c "$BACKUP/zagstore.app.sha256" >/dev/null && echo "Site file restored to its previous contents." >&2
    exit 1
}
trap rollback ERR

install -d -o root -g root -m 0755 "$ROOT" "$ROOT/translations" "$ROOT/translations/loader" "$ROOT/translations/loader/v1" "$ROOT/translations/loader/v1/catalogs"
install -d -o root -g root -m 0750 "$ARCHIVE"
install -o root -g root -m 0644 "$HERE/zag-loader-translations.conf" "$SNIPPET"
install -o root -g root -m 0644 "$HERE/zag-loader-translations-rate-limit.conf" "$ZONE"
python3 -I - "$SITE" "$ANCHOR" "$INCLUDE" <<'PY'
import os, sys
path, anchor, include = sys.argv[1:]
text = open(path, encoding="utf-8").read()
lines = text.split("\n")
index = [i for i, line in enumerate(lines) if line == anchor]
assert len(index) == 1
lines.insert(index[0], include)
temporary = path + ".zag-next"
with open(temporary, "w", encoding="utf-8") as handle:
    handle.write("\n".join(lines))
st = os.stat(path)
os.chown(temporary, st.st_uid, st.st_gid)
os.chmod(temporary, st.st_mode & 0o7777)
os.replace(temporary, path)
PY
nginx -t
systemctl reload nginx
sleep 2
health
trap - ERR
fingerprint > "$BACKUP/config-after.sha256"
changes="$(diff "$BACKUP/config-before.sha256" "$BACKUP/config-after.sha256" | sed -n 's/^[<>] [0-9a-f]*  //p' | sort -u)"
expected="$(printf '%s\n' "$ZONE" "$SNIPPET" "$SITE" | sort -u)"
if [[ "$changes" == "$expected" ]]; then
    echo "Configuration changes limited to: $(tr '\n' ' ' <<<"$changes")"
else
    echo "WARNING: unexpected configuration differences (not made by this script?):" >&2
    comm -3 <(echo "$changes") <(echo "$expected") >&2
fi
echo "Installed. Backup of /etc/nginx and the previous site file: $BACKUP"
