#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
TMP=$(mktemp -d);trap 'rm -rf "$TMP"' EXIT
python3 - "$TMP/Continuity.swift" <<'PYTEST'
from pathlib import Path
import sys
s=Path('Feather/Utilities/ZagSelfUpdateCoordinator.swift').read_text()
a=s.index('// MARK: - Self-update structural profile continuity')
b=s.index('/// Self-update preparation and launch reconciliation.',a)
Path(sys.argv[1]).write_text('import Foundation\n'+s[a:b])
PYTEST
swiftc "$TMP/Continuity.swift" scripts/ZagSelfUpdateProfileContinuityTests.swift -o "$TMP/tests"
"$TMP/tests"
