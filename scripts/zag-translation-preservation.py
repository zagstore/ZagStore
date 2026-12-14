#!/usr/bin/env python3
"""Enrich translations without touching approved ones.

  add FILE [--apply]   Adds new catalogue keys and missing translations from a
                       JSON file {"keys": [english...], "translations": {lang: {key: value}}}.
                       Refuses to change or remove any existing translation.
  verify --base REF [--authority LANG=PACK.json ...]
                       Asserts that every translation present at git REF is
                       still present and byte-identical, in the catalogue and
                       in every bundled JSON default, and reports coverage.
                       With an authority pack (the user's approved official
                       wording), every non-null value in it must appear in
                       the catalogue verbatim; only those values may differ
                       from REF for that language.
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


def verify(ref, authorities=()):
    before = json.loads(at(ref, CATALOGUE))
    after = manager.load(root / CATALOGUE)
    old, new = translations(before), translations(after)
    added = [k for k in new if k not in old]
    approved = {}
    for spec in authorities:
        language, _, path = spec.partition("=")
        manager.require(language in manager.LANGS and path, f"Invalid authority {spec!r}")
        pack = json.loads(Path(path).read_text(encoding="utf-8"))
        for key, value in pack.items():
            if value is not None and not key.startswith("_"):
                approved[(key, language)] = value
    authority_failures = [f"NOT VERBATIM {l}: {k!r}" for (k, l), v in approved.items() if new.get((k, l)) != v]
    # An approved value replacing an older bundled one is the intended change.
    old = {k: v for k, v in old.items() if k not in approved}
    removed = [k for k in old if k not in new]
    changed = [k for k in old if k in new and new[k] != old[k]]
    failures = []
    for key, language in removed[:20]:
        failures.append(f"REMOVED {language}: {key!r}")
    for key, language in changed[:20]:
        failures.append(f"CHANGED {language}: {key!r}")
    failures += authority_failures[:40]
    for language in manager.LANGS:
        text = at(ref, DEFAULTS.format(language))
        current = root / DEFAULTS.format(language)
        if text is None or not current.exists():
            continue
        base, now = json.loads(text), json.loads(current.read_text(encoding="utf-8"))
        for key, value in base.items():
            if value is None or (key, language) in approved:
                continue
            if key not in now:
                failures.append(f"REMOVED default {language}: {key!r}")
            elif now[key] != value:
                failures.append(f"CHANGED default {language}: {key!r}")
    if approved:
        print(f"Authority values present verbatim: {len(approved) - len(authority_failures)} of {len(approved)}")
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
    v.add_argument("--authority", action="append", default=[], metavar="LANG=PACK")
    args = parser.parse_args()
    if args.action == "add":
        add(args.file, args.apply)
    else:
        verify(args.base, args.authority)


if __name__ == "__main__":
    main()
