#!/bin/bash
# Certificate status (Zsign checkCert) and Base64: runs the pinned Zsign's
# own synthetic, offline tests on the commit this checkout pins, exported
# with git archive so the submodule's working tree does not matter:
#   test/zag/base64-tests.sh       byte-identical to the original Base64 and
#                                  clean under ASan and UBSan
#   test/zag/ocsp-status-tests.sh  OCSP verification and checkCert, once
#                                  plain and once under ASan and UBSan, with
#                                  no check excluded
# With ZAG_REAL_CERT_PEM (a real Apple Development certificate, public part
# only) it also runs test/zag/ocsp-real-apple.sh, which contacts Apple's
# responder.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PIN=$(git -C "$ROOT" ls-tree HEAD Zsign | awk '{print $3}')
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-ocsp-pin.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
git -C "$ROOT/Zsign" archive "$PIN" | tar -x -C "$WORK/" && mkdir -p "$WORK/ref"
for f in test/zag/ocsp-status-tests.sh test/zag/ocsp-verify-check.cpp test/zag/base64-tests.sh; do
	[ -f "$WORK/$f" ] || { echo "FAIL: Zsign $PIN has no $f"; exit 1; }
done
echo "Zsign pinned at ${PIN:0:7}"
# The original Base64, from the commit before it was changed.
git -C "$ROOT/Zsign" show 3872344d872e81c43c7389e71356bccc9a8b422a:src/common/base64.cpp > "$WORK/ref/base64.cpp"
ZAG_BASE64_REFERENCE="$WORK/ref/base64.cpp" bash "$WORK/test/zag/base64-tests.sh"
bash "$WORK/test/zag/ocsp-status-tests.sh"
ZAG_SANITIZE=address,undefined bash "$WORK/test/zag/ocsp-status-tests.sh"
if [ -n "${ZAG_REAL_CERT_PEM:-}" ]; then
	bash "$WORK/test/zag/ocsp-real-apple.sh" "$ZAG_REAL_CERT_PEM"
fi
