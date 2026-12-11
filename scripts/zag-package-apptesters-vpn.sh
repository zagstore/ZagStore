#!/bin/bash
# Builds Zag Store with Zag VPN (ZagTunnel.appex) from the committed checkout
# and signs it with the AppTesters single-profile workflow: the app and its
# packet-tunnel extension both carry the one profile's entitlements, as in
# the physically validated 1.0.1 build 10/11 packages. Writes a NEW IPA and
# never overwrites an existing package.
#
# This is not the ordinary packager (~/Documents/ZagStore-VPN-Package.zsh),
# which removes ZagTunnel.appex.
#
# Usage: scripts/zag-package-apptesters-vpn.sh <build-number> [output.ipa]
# Environment overrides: ZAG_APPTESTERS_PROFILE, ZAG_APPTESTERS_IDENTITY,
# ZAG_APPTESTERS_BUNDLE_ID, ZAG_VERSION.
#
# Single-profile signing works only with a profile that grants the
# packet-tunnel-provider Network Extension and whose App ID the extension
# may share (wildcard-capable enterprise profiles such as AppTesters'). It is
# not a general method: a free Personal Team profile does not grant Packet
# Tunnel, and the packager refuses such a profile instead of shipping a
# Zag VPN that cannot run.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUILD="${1:?Supply the build number, for example 12}"
VERSION="${ZAG_VERSION:-$(sed -n 's/^FEATHER_PROJECT_VERSION=//p' Feather.xcconfig)}"
DEFAULT_PROFILE="$HOME/Documents/Apptesters Certificate Petar's iPhone/00008130-000E3D9C2110001C.mobileprovision"
PROFILE="${ZAG_APPTESTERS_PROFILE:-$DEFAULT_PROFILE}"
IDENTITY="${ZAG_APPTESTERS_IDENTITY:-iPhone Distribution: Youtan Wu (7S3MGZK59N)}"
BUNDLE_ID="${ZAG_APPTESTERS_BUNDLE_ID:-com.cwd43.gu29}"
CHANNEL="$(sed -n 's/^ZAG_RELEASE_CHANNEL=//p' Feather.xcconfig)"
PRERELEASE="$(sed -n 's/^ZAG_PRERELEASE_NUMBER=//p' Feather.xcconfig)"
LABEL="$VERSION"; [[ "$CHANNEL" == beta && -n "$PRERELEASE" ]] && LABEL="$VERSION-Beta$PRERELEASE"
OUTPUT="${2:-$HOME/Documents/ZagStore-${LABEL}-build${BUILD}-ZagVPN-AppTesters.ipa}"
TUNNEL_ID="$BUNDLE_ID.Tunnel"

fail() { echo "ERROR: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# MARK: Inputs

[[ ! -e "$OUTPUT" ]] || fail "$OUTPUT already exists; previous packages are never overwritten"
[[ -f "$PROFILE" ]] || fail "Provisioning profile not found: $PROFILE"
security find-identity -v -p codesigning | grep -qF "$IDENTITY" || fail "Signing identity not in the keychain: $IDENTITY"
git diff --quiet HEAD -- || fail "Tracked changes present; commit first so the package matches a commit"
for module in IDeviceKitten Zsign; do
	[[ "$(git -C "$module" rev-parse HEAD)" == "$(git rev-parse "HEAD:$module")" ]] || fail "Submodule $module is not at its pinned commit"
done
COMMIT="$(git rev-parse HEAD)"
pass "Inputs: commit ${COMMIT:0:8}, pinned submodules, profile and identity"

STAGE="$(mktemp -d "${TMPDIR:-/tmp/}ZagStore-VPN-Package.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

# MARK: Profile

security cms -D -i "$PROFILE" > "$STAGE/profile.plist"
pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$2" 2>/dev/null; }
TEAM_ID="$(pb TeamIdentifier:0 "$STAGE/profile.plist")"
PROFILE_APP_ID="$(pb Entitlements:application-identifier "$STAGE/profile.plist")"
[[ "$PROFILE_APP_ID" == "$TEAM_ID.$BUNDLE_ID" ]] || fail "Profile App ID $PROFILE_APP_ID does not match $TEAM_ID.$BUNDLE_ID"
EXPIRY="$(pb ExpirationDate "$STAGE/profile.plist")"
/usr/libexec/PlistBuddy -x -c 'Print :Entitlements' "$STAGE/profile.plist" > "$STAGE/entitlements.plist"
grep -q '<string>packet-tunnel-provider</string>' "$STAGE/entitlements.plist" \
	|| fail "The profile does not grant packet-tunnel-provider; Zag VPN would not run"
pass "Profile: team $TEAM_ID, App ID $PROFILE_APP_ID, Packet Tunnel granted, expires $EXPIRY"

# MARK: Build

bash ZagTunnel/tests/run.sh
make RPPairingCore/build/device/libzag_rppairing_core.a apple-bridge-iphoneos > "$STAGE/dependencies.log" 2>&1 \
	|| { tail -40 "$STAGE/dependencies.log"; fail "Dependency build failed"; }
xcodebuild -project Feather.xcodeproj -scheme Feather -configuration Release \
	-destination generic/platform=iOS -derivedDataPath "${TMPDIR:-/tmp/}Feather-$(basename "$ROOT")/iphoneos" \
	-skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES=NO \
	CURRENT_PROJECT_VERSION="$BUILD" DSTROOT="$STAGE/_build" build > "$STAGE/build.log" 2>&1 \
	|| { grep -E 'error:' "$STAGE/build.log" | sort -u | head -40; fail "xcodebuild failed"; }
apps=("$STAGE"/_build/Applications/*.app)
[[ ${#apps[@]} == 1 && -d "${apps[0]}" ]] || fail "Expected exactly one compiled app"
pass "Release build"

APP="$STAGE/Payload/Feather.app"
mkdir -p "$STAGE/Payload"
ditto "${apps[0]}" "$APP"
rm -f "$APP/server.crt" "$APP/server.pem" "$APP/commonName.txt"
if grep -rqaF -- 'ZAG-FIRST-LAUNCH-TEST-BUILD-NOT-FOR-RELEASE' "$APP"; then fail "First-launch test build"; fi
if grep -qaF 'Zag VPN Research' "$APP/Feather"; then fail "Research pairing identity found in the executable"; fi
grep -qaF 'Zag Store' "$APP/Feather" || fail "Production pairing identity missing"

# MARK: Zag VPN extension

EXT="$APP/PlugIns/ZagTunnel.appex"
mkdir -p "$EXT"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun -sdk iphoneos swiftc -O -parse-as-library -emit-executable -application-extension \
	-target arm64-apple-ios16.4 -sdk "$SDK" -module-name ZagTunnel \
	Feather/Utilities/ZagVPNConfiguration.swift ZagTunnel/PacketTunnelProvider.swift \
	-framework Foundation -framework NetworkExtension \
	-Xlinker -e -Xlinker _NSExtensionMain -o "$EXT/ZagTunnel"
sed -e "s/\$(PARENT)/$BUNDLE_ID/" -e "s/\$(VERSION)/$VERSION/" -e "s/\$(BUILD)/$BUILD/" ZagTunnel/Info.plist > "$EXT/Info.plist"
plutil -convert binary1 "$EXT/Info.plist"
pass "ZagTunnel.appex compiled"

# MARK: Identity

/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" \
	-c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" "$APP/Info.plist"
cp "$PROFILE" "$APP/embedded.mobileprovision"
bash scripts/zag-check-bundle-contents.sh "$APP"
if find "$APP" -type f \( -iname '*.p12' -o -iname '*.p8' -o -iname '*.key' -o -iname '*private*key*' \) | grep -q .; then
	fail "Key material found in the bundle"
fi
xattr -cr "$APP"

# MARK: Sign (inside out)

if [[ -d "$APP/Frameworks" ]]; then
	while IFS= read -r -d '' item; do
		codesign --force --sign "$IDENTITY" --timestamp=none "$item"
	done < <(find "$APP/Frameworks" \( -name '*.framework' -o -name '*.dylib' \) -prune -print0)
fi
codesign --force --sign "$IDENTITY" --entitlements "$STAGE/entitlements.plist" --timestamp=none "$EXT"
codesign --force --sign "$IDENTITY" --entitlements "$STAGE/entitlements.plist" --timestamp=none "$APP"

# MARK: Verify

codesign --verify --deep --strict "$APP" || fail "Signature does not verify"
for target in "$APP" "$EXT"; do
	info=$(codesign -dvv "$target" 2>&1); grep -Fxq "Authority=$IDENTITY" <<<"$info" || fail "$(basename "$target") not signed by $IDENTITY"
	codesign -d --entitlements - --xml "$target" 2>/dev/null > "$STAGE/signed.plist"
	[[ "$(pb application-identifier "$STAGE/signed.plist")" == "$TEAM_ID.$BUNDLE_ID" ]] || fail "$(basename "$target") application-identifier"
	grep -q '<string>packet-tunnel-provider</string>' "$STAGE/signed.plist" || fail "$(basename "$target") lacks packet-tunnel-provider"
done
[[ "$(pb CFBundleIdentifier "$EXT/Info.plist")" == "$TUNNEL_ID" ]] || fail "Extension bundle ID"
[[ "$(pb NSExtension:NSExtensionPrincipalClass "$EXT/Info.plist")" == "ZagTunnel.PacketTunnelProvider" ]] || fail "Principal class"
[[ "$(pb NSExtension:NSExtensionPointIdentifier "$EXT/Info.plist")" == "com.apple.networkextension.packet-tunnel" ]] || fail "Extension point"
[[ "$(pb CFBundleVersion "$EXT/Info.plist")" == "$BUILD" && "$(pb CFBundleShortVersionString "$EXT/Info.plist")" == "$VERSION" ]] || fail "Extension version"
[[ ! -e "$EXT/embedded.mobileprovision" ]] || fail "Extension must not embed a second profile"
lipo -archs "$EXT/ZagTunnel" | grep -qw arm64 || fail "Extension architecture"
pass "Signatures, identities, entitlements and extension metadata"

# MARK: Package

(cd "$STAGE" && /usr/bin/zip -qry -X "$STAGE/out.ipa" Payload)
unzip -tq "$STAGE/out.ipa" >/dev/null
bash scripts/zag-check-bundle-contents.sh "$STAGE/out.ipa"
listing=$(unzip -Z1 "$STAGE/out.ipa"); grep -qx 'Payload/Feather.app/PlugIns/ZagTunnel.appex/ZagTunnel' <<<"$listing" || fail "ZagTunnel.appex missing from the IPA"
[[ ! -e "$OUTPUT" ]] || fail "$OUTPUT appeared during packaging"
mv "$STAGE/out.ipa" "$OUTPUT"
(cd "$(dirname "$OUTPUT")" && shasum -a 256 "$(basename "$OUTPUT")") | tee "$OUTPUT.sha256"
echo "$COMMIT" > "$OUTPUT.commit"
echo
echo "Packaged Zag Store $VERSION ($BUILD) with Zag VPN: $OUTPUT"
echo "Bundle IDs: $BUNDLE_ID, $TUNNEL_ID. Replaces an installed $BUNDLE_ID (Stable) when installed."
