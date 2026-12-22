#!/bin/bash
# G5: the experiment configuration builds and LINKS for iOS, offline, with
# live operations impossible (checklist S1/S4; remediation item 4):
#  1. the iOS bridge library with default features (no `live`: the bridge
#     cannot reach the network) and the placeholder constants (never arm);
#  2. Release, the three experiment conditions, never DEBUG: must link, and
#     the executable must pass the experiment scan (placeholder mode);
#  3. the same without the library: must FAIL to link on zag_bridge_*
#     (no stub hides a missing bridge).
# Builds go to a temporary folder, deleted afterwards. No IPA is made.
#
#   test-zag-g5-experiment-link.sh [existing-account]
# With existing-account, the same for that mode (issue #37).
set -euo pipefail
MODE="${1:-}"
case "$MODE" in "" | existing-account) ;; *) echo "unknown mode $MODE" >&2; exit 2 ;; esac
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BRIDGE="$ROOT/AppleAuthCore/zag-apple-bridge"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-g5-link.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
grep -q 'static let campaignID = "G5-C0"' "$ROOT/Feather/Utilities/FreeAccount/ZagLiveExperimentCampaignConstants.swift" \
	|| { echo "FAIL: the link check runs only with the placeholder constants" >&2; exit 1; }

(cd "$BRIDGE" && cargo build --quiet --release --target aarch64-apple-ios 2>/dev/null)
LIB="$BRIDGE/target/aarch64-apple-ios/release/libzag_apple_bridge.a"
SETTINGS=()
while IFS= read -r line; do SETTINGS+=("$line"); done < <(bash "$ROOT/scripts/zag-g5-build-check.sh" link-settings "$LIB" $MODE)
CONDITIONS="${SETTINGS[0]}"

build() { # log [settings...]
	local log="$1"; shift
	xcodebuild -project "$ROOT/Feather.xcodeproj" -scheme Feather -configuration Release -destination "generic/platform=iOS" \
		-derivedDataPath "$WORK/dd" -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES=NO \
		DSTROOT="$WORK/root" "$@" > "$log" 2>&1
}

build "$WORK/linked.log" "${SETTINGS[@]}" || { grep -E 'error:|Undefined' "$WORK/linked.log" | sort -u | head -20; echo "FAIL: the experiment configuration does not link" >&2; exit 1; }
APP="$WORK/root/Applications/Feather.app"
echo "PASS: the experiment configuration (Release, $CONDITIONS) builds and links with the iOS bridge library"
bash "$ROOT/scripts/test-zag-g5-experiment-binary.sh" "$APP" G5-C0 - "${MODE:-empty-account}"
rm -rf "$WORK/root"

# Since 64ecab90 the standard device build links the bridge library itself
# (free Apple ID signing ships), so this build drops it from the project's own
# linker flags: everything else is linked exactly as in the product. The
# library enters Feather's OTHER_LDFLAGS only through ZAG_APPLE_BRIDGE_LIBRARY;
# emptying that one setting leaves every other target's flags (the integrated
# LiveContainer targets included) untouched, which a command-line OTHER_LDFLAGS
# cannot do.
settings() { xcodebuild -project "$ROOT/Feather.xcodeproj" -scheme Feather -configuration Release -destination "generic/platform=iOS" \
	-showBuildSettings "$@" 2>/dev/null | sed -n 's/^ *OTHER_LDFLAGS = //p' | head -1; }
LDFLAGS=$(settings)
grep -q 'libzag_apple_bridge\.a' <<< "$LDFLAGS" || { echo "FAIL: the product no longer links the bridge library; review this check" >&2; exit 1; }
UNLINKED=$(settings ZAG_APPLE_BRIDGE_LIBRARY=)
! grep -q 'zag_apple_bridge' <<< "$UNLINKED" || { echo "FAIL: the bridge library is linked other than through ZAG_APPLE_BRIDGE_LIBRARY" >&2; exit 1; }
[ "$(tr ' ' '\n' <<< "$LDFLAGS" | grep -v 'libzag_apple_bridge\.a' | grep -v '^$')" = "$(tr ' ' '\n' <<< "$UNLINKED" | grep -v '^$')" ] \
	|| { echo "FAIL: emptying ZAG_APPLE_BRIDGE_LIBRARY changed other linker flags" >&2; exit 1; }
if build "$WORK/unlinked.log" "$CONDITIONS" "ZAG_APPLE_BRIDGE_LIBRARY=" "INFOPLIST_KEY_CFBundleDisplayName=Zag LIVE TEST"; then
	echo "FAIL: the experiment configuration linked without the bridge library" >&2; exit 1
fi
grep -q 'Undefined symbols' "$WORK/unlinked.log" && grep -qE '"_zag_bridge_[a-z_]+"' "$WORK/unlinked.log" \
	|| { grep -E 'error:' "$WORK/unlinked.log" | sort -u | head; echo "FAIL: the build without the library failed for another reason" >&2; exit 1; }
others=$(grep -oE '"_[A-Za-z0-9_]+", referenced' "$WORK/unlinked.log" | grep -v '"_zag_bridge_' | sort -u || true)
[ -z "$others" ] || { echo "FAIL: other undefined symbols: $others" >&2; exit 1; }
[ ! -e "$WORK/root/Applications/Feather.app/Feather" ] || { echo "FAIL: an executable was produced without the library" >&2; exit 1; }
echo "PASS: without the bridge library the build fails to link, on zag_bridge_* only, and produces no executable"
echo "SUCCESS: the G5 experiment configuration links offline (placeholder constants, no live network); products deleted"
