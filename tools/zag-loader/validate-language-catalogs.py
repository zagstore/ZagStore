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
        require(key not in entries and safe_text(key, 512) and safe_text(value, 2048), "Invalid or duplicate entry")
        require("%" not in key + value, "Format strings require a separate reviewed schema")
        require(placeholders(key) == placeholders(value), "Translation placeholders differ: " + key)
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
    require(all(safe_text(value, 2048) and "%" not in value for value in translations.values()), "Invalid translation value")
    require(all(placeholders(key) == placeholders(value) for key, value in translations.items()), "Translation placeholders differ")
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
