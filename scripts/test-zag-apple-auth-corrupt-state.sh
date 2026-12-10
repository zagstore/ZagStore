#!/bin/bash
# Offline: a malformed stored ADI state fails at aauth_client_create with no
# request, the only case in which ZagAppleAuthMachine replaces an identity.
# Needs a macOS build of the same apple-auth: pass its directory, or the
# newest one in Zag Loader's cache is used. Nothing contacts Apple.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
lib="${1:-$(ls -t "$HOME"/Library/Caches/app.zagstore.desktop-installer/*/libZagAppleAuth.a 2>/dev/null | head -1 | xargs dirname)}"
[[ -f "$lib/libZagAppleAuth.a" ]] || { echo "FAIL: no apple-auth macOS build"; exit 1; }
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-apple-auth-corrupt.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
cc -I "$lib/include" "$ROOT/scripts/ZagAppleAuthCorruptStateTest.c" "$lib/libZagAppleAuth.a" -lc++ -framework CoreFoundation -framework Security -o "$WORK/corrupt"
"$WORK/corrupt"
