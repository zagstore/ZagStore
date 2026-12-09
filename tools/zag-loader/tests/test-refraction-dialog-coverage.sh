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
for required in ("RefractionDialogHeader(", "RefractionDialogChrome()", "RefractionFieldChrome(", "RefractionSealButtonStyle()", "RefractionHandCursor(", ".disabled(!valid)", ".keyboardShortcut(.cancelAction)", "^[0-9a-fA-F]{64}$", "guard current == nil", "withCheckedContinuation", "beginSheet(window)", "windowShouldClose", "completion.resume(returning:", "guard let completion else"):
    assert required in dialog, required
assert "NSApp.runModal(for:" not in s and "NSApp.stopModal()" not in s
assert all("await RefractionModal.ask" in line for line in s.splitlines() if "RefractionModal.ask" in line)
cancel = s.split("private struct RefractionCancelLink: View", 1)[1].split("private struct RefractionQuietButtonStyle", 1)[0]
assert "RefractionCursorRegion(active: enabled)" in cancel
assert ".onSubmit { if valid { respond(0, digest.lowercased()) } }" in dialog
assert 'symbol: "checkmark.shield", primary: "Continue", checksum: true' in s
assert '.sheet(item: $localChecksumRequest, onDismiss: finishLocalChecksum)' in s
assert 'guard localChecksumRequest?.id == request.id else { return }' in s
assert 'selectIPA(approved.url, localSHA: approved.digest.lowercased())' in s
assert 'RefractionModal.ask(title: "Verify Local Build"' not in s
print("PASS: Refraction dialog source coverage and checksum guards")
PY
