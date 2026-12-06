#!/usr/bin/env bash
# TrollStore handoff model, local archive staging and handoff policy (no device needed).
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/test-zag-trollstore-handoff.sh
bash scripts/test-zag-trollstore-local-archive.sh
WORK="$(mktemp -d "${TMPDIR:-/tmp/}zag-trollstore.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
swiftc -warnings-as-errors Feather/Utilities/ZagTrollStorePreference.swift scripts/ZagTrollStorePreferenceTests.swift -o "$WORK/preference"
"$WORK/preference"
