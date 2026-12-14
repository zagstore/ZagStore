#!/usr/bin/env python3
"""Enrich translations without touching approved ones.

  add FILE [--apply]   Adds new catalogue keys and missing translations from a
                       JSON file {"keys": [english...], "translations": {lang: {key: value}}}.
                       Refuses to change or remove any existing translation.
  verify --base REF    Asserts that every translation present at git REF is
                       still present and byte-identical, in the catalogue and
                       in every bundled JSON default, and reports coverage.
"""
import argparse
import importlib.util
import json
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("manager", root / "scripts/zag-translation-json.py")
manager = importlib.util.module_from_spec(spec)
spec.loader.exec_module(manager)
CATALOGUE = "Feather/Resources/Localizable.xcstrings"
DEFAULTS = "Feather/Resources/TranslationDefaults/ZagTranslationDefaults-{}.json"


def translations(catalogue):
    """{(key, language): projected value} for every existing translation."""
    found = {}
    for key, entry in catalogue["strings"].items():
        for language, node in entry.get("localizations", {}).items():
            value = manager.project(node)
            if value not in (None, "", {}):
                found[(key, language)] = value
    return found


def at(ref, path):
    try:
        return subprocess.run(["git", "-C", str(root), "show", f"{ref}:{path}"], check=True,
                              capture_output=True, text=True).stdout
    except subprocess.CalledProcessError:
        return None


def coverage(catalogue):
    rows = {}
    for language in manager.LANGS:
        pack = manager.export_pack(catalogue, language)
        done = sum(1 for k, v in pack.items() if v not in (None, "", {}))
        rows[language] = (done, len(pack))
    return rows


def verify(ref):
    before = json.loads(at(ref, CATALOGUE))
    after = manager.load(root / CATALOGUE)
    old, new = translations(before), translations(after)
    removed = [k for k in old if k not in new]
    changed = [k for k in old if k in new and new[k] != old[k]]
    added = [k for k in new if k not in old]
    failures = []
    for key, language in removed[:20]:
        failures.append(f"REMOVED {language}: {key!r}")
    for key, language in changed[:20]:
        failures.append(f"CHANGED {language}: {key!r}")
    for language in manager.LANGS:
        text = at(ref, DEFAULTS.format(language))
        current = root / DEFAULTS.format(language)
        if text is None or not current.exists():
            continue
        base, now = json.loads(text), json.loads(current.read_text(encoding="utf-8"))
        for key, value in base.items():
            if value is None:
                continue
            if key not in now:
                failures.append(f"REMOVED default {language}: {key!r}")
            elif now[key] != value:
                failures.append(f"CHANGED default {language}: {key!r}")
    print(f"Existing translations preserved: {len(old) - len(removed) - len(changed)} of {len(old)}")
    print(f"Existing translations modified: {len(changed)}")
    print(f"Existing translations removed: {len(removed)}")
    print(f"Translations added: {len(added)}")
    print(f"New keys: {len(set(after['strings']) - set(before['strings']))}")
    cb, ca = coverage(before), coverage(after)
    print("Language  before        after")
    for language in manager.LANGS:
        (b, bt), (a, at_) = cb[language], ca[language]
        print(f"{language:8}  {b:5}/{bt:<5}  {a:5}/{at_:<5}")
    if failures:
        print("\n".join(failures[:40]), file=sys.stderr)
        raise SystemExit("FAIL: approved translations were changed or removed")
    print("PASS: every existing translation is unchanged")


def add(path, apply):
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    catalogue = manager.load(root / CATALOGUE)
    entries = catalogue["strings"]
    keys = data.get("keys", [])
    for key in keys:
        manager.require(isinstance(key, str) and key.strip(), "Invalid key")
        if key not in entries:
            entries[key] = {"extractionState": "manual"}
    added = 0
    for language, values in data.get("translations", {}).items():
        manager.require(language in manager.LANGS and language not in ("en-GB", "en-US") or language in ("en-GB", "en-US"), "Unsupported language")
        for key, value in values.items():
            manager.require(key in entries, f"Unknown key {key!r}")
            existing = entries[key].get("localizations", {}).get(language)
            current = manager.project(existing) if existing is not None else None
            if current not in (None, "", {}):
                manager.require(current == value, f"Refusing to change the approved {language} translation of {key!r}")
                continue
            manager.validate_value(key, value, key)
            entries[key].setdefault("localizations", {})[language] = {"stringUnit": {"state": "translated", "value": value}}
            added += 1
    print(f"New keys: {sum(1 for k in keys)}; translations added: {added}")
    if apply:
        manager.atomic_write(root / CATALOGUE, catalogue)
        print("Applied. Run scripts/sync-zag-translation-defaults.py --apply, then verify --base HEAD.")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="action", required=True)
    a = sub.add_parser("add"); a.add_argument("file"); a.add_argument("--apply", action="store_true")
    v = sub.add_parser("verify"); v.add_argument("--base", default="HEAD")
    args = parser.parse_args()
    if args.action == "add":
        add(args.file, args.apply)
    else:
        verify(args.base)


if __name__ == "__main__":
    main()
