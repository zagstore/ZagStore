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
