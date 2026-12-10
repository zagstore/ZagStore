# Publishing signed translation updates

Status in 1.2.0 (Build 5): production key **provisioned and trusted by the app**; first release
(sequence 1) signed and verified locally; **feed not yet deployed** (see
`tools/zag-loader/deploy/translation-feed/README.md`). Until it is deployed, the app's daily
check receives a 404, reports the feed as unavailable and keeps the bundled catalogues.

## Production key

| | |
|---|---|
| Key id | `zag-loader-translations-v1` |
| Algorithm | Ed25519 (RFC 8032), signature domain `zag-loader-translation-manifest/v1\n` |
| Public key (raw, base64) | `YggNRk5tO+SGFDH/cDhfBEzSN9JA/9lL3dxlG/W+zJM=` |
| Fingerprint, SHA-256 of SubjectPublicKeyInfo DER | `17859c4eba1b3536b44adf86979a29216d6823a34a91b69c5ac52cebb605ec4d` |
| Fingerprint, SHA-256 of raw key | `d234e516f336dd2a11d1332e73a37829dc878ff2eb940f4eaeb65ab0124fa830` |
| Trusted by | `DesktopTranslationKeyring.production` only |

The key is used for nothing else. Sparkle (`SUPublicEDKey`), Zag Store releases
(`zag-v2-2026-b`), website TLS and code signing use different, independently generated keys, and
the signature domain prefix stops a translation signature from being valid for any other format.

### Custody

- The private key exists only inside an AES-256 encrypted APFS disk image:
  `~/Library/Application Support/Zag Loader Translation Signing/zag-loader-translations-v1.sparseimage`
  (folder 0700, image 0600), as `keys/zag-loader-translations-v1.pem` (PKCS#8, 0600) on the
  volume `ZagLoaderTranslationKey`. It was generated inside the mounted image and never written
  unencrypted to disk, printed or copied elsewhere.
- The image passphrase is a random 256-bit value stored in the login keychain, item
  **"Zag Loader Translation Signing"**, account `zag-loader-translations-v1`. Reading it
  (Keychain Access → Show Password, or `security find-generic-password -s "Zag Loader Translation Signing" -w`)
  asks for your login password.
- Mount only to sign, then eject:

```sh
V="$HOME/Library/Application Support/Zag Loader Translation Signing/zag-loader-translations-v1.sparseimage"
hdiutil attach -nobrowse -mountpoint /tmp/zl-key "$V"          # prompts for the passphrase, or use Keychain
python3 tools/zag-loader/translation-feed.py sign --manifest <manifest.json> \
    --key /tmp/zl-key/keys/zag-loader-translations-v1.pem --key-id zag-loader-translations-v1 --out <v1.json>
hdiutil detach /tmp/zl-key
```

### Backup (do this now — requires you)

1. Copy the `.sparseimage` file to two offline media (for example two encrypted USB drives kept
   in separate places). The file is encrypted; copying it does not expose the key.
2. Record the passphrase outside this Mac: open Keychain Access, find
   "Zag Loader Translation Signing", Show Password, and store it in your password manager and/or
   on paper with the drives. Without the passphrase the backup cannot be opened.
3. Optionally verify a backup: `hdiutil attach -readonly <copy>`, check
   `python3 tools/zag-loader/translation-feed.py public-key /Volumes/ZagLoaderTranslationKey/keys/zag-loader-translations-v1.pem`
   prints the public key above, then detach.

### Recovery

On a replacement Mac: copy the image back, attach it with the recorded passphrase, confirm the
public key matches the table above, and sign as usual. If both the image and the passphrase are
lost, the key cannot be recovered: generate `zag-loader-translations-v2`, ship it in an app
update (keeping v1 trusted until then), and continue the sequence numbering from the last
published release.

## Feed layout

```
https://zagstore.app/translations/loader/v1.json              signed envelope
https://zagstore.app/translations/loader/v1/catalogs/<id>-<version>.json   artifacts
```

Envelope (canonical JSON): `format`, `keyId`, `manifest` (base64 of the canonical
manifest bytes), `signature` (Ed25519 over `"zag-loader-translation-manifest/v1\n" + manifest`).

Manifest (schema 2): `feed`, `schemaVersion`, `sequence` (strictly increasing),
`published`/`expires` (UTC, at most 400 days apart), `application.minimumVersion`
/ `maximumVersionExclusive`, `sourceCatalogs`, and per language: metadata, `kind`
(`update` for bundled languages, `additional` for official new languages),
`catalogVersion`, `sourceCatalog`, `path`, `sha256`, `size`, `keyCount`, `contributors`.

The app rejects: unknown keys, invalid signatures, untrusted or revoked key ids,
sequence replays, a different manifest with the same sequence, expired manifests,
incompatible app versions, artifacts outside `/translations/loader/v1/` or on another
host, redirects off that prefix, size or digest mismatches, incomplete `update`
catalogues and per-language downgrades. Verified updates are installed in one
journalled transaction and only when signing, installation and pairing are idle.
A feed outage never blocks launch; the last verified catalogues stay in use.

## Release procedure (offline release machine)

```sh
cd tools/zag-loader
# 1. One time (done 2026-12-09 for zag-loader-translations-v1): generate inside the encrypted image.
python3 translation-feed.py keygen --production --key-id zag-loader-translations-v1 --out /tmp/zl-key/keys
# 2. Build artifacts from the reviewed bundled catalogues (+ reviewed additional languages).
python3 translation-feed.py build --out build/feed --catalog-version 2 [--additional reviewed/ca.json]
# 3. Canonical manifest; sequence = previous sequence + 1.
python3 translation-feed.py manifest --artifacts build/feed --sequence 1 \
    --published 2027-01-05T00:00:00Z --expires 2027-04-05T00:00:00Z --out build/manifest.json
# 4. Sign, then verify with the public key, the artifacts and the previously published feed.
python3 translation-feed.py sign --manifest build/manifest.json --key <key.pem> --key-id <key id> --out build/v1.json
python3 translation-feed.py verify --envelope build/v1.json --public-key <base64> --artifacts build/feed --previous <live v1.json>
# 5. Confirm the app's own Swift verifier accepts it.
python3 translation-feed.py interop --envelope build/v1.json --public-key <base64> --key-id <key id> --artifacts build/feed
# 6. Assemble the publication directory (local only; deployment is a separate, approved step).
python3 translation-feed.py prepare --envelope build/v1.json --public-key <base64> --artifacts build/feed --out build/publication
```

`prepare` refuses development keys (`zl-dev-*`). `keygen` refuses to write inside the
git working tree and creates the private key with mode 0600. Artifacts are immutable:
never change a published `<id>-<version>.json`; publish a new version instead.

## Catalogue versions

The bundled catalogues are catalogue version `catalogVersion` in `Localizations/manifest.json`
(1 for 1.2.0). An official update applies to a bundled language only when its version is
higher, so sequence 1 republishes the approved baseline at version 1 and clients download
nothing. Corrections use version 2 and up; a future app release that bundles corrected
catalogues must raise `catalogVersion` to the highest version it contains.

## Key rotation and revocation

- The keyring maps key ids to public keys, so a release may trust two keys during a
  rotation: ship the new key first, then sign with it.
- Compromised keys go into `revoked`; envelopes signed with them are rejected even
  though the public key is still known.
- The highest accepted sequence is stored with the translation store and mirrored to
  user defaults, so restoring an older store cannot roll the sequence back.
- Revocation reaches users only through an app update (Sparkle), which is signed
  independently of the translation feed.
