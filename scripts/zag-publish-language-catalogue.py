#!/usr/bin/env python3
"""Prepare the signed language catalogue for dynamic languages. Never deploys or uses the network.

The catalogue lists additional (non-bundled) languages: metadata only, never
code, images or rules. Each listed language must have a signed pack in the
same release (see zag-publish-translation-packs.py --catalogue-source), so a
language never appears before it can be downloaded. Completeness is computed
from that pack, not typed by hand.

  python3 scripts/zag-publish-language-catalogue.py --source languages.json \
      --release prepared-release --previous current-catalogue.json \
      --private-key KEY.pem --output new-catalogue-release

The output directory holds <schema>/catalogue.json. Upload packs and manifests
first, then the catalogue, with zag-serve-translation-packs.py publish.
"""
import argparse, datetime, getpass, hashlib, importlib.util, json, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('policy', Path(__file__).resolve().parent / 'zag_language_policy.py')
policy = importlib.util.module_from_spec(spec); spec.loader.exec_module(policy)


def load_key(path):
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    from cryptography.hazmat.primitives.serialization import load_pem_private_key, Encoding, PublicFormat
    data = path.read_bytes()
    if len(data) == 32:
        key = Ed25519PrivateKey.from_private_bytes(data)
    else:
        try:
            key = load_pem_private_key(data, password=None)
        except TypeError:
            key = load_pem_private_key(data, password=getpass.getpass('Translation signing key passphrase: ').encode())
    if not isinstance(key, Ed25519PrivateKey) or key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw) != policy.PUBLIC_KEY:
        raise SystemExit('Key does not match the provisioned production trust anchor')
    return key


def translatable(english):
    # Keys a pack may supply: plain UK English strings without native format specifiers.
    return {k for k, v in english.items() if isinstance(v, str) and '%' not in k and '%' not in v}


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--source', type=Path, required=True, help='JSON {"languages": [metadata without completeness]}')
    p.add_argument('--release', type=Path, required=True, help='Prepared pack release containing every listed language')
    p.add_argument('--previous', type=Path, help='Currently published catalogue.json: enforces a higher revision and reports removals')
    p.add_argument('--defaults', type=Path, default=ROOT / 'Feather/Resources/TranslationDefaults')
    p.add_argument('--revision', type=int, help='Positive, higher than the published one (default: UTC Unix milliseconds)')
    p.add_argument('--days', type=int, default=30, help='Validity, at most 31 days; renew before expiry')
    p.add_argument('--private-key', type=Path, required=True)
    p.add_argument('--output', type=Path, required=True, help='New empty output path')
    a = p.parse_args()
    if a.output.exists():
        raise SystemExit('Output must not exist')
    if not 1 <= a.days <= policy.MAX_LIFETIME_DAYS:
        raise SystemExit('Validity must be 1-31 days')
    english_data = (a.defaults / 'ZagTranslationDefaults-en-GB.json').read_bytes()
    schema = hashlib.sha256(english_data).hexdigest()
    keys = translatable(policy.decode(english_data))
    source = policy.decode(a.source.read_bytes())
    if set(source) != {'languages'} or not isinstance(source['languages'], list):
        raise SystemExit('Source must be {"languages": [...]}')
    entries = []
    for meta in source['languages']:
        if not isinstance(meta, dict) or 'completeness' in meta or 'id' not in meta:
            raise SystemExit('Each source language needs an id and no hand-written completeness')
        error = policy.validate_entry(dict(meta, completeness=0))
        if error:
            raise SystemExit(f"Refused: {meta['id']}: {error}")
        manifest = a.release / schema / meta['id'] / 'manifest.json'
        if not manifest.is_file():
            raise SystemExit(f"{meta['id']}: no signed pack in {a.release}; publish its pack first")
        packs = [f for f in manifest.parent.glob('*.json') if f.name != 'manifest.json']
        if len(packs) != 1:
            raise SystemExit(f"{meta['id']}: expected exactly one pack")
        wording = policy.decode(packs[0].read_bytes())
        supplied = len(keys & set(wording))
        entries.append(dict(meta, completeness=supplied * 100 // len(keys)))
    revision = a.revision or int(datetime.datetime.now(datetime.timezone.utc).timestamp() * 1000)
    if a.previous:
        try:
            old = policy.open_envelope(a.previous.read_bytes())
        except Exception as error:
            raise SystemExit(f'The previous catalogue does not verify: {error!r}')
        if revision <= old['revision']:
            raise SystemExit(f"Revision must exceed the published {old['revision']}")
        removed = sorted({e['id'] for e in old['languages']} - {e['id'] for e in entries})
        for tag in removed:
            print(f'NOTE: {tag} is withdrawn; installed copies keep working but are no longer offered')
    now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
    payload = {'schemaVersion': 1, 'kind': policy.CATALOGUE_KIND, 'schema': schema, 'revision': revision,
               'issuedAt': policy.utc(now), 'expiresAt': policy.utc(now + datetime.timedelta(days=a.days)), 'languages': entries}
    try:
        policy.validate_catalogue(payload, schema)
    except ValueError as error:
        raise SystemExit('Refused: ' + str(error))
    body = policy.encode(payload)
    envelope = policy.sign(body, load_key(a.private_key))
    if len(envelope) > 393_216:
        raise SystemExit('Catalogue too large')
    out = a.output / schema / 'catalogue.json'
    out.parent.mkdir(parents=True)
    out.write_bytes(envelope)
    for e in entries:
        print(f"{e['id']}: {e['nativeName']} ({e['englishName']}), {e['completeness']}% complete")
    print('Schema:', schema, '\nRevision:', revision, '\nExpires:', payload['expiresAt'])
    print('Prepared:', out, '\nNo publication performed.')


if __name__ == '__main__':
    main()
