#!/bin/zsh
# Compiles and runs the pure ZagNativeSigningReadiness unit test (no app deps).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

swiftc -O \
	"$root/Feather/Utilities/ZagDeviceWording.swift" \
	"$root/Feather/Utilities/ZagDeviceFamilyPolicy.swift" \
	"$root/Feather/Utilities/FreeAccount/ZagNativeSigningReadiness.swift" \
	"$root/scripts/ZagAppLanguageTestSupport.swift" \
	"$root/scripts/ZagNativeSigningReadinessTests.swift" \
	-o "$out/readiness-test"
"$out/readiness-test"
