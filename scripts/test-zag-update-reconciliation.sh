#!/bin/bash
# Update reconciliation: one Installed record per installation, one update per
# installation, and every update entry point installs through the same
# transaction manager (the avatar popup Update left a signed, uninstalled copy
# that the Apps page listed as a second installed app).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-update-reconciliation.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
swiftc -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$WORK/module-cache}" -parse-as-library \
	"$ROOT/Feather/Utilities/ZagInstalledRecordReconciliation.swift" "$ROOT/Feather/Utilities/ZagUpdateOperationGuard.swift" \
	"$ROOT/scripts/ZagUpdateReconciliationTests.swift" -o "$WORK/tests"
"$WORK/tests"
python3 - "$ROOT" <<'PY'
from pathlib import Path
import re, sys
root = Path(sys.argv[1])
lib = (root / 'Feather/Views/Library/LibraryView.swift').read_text()
manager = lib.split('final class ZagUpdateTransactionManager', 1)[1]
prepare = manager.split('func prepare(', 1)[1].split('\n\tfunc ', 1)[0]
# An update always installs: no sign-only outcome whatever Install After Signing says.
assert 'savedOnly' not in lib, 'sign-only update path remains'
# Signing never installs by itself (options.installAfterSigning = false); the
# manager installs the signed record through installPreparedUpdate.
assert 'post_installAppAfterSigned' not in manager
assert [l.strip() for l in manager.splitlines() if 'installAfterSigning' in l] == ['options.installAfterSigning = false']
assert 'nativePendingUpdates[saved.uuid] = update.id' in prepare
assert 'pendingBySignedUUID[signedUUID] = PendingUpdate(' in prepare and 'recordPendingInstallation(update, signedUUID: signedUUID)' in prepare
# One update per installation, checked before any download or signing.
g = prepare.index('ZagUpdateOperationGuard.conflictingUpdateID')
assert g < prepare.index('updateBundleIDs[update.id] = update.installedBundleID') < prepare.index('Task')
# A failure keeps the staged record out of the installed list and is reported.
fail = manager.split('func failInstallation(', 1)[1].split('\n\t}\n', 1)[0]
assert 'deleteApp' not in fail and '.failed(' in fail
# The Apps page lists one Installed row per installation; demoted records stay as signed copies.
assert 'ZagInstalledRecordReconciliation.installedUUIDs(' in lib and 'demotedUUIDs.contains(uuid)' in lib
recon = (root / 'Feather/Utilities/ZagInstalledRecordReconciliation.swift').read_text()
for word in ('deleteApp', 'uninstall(', 'revoke', 'Storage.shared'):
    assert word not in recon.split('enum ', 1)[1], word
# Every update entry point reaches the same prepare/install pair.
entry = {
    'Feather/Views/Library/LibraryView.swift': ['transactionManager.prepare', 'installPreparedUpdate'],      # avatar popup row
    'Feather/Views/Library/LibraryCellView.swift': ['.prepare(', 'installPreparedUpdate'],                   # Apps page row, context menu
    'Feather/Views/Sources/Apps/DownloadButtonView.swift': ['manager.prepare(update)', 'installPreparedUpdate'],
    'Feather/Utilities/ZagBatchCoordinator.swift': ['manager.prepareAsync(update', 'installPreparedUpdate(signedUUID: signedUUID, verifyDevice: true)'],  # Update All, quick actions, Shortcuts
}
for path, needles in entry.items():
    text = (root / path).read_text()
    for n in needles: assert n in text, (path, n)
assert 'ZagBatchCoordinator.shared.start(operation, origin: .quickAction)' in (root / 'Feather/Utilities/ZagBatchActions.swift').read_text()
print('PASS: update entry points share one transaction path')
PY
