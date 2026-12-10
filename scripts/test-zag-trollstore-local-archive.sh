#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
swiftc -warnings-as-errors Feather/Utilities/ZagTrollStoreHandoff.swift Feather/Utilities/ZagTrollStoreLocalArchive.swift scripts/ZagTrollStoreLocalArchiveTests.swift -o "$WORK/test"
"$WORK/test"
