#!/usr/bin/env python3
"""Build 16: adds the English source strings of the configuration-aware updater and the
Standard-edition Containers message to
Feather/Resources/Localizable.xcstrings as manual entries (no translations;
Bulgarian stays with the official translator). Quote-aware literal scan of
ZagRuntimeTextBridge.text("…") and ZagAppLanguage.localized("…") calls.
Usage: add_build16_strings.py <repo root> [--apply]"""
import json, re, sys
from pathlib import Path

root = Path(sys.argv[1]); apply = "--apply" in sys.argv
zag = root / "ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag"
files = [root / "Feather/Utilities/ZagSelfUpdateCoordinator.swift", root / "Feather/Utilities/ZagContainers/ZagContainerHandoff.swift"]
call = re.compile(r'(?:ZagRuntimeTextBridge\.text|ZagAppLanguage\.localized)\(\s*"((?:[^"\\]|\\.)*)"')
found = []
for f in files:
    for m in call.finditer(f.read_text()):
        text = m.group(1).encode().decode("unicode_escape").encode("latin-1").decode("utf-8")
        if "\\(" in m.group(1): continue        # interpolated: not a key
        if text not in found: found.append(text)
# Chosen by a condition (not a literal call), so listed here.
for text in ("This installation doesn't include Containers. Ordinary app signing remains available.",):
    if text not in found: found.append(text)
path = root / "Feather/Resources/Localizable.xcstrings"
data = json.loads(path.read_text())
missing = [t for t in found if t not in data["strings"]]
for t in missing: print("+", t)
print(f"{len(missing)} new of {len(found)} strings")
if apply and missing:
    # Text insertion: the catalogue mixes orderings and hand edits, so it is
    # never re-serialised; existing entries stay byte for byte.
    raw = path.read_text()
    marker = '"strings" : {\n'
    assert raw.count(marker) == 1
    block = "".join(f'    {json.dumps(t, ensure_ascii=False)} : {{\n      "extractionState" : "manual"\n    }},\n' for t in missing)
    raw = raw.replace(marker, marker + block)
    json.loads(raw)
    path.write_text(raw)
