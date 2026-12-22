#!/bin/bash
# Builds the unsigned Zag Security Probe IPA (laboratory guest, arm64, iOS 16.4+).
# A separate bundle ID: Guest Probe and PlainUIKit are not touched. No signing,
# no network. ZAG_SECURITY_PROBE_OUT sets the IPA path.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ID="app.zagstore.containers.securityprobe"
IPA="${ZAG_SECURITY_PROBE_OUT:-$HERE/build/ZagSecurityProbe.ipa}"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Payload/ZagSecurityProbe.app"; mkdir -p "$APP" "$(dirname "$IPA")"
xcrun -sdk iphoneos swiftc -parse-as-library -O -target arm64-apple-ios16.4 "$HERE/ZagSecurityProbe.swift" -o "$APP/ZagSecurityProbe"
cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>Security Probe</string>
<key>CFBundleDisplayName</key><string>Security Probe</string>
<key>CFBundleExecutable</key><string>ZagSecurityProbe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
<key>MinimumOSVersion</key><string>16.4</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UIRequiredDeviceCapabilities</key><array><string>arm64</string></array>
<key>LSRequiresIPhoneOS</key><true/>
</dict></plist>
PLIST
plutil -lint -s "$APP/Info.plist"
plutil -convert binary1 "$APP/Info.plist"
rm -f "$IPA"; (cd "$WORK" && zip -qry "$IPA" Payload)
echo "$IPA"
