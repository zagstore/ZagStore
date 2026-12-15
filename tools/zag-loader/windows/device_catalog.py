"""Build the Windows presentation resource from DesktopDeviceModels.swift."""
import json
from pathlib import Path
import re
import sys


def catalog():
    models = {}
    source = Path(__file__).resolve().parents[1] / "DesktopDeviceModels.swift"
    for line in source.read_text(encoding="utf-8").splitlines():
        if not line.strip().startswith(('add("', 'phone("', 'pad("')):
            continue
        row = re.fullmatch(r' *(add|phone|pad)\("([^"]+)", "([^"]+)", \.(\w+)(?:, ([\d.]+), ([\d.]+))?\)', line)
        if not row:
            raise ValueError(line)
        kind, identifiers, name, face, width, height = row.groups()
        for identifier in identifiers.split():
            if identifier in models:
                raise ValueError(identifier)
            models[identifier] = dict(Name=name, Face=face, Width=float(width or (36 if kind == "pad" else 27)),
                                      Height=float(height or 49))
    if models["iPad11,6"]["Face"] != "tabletHome":
        raise ValueError("Missing iPad artwork")
    return models


if __name__ == "__main__":
    Path(sys.argv[1]).write_text(json.dumps(catalog()), encoding="utf-8")
