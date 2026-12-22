#!/usr/bin/env python3
"""Build 16: English source strings for Containers Picture in Picture, added
to Localizable.xcstrings as manual entries (no translations; Bulgarian stays
with the official translator). Same text-insertion method as add_build16_strings.py.
Usage: add_pip_strings.py <repo root> [--apply]"""
import json, sys
from pathlib import Path

STRINGS = [
    "Picture in Picture",
    "Stop Picture in Picture",
    "{0} is in Picture in Picture now. Starting it here replaces it.",
    "Keeps this app visible over other apps after you leave Zag Store. Picture in Picture only shows the app; to use it, return to Zag Store.",
    "Picture in Picture When Leaving",
    "The front window continues in Picture in Picture when you leave Zag Store. It only shows the app; return to Zag Store to use it.",
]
root = Path(sys.argv[1]); apply = "--apply" in sys.argv
path = root / "Feather/Resources/Localizable.xcstrings"
data = json.loads(path.read_text())
missing = [t for t in STRINGS if t not in data["strings"]]
for t in missing: print("+", t)
print(f"{len(missing)} new of {len(STRINGS)} strings")
if apply and missing:
    raw = path.read_text(); marker = '"strings" : {\n'
    assert raw.count(marker) == 1
    block = "".join(f'    {json.dumps(t, ensure_ascii=False)} : {{\n      "extractionState" : "manual"\n    }},\n' for t in missing)
    raw = raw.replace(marker, marker + block); json.loads(raw); path.write_text(raw)
