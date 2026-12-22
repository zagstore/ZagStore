#!/bin/bash
# Stage the real VPN manifest next to a disposable copy of the unsigned lab.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
app="$tmp/Lab.app"
ditto "${1:?compiled lab .app}" "$app"
tunnel="$app/PlugIns/ZagTunnel.appex"
mkdir -p "$tunnel"
cp ../../ZagTunnel/Info.plist "$tunnel/"
parent=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
plutil -replace CFBundleIdentifier -string "$parent.Tunnel" "$tunnel/Info.plist"
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
typealias Compatibility = ZagTunnelExtensionCompatibility
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let runner = root.appendingPathComponent("Extensions/Runner.appex/Runner")
let image = try Data(contentsOf: runner)
precondition(Compatibility.zagTunnel(in: root) != nil)
precondition(Compatibility.grantsPacketTunnel([Compatibility.entitlementKey: ["packet-tunnel-provider"]]))
let removed = try Compatibility.removeUnsupported(from: root)
let after = try Data(contentsOf: runner)
precondition(removed && Compatibility.zagTunnel(in: root) == nil && image == after)
print("PASS VPN manifest recognized, free signing removes only tunnel, Runner intact")
SWIFT
swiftc -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$tmp/cache}" ../../Feather/Utilities/ZagTunnelExtensionCompatibility.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check" "$app"
diff -qr "$1/Extensions" "$app/Extensions"
