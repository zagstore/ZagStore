#!/bin/bash
# Build an internal candidate of the next public release: Zag Store 1.0.1
# (Build 10). Candidates keep the public version and build in Info.plist; they
# are told apart by a timestamped identifier in the file name and in
# PROVENANCE.json, never by an inflated CFBundleVersion. Nothing is installed,
# signed for a device or published. An approved candidate is published
# byte-identically under its public name (ZagStore-1.0.1.ipa) after
# ops/releases/zag-public-release-policy.py passes.
#
# Usage: bash scripts/zag-build-release-candidate.sh [output-root]
# Default output root: ~/Documents/ZagStore-1.0.1-Candidates
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=1.0.1
BUILD=10
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
OUT_ROOT="${1:-$HOME/Documents/ZagStore-1.0.1-Candidates}"
SYMBOLS="$HOME/Documents/ZagStore-Symbols"

# The source digest identifies the exact tree (this checkout has no Git).
SOURCE_DIGEST=$(cd "$ROOT" && find Feather AltSourceKit/Sources NimbleKit/Sources Feather.xcodeproj/project.pbxproj Feather.xcconfig \
	-type f ! -name '.DS_Store' ! -path '*/xcuserdata/*' -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -c1-12)
ID="$VERSION-$BUILD-candidate-$STAMP-$SOURCE_DIGEST"
OUT="$OUT_ROOT/$ID"
mkdir -p "$OUT"
DERIVED="$OUT/DerivedData"

cd "$ROOT"
grep -q '^FEATHER_PROJECT_VERSION=1.0.1$' Feather.xcconfig
grep -q '^ZAG_RELEASE_CHANNEL=stable$' Feather.xcconfig

xcodebuild -project Feather.xcodeproj -scheme Feather -configuration Release \
	-destination generic/platform=iOS -derivedDataPath "$DERIVED" \
	-clonedSourcePackagesDirPath "$ROOT/DerivedData/SourcePackages" -disableAutomaticPackageResolution \
	-skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES=NO \
	CURRENT_PROJECT_VERSION=$BUILD OTHER_SWIFT_FLAGS=-DZAG_BYOC_HANDOFF DSTROOT="$OUT/_build" build \
	> "$OUT/build.log" 2>&1 || { tail -40 "$OUT/build.log"; echo "FAIL: build ($OUT/build.log)"; exit 1; }

# Packaging mirrors the Makefile's iphoneos target.
APP=$(find "$OUT/_build" -maxdepth 3 -name '*.app' -type d | head -1)
mkdir -p "$OUT/Payload"
cp -R "$APP" "$OUT/Payload/Feather.app"
chmod -R 0755 "$OUT/Payload/Feather.app"
rm -f "$OUT/Payload/Feather.app/server.crt" "$OUT/Payload/Feather.app/server.pem" "$OUT/Payload/Feather.app/commonName.txt"
bash scripts/zag-check-bundle-contents.sh "$OUT/Payload/Feather.app"
if [ -d "$OUT/Payload/Feather.app/Frameworks/OpenSSL.framework" ]; then
	codesign --force --sign - --timestamp=none "$OUT/Payload/Feather.app/Frameworks/OpenSSL.framework"
fi
codesign --force --sign - --timestamp=none "$OUT/Payload/Feather.app"
codesign --verify --deep --strict "$OUT/Payload/Feather.app"
IPA="$OUT/ZagStore-$ID.ipa"
(cd "$OUT" && ditto -c -k --sequesterRsrc --keepParent Payload "$IPA")
rm -rf "$OUT/Payload" "$OUT/_build"

PLIST_VERSION=$(unzip -p "$IPA" Payload/Feather.app/Info.plist | plutil -extract CFBundleShortVersionString raw -)
PLIST_BUILD=$(unzip -p "$IPA" Payload/Feather.app/Info.plist | plutil -extract CFBundleVersion raw -)
PLIST_CHANNEL=$(unzip -p "$IPA" Payload/Feather.app/Info.plist | plutil -extract ZagReleaseChannel raw -)
[[ "$PLIST_VERSION" == "$VERSION" && "$PLIST_BUILD" == "$BUILD" && "$PLIST_CHANNEL" == stable ]] \
	|| { echo "FAIL: Info.plist is $PLIST_VERSION ($PLIST_BUILD) $PLIST_CHANNEL"; exit 1; }

DSYM=$(find "$DERIVED/Build/Products" -name 'Feather.app.dSYM' -type d | head -1)
UUID=$(dwarfdump --uuid "$DSYM" | awk '{print $2; exit}')
mkdir -p "$SYMBOLS"
cp -R "$DSYM" "$SYMBOLS/ZagStore-$ID-${UUID%%-*}.dSYM"
SHA=$(shasum -a 256 "$IPA" | cut -d' ' -f1)
XCODE=$(xcodebuild -version | tr '\n' ' ')

cat > "$OUT/PROVENANCE.json" <<JSON
{
  "candidate": "$ID",
  "version": "$VERSION",
  "build": "$BUILD",
  "releaseChannel": "stable",
  "builtAt": "$STAMP",
  "sourceDigest": "$SOURCE_DIGEST",
  "sourceBaseline": "745270e032266fdec7f6940afa86ff62460fed5d plus local changes (see ZagStore-Beta10-Pairing.tfTm0TNk-backups)",
  "ipa": "$(basename "$IPA")",
  "ipaSHA256": "$SHA",
  "executableUUID": "$UUID",
  "dSYM": "$SYMBOLS/ZagStore-$ID-${UUID%%-*}.dSYM",
  "xcode": "$XCODE",
  "status": "internal candidate - not installed, not published"
}
JSON
rm -rf "$DERIVED"
echo "PASS: candidate $ID"
echo "IPA: $IPA"
echo "SHA-256: $SHA  executable UUID: $UUID"
