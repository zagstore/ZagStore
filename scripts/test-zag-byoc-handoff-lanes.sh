#!/bin/bash
# The certificate handoff end to end in both website lanes, each with the
# receiving apps that exist in the field. Every harness is built from that
# app version's own handoff sources; the gateway, handoff store and page
# script are the website checkout's (ZagStore-BYOC-Beta8: production in
# backend/ and web/, the isolated preview in preview/). Synthetic data only;
# nothing leaves loopback.
#   production (zagstore.app, zagstore://):  Beta 8 release and Beta 7 (7926b204)
#   preview (preview.zagstore.app, zagstore-test://): the Beta 8 Safari test
#     edition (beta8/preview-test-edition) and the deployed Build 70801
#     source (ZAG_70801_SOURCE, default the recorded checkout)
#   ZAG_WEBSITE_BETA8  website checkout (default ~/Documents/ZagStore-BYOC-Beta8)
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WEB="${ZAG_WEBSITE_BETA8:-$HOME/Documents/ZagStore-BYOC-Beta8}"
OLD_PREVIEW="${ZAG_70801_SOURCE:-/private/tmp/zag-store-test-70801.qxme4Vun/source}"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-handoff-lanes.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
FILES="Feather/Utilities/BYOC/ZagCertificateHandoff.swift Feather/Utilities/BYOC/ZagCertificateHandoffFlow.swift Feather/Utilities/BYOC/ZagCodeSignatureSigner.swift scripts/ZagCertificateHandoffTests.swift"

# harness NAME SOURCE: SOURCE is a Git revision of this checkout, or a directory.
harness() {
	mkdir -p "$WORK/$1"
	for f in $FILES; do
		if [ -d "$2" ]; then cp "$2/$f" "$WORK/$1/"; else git -C "$ROOT" show "$2:$f" > "$WORK/$1/$(basename "$f")"; fi
	done
	xcrun swiftc -O -D ZAG_BYOC_HANDOFF -parse-as-library -o "$WORK/$1/harness" "$WORK/$1"/*.swift 2>&1 | grep -E 'error' || true
	[ -x "$WORK/$1/harness" ] || { echo "FAIL: the $1 harness did not build" >&2; exit 1; }
	if "$WORK/$1/harness" unit > "$WORK/$1/unit.log" 2>&1; then
		echo "built $1 ($(grep -c '^PASS' "$WORK/$1/unit.log") unit checks pass)"
	elif [ -d "$2" ]; then
		# A deployed build stands in as it is; its own unit results are reported, not required.
		echo "built $1 (its own unit tests: $(grep '^FAIL' "$WORK/$1/unit.log" | tr '\n' ';'))"
	else
		tail -5 "$WORK/$1/unit.log"; echo "FAIL: $1 unit tests" >&2; exit 1
	fi
}
[ -d "$OLD_PREVIEW" ] || { echo "SKIP: the Build 70801 source is not at $OLD_PREVIEW (set ZAG_70801_SOURCE)" >&2; exit 3; }
harness beta8 beta8/certificate-compatibility
harness beta7 7926b2049f007246ae29dfb2c64279ee550d8d11
harness beta8-test beta8/preview-test-edition
harness build70801 "$OLD_PREVIEW"

status=0
echo "== Production lane"
mkdir -m 700 "$WORK/production"
python3 -I "$ROOT/scripts/zag_byoc_handoff_lanes.py" "$WEB/backend" "$WEB/web/handoff.js" zagstore.app \
	"$ROOT/scripts/zag_byoc_handoff_page.mjs" "$WORK/production" \
	"beta8=$WORK/beta8/harness:empty-password" "beta7=$WORK/beta7/harness:-" || status=1
echo "== Preview lane"
mkdir -m 700 "$WORK/preview"
python3 -I "$ROOT/scripts/zag_byoc_handoff_lanes.py" "$WEB/preview/backend" "$WEB/preview/web/handoff-safari-test-70801.js" preview.zagstore.app \
	"$ROOT/scripts/zag_byoc_handoff_page.mjs" "$WORK/preview" \
	"beta8-test=$WORK/beta8-test/harness:empty-password" "build70801=$WORK/build70801/harness:-" || status=1
[ $status -eq 0 ] && echo "SUCCESS: handoff end to end in both lanes, every receiving app, with and without a password"
exit $status
