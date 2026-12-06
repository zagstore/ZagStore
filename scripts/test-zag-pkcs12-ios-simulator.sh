#!/bin/bash
# The PKCS#12 acceptance policy (Zsign src/zag_pkcs12.cpp) in the iOS
# Simulator, linked against the OpenSSL framework the app ships (the
# krzyzanowskim/OpenSSL package pinned in Package.resolved): the full fixture
# matrix, an 8-thread rerun, and a cold first use of OpenSSL in a new process
# for each archive family. Synthetic fixtures only, generated on the Mac.
#   ZAG_OPENSSL_XCFRAMEWORK  OpenSSL.xcframework (default: the resolved package
#                            in DerivedData, from an Xcode build of this checkout)
#   ZAG_SIMULATOR            simulator UDID (default: the first available iPhone)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
Z="$ROOT/Zsign"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-pkcs12-simulator.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

XF="${ZAG_OPENSSL_XCFRAMEWORK:-}"
if [ -z "$XF" ]; then
	XF=$(find ${ZAG_DERIVED_DATA:+"$ZAG_DERIVED_DATA"} "$HOME/Library/Developer/Xcode/DerivedData" -maxdepth 6 \
		-path '*SourcePackages/checkouts/OpenSSL/Frameworks/OpenSSL.xcframework' 2>/dev/null | head -1)
fi
[ -d "$XF" ] || { echo "SKIP: OpenSSL.xcframework not found (build the app once, or set ZAG_OPENSSL_XCFRAMEWORK)" >&2; exit 3; }
PINNED=$(python3 -I -c 'import json,sys; print(next(p["state"]["version"] for p in json.load(open(sys.argv[1]))["pins"] if p["identity"] == "openssl"))' \
	"$ROOT/Feather.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
SLICE="$XF/ios-arm64_x86_64-simulator"
[ -d "$SLICE" ] || { echo "FAIL: no simulator slice in $XF" >&2; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$SLICE/OpenSSL.framework/Info.plist" 2>/dev/null || echo unknown)
echo "OpenSSL framework $VERSION (Package.resolved pins $PINNED)"

DEVICE="${ZAG_SIMULATOR:-$(xcrun simctl list devices available -j | python3 -I -c '
import json, sys
devices = [d for runtime, ds in json.load(sys.stdin)["devices"].items() if "iOS" in runtime for d in ds if d["name"].startswith("iPhone")]
print(devices[0]["udid"] if devices else "")')}"
[ -n "$DEVICE" ] || { echo "SKIP: no iPhone simulator is available" >&2; exit 3; }
BOOTED=$(xcrun simctl list devices -j | python3 -I -c 'import json,sys; print(any(d["udid"]==sys.argv[1] and d["state"]=="Booted" for ds in json.load(sys.stdin)["devices"].values() for d in ds))' "$DEVICE")
[ "$BOOTED" = True ] || { xcrun simctl boot "$DEVICE"; trap 'xcrun simctl shutdown "$DEVICE" >/dev/null 2>&1; rm -rf "$WORK"' EXIT; }

mkdir "$WORK/fixtures"
"$Z/test/zag/pkcs12/generate-fixtures.sh" "$WORK/fixtures" >/dev/null
ARCH=$(uname -m); [ "$ARCH" = arm64 ] || ARCH=x86_64
xcrun -sdk iphonesimulator clang++ -std=c++17 -O1 -Wall -Wextra -Werror -Wno-deprecated-declarations \
	-target "$ARCH-apple-ios16.4-simulator" -F"$SLICE" -I"$SLICE/OpenSSL.framework/Headers" -I"$Z/src" \
	"$Z/src/zag_pkcs12.cpp" "$Z/test/zag/pkcs12/pkcs12-matrix.cpp" -framework OpenSSL \
	-Wl,-rpath,"$SLICE" -o "$WORK/matrix"

status=0
xcrun simctl spawn "$DEVICE" "$WORK/matrix" "$WORK/fixtures" "$Z/test/zag/pkcs12/expected.tsv" || status=1
for c in legacy-rc2-3des-sha1mac.p12 modern-aes256-sha256mac.p12 rc4-128.p12 des-cbc-pbes2.p12 pbmac1.p12 aes128-sha256mac.p12; do
	xcrun simctl spawn "$DEVICE" "$WORK/matrix" "$WORK/fixtures" --cold "$c" test-only || status=1
done
[ $status -eq 0 ] && echo "SUCCESS: the PKCS#12 policy passes in the iOS Simulator with OpenSSL $VERSION" \
	|| echo "FAIL: see above"
exit $status
