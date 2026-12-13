#!/usr/bin/env python3
"""Regenerate bundled JSON templates from the native catalogue; never touch personal exports."""
import argparse
import importlib.util
from pathlib import Path
root = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("manager", root / "scripts/zag-translation-json.py")
manager = importlib.util.module_from_spec(spec)
spec.loader.exec_module(manager)
p = argparse.ArgumentParser(description=__doc__)
p.add_argument("--apply", action="store_true")
a = p.parse_args()
cat = manager.load(root / "Feather/Resources/Localizable.xcstrings")
folder = root / "Feather/Resources/TranslationDefaults"
changes = []
for lang in manager.LANGS:
    path = folder / f"ZagTranslationDefaults-{lang}.json"
    pack = manager.export_pack(cat, lang)
    assert manager.merge(cat, lang, pack)[1] == 0, lang
    if not path.exists() or path.read_text(encoding="utf-8") != manager.encode(pack):
        changes.append((path, pack))
for path, pack in changes:
    print("OUTDATED:", path.name)
    if a.apply:
        folder.mkdir(parents=True, exist_ok=True)
        manager.atomic_write(path, pack)
if changes and not a.apply:
    raise SystemExit("Run again with --apply to regenerate bundled defaults.")
print("PASS: All bundled JSON defaults match the native catalogue")
