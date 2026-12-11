#!/bin/bash
# Host tests for Zag VPN's shared configuration and packet reflection.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc "$ROOT/Feather/Utilities/ZagVPNConfiguration.swift" \
	"$ROOT/research/transport-probe/tunnel/LocalPacketReflection.swift" \
	"$ROOT/ZagTunnel/tests/main.swift" -o "$tmp/zag-vpn-tests"
"$tmp/zag-vpn-tests"
swiftc "$ROOT/Feather/Utilities/ZagVPNOwnership.swift" "$ROOT/ZagTunnel/tests/ownership/main.swift" -o "$tmp/zag-vpn-ownership"
"$tmp/zag-vpn-ownership"
swiftc "$ROOT/Feather/Utilities/ZagVPNConfiguration.swift" "$ROOT/Feather/Utilities/ZagVPNOwnership.swift" \
	"$ROOT/Feather/Utilities/ZagDeviceOperationFlow.swift" "$ROOT/ZagTunnel/tests/flow/main.swift" -o "$tmp/zag-flow"
"$tmp/zag-flow"
