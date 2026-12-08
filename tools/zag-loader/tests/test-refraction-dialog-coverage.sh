#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT/ZagLoaderApp.swift" <<'PY'
from pathlib import Path
import sys
s = Path(sys.argv[1]).read_text()
for forbidden in ("NSAlert(", ".alert(", ".confirmationDialog(", "orderFrontStandardAboutPanel"):
    assert forbidden not in s, forbidden
dialog = s.split("// BEGIN REFRACTION STANDARD DIALOGS", 1)[1].split("// END REFRACTION STANDARD DIALOGS", 1)[0]
for required in ("RefractionDialogHeader(", "RefractionDialogChrome()", "RefractionFieldChrome(", "RefractionSealButtonStyle()", "RefractionHandCursor(", ".disabled(!valid)", ".keyboardShortcut(.cancelAction)", "^[0-9a-fA-F]{64}$", "guard !presenting"):
    assert required in dialog, required
assert 'symbol: "checkmark.shield", primary: "Continue", checksum: true' in s
assert 'selectIPA(url, localSHA: digest.lowercased())' in s
print("PASS: Refraction dialog source coverage and checksum guards")
PY
