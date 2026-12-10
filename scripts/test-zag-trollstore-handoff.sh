#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
swiftc -warnings-as-errors Feather/Utilities/ZagTrollStoreHandoff.swift scripts/ZagTrollStoreHandoffTests.swift -o "$WORK/handoff-tests"
"$WORK/handoff-tests"
# The handoff controller ends handoffs without deleting: UIKit doesn't reliably
# order the menu's dismissal against a send, and the receiving app may read the
# archive after the send ends. Only the purge (after a grace period) deletes.
if sed -n '/^#if canImport(UIKit)/,$p' Feather/Utilities/ZagTrollStoreHandoff.swift | grep -q "removeItem"; then
    echo "FAIL: the handoff controller deletes files" >&2; exit 1
fi
echo "PASS: the handoff controller never deletes files"
