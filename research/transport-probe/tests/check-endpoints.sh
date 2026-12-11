#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc app/ProbeEndpoints.swift tests/main.swift -o "$tmp/swift-endpoints"
"$tmp/swift-endpoints"
python3 - "../../RPPairingCore/rust-core/src/lib.rs" "$tmp/endpoints.rs" <<'PY'
import pathlib, sys
s = pathlib.Path(sys.argv[1]).read_text()
start = s.index("fn remote_pairing_endpoint(")
end = s.index("async fn with_zag_device_session<", start)
test_start = s.index("#[cfg(test)]\nmod remote_pairing_endpoint_tests")
pathlib.Path(sys.argv[2]).write_text("use std::net::{IpAddr, SocketAddr};\n" + s[start:end] + "\n" + s[test_start:] + "\n")
PY
rustc --edition=2021 --test "$tmp/endpoints.rs" -o "$tmp/rust-endpoints"
"$tmp/rust-endpoints"

# Confirm the deterministic host identity and that the old file is not reused.
python3 - <<'PY'
import pathlib, plistlib, re, uuid
s = pathlib.Path("app/ProbeApp.swift").read_text()
name = re.search(r'static let nativeHostName = "([^"]+)"', s).group(1)
identifier = re.search(r'static let nativeHostIdentifier = "([^"]+)"', s).group(1)
assert name == "Zag Probe"
assert str(uuid.uuid3(uuid.NAMESPACE_DNS, name)) == identifier
assert uuid.uuid3(uuid.NAMESPACE_DNS, name) != uuid.uuid3(uuid.NAMESPACE_DNS, "Zag Store")
assert 'support.appendingPathComponent("zag-probe-identity-v1", isDirectory: true)' in s
assert 'nativePairingDirectory.appendingPathComponent("rppairing.plist")' in s
assert 'nativePairingDirectory.appendingPathComponent("rppairing-host-identity.bin")' in s
assert 'ProbePaths.nativeHostName.withCString' in s
assert 'ProbePaths.nativePairingExists else { return }' in s
with open("app/Info.plist", "rb") as f:
    p = plistlib.load(f)
assert p["CFBundleIdentifier"] == "app.zagstore.research.transportprobe"
assert p["CFBundleDisplayName"] == "Zag Probe"
print("PASS: separate deterministic pairing identity, isolated paths, unchanged bundle ID")
PY
