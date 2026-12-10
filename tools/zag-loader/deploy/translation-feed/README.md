# Translation feed deployment (zagstore.app)

Serves `https://zagstore.app/translations/loader/v1.json` and its catalogue artifacts as
public static files. The server never holds the signing key; it only stores files that were
signed and verified on the release Mac.

## Architecture

- `zagstore.app` is WordPress (nginx + PHP-FPM, `zagstore-prod-01`) behind Cloudflare.
  Unknown paths currently fall through `location /` to WordPress and return its 404 page.
- The feed gets its own static root, **outside** WordPress: `/var/www/zagstore-translations`
  (root-owned, 0755/0644). Manifests that are replaced are archived in
  `/var/www/zagstore-translations-archive` (0750, not served).
- `zag-loader-translations.conf` adds three locations, included immediately before the
  source-copy deny snippet. Exact (`=`) and `^~` locations win over every regex location, so
  WordPress, PHP execution and the deny rules are never involved, and no other route changes.

| Path | Cache-Control | Notes |
|---|---|---|
| `/translations/loader/v1.json` | `public, max-age=300, must-revalidate` | replaced by atomic rename |
| `/translations/loader/v1/catalogs/<id>-<version>.json` | `public, max-age=31536000, immutable` | never modified or deleted |
| anything else under `/translations/loader/` | — | plain 404 |

All: `GET`/`HEAD` only, `application/json; charset=utf-8`, `nosniff`, no query strings, no
symlinks, no directory listing, rate limit 120 requests/min per client with a burst of 60
(keyed on the Cloudflare real client IP already configured in `conf.d/cloudflare-real-ip.conf`).
HTTPS uses the existing Cloudflare origin certificate. Cloudflare does not cache JSON by default
(the current 404 shows `cf-cache-status: DYNAMIC`); no Cloudflare change is required.

## First deployment (requires interactive sudo on the server)

From the repository root on the release Mac:

```sh
R=~/Documents/ZagLoader-Translation-Feed-Production-20261209-220405
B=zag-translation-feed-seq-000001
rsync -a "$R/publication/" "zagstore:$B/publication/"
rsync -a tools/zag-loader/deploy/translation-feed/ "zagstore:$B/deploy/"
ssh -t zagstore "cd ~/$B && sudo bash deploy/install-server-config.sh && sudo bash deploy/publish-release.sh ~/$B/publication"
bash tools/zag-loader/deploy/translation-feed/verify-live.sh "$R/publication"
```

`install-server-config.sh` refuses to run twice, backs up the site file to
`/etc/nginx/zagstore.app.before-translations-<UTC>`, inserts one `include` line, runs
`nginx -t`, and restores the backup automatically if the test fails. Only then is nginx
reloaded (graceful; no dropped connections).

## Later releases

Sign a new sequence with `translation-feed.py`, then:

```sh
rsync -a "$R/publication/" "zagstore:$B/publication/"
ssh -t zagstore "sudo bash ~/$B/deploy/publish-release.sh ~/$B/publication"
bash tools/zag-loader/deploy/translation-feed/verify-live.sh "$R/publication"
```

`publish-release.sh` verifies `SHA256SUMS`, refuses any sequence that is not higher than the
live one, adds new artifacts (an existing artifact with different bytes aborts the release),
archives the live manifest, then replaces `v1.json` with a single `rename(2)`. Clients therefore
see either the old or the new manifest, never a partial file, and artifacts referenced by the old
manifest stay available.

## Renewal

The manifest expires (sequence 1: 2027-03-09T00:00:00Z). Expired manifests are rejected by the
app, which then keeps its current translations. At least 30 days before expiry (by 2027-02-07),
re-sign the same artifacts as the next sequence with new dates:

```sh
python3 tools/zag-loader/translation-feed.py manifest --artifacts "$R/artifacts" --sequence 2 \
    --published <now> --expires <now + 90 days> --out "$NEW/manifest.json"
# sign / verify --previous / interop / prepare as in Localizations/PUBLISHING.md
```

Unchanged artifact versions are not downloaded again; clients only record the new sequence.

## Rollback and recovery

- **Never republish an older manifest.** Clients that saw sequence N reject anything below N
  (and `publish-release.sh` refuses it). To restore earlier wording, publish sequence N+1 whose
  catalogues contain the intended wording with a **higher** catalogue version.
- **Withdraw the feed** (emergency): `sudo mv /var/www/zagstore-translations/translations/loader/v1.json /var/www/zagstore-translations-archive/withdrawn-<UTC>.json`.
  Clients get 404, report the feed as unavailable and keep their installed translations.
- **Remove the configuration**: restore `/etc/nginx/zagstore.app.before-translations-<UTC>` to
  `/etc/nginx/sites-available/zagstore.app`, delete the snippet and rate-limit files,
  `sudo nginx -t && sudo systemctl reload nginx`.
- **Server loss**: everything served is reproducible from the release directory on the Mac
  (`publication/`); re-run the first-deployment commands. The live sequence must be at least
  the highest sequence ever published (see the archive or the release records).
- **Signing key compromise**: withdraw the manifest, ship a Zag Loader update (signed with
  Sparkle, which this key cannot authenticate) that adds the key id to `revoked` and trusts a
  new key, then publish with the new key at a higher sequence.
