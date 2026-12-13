#!/usr/bin/env python3
"""Edit Zag Store's xcstrings through per-language JSON files (Python 3.9+)."""
import argparse
import copy
import json
import os
import re
import stat
import tempfile
from pathlib import Path

DEFAULT = Path('Feather/Resources/Localizable.xcstrings')
LANGS = ('en-GB','en-US','bg','ko','ar','cs','de','es','fr','id','it','pl','ru','tr','vi','zh-Hans')
MAX_BYTES = 16 * 1024 * 1024
# Preserve argument indices and types, including stringsdict substitutions.
FORMAT = re.compile(r'%%|%(?:(\d+)\$)?(?:#@([A-Za-z_][\w.-]*)@|([-+ #0]*)(\d+)?(?:\.(\d+))?(hh|ll|[hljztLq])?([@diouxXfFeEgGaAcCsSp]))')


def require(ok, message):
    if not ok:
        raise ValueError(message)


def unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, f'Duplicate JSON key: {key!r}')
        result[key] = value
    return result


def load(path):
    require(path.is_file() and not path.is_symlink(), f'Not a regular file: {path}')
    require(path.stat().st_size <= MAX_BYTES, f'File too large: {path}')
    return json.loads(path.read_text(encoding='utf-8'), object_pairs_hook=unique_pairs)


def encode(obj):
    return json.dumps(obj, ensure_ascii=False, indent=2, separators=(',', ' : ')) + '\n'


def atomic_write(path, obj):
    require(not path.is_symlink(), f'Refusing symlink: {path}')
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o644
    fd, tmp = tempfile.mkstemp(prefix='.' + path.name + '.', dir=path.parent)
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as out:
            out.write(encode(obj))
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def active(entry, key):
    return bool(key.strip()) and entry.get('shouldTranslate') is not False and entry.get('extractionState') != 'stale'


def project(node):
    """A string for a plain unit; otherwise only editable leaves, not Xcode metadata."""
    if not isinstance(node, dict):
        return None
    if set(node) == {'stringUnit'}:
        return node['stringUnit'].get('value')
    result = {}
    for key, value in node.items():
        if key == 'stringUnit' and isinstance(value, dict) and isinstance(value.get('value'), str):
            result[key] = value['value']
        elif isinstance(value, dict):
            child = project(value)
            if child is not None and child != {}:
                result[key] = child
    return result or None


def english(key, entry):
    return project(entry.get('localizations', {}).get('en', {})) or key


def export_pack(catalogue, language):
    result = {}
    for key, entry in catalogue['strings'].items():
        if not active(entry, key):
            continue
        localized = entry.get('localizations', {}).get(language)
        value = project(localized)
        if value is None and language in ('en-GB', 'en-US'):
            value = english(key, entry)
        result[key] = value
    return dict(sorted(result.items()))


def signature(value):
    args, index, percent = [], 0, 0
    for m in FORMAT.finditer(value):
        if m.group() == '%%':
            percent += 1
            continue
        index += 1
        pos, sub, flags, width, precision, length, conv = m.groups()
        args.append((int(pos) if pos else index, '#@'+sub+'@' if sub else (length or '')+conv, width or '', precision or '', flags or ''))
    return sorted(args), percent


def validate_value(reference, value, key):
    require(isinstance(value, str), f'{key!r}: expected a string')
    require(len(value) <= 32768, f'{key!r}: translation too long')
    require(value.strip() or not reference.strip(), f'{key!r}: blank translation')
    require(not any(ord(c) < 32 and c not in '\n\r\t' or 0xD800 <= ord(c) <= 0xDFFF for c in value), f'{key!r}: invalid control character')
    require(not re.search(r'%(?:\d+\$)?[-+ #0]*(?:\*|\d+\.\*)', reference + value), f'{key!r}: dynamic-width formatting requires manual review')
    require(signature(reference) == signature(value), f'{key!r}: formatting arguments changed')
    require(sorted(re.findall(r'\{([0-9]+)\}', reference)) == sorted(re.findall(r'\{([0-9]+)\}', value)), f'{key!r}: numbered placeholders changed')
    urls = lambda s: sorted(re.findall(r'https?://[^\s)<>\]"\']+', s))
    require(urls(reference) == urls(value), f'{key!r}: URL changed')
    require(reference.startswith(' ') == value.startswith(' ') and reference.endswith(' ') == value.endswith(' '), f'{key!r}: leading/trailing space changed')


def merge_node(node, edited, key):
    """Only update existing editable leaves. Never rewrite plural/substitution metadata."""
    before = project(node)
    if edited == before:
        return 0
    if isinstance(before, str):
        validate_value(before, edited, key)
        node['stringUnit']['value'] = edited
        node['stringUnit']['state'] = 'translated'
        return 1
    require(isinstance(before, dict) and isinstance(edited, dict) and set(edited) == set(before), f'{key!r}: structured keys changed')
    count = 0
    for part, value in edited.items():
        if part == 'stringUnit':
            if value != before[part]:
                validate_value(before[part], value, key)
                node[part]['value'] = value
                node[part]['state'] = 'translated'
                count += 1
        else:
            count += merge_node(node[part], value, key + '/' + part)
    return count


def merge(catalogue, language, pack):
    require(language in LANGS, 'Unsupported language')
    require(isinstance(pack, dict), 'Expected a JSON object')
    result = copy.deepcopy(catalogue)
    entries = result['strings']
    changed = 0
    for key, value in pack.items():
        require(key in entries and active(entries[key], key), f'Unknown or inactive key: {key!r}')
        if value is None:  # null means leave unchanged; never remove a translation
            continue
        entry = entries[key]
        localizations = entry.get('localizations', {})
        existing = localizations.get(language)
        if existing is not None and project(existing) is not None:
            changed += merge_node(existing, value, key)
            continue
        ref = english(key, entry)
        # For regional English, exporting inherited values must round-trip as a no-op.
        if language in ('en-GB', 'en-US') and value == ref:
            continue
        require(isinstance(ref, str) and not any('variations' in loc or 'substitutions' in loc for loc in localizations.values()), f'{key!r}: no existing structured translation; author plural structure in Xcode first')
        validate_value(ref, value, key)
        require(existing is None, f'{key!r}: existing unsupported metadata; inspect in Xcode')
        entry.setdefault('localizations', {})[language] = {'stringUnit': {'state': 'translated', 'value': value}}
        changed += 1
    return result, changed


def self_test():
    def unit(v):
        return {'stringUnit': {'state': 'translated', 'value': v}}
    original = {'sourceLanguage':'en','version':'1.0','strings': {
        'Settings': {'localizations': {'bg': unit('Настройки')}},
        '%@ — %@': {'localizations': {'en': unit('%1$@ — %2$@'), 'bg': unit('%1$@ — %2$@')}},
        '%lld Apps': {'localizations': {'bg': {'variations': {'plural': {'one': unit('%lld приложение'), 'other': unit('%lld приложения')}}}}},
        'Missing': {}, 'Old': {'extractionState':'stale'},
        'Link https://example.org': {'localizations': {'bg': unit('Връзка https://example.org')}},
        'Sub': {'localizations': {'bg': {'stringUnit': {'state':'translated','value':'%#@count@'}, 'substitutions': {'count': {'argNum':1,'formatSpecifier':'lld','variations': {'plural': {'other':unit('%lld приложения')}}}}}}}
    }}
    pack = export_pack(original, 'bg')
    assert 'Old' not in pack and pack['Missing'] is None
    assert merge(original, 'bg', pack)[1] == 0
    pack['Settings'] = 'Предпочитания'
    pack['Missing'] = 'Липсва'
    pack['%lld Apps']['variations']['plural']['other'] = '%lld апликации'
    pack['Sub']['substitutions']['count']['variations']['plural']['other'] = '%lld апликации'
    result, changed = merge(original, 'bg', pack)
    assert changed == 4 and original['strings']['Settings']['localizations']['bg']['stringUnit']['value'] == 'Настройки'
    assert result['strings']['Sub']['localizations']['bg']['substitutions']['count']['argNum'] == 1
    assert merge(result, 'bg', pack)[1] == 0
    print('PASS: Flat and structured round-trip, missing entries, metadata preservation, repeat merge')
    for key, bad in [('Settings', 'Bad %@'), ('%@ — %@', '%1$@'), ('Old','X'), ('Settings',''), ('%lld Apps',{'variations':{'plural':{'one':'%lld'}}}), ('Link https://example.org','https://other.org'), ('Settings','\x00')]:
        try: merge(original, 'bg', {key:bad})
        except ValueError: pass
        else: raise AssertionError(f'Accepted invalid input {key}')
    try: json.loads('{"x":1,"x":2}', object_pairs_hook=unique_pairs)
    except ValueError: pass
    else: raise AssertionError('duplicate key accepted')
    assert signature('%@ %lld') == signature('%2$lld %1$@')
    print('PASS: Invalid format, unknown key, incomplete plural, URL, controls, duplicate keys rejected')
    assert merge(original, 'en-GB', export_pack(original,'en-GB'))[1] == 0
    print('PASS: Regional English fallback round-trip')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--catalogue', type=Path, default=DEFAULT)
    sub = parser.add_subparsers(dest='action', required=True)
    e = sub.add_parser('export'); e.add_argument('folder', type=Path); e.add_argument('--language', choices=LANGS)
    i = sub.add_parser('import'); i.add_argument('file',type=Path); i.add_argument('--language',choices=LANGS); i.add_argument('--apply',action='store_true')
    sub.add_parser('self-test')
    args = parser.parse_args()
    if args.action == 'self-test':
        self_test(); return
    cat = load(args.catalogue)
    require(cat.get('sourceLanguage') == 'en' and isinstance(cat.get('strings'),dict), 'Unexpected catalogue schema')
    if args.action == 'export':
        args.folder.mkdir(parents=True,exist_ok=True)
        for lang in ([args.language] if args.language else LANGS):
            path = args.folder / (lang+'.json')
            pack = export_pack(cat, lang)
            try:
                with path.open('x', encoding='utf-8') as out:
                    out.write(encode(pack))
            except FileExistsError:
                print('PRESERVED:', path); continue
            print('EXPORTED:', path, f'({len(pack)} keys)')
    else:
        lang = args.language or args.file.stem
        require(lang in LANGS, 'Specify a supported --language')
        result, count = merge(cat,lang,load(args.file))
        print(f'{lang}: {count} changed translation values')
        if args.apply and count:
            atomic_write(args.catalogue,result)
            print('UPDATED:',args.catalogue)
        else:
            print('No catalogue write:', 'no changes' if not count else 'dry run')

if __name__ == '__main__':
    try: main()
    except (ValueError, OSError, KeyError, TypeError) as exc:
        raise SystemExit('ERROR: '+str(exc))
