#!/bin/bash
# Publishing tools for dynamic languages, signed with a throwaway key. No network, no deployment.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PY=/usr/bin/python3   # provides the cryptography package
"$PY" - "$ROOT" "$WORK" <<'PYTHON'
import importlib.util, json, sys
from pathlib import Path
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat, PrivateFormat, NoEncryption
root, work = Path(sys.argv[1]), Path(sys.argv[2])
def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m); return m
packs = load('packs', root / 'scripts/zag-publish-translation-packs.py')
cat = load('cat', root / 'scripts/zag-publish-language-catalogue.py')
key = Ed25519PrivateKey.generate()
public = key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
# Throwaway trust anchor for this process only; the files on disk keep the production key.
packs.PUBLIC_KEY = public; cat.policy.PUBLIC_KEY = public; packs.policy.PUBLIC_KEY = public
(work / 'key').write_bytes(key.private_bytes(Encoding.Raw, PrivateFormat.Raw, NoEncryption()))
(work / 'public.hex').write_text(public.hex())
english = json.loads((root / 'Feather/Resources/TranslationDefaults/ZagTranslationDefaults-en-GB.json').read_text())
tr = work / 'translations'; tr.mkdir()
export = {k: None for k in english}; export.update({'Language': 'Idioma', 'Cancel': 'Cancelar'})
(tr / 'pt-BR.json').write_text(json.dumps(export, ensure_ascii=False))
meta = {'id': 'pt-BR', 'nativeName': 'Português (Brasil)', 'englishName': 'Portuguese (Brazil)', 'region': 'BR',
        'direction': 'ltr', 'plural': 'french', 'contributors': [{'name': 'Ana Souza', 'role': 'translator'}]}
def source(entries, name='languages.json'):
    p = work / name; p.write_text(json.dumps({'languages': entries}, ensure_ascii=False)); return str(p)
def run(module, args):
    sys.argv = ['tool'] + args
    try: module.main(); return None
    except SystemExit as e: return str(e)
    except ValueError as e: return str(e)
def check(ok, name):
    print(('PASS: ' if ok else 'FAIL: ') + name)
    if not ok: sys.exit(1)
src = source([meta])
check(run(packs, ['--translations', str(tr), '--private-key', str(work / 'key'), '--output', str(work / 'release'),
                  '--catalogue-source', src, '--revision', '5']) is None, 'Pack prepared for a catalogue language')
before = {p.name: p.read_bytes() for p in (root / 'Feather/Resources/TranslationDefaults').iterdir()}
check(run(cat, ['--source', src, '--release', str(work / 'release'), '--private-key', str(work / 'key'),
                '--output', str(work / 'catalogue'), '--revision', '7']) is None, 'Catalogue signed')
check(before == {p.name: p.read_bytes() for p in (root / 'Feather/Resources/TranslationDefaults').iterdir()}, 'Bundled packs untouched')
schema = next((work / 'catalogue').iterdir()).name
published = work / 'catalogue' / schema / 'catalogue.json'
payload = cat.policy.open_envelope(published.read_bytes(), public)
check(payload['revision'] == 7 and payload['languages'][0]['completeness'] == 0 and payload['schema'] == schema, 'Catalogue verifies; completeness computed from the pack')
bad = [('Bidirectional override in name', dict(meta, nativeName='Portu‮guês')), ('Bundled language', dict(meta, id='bg', region='BG')),
       ('Image field', dict(meta, flag='https://example.com/br.png')), ('Unknown plural family', dict(meta, plural='quantum')),
       ('Wrong direction', dict(meta, direction='rtl'))]
for i, (name, entry) in enumerate(bad):
    err = run(cat, ['--source', source([entry], f'bad{i}.json'), '--release', str(work / 'release'), '--private-key', str(work / 'key'),
                    '--output', str(work / f'bad{i}'), '--revision', '8'])
    check(err is not None and not (work / f'bad{i}').exists(), name + ' refused: ' + str(err))
err = run(cat, ['--source', src, '--release', str(work / 'release'), '--previous', str(published), '--private-key', str(work / 'key'),
                '--output', str(work / 'rollback'), '--revision', '7'])
check(err is not None and 'exceed' in err, 'Catalogue revision rollback refused')
err = run(cat, ['--source', source([dict(meta, id='pt-PT', region='PT', nativeName='Português')], 'nopack.json'), '--release', str(work / 'release'),
                '--private-key', str(work / 'key'), '--output', str(work / 'nopack'), '--revision', '9'])
check(err is not None and 'no signed pack' in err, 'Catalogue language without a pack refused')
unsafe = dict(export, Cancel='Can​celar'); (tr / 'pt-BR.json').write_text(json.dumps(unsafe, ensure_ascii=False))
err = run(packs, ['--translations', str(tr), '--private-key', str(work / 'key'), '--output', str(work / 'unsafe'), '--catalogue-source', src, '--revision', '6'])
check(err is not None, 'Pack with invisible characters refused')
# Merge for the interop check: packs and catalogue under one static root.
import shutil; shutil.copy(published, work / 'release' / schema / 'catalogue.json')
PYTHON
APP="$WORK/Interop.app/Contents"; mkdir -p "$APP/MacOS" "$APP/Resources"
cp "$ROOT"/Feather/Resources/TranslationDefaults/*.json "$APP/Resources/"
printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>app.zagstore.interop-tests</string><key>CFBundleExecutable</key><string>tests</string></dict></plist>' > "$APP/Info.plist"
U="$ROOT/Feather/Utilities"
xcrun swiftc -parse-as-library "$U/ZagPersonalTranslations.swift" "$U/ZagAppLanguage.swift" "$U/ZagLanguageRegistry.swift" \
    "$U/ZagTranslationManifest.swift" "$U/ZagUpdateTrustStore.swift" "$ROOT/scripts/ZagLanguageToolInteropTests.swift" -o "$APP/MacOS/tests"
"$APP/MacOS/tests" "$WORK/release" "$(cat "$WORK/public.hex")"
python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$ROOT/scripts/zag-serve-translation-packs.py" && echo "PASS: Server tool parses (publishing needs root on the production host and was not run)"
