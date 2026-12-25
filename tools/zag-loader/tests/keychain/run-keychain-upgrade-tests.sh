#!/bin/bash
# Upgrade regression tests for the macOS Keychain helper (test_keychain_upgrade.py).
#   run-keychain-upgrade-tests.sh HELPER-1.2.1 HELPER-1.2.2 NEW-HELPER
# The helpers are the shipped zag-desktop-signer binaries of 1.2.1 and 1.2.2
# (x86_64 runs on Intel; on Apple Silicon use the arm64 1.2.2 helper) and the
# newly built one. Everything happens in a new temporary directory; the user's
# login keychain and saved sessions are never opened.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
[[ $# -eq 3 ]] || { echo "usage: $0 HELPER-1.2.1 HELPER-1.2.2 NEW-HELPER" >&2; exit 2; }
work="$(mktemp -d "${TMPDIR:-/tmp}/zag-keychain-tests.XXXXXX")"
trap 'for k in "$work"/*.keychain-db; do [[ -e "$k" ]] && security delete-keychain "$k"; done; rm -rf "$work"' EXIT
mkdir "$work/helpers"
cp "$1" "$work/helpers/signer-1.2.1"; cp "$2" "$work/helpers/signer-1.2.2"; cp "$3" "$work/helpers/signer-new"
clang -dynamiclib -Wno-deprecated-declarations -framework Security -framework CoreFoundation \
    "$here/isolate.c" -o "$work/isolate.dylib"
before="$(security list-keychains -d user)"
ZAG_KEYCHAIN_TEST_ROOT="$work" ZAG_KEYCHAIN_TEST_SHIM="$work/isolate.dylib" ZAG_KEYCHAIN_TEST_HELPERS="$work/helpers" \
    PYTHONDONTWRITEBYTECODE=1 python3 -B "$here/test_keychain_upgrade.py" -v
[[ "$(security list-keychains -d user)" == "$before" ]] || { echo "FAIL: keychain search list changed" >&2; exit 1; }
echo "PASS: Keychain upgrade regression tests (1.2.1 and 1.2.2 helpers, disposable keychains only)"
