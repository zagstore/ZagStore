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
ssh zagstore "mkdir -m 0755 ~/$B ~/$B/publication ~/$B/deploy"
rsync -a "$R/publication/" "zagstore:$B/publication/"
rsync -a tools/zag-loader/deploy/translation-feed/ tools/zag-loader/translation-feed.py "zagstore:$B/deploy/"
ssh -t zagstore "cd ~/$B && sudo bash deploy/install-server-config.sh && sudo bash deploy/publish-release.sh ~/$B/publication"
bash tools/zag-loader/deploy/translation-feed/verify-live.sh "$R/publication" public
bash tools/zag-loader/deploy/translation-feed/verify-live.sh "$R/publication" origin
```

`install-server-config.sh` refuses to start unless `nginx -t` passes and the main and preview
sites answer 200; refuses to run twice; backs up all of `/etc/nginx` (and the site file) to
`/var/backups/zag-loader-translations/<UTC>/`; inserts one `include` line atomically; runs
`nginx -t`, reloads gracefully and re-checks both sites. Any failure restores the previous
configuration and reloads it. `publish-release.sh` verifies the Ed25519 signature with the
pinned production key (`verify-publication.py`) before and after publishing.

## Production baseline: sequence 1

Verified live on 2026-12-10 (public through Cloudflare and at the origin, Python and Swift
verifiers, native check in Zag Loader 1.2.0 (5)). Every later sequence builds on this record.

| | |
|---|---|
| URL | `https://zagstore.app/translations/loader/v1.json` |
| Installed | 2026-12-10T01:14:01Z, scripts from 276e29fd |
| Sequence | 1 (published 2026-12-09T22:00:00Z, **expires 2027-03-09T00:00:00Z**, renew by 2027-02-07) |
| Applies to | Zag Loader 1.2.0 up to, not including, 1.3.0; 40 languages, catalogue version 1 (= bundled) |
| Key | `zag-loader-translations-v1`, SPKI SHA-256 `17859c4eba1b3536b44adf86979a29216d6823a34a91b69c5ac52cebb605ec4d` |
| Manifest SHA-256 | `f9d40e038612c04ce13f1951dc768600c2d0459e56840ac8e5acbd971ce66136` |
| `v1.json` SHA-256 | `109554ef6da4f6b1f8e8ba6e55e8769876dbb313d3dbc6b8a0bf04e74f9d1883` |
| Release directory (Mac) | `~/Documents/ZagLoader-Translation-Feed-Production-20261209-220405` |
| Live tree (root, 0755) | `/var/www/zagstore-translations` (41 files) |
| Release archive (root, 0750) | `/var/www/zagstore-translations-archive/seq-000001-20261210T0114*Z/` |
| nginx backup (root, 0700) | `/var/backups/zag-loader-translations/20261210T0114*Z/` (`etc-nginx.tar`, previous `zagstore.app`) |

Sequence 1 downloads nothing: clients only record the sequence, so it cannot be replayed or
downgraded later.

## Later releases

Publication tooling is staged once, from a reviewed commit, at `~/zag-translation-feed-tools` on
the server (`SOURCE-COMMIT` and `SHA256SUMS` record exactly what it is; check with
`sha256sum -c SHA256SUMS` before use). Sign a new sequence with `translation-feed.py`, then:

```sh
B=zag-translation-feed-seq-00000N   # new bundle directory per sequence, publication only
ssh zagstore "mkdir -m 0755 ~/$B ~/$B/publication"
rsync -a "$R/publication/" "zagstore:$B/publication/"
ssh -t zagstore "cd ~/zag-translation-feed-tools && sha256sum --quiet --strict -c SHA256SUMS && sudo bash publish-release.sh ~/$B/publication"
bash tools/zag-loader/deploy/translation-feed/verify-live.sh "$R/publication" public
bash tools/zag-loader/deploy/translation-feed/verify-live.sh "$R/publication" origin
```

`publish-release.sh` first copies the bundle and its verifiers into a root-owned 0700 snapshot
under `/root`, then reads only that snapshot.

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
- **Remove the configuration**: restore `/var/backups/zag-loader-translations/<UTC>/zagstore.app` to
  `/etc/nginx/sites-available/zagstore.app`, delete the snippet and rate-limit files,
  `sudo nginx -t && sudo systemctl reload nginx`.
- **Server loss**: everything served is reproducible from the release directory on the Mac
  (`publication/`); re-run the first-deployment commands. The live sequence must be at least
  the highest sequence ever published (see the archive or the release records).
- **Signing key compromise**: withdraw the manifest, ship a Zag Loader update (signed with
  Sparkle, which this key cannot authenticate) that adds the key id to `revoked` and trusts a
  new key, then publish with the new key at a higher sequence.
