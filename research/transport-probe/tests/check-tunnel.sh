#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc tunnel/LocalPacketReflection.swift tunnel/tests/main.swift -o "$tmp/packet-test"
"$tmp/packet-test"
swiftc tunnel/TunnelExperiment.swift tunnel/tests/experiment/main.swift -o "$tmp/experiment-test"
"$tmp/experiment-test"
python3 -B tunnel/tests/test_preflight.py
