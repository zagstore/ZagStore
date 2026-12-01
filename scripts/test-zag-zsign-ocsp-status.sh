#!/bin/bash
# Certificate status (Zsign checkCert): runs the pinned Zsign's own
# synthetic, offline OCSP tests (Zsign/test/zag/ocsp-status-tests.sh) on
# the commit this checkout pins, exported with git archive so the
# submodule's working tree does not matter: once plain, and once under
# AddressSanitizer and UndefinedBehaviorSanitizer. Alignment is the one
# check left out under the sanitizers: common/base64.cpp reads and writes
# unaligned words, which is outside checkCert and reported separately
# (docs/BETA6-IOS16-LEGACY-TRANSPORT-2026-11-30.md).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PIN=$(git -C "$ROOT" ls-tree HEAD Zsign | awk '{print $3}')
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-ocsp-pin.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
git -C "$ROOT/Zsign" archive "$PIN" | tar -x -C "$WORK"
[ -f "$WORK/test/zag/ocsp-status-tests.sh" ] || { echo "FAIL: Zsign $PIN has no certificate status tests"; exit 1; }
echo "Zsign pinned at ${PIN:0:7}"
bash "$WORK/test/zag/ocsp-status-tests.sh"
ZAG_SANITIZE=address,undefined ZAG_SANITIZE_EXCLUDE=alignment bash "$WORK/test/zag/ocsp-status-tests.sh"
