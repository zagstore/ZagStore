# Publishing signed translation updates

Status in 1.2.0 (Build 5): **not deployed**. The production keyring in
`DesktopLocalization.swift` (`DesktopTranslationKeyring.production`) is empty, so the
app reports "Translation updates are not configured." and makes no translation
network requests. Everything below has been rehearsed locally with a development key only.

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
# 1. One time: generate the production key outside any repository.
python3 translation-feed.py keygen --production --key-id zagloader-translations-2027-a \
    --out "/Volumes/<offline media>/zag-translation-keys"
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

## Enabling the feed in the app (requires approval)

1. Add the production public key to `DesktopTranslationKeyring.production`
   (`keys: ["<key id>": <Curve25519.Signing.PublicKey>]`). Never add a development key.
2. Deploy the publication directory to the website (separate change and review).
3. Ship the app build containing the key.

## Key rotation and revocation

- The keyring maps key ids to public keys, so a release may trust two keys during a
  rotation: ship the new key first, then sign with it.
- Compromised keys go into `revoked`; envelopes signed with them are rejected even
  though the public key is still known.
- The highest accepted sequence is stored with the translation store and mirrored to
  user defaults, so restoring an older store cannot roll the sequence back.
- Revocation reaches users only through an app update (Sparkle), which is signed
  independently of the translation feed.
