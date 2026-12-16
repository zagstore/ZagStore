"""Shared rules for dynamic Zag Store languages (mirror of ZagLanguageRegistry.swift).

Used by the local publishing tools only. The app re-validates everything it
downloads; these checks stop an invalid catalogue being signed in the first place.
"""
import base64, datetime, json, re, unicodedata

CATALOGUE_DOMAIN = b'ZagStore.language-catalogue.v1\n'
CATALOGUE_KIND = 'zagstore-language-catalogue'
KEY_ID = 'zag-v2-2026-b'
PUBLIC_KEY = bytes.fromhex('97d3cdfae45c59280ad546bcd48f43bdb20b503cadc1d7c018b4a45893b3109b')
BUILT_IN = ('en-GB', 'en-US', 'bg', 'ar', 'cs', 'de', 'es', 'fr', 'id', 'it', 'ko', 'pl', 'ru', 'tr', 'vi', 'zh-Hans')
PLURAL_FAMILIES = {'none', 'one', 'one-zero', 'french', 'romance-millions', 'east-slavic', 'polish', 'czech', 'romanian',
                   'latvian', 'lithuanian', 'arabic', 'hebrew', 'filipino', 'south-slavic', 'slovenian', 'icelandic'}
FLAG_REGIONS = {'GB', 'US', 'DE', 'FR', 'IT', 'BG', 'ES', 'PL', 'RU', 'ID', 'CZ', 'VN', 'CN', 'TR', 'KR', 'SA',
                'PT', 'BR', 'NL', 'UA', 'RO', 'GR', 'SK', 'HU', 'SE', 'DK', 'NO', 'FI', 'LV', 'LT',
                'TW', 'JP', 'TH', 'MY', 'PH', 'IN', 'BD', 'PK', 'IL', 'IR'}
ROLES = {'translator', 'reviewer', 'maintainer'}
RESERVED = {'und', 'mul', 'mis', 'zxx', 'root'}
DEPRECATED = {'iw', 'in', 'ji', 'jw', 'mo', 'sh'}
ALIASES = {'no': 'nb', 'fil': 'tl', 'zsm': 'ms', 'pes': 'fa', 'arb': 'ar', 'cmn': 'zh', 'ekk': 'et', 'lvs': 'lv', 'swh': 'sw', 'tw': 'ak'}
RTL_SCRIPTS = {'Arab', 'Aran', 'Hebr', 'Thaa', 'Syrc', 'Nkoo', 'Adlm', 'Rohg', 'Samr', 'Mand', 'Mend', 'Yezi'}
# Default script for languages that publishers may omit a script subtag for.
LIKELY_SCRIPT = {'ar': 'Arab', 'fa': 'Arab', 'ur': 'Arab', 'ps': 'Arab', 'ckb': 'Arab', 'ug': 'Arab', 'sd': 'Arab', 'ks': 'Arab',
                 'he': 'Hebr', 'yi': 'Hebr', 'dv': 'Thaa', 'syr': 'Syrc', 'nqo': 'Nkoo'}
ARABIC_JOINERS = {'fa', 'prs', 'ur', 'ps', 'ckb', 'ug', 'sd', 'ks', 'bal', 'glk', 'mzn', 'lrc', 'sdh'}
INDIC_JOINERS = {'hi', 'mr', 'ne', 'sa', 'bn', 'as', 'pa', 'gu', 'or', 'ta', 'te', 'kn', 'ml', 'si', 'mai', 'bho', 'kok', 'doi'}
INDIC_SCRIPTS = {'Deva', 'Beng', 'Guru', 'Gujr', 'Orya', 'Taml', 'Telu', 'Knda', 'Mlym', 'Sinh'}
ARABIC_RANGES = [(0x0600, 0x06FF), (0x0750, 0x077F), (0x0870, 0x089F), (0x08A0, 0x08FF), (0xFB50, 0xFDFF), (0xFE70, 0xFEFF)]
INDIC_RANGES = [(0x0900, 0x0DFF)]
SPACES = {0x20, 0xA0, 0x2009, 0x202F, 0x3000}
IGNORABLE = [(0x00AD, 0x00AD), (0x034F, 0x034F), (0x061C, 0x061C), (0x115F, 0x1160), (0x17B4, 0x17B5), (0x180B, 0x180F),
             (0x200B, 0x200F), (0x202A, 0x202E), (0x2060, 0x206F), (0x3164, 0x3164), (0xFE00, 0xFE0F), (0xFEFF, 0xFEFF),
             (0xFFA0, 0xFFA0), (0xFFF0, 0xFFF8), (0x1BCA0, 0x1BCA3), (0x1D173, 0x1D17A), (0xE0000, 0xE0FFF)]
TECHNICAL = re.compile(r'(?i)\b[a-z][a-z0-9+.-]*://|[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z0-9-]+|\bwww\.')
ENGLISH_NAME = re.compile(r"^[A-Za-zÀ-ɏ][A-Za-zÀ-ɏ ()'.,-]{0,63}$")
MAX_LANGUAGES, MAX_CONTRIBUTORS, MAX_LIFETIME_DAYS = 256, 32, 31


def parse_tag(raw):
    if not raw or len(raw) > 35 or not re.fullmatch(r'[A-Za-z0-9-]+', raw):
        return None
    sub = raw.split('-')
    if not (2 <= len(sub[0]) <= 3 and sub[0].isalpha()):
        return None
    lang, script, region, variants, i = sub[0].lower(), None, None, [], 1
    if i < len(sub) and len(sub[i]) == 4 and sub[i].isalpha():
        script = sub[i].title(); i += 1
    if i < len(sub) and ((len(sub[i]) == 2 and sub[i].isalpha()) or (len(sub[i]) == 3 and sub[i].isdigit())):
        region = sub[i].upper(); i += 1
    while i < len(sub):
        v = sub[i].lower()
        if not ((5 <= len(v) <= 8) or (len(v) == 4 and v[0].isdigit())) or v in variants or len(variants) >= 2:
            return None
        variants.append(v); i += 1
    if lang in RESERVED or (len(lang) == 3 and 'qaa' <= lang <= 'qtz'):
        return None
    return lang, script, region, variants


def canonical(raw):
    p = parse_tag(raw)
    return None if p is None else '-'.join([x for x in p[:3] if x] + p[3])


def expected_direction(tag):
    lang, script, _, _ = parse_tag(tag)
    # Without a script subtag, only the listed languages default to a right-to-left script.
    script = script or LIKELY_SCRIPT.get(lang) or ('Arab' if lang in ARABIC_JOINERS else None)
    return 'ltr' if script is None else ('rtl' if script in RTL_SCRIPTS else 'ltr')


def comparison_key(tag):
    lang, script, region, variants = parse_tag(tag)
    lang = ALIASES.get(lang, lang)
    if lang == 'zh' and script is None:
        script = 'Hant' if region in ('TW', 'HK', 'MO') else 'Hans'
    if lang in ('nb', 'no') and region is None:
        region = 'NO'
    return '-'.join([x for x in (lang, script, region) if x] + variants).lower()


def joiners(language):
    p = parse_tag(language) if language else None
    if p is None:
        return False, False, []
    lang, script = p[0], p[1]
    if script:
        if script in ('Arab', 'Aran'):
            return (False, False, []) if lang == 'ar' else (True, False, ARABIC_RANGES)
        return (True, True, INDIC_RANGES) if script in INDIC_SCRIPTS else (False, False, [])
    if lang in ARABIC_JOINERS:
        return True, False, ARABIC_RANGES
    if lang in INDIC_JOINERS:
        return True, True, INDIC_RANGES
    return False, False, []


def _letter_or_mark(c, ranges):
    return any(a <= ord(c) <= b for a, b in ranges) and unicodedata.category(c)[0] in 'LM'


def is_safe(value, language, maximum=8192, line_breaks=False):
    if not isinstance(value, str) or not value.strip() or len(value) > maximum:
        return False
    zwnj, zwj, ranges = joiners(language)
    count = combining = 0
    for i, c in enumerate(value):
        o = ord(c)
        if line_breaks and o in (9, 10, 13):
            combining = 0; continue
        if o in (0x200C, 0x200D):
            if not (zwnj if o == 0x200C else zwj) or i == 0 or i + 1 >= len(value):
                return False
            if not (_letter_or_mark(value[i - 1], ranges) and _letter_or_mark(value[i + 1], ranges)):
                return False
            count += 1
            if count > 64:
                return False
            combining = 0; continue
        cat = unicodedata.category(c)
        if cat in ('Cc', 'Cf', 'Cs', 'Co', 'Cn', 'Zl', 'Zp') or (cat == 'Zs' and o not in SPACES):
            return False
        if (0xFDD0 <= o <= 0xFDEF) or (o & 0xFFFE) == 0xFFFE or any(a <= o <= b for a, b in IGNORABLE):
            return False
        if cat in ('Mn', 'Me'):
            combining += 1
            if combining > 4:
                return False
        else:
            combining = 0
    return True


def validate_entry(e):
    """Returns an error message, or None for a valid catalogue entry."""
    allowed = {'id', 'nativeName', 'englishName', 'region', 'direction', 'plural', 'completeness', 'contributors'}
    required = {'id', 'nativeName', 'englishName', 'direction', 'plural', 'completeness'}
    if not isinstance(e, dict) or not required <= set(e) <= allowed:
        return 'unexpected or missing fields'
    tag = e['id']
    if not isinstance(tag, str) or canonical(tag) != tag or parse_tag(tag)[0] in DEPRECATED:
        return 'identifier must be a canonical, current BCP 47 tag'
    if tag in BUILT_IN or tag == 'system':
        return 'bundled languages are never redefined by the catalogue'
    name = e['nativeName']
    if (not isinstance(name, str) or len(name) > 64 or name != name.strip() or not is_safe(name, tag, 64)
            or '{' in name or '%' in name or TECHNICAL.search(name)):
        return 'unsafe native name'
    if not isinstance(e['englishName'], str) or not ENGLISH_NAME.fullmatch(e['englishName']):
        return 'English name must be Latin script'
    region = e.get('region')
    if region is not None:
        tag_region = parse_tag(tag)[2]
        if (not isinstance(region, str) or not re.fullmatch(r'[A-Z]{2}', region) or region in ('AA', 'ZZ')
                or region.startswith('X') or 'QM' <= region <= 'QZ' or (tag_region and tag_region != region)):
            return 'invalid region'
    if e['direction'] not in ('ltr', 'rtl'):
        return 'direction must be ltr or rtl'
    expected = expected_direction(tag)
    if expected and expected != e['direction']:
        return 'direction contradicts the script'
    if e['plural'] not in PLURAL_FAMILIES:
        return 'plural family unknown to this app version'
    c = e['completeness']
    if type(c) is not int or not 0 <= c <= 100:
        return 'completeness must be an integer 0-100'
    people = e.get('contributors', [])
    if not isinstance(people, list) or len(people) > MAX_CONTRIBUTORS:
        return 'too many contributors'
    for p in people:
        if (not isinstance(p, dict) or not {'name'} <= set(p) <= {'name', 'role'} or not isinstance(p['name'], str)
                or len(p['name']) > 64 or p['name'] != p['name'].strip() or not is_safe(p['name'], None, 64)
                or TECHNICAL.search(p['name']) or p.get('role', 'translator') not in ROLES):
            return 'invalid contributor'
    return None


def utc(date):
    return date.strftime('%Y-%m-%dT%H:%M:%SZ')


def parse_utc(text):
    return datetime.datetime.strptime(text, '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=datetime.timezone.utc)


def encode(obj):
    return (json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(',', ':')) + '\n').encode()


def pairs(items):
    d = {}
    for k, v in items:
        if k in d:
            raise ValueError('Duplicate JSON key: ' + k)
        d[k] = v
    return d


def decode(data):
    def reject(value):
        raise ValueError('Non-integer number: ' + value)
    return json.loads(data, object_pairs_hook=pairs, parse_float=reject, parse_constant=reject)


def validate_catalogue(payload, schema):
    """Full payload check; raises ValueError."""
    if set(payload) != {'schemaVersion', 'kind', 'schema', 'revision', 'issuedAt', 'expiresAt', 'languages'}:
        raise ValueError('Unexpected catalogue fields')
    if payload['schemaVersion'] != 1 or payload['kind'] != CATALOGUE_KIND or payload['schema'] != schema:
        raise ValueError('Wrong catalogue version, kind or schema')
    if type(payload['revision']) is not int or not 0 < payload['revision'] < 2 ** 53:
        raise ValueError('Invalid revision')
    issued, expires = parse_utc(payload['issuedAt']), parse_utc(payload['expiresAt'])
    if not issued < expires <= issued + datetime.timedelta(days=MAX_LIFETIME_DAYS):
        raise ValueError('Invalid validity period')
    langs = payload['languages']
    if not isinstance(langs, list) or len(langs) > MAX_LANGUAGES:
        raise ValueError('Too many languages')
    seen = {}
    for e in langs:
        error = validate_entry(e)
        if error:
            raise ValueError(f"{e.get('id') if isinstance(e, dict) else e}: {error}")
        key = comparison_key(e['id'])
        if key in seen or key in {comparison_key(b) for b in BUILT_IN}:
            raise ValueError(f"{e['id']}: duplicates {seen.get(key, 'a bundled language')}")
        seen[key] = e['id']


def sign(payload_bytes, key):
    sig = key.sign(CATALOGUE_DOMAIN + payload_bytes)
    return encode({'keyID': KEY_ID, 'payload': base64.b64encode(payload_bytes).decode(), 'signature': base64.b64encode(sig).decode()})


def open_envelope(data, public_key=None):
    """Verifies a catalogue envelope with the cryptography package; returns the payload dict."""
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
    e = decode(data)
    if set(e) != {'keyID', 'payload', 'signature'} or e['keyID'] != KEY_ID:
        raise ValueError('Unexpected catalogue envelope')
    body = base64.b64decode(e['payload'], validate=True)
    Ed25519PublicKey.from_public_bytes(public_key or PUBLIC_KEY).verify(base64.b64decode(e['signature'], validate=True), CATALOGUE_DOMAIN + body)
    return decode(body)
