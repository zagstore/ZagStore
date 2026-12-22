#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
clang -fobjc-arc -framework Foundation -framework Security native-tests/PasswordScope.m -o "$out/check"
"$out/check"
