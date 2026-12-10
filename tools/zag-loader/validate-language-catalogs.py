"""Validate reviewed static language packs and community JSON submissions."""
import argparse
import json
import os
import tempfile
import re
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parent / "Localizations"
BASE_LANGUAGES = ('en', 'en-US', 'de', 'fr', 'es', 'bg', 'it')
ALLOWED_LANGUAGES = ('en', 'en-US', 'de', 'fr', 'es', 'bg', 'it', 'pt-PT', 'pt-BR', 'nl', 'pl', 'uk', 'ru', 'ro', 'el', 'cs', 'sk', 'hu', 'sv', 'da', 'nb', 'fi', 'lv', 'lt', 'zh-Hans', 'zh-Hant', 'ja', 'ko', 'vi', 'th', 'id', 'ms', 'tl', 'hi', 'bn', 'ur', 'ar', 'he', 'fa', 'tr')
_manifest_ids = tuple(e["id"] for e in json.loads((ROOT / "manifest.json").read_text())["languages"])
if _manifest_ids[:len(BASE_LANGUAGES)] != BASE_LANGUAGES or len(set(_manifest_ids)) != len(_manifest_ids) or not set(_manifest_ids) <= set(ALLOWED_LANGUAGES):
    raise ValueError("Invalid launch language manifest")
LANGUAGES = _manifest_ids
ENTRY = re.compile(r'("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*");')

def require(ok, message):
    if not ok:
        raise ValueError(message)

def unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "Duplicate JSON key")
        result[key] = value
    return result

def read_json(path, limit):
    require(path.is_file() and not path.is_symlink(), "Expected regular JSON file")
    with path.open("rb") as source:
        data = source.read(limit + 1)
    require(len(data) <= limit, "JSON file exceeds size limit")
    return json.loads(data.decode("utf-8"), object_pairs_hook=unique_pairs)

def safe_text(value, limit):
    return (isinstance(value, str) and 0 < len(value) <= limit and bool(value.strip())
            and not any(unicodedata.category(c) in ("Cc", "Cf", "Cs") for c in value))

# Language-aware Unicode policy. Mirrors DesktopUnicodePolicy in
# DesktopLocalization.swift exactly; keep both in step.
ARABIC_JOINER_LANGUAGES = {"fa", "prs", "ur", "ps", "ckb", "ug", "sd", "ks", "bal", "glk", "mzn", "lrc", "sdh"}
INDIC_JOINER_LANGUAGES = {"hi", "mr", "ne", "sa", "bn", "as", "pa", "gu", "or", "ta", "te", "kn", "ml", "si", "mai", "bho", "kok", "doi"}
INDIC_SCRIPTS = {"Deva", "Beng", "Guru", "Gujr", "Orya", "Taml", "Telu", "Knda", "Mlym", "Sinh"}
ARABIC_RANGES = ((0x0600, 0x06FF), (0x0750, 0x077F), (0x0870, 0x089F), (0x08A0, 0x08FF), (0xFB50, 0xFDFF), (0xFE70, 0xFEFF))
INDIC_RANGES = ((0x0900, 0x0DFF),)
ALLOWED_SPACES = {0x20, 0xA0, 0x2009, 0x202F, 0x3000}
IGNORABLE = ((0x00AD, 0x00AD), (0x034F, 0x034F), (0x061C, 0x061C), (0x115F, 0x1160), (0x17B4, 0x17B5), (0x180B, 0x180F),
             (0x200B, 0x200F), (0x202A, 0x202E), (0x2060, 0x206F), (0x3164, 0x3164), (0xFE00, 0xFE0F), (0xFEFF, 0xFEFF),
             (0xFFA0, 0xFFA0), (0xFFF0, 0xFFF8), (0x1BCA0, 0x1BCA3), (0x1D173, 0x1D17A), (0xE0000, 0xE0FFF))
MAXIMUM_JOINERS = 64
MAXIMUM_COMBINING_RUN = 4
TECHNICAL_REFERENCE = re.compile(r"(?i)\b[a-z][a-z0-9+.-]*://[^\s]+|[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+|\bwww\.[^\s]+")

def _in(ranges, code):
    return any(low <= code <= high for low, high in ranges)

def joiners(language):
    """Return (zwnj allowed, zwj allowed, neighbour ranges) for a language tag."""
    if not isinstance(language, str) or not language:
        return False, False, ()
    parts = language.split("-")
    primary = parts[0].lower()
    script = next((p[:1].upper() + p[1:].lower() for p in parts[1:2] if len(p) == 4 and p.isalpha()), None)
    if script:
        if script in ("Arab", "Aran"):
            return (False, False, ()) if primary == "ar" else (True, False, ARABIC_RANGES)
        if script in INDIC_SCRIPTS:
            return True, True, INDIC_RANGES
        return False, False, ()
    if primary in ARABIC_JOINER_LANGUAGES:
        return True, False, ARABIC_RANGES
    if primary in INDIC_JOINER_LANGUAGES:
        return True, True, INDIC_RANGES
    return False, False, ()

def _letter_or_mark(char, ranges):
    return _in(ranges, ord(char)) and unicodedata.category(char)[0] in "LM"

def safe_translation_text(value, language, limit=2048):
    """Reject invisible, bidirectional, control and unassigned characters except
    orthographic joiners between two letters of the language's own script."""
    if not isinstance(value, str) or not 0 < len(value) <= limit or len(value.encode("utf-8")) > limit * 4:
        return False
    if all(unicodedata.category(c) == "Zs" for c in value):
        return False
    zwnj, zwj, ranges = joiners(language)
    count = combining = 0
    for index, char in enumerate(value):
        code = ord(char)
        if code in (0x200C, 0x200D):
            allowed = zwnj if code == 0x200C else zwj
            if not (allowed and 0 < index < len(value) - 1 and _letter_or_mark(value[index - 1], ranges)
                    and _letter_or_mark(value[index + 1], ranges)):
                return False
            count += 1
            if count > MAXIMUM_JOINERS:
                return False
            combining = 0
            continue
        category = unicodedata.category(char)
        if category in ("Cc", "Cf", "Cs", "Co", "Cn", "Zl", "Zp"):
            return False
        if category == "Zs" and code not in ALLOWED_SPACES:
            return False
        if (code & 0xFFFE) == 0xFFFE or 0xFDD0 <= code <= 0xFDEF or _in(IGNORABLE, code):
            return False
        if category in ("Mn", "Me"):
            combining += 1
            if combining > MAXIMUM_COMBINING_RUN:
                return False
        else:
            combining = 0
    return True

def placeholder_list(text):
    return sorted(re.findall(r"\{[0-9]+\}", text))

def valid_translation(value, key, language, limit=2048):
    return (safe_translation_text(value, language, limit) and "%" not in value
            and placeholder_list(value) == placeholder_list(key)
            and all(reference in key for reference in TECHNICAL_REFERENCE.findall(value)))

def placeholders(text):
    return set(re.findall(r"\{[0-9]+\}", text))

def contributors(names):
    require(isinstance(names, list) and len(names) <= 64, "Invalid contributor list")
    require(all(safe_text(name, 120) for name in names), "Invalid contributor name")
    require(len(set(names)) == len(names), "Duplicate contributor names")

def read_catalog(language):
    require(language in LANGUAGES, "Unsupported language")
    path = ROOT / (language + ".lproj") / "Localizable.strings"
    require(not path.is_symlink() and not path.parent.is_symlink(), "Symlink catalog")
    require(path.stat().st_size <= 512 * 1024, "Catalog exceeds size limit")
    entries = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line or line == "/* Zag Loader bundled language pack, schema 1. */":
            continue
        match = ENTRY.fullmatch(line)
        require(match is not None, "Invalid strings entry")
        key, value = map(json.loads, match.groups())
        require(key not in entries and safe_text(key, 512), "Invalid or duplicate entry")
        require("%" not in key, "Format strings require a separate reviewed schema")
        require(valid_translation(value, key, language), "Unsafe or inconsistent translation: " + key)
        entries[key] = value
    return entries

def validate_manifest(manifest):
    require(isinstance(manifest, dict) and set(manifest) == {"schemaVersion", "catalogVersion", "languages"}, "Invalid manifest fields")
    require(type(manifest["schemaVersion"]) is int and manifest["schemaVersion"] == 1 and type(manifest["catalogVersion"]) is int and manifest["catalogVersion"] == 1, "Unsupported manifest version")
    entries = manifest["languages"]
    require(isinstance(entries, list) and len(entries) == len(LANGUAGES), "Invalid language list")
    for expected, entry in zip(LANGUAGES, entries):
        require(isinstance(entry, dict) and set(entry) == {"id", "contributors"} and entry["id"] == expected, "Invalid language entry")
        contributors(entry["contributors"])

def validate_submission(pack, english):
    require(isinstance(pack, dict) and set(pack) == {"schemaVersion", "catalogVersion", "language", "contributors", "translations"}, "Invalid pack fields")
    require(type(pack["schemaVersion"]) is int and pack["schemaVersion"] == 1 and type(pack["catalogVersion"]) is int and pack["catalogVersion"] == 1, "Unsupported pack version")
    require(pack["language"] in LANGUAGES[1:], "Unsupported submission language")
    contributors(pack["contributors"])
    translations = pack["translations"]
    require(isinstance(translations, dict) and translations.keys() == english.keys(), "Translation keys must match English template")
    require(all(valid_translation(value, key, pack["language"]) for key, value in translations.items()), "Invalid translation value")
    return translations

def merge_overrides(directory, refresh_untranslated=False):
    """Add new defaults, preserving all existing string values. Reject invalid files."""
    require(not directory.is_symlink(), "Translation directory must not be a symlink")
    directory.mkdir(parents=True, exist_ok=True)
    pending = []
    english = read_catalog("en") if refresh_untranslated else {}
    american = read_catalog("en-US") if refresh_untranslated else {}
    # Validate all existing files before writing anything.
    for language in LANGUAGES:
        defaults = read_catalog(language)
        path = directory / (language + ".json")
        require(not path.is_symlink(), "Translation file must not be a symlink")
        existing = read_json(path, 2 * 1024 * 1024) if path.exists() else {}
        require(isinstance(existing, dict) and all(isinstance(value, str) for value in existing.values()), "Expected JSON object of strings")
        for key, value in existing.items():
            if key in defaults:
                require(placeholders(key) == placeholders(value), "Existing translation placeholders differ: " + key)
        merged = dict(defaults)
        merged.update(existing)
        if refresh_untranslated:
            for key, value in existing.items():
                # Replace only exact source-language defaults; preserve customised values.
                if key not in defaults:
                    continue
                source_defaults = {key}
                if language not in ("en", "en-US"):
                    source_defaults.update((english[key], american[key]))
                if value in source_defaults and defaults[key] != value:
                    merged[key] = defaults[key]
        if merged != existing:
            payload = json.dumps(merged, ensure_ascii=False, indent=2) + "\n"
            require(len(payload.encode("utf-8")) <= 2 * 1024 * 1024, "Merged JSON exceeds size limit")
            pending.append((path, payload, len(merged) - len(existing), sum(1 for key, value in existing.items() if merged[key] != value)))
    for path, payload, count, updated in pending:
        # Atomic replacement prevents an interrupted write from corrupting a JSON file.
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=directory, prefix=".translation-", delete=False) as output:
            temporary = Path(output.name)
            try:
                output.write(payload)
                output.flush()
                os.fsync(output.fileno())
                os.replace(temporary, path)
            finally:
                temporary.unlink(missing_ok=True)
        print(f"{path.name}: added {count} keys; refreshed {updated} unchanged defaults; other values preserved")
    print("PASS: editable translation defaults merged")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--template", choices=LANGUAGES[1:], help="Print a community JSON template to stdout")
    group.add_argument("--submission", type=Path, help="Validate a community JSON pack without installing it")
    group.add_argument("--export-overrides", type=Path, help="Export editable JSON defaults without overwriting existing files")
    group.add_argument("--merge-overrides", type=Path, help="Add new keys to editable JSON files without replacing existing values")
    group.add_argument("--refresh-untranslated-overrides", type=Path, help="Refresh unchanged English defaults while preserving other personal wording")
    args = parser.parse_args()
    english = read_catalog("en")
    validate_manifest(read_json(ROOT / "manifest.json", 32768))
    for language in LANGUAGES:
        require(read_catalog(language).keys() == english.keys(), "Catalog key mismatch: " + language)
    if args.refresh_untranslated_overrides:
        merge_overrides(args.refresh_untranslated_overrides, refresh_untranslated=True)
    elif args.merge_overrides:
        merge_overrides(args.merge_overrides)
    elif args.export_overrides:
        args.export_overrides.mkdir(parents=True, exist_ok=True)
        for language in LANGUAGES:
            path = args.export_overrides / (language + ".json")
            try:
                with path.open("x", encoding="utf-8") as target:
                    target.write(json.dumps(read_catalog(language), ensure_ascii=False, indent=2) + "\n")
            except FileExistsError:
                print(f"Preserved existing {path.name}")
        print("PASS: editable translation defaults exported")
    elif args.template:
        print(json.dumps({"schemaVersion": 1, "catalogVersion": 1, "language": args.template,
                          "contributors": [], "translations": read_catalog(args.template)}, ensure_ascii=False, indent=2))
    elif args.submission:
        validate_submission(read_json(args.submission, 512 * 1024), english)
        print("PASS: community submission; no files installed")
    else:
        print(f"PASS: {len(english)} keys in each of {len(LANGUAGES)} bundled catalogs")

if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, TypeError) as error:
        raise SystemExit(f"Invalid language catalog or submission: {error}") from None
