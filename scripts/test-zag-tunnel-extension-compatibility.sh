#!/bin/bash
# Removal of Zag VPN's extension before Apple ID or non-Packet-Tunnel signing.
# macOS only; works on temporary fake bundles.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-tunnel-compat.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
swiftc -module-cache-path "$WORK/cache" \
	"$ROOT/Feather/Utilities/ZagTunnelExtensionCompatibility.swift" \
	"$ROOT/scripts/tunnel-compat/main.swift" -o "$WORK/tests"
"$WORK/tests"
grep -q 'ZagTunnelExtensionCompatibility.removeUnsupported(from: app)' "$ROOT/Feather/Utilities/ZagNativeAccountInstall.swift" \
	&& echo "PASS  Apple ID signing removes it before enumerating components" || { echo "FAIL  Apple ID signing hook"; exit 1; }
grep -q 'ZagTunnelExtensionCompatibility.removeUnsupported(from: staged)' "$ROOT/Feather/Utilities/ZagSelfUpdateCoordinator.swift" \
	&& echo "PASS  certificate self-update removes it when the profile lacks Packet Tunnel" || { echo "FAIL  self-update hook"; exit 1; }
grep -q 'throw UpdateError.wouldRemoveZagVPN' "$ROOT/Feather/Utilities/ZagSelfUpdateCoordinator.swift" \
	&& echo "PASS  a Zag VPN installation never self-updates to a copy without it" || { echo "FAIL  Zag VPN update guard"; exit 1; }
