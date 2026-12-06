#!/bin/bash
# Builds the unsigned Zag Store 1.0.0 Beta 8 (Build 8) candidate with the
# certificate handoff, from a committed, clean tree, the same way Beta 7 was
# built (make iphoneos), and checks the package. It does not sign, publish
# or install.  usage: zag-build-beta8-candidate.sh <output directory>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="${1:?output directory}"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
IPA="$OUT/ZagStore-1.0.0-Beta8-Build8-unsigned.ipa"
[ ! -e "$IPA" ] || { echo "$IPA already exists" >&2; exit 1; }
git diff --quiet HEAD -- || { echo "Tracked files differ from HEAD; commit first" >&2; exit 1; }
for module in IDeviceKitten Zsign; do
	[ "$(git -C "$module" rev-parse HEAD)" = "$(git rev-parse "HEAD:$module")" ] || { echo "$module is not at its pointer" >&2; exit 1; }
done
for f in IDeviceKitten/swift/IDevice.xcframework/ios-arm64/libidevice_ffi.a RPPairingCore/build/device/libzag_rppairing_core.a; do
	xcrun lipo "$f" -verify_arch arm64
done

umask 022
unset XCODE_XCCONFIG_FILE OTHER_SWIFT_FLAGS
make clean
touch "$OUT/build-started"
make iphoneos ZAG_BUILD_NUMBER=8 ZAG_BYOC_HANDOFF=yes > "$OUT/build.log" 2>&1 || { tail -40 "$OUT/build.log"; exit 1; }

app=_build/Payload/Feather.app
python3 -I - "$app/Info.plist" <<'PY'
import plistlib, sys
info = plistlib.load(open(sys.argv[1], "rb"))
assert info["CFBundleIdentifier"] == "app.zagstore.ios", info["CFBundleIdentifier"]
assert info["CFBundleShortVersionString"] == "1.0.0"
assert info["CFBundleVersion"] == "8", info["CFBundleVersion"]
assert info["MinimumOSVersion"] == "16.4"
schemes = [s for kind in info["CFBundleURLTypes"] for s in kind["CFBundleURLSchemes"]]
assert "zagstore" in schemes and "zagstore-test" not in schemes, schemes
UT = {t for d in info.get("CFBundleDocumentTypes", []) for t in d.get("LSItemContentTypes", [])}
print("document types:", sorted(UT))
PY
binary="$app/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Info.plist")"
grep -aq 'zag-byoc-cert-handoff-v1' "$binary" || { echo "Handoff protocol missing from the binary" >&2; exit 1; }
grep -aq 'zag-identity.json' "$binary" || { echo "Certificate identity records missing from the binary" >&2; exit 1; }
if grep -aq -e 'zagstore-test' -e 'app.zagstore.ios.test' "$binary"; then echo "Test identity present" >&2; exit 1; fi
if grep -aq 'PKCS#12 Diagnostics' "$binary"; then echo "The diagnostics harness is in a release build" >&2; exit 1; fi
[ ! -e "$app/embedded.mobileprovision" ]
codesign --verify --deep --strict "$app"

compiled=(_build/Applications/*.app)
[ ${#compiled[@]} -eq 1 ] || { echo "Expected one compiled app" >&2; exit 1; }
[ "${compiled[0]}/$(basename "$binary")" -nt "$OUT/build-started" ] && [ packages/ZagStore.ipa -nt "$OUT/build-started" ] \
	|| { echo "The executable or IPA predates this build" >&2; exit 1; }
uuid=$(dwarfdump --uuid "${compiled[0]}/$(basename "$binary")" | awk '/arm64/ { print $2 }')
[ "$(dwarfdump --uuid "$binary" | awk '/arm64/ { print $2 }')" = "$uuid" ] || { echo "Packaged executable differs from the compiled one" >&2; exit 1; }

cp packages/ZagStore.ipa "$IPA"
shasum -a 256 "$IPA" | tee "$IPA.sha256"
{
	echo "Zag Store 1.0.0 Beta 8 (Build 8), $(git rev-parse --abbrev-ref HEAD) $(git rev-parse HEAD)"
	echo "Zsign $(git rev-parse HEAD:Zsign), IDeviceKitten $(git rev-parse HEAD:IDeviceKitten)"
	echo "Executable UUID: $uuid"
	echo "$(xcodebuild -version | tr '\n' ' ')"
	echo "Unsigned; built with make iphoneos ZAG_BUILD_NUMBER=8 ZAG_BYOC_HANDOFF=yes"
} | tee "$OUT/MANIFEST.txt"
