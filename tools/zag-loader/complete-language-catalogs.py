#!/usr/bin/env python3
"""Developer-only local translation utility. No runtime dependency or user-data translation.

Requires Argos Translate and the five direct English-to-target models. Model
installation is explicit. Translation input is exclusively the bundled static
English source catalogue, never personal override files or runtime data.
"""
import argparse
from collections import Counter
import importlib.util
import json
import os
import re
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('validator', HERE / 'validate-language-catalogs.py')
v = importlib.util.module_from_spec(spec)
spec.loader.exec_module(v)
TARGETS = ('bg', 'de', 'fr', 'es', 'it')
# Invariant brands, protocols, file paths, exceptions and pure placeholders.
INVARIANT = re.compile(r'^(?:Z|OK|USB|Wi-Fi|Apple TV|Apple ID|Apple IDs|App ID|IPA|SHA-256|UDID|PIN|PKCS#12|Zag Loader|Zag Store|LocalDevVPN|iOS|iPadOS|tvOS|macOS|Python|Xcode|Cargo|Discord|GitHub|Reddit|Sparkle|SN|[A-Za-z]+(?:Error|Exception)\.?|name@example\.com|(?:\{\d+\}[\s·]*)+)$')
PROTECTED = re.compile(r'\{\d+\}|https?://[^\s]+|/Applications/[^\s]+|\b(?:Zag Loader|Zag Store|zLoader|LocalDevVPN|Apple TV|Apple ID|App ID|iPadOS|tvOS|macOS|iOS|iPhone|iPad|PKCS#12|SHA-256|UDID|USB|IPA|PIN|Wi-Fi|Xcode|Cargo|Sparkle|ZAG_[A-Z0-9_]+)\b|⌘[A-Z]|⇧|⌥|\.p12\b')

# Non-display metadata accidentally captured by the original extraction.
TECHNICAL = re.compile(r'^(?:SU(?:FeedURL|PublicEDKey|RequireSignedFeed|VerifyUpdateBeforeExtraction)|Zag(?:LaunchPreview|NativeInstallDevelopment|PrivateDesktopUpdates|PublicUpdates|UpdatesReady)|zLoader\.[A-Za-z0-9_.]+|(?:arrow|checkmark|clock|exclamationmark|hand|info|list|lock|plus|square|xmark)\.[a-z0-9.]+|BadZipFile\.?|(?:\{\d+\}[\s·]*)+)$')


def invariant(key):
    stripped = key.strip().rstrip(':')
    return bool(INVARIANT.fullmatch(stripped) or TECHNICAL.fullmatch(stripped))


def english_default(key, value, source, us):
    return value in (key, source[key], us[key])


def placeholder_counts(text):
    return Counter(re.findall(r'\{[0-9]+\}', text))


def candidate(key, translate):
    # Translate prose, not identifiers or the placeholders consumed by the UI.
    tokens = []
    def mask(m):
        tokens.append(m.group())
        return f' ZXQ{len(tokens)-1}QXZ '
    masked = PROTECTED.sub(mask, key)
    def restore(text):
        for i, token in enumerate(tokens):
            rx = re.compile(r'ZXQ\s*' + str(i) + r'\s*QXZ', re.I)
            if len(rx.findall(text)) != 1:
                return None
            text = rx.sub(lambda _: token, text)
        if re.search(r'ZXQ|QXZ', text, re.I):
            return None
        return text
    def valid(result):
        if not result or not v.safe_text(result, 2048) or '%' in result:
            return False
        if placeholder_counts(key) != placeholder_counts(result):
            return False
        return all(result.count(t) >= key.count(t) for t in set(tokens))
    def edges(original, translated):
        return original[:len(original)-len(original.lstrip())] + translated.strip() + original[len(original.rstrip()):]
    result = restore(translate(masked.strip()).strip())
    if result is not None:
        result = edges(key, re.sub(r'[ \t]{2,}', ' ', result))
        if valid(result) and result != key:
            return result
    # A model may corrupt sentinels. Translate the surrounding spans instead,
    # retaining the original whitespace, protected token order and punctuation.
    def span(part):
        if not re.search(r'[A-Za-z]', part):
            return part
        return edges(part, translate(part.strip()))
    parts = []
    pos = 0
    for match in PROTECTED.finditer(key):
        parts.append(span(key[pos:match.start()]))
        parts.append(match.group())
        pos = match.end()
    parts.append(span(key[pos:]))
    result = ''.join(parts)
    return result if valid(result) and result != key else None


class DirectModel:
    """Argos package tokenizer and CTranslate2, without Stanza/SBD inference.

    Catalogue entries are already bounded, independent text segments. The
    normal Argos 1.9.6 pipeline need not segment them again. Its package
    tokenizer, target prefix and decoding parameters are preserved.
    """
    def __init__(self, pkg):
        import ctranslate2
        self.pkg = pkg
        self.translator = ctranslate2.Translator(
            str(pkg.package_path / 'model'), device='cpu', intra_threads=4)

    def translate(self, text):
        if not text.strip():
            return text
        pieces = self.pkg.tokenizer.encode(text)
        if not pieces or len(pieces) > 512:
            raise ValueError('Unexpected source token count')
        prefix = self.pkg.target_prefix
        result = self.translator.translate_batch(
            [pieces], target_prefix=[[prefix]] if prefix else None,
            replace_unknowns=True, beam_size=4, num_hypotheses=1,
            length_penalty=0.2, max_input_length=512, max_decoding_length=1024)[0]
        tokens = result.hypotheses[0]
        if not tokens or len(tokens) >= 1024:
            raise ValueError('Empty or truncated model output')
        value = self.pkg.tokenizer.decode(tokens)
        if prefix and value.startswith(prefix):
            value = value[len(prefix):]
        return value.strip()


def audit(overrides=None):
    source, us = v.read_catalog('en'), v.read_catalog('en-US')
    report = {}
    for lang in TARGETS:
        data = v.read_catalog(lang)
        pending = [k for k, x in data.items() if english_default(k, x, source, us) and not invariant(k)]
        unchanged = [k for k, x in data.items() if english_default(k, x, source, us) and invariant(k)]
        row = dict(total=len(data), untranslated_bundled=pending, invariant_unchanged=unchanged)
        if overrides is not None:
            path = overrides / (lang + '.json')
            personal = v.read_json(path, 2*1024*1024) if path.exists() else {}
            v.require(isinstance(personal, dict) and all(isinstance(x, str) for x in personal.values()), 'Invalid override file: '+str(path))
            row['untranslated_effective'] = [k for k in data if english_default(k, personal.get(k, data[k]), source, us) and not invariant(k)]
            row['stale_english_overrides'] = [k for k in data if k in personal and english_default(k, personal[k], source, us) and not english_default(k, data[k], source, us) and not invariant(k)]
            if lang == 'bg':
                row['bulgarian_without_cyrillic'] = [k for k in data if not invariant(k) and not re.search(r'[\u0400-\u04ff]', personal.get(k, data[k]))]
        report[lang] = row
        print(f'{lang}: {len(pending)} untranslated bundled / {len(data)} total', end='')
        if 'untranslated_effective' in row:
            print(f"; {len(row['untranslated_effective'])} effective English defaults; {len(row['stale_english_overrides'])} stale overrides", end='')
        print(flush=True)
    return report


def atomic_text(path, text):
    with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=path.parent, prefix='.zag-translation-', delete=False) as f:
        temp = Path(f.name)
        try:
            f.write(text); f.flush(); os.fsync(f.fileno()); os.replace(temp, path)
        finally:
            temp.unlink(missing_ok=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--install-models', action='store_true', help='Download missing direct models from Argos package index')
    ap.add_argument('--report', type=Path, required=True, help='Write actual coverage and unresolved keys')
    ap.add_argument('--audit-only', action='store_true', help='Inspect current coverage without importing a model or modifying translations')
    ap.add_argument('--overrides', type=Path, help='Audit the effective text including personal overrides (read-only)')
    args = ap.parse_args()
    source, us = v.read_catalog('en'), v.read_catalog('en-US')
    args.report.parent.mkdir(parents=True, exist_ok=True)
    if args.audit_only:
        atomic_text(args.report, json.dumps(audit(args.overrides), ensure_ascii=False, indent=2) + '\n')
        return
    from argostranslate import package
    installed = {(p.from_code, p.to_code) for p in package.get_installed_packages()}
    if args.install_models and any(('en', lang) not in installed for lang in TARGETS):
        package.update_package_index()
        available = package.get_available_packages()
        for lang in TARGETS:
            if ('en', lang) not in installed:
                matches = [p for p in available if p.from_code == 'en' and p.to_code == lang]
                if not matches:
                    raise SystemExit(f'No direct English-to-{lang} Argos model found')
                print(f'Installing local translation model: en → {lang}', flush=True)
                package.install_from_path(matches[-1].download())
    packages = {p.to_code: p for p in package.get_installed_packages() if p.from_code == 'en' and p.to_code in TARGETS}
    if not all(lang in packages for lang in TARGETS):
        raise SystemExit('Missing direct models. Rerun explicitly with --install-models.')
    # Smoke-test every model before touching any catalogue. Fail visibly if
    # inference itself is broken instead of reporting thousands of skipped rows.
    for lang in TARGETS:
        model = DirectModel(packages[lang])
        sample = model.translate('Please connect your device and try again.')
        if not sample or sample == 'Please connect your device and try again.' or (lang == 'bg' and not re.search(r'[\u0400-\u04ff]', sample)):
            raise SystemExit(f'{lang}: model smoke test failed: {sample!r}')
        print(f'{lang} model: {sample}', flush=True)
        del model
    progress = {}
    for lang in TARGETS:
        data = v.read_catalog(lang)
        model = DirectModel(packages[lang])
        pending = [k for k, x in data.items() if english_default(k, x, source, us) and not invariant(k)]
        changed, unresolved = 0, []
        print(f'{lang}: {len(pending)} English defaults to translate', flush=True)
        for i, key in enumerate(pending, 1):
            # Model errors now stop the run; only rejected text is unresolved.
            value = candidate(source[key], model.translate)
            if value is not None and placeholder_counts(key) == placeholder_counts(value) and not english_default(key, value, source, us):
                if lang != 'bg' or re.search(r'[\u0400-\u04ff]', value):
                    data[key] = value; changed += 1
                else:
                    unresolved.append(key)
            else:
                unresolved.append(key)
            if i % 50 == 0:
                print(f'{lang}: {i}/{len(pending)} checked; {changed} translated', flush=True)
        path = v.ROOT / (lang + '.lproj') / 'Localizable.strings'
        contents = '/* Zag Loader bundled language pack, schema 1. */\n' + ''.join(json.dumps(k, ensure_ascii=False) + ' = ' + json.dumps(x, ensure_ascii=False) + ';\n' for k, x in data.items())
        v.require(len(contents.encode('utf-8')) <= 512 * 1024, 'Catalogue too large')
        for key, value in data.items():
            v.require(v.safe_text(value, 2048) and '%' not in value and placeholder_counts(key) == placeholder_counts(value), 'Invalid translation: '+key)
        atomic_text(path, contents)
        v.read_catalog(lang)
        progress[lang] = {'generated': changed, 'needs_review': unresolved}
        atomic_text(args.report, json.dumps(progress, ensure_ascii=False, indent=2) + '\n')
        print(f'{lang}: {changed} generated; {len(unresolved)} require review', flush=True)
        del model
    report = audit(args.overrides)
    for lang in TARGETS:
        report[lang].update(progress[lang])
    atomic_text(args.report, json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print('Generation finished. Remaining English defaults are listed in the report; machine translations still require review.', flush=True)

if __name__ == '__main__':
    main()
