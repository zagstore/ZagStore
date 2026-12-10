#!/bin/bash
# Screenshots of Activity and of the Sources page's Your Sources card on a
# simulator. The full app can't run
# on a simulator (IDevice.xcframework has no simulator slice), so this builds
# a small app from the real Activity sources, with stand-ins for what they
# read from the rest of the app (scripts/ZagActivityPreview), and renders the
# history through the real timeline.
#
# Usage: bash scripts/zag-activity-preview.sh <output-dir> [simulator-udid]
# Default simulator: the booted one. Nothing is installed on a device and
# nothing leaves this Mac.
# ZAG_PREVIEW_SCENES     the scenes (see ZagActivityPreviewApp.swift)
# ZAG_PREVIEW_APPEARANCES  "light dark" by default
# ZAG_PREVIEW_CONTENT_SIZE a Dynamic Type size such as
#                        accessibility-extra-extra-extra-large; restored after
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT=${1:?usage: zag-activity-preview.sh <output-dir> [simulator-udid]}
SIM=${2:-booted}
F="$ROOT/Feather"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-activity-preview.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT" "$WORK/modules" "$WORK/src"
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
TARGET="$(uname -m)-apple-ios16.4-simulator"
BUNDLE_ID=app.zagstore.activity-preview
APP="$WORK/ZagActivityPreview.app"
mkdir -p "$APP"

# The page's shell without its data model (Core Data, signing); the stand-in
# model has the same surface. ZagLibraryHeader and the repository badge come
# from the Apps page's own sources.
awk '/^\/\/ MARK: - App Activity model/{skip=1} /^\/\/ MARK: - Account Activity model/{skip=0} !skip' \
	"$F/Views/Activity/ZagActivityPage.swift" > "$WORK/src/ZagActivityPageShell.swift"
{ echo "import SwiftUI"; awk '/^struct ZagLibraryHeader: View/{p=1} p{print} p&&/^}/{exit}' "$F/Views/Library/LibraryView.swift"; } > "$WORK/src/ZagLibraryHeader.swift"
{ echo "import SwiftUI"; echo "import NukeUI"; awk '/^struct ZagRepositoryIconBadge: View/{p=1} p{print} p&&/^}/{exit}' "$F/Views/Library/LibraryCellView.swift"; } > "$WORK/src/ZagRepositoryIconBadge.swift"
# Only the shared components Activity uses from ZagUIComponents (the rest of
# that file needs the tab bar).
{ echo "import SwiftUI"; echo "import UIKit"; for name in ZagCountBadge ZagSectionHeader ZagAppleIDMark; do
	awk -v n="$name" '$0 ~ "^struct "n": View" {p=1} p{print} p&&/^}/{exit}' "$F/Views/Settings/Appearance/ZagUIComponents.swift"
done; } > "$WORK/src/ZagUIComponentsSubset.swift"
# The Sources page's atom icon and the theme's wide-gamut colour, which the
# Your Sources card uses, from their own files.
{ echo "import SwiftUI"; awk '/^struct ZagSourcesAtomIcon: View/{p=1} p{print} p&&/^}/{exit}' "$F/Views/Sources/SourcesView.swift"; } > "$WORK/src/ZagSourcesAtomIcon.swift"
{ echo "import SwiftUI"; echo "import UIKit"; awk '/^enum ZagWideGamutTint/{p=1} p{print} p&&/^}/{exit}' "$F/Views/TabView/VariedTabbarView.swift"; } > "$WORK/src/ZagWideGamutTint.swift"
grep -q 'struct ZagSourcesAtomIcon' "$WORK/src/ZagSourcesAtomIcon.swift" && grep -q 'enum ZagWideGamutTint' "$WORK/src/ZagWideGamutTint.swift" || {
	echo "FAIL  could not extract the Sources components" >&2; exit 1
}
# The Apple Account validity policy, as the Apps page uses it.
{ echo "import Foundation"; awk '/^enum ZagAppleIDProfileValidity/{p=1} p{print} p&&/^}/{exit}' "$F/Utilities/FreeAccount/ZagFreeAccountRefresh.swift"; } > "$WORK/src/ZagAppleIDProfileValidity.swift"
grep -q 'struct ZagLibraryHeader' "$WORK/src/ZagLibraryHeader.swift" && grep -q 'struct ZagRepositoryIconBadge' "$WORK/src/ZagRepositoryIconBadge.swift" || {
	echo "FAIL  could not extract the Apps page components" >&2; exit 1
}

xcrun --sdk iphonesimulator swiftc -target "$TARGET" -sdk "$SDK" -parse-as-library -module-name NukeUI \
	-emit-module -emit-module-path "$WORK/modules/NukeUI.swiftmodule" -emit-library -static \
	"$ROOT/scripts/ZagActivityPreview/NukeUIStub.swift" -o "$WORK/libNukeUI.a"
xcrun --sdk iphonesimulator swiftc -target "$TARGET" -sdk "$SDK" -parse-as-library -module-name NimbleViews \
	-emit-module -emit-module-path "$WORK/modules/NimbleViews.swiftmodule" -emit-library -static \
	"$ROOT/NimbleKit/Sources/NimbleViews/Views/NBNavigationView.swift" -o "$WORK/libNimbleViews.a"
xcrun --sdk iphonesimulator swiftc -target "$TARGET" -sdk "$SDK" -parse-as-library -module-name ZagActivityPreview \
	-I "$WORK/modules" "$WORK"/src/*.swift \
	"$F/Views/Activity/ZagActivityTimelineViews.swift" "$F/Views/Activity/ZagAccountActivityViews.swift" \
	"$F/Views/Activity/ZagActivityInsightsView.swift" \
	"$F/Utilities/ZagAppActivityTimeline.swift" "$F/Utilities/ZagAppOperationLog.swift" "$F/Utilities/ZagAccountActivity.swift" \
	"$F/Views/Common/ZagScopeBar.swift" "$F/Views/ZagListLayout.swift" "$F/Views/TabView/ZagSectionHeading.swift" "$F/Views/TabView/ZagCarousel.swift" \
	"$F/Extensions/Image++.swift" "$F/Views/Common/ZagNumericTextTransition.swift" \
	"$F/Utilities/ZagSourcesOverview.swift" "$F/Views/Sources/ZagSourcesOverviewCard.swift" \
	"$F/Utilities/ZagDeviceWording.swift" "$F/Utilities/ZagDeviceFamilyPolicy.swift" "$F/Utils/ZagStoreRouter.swift" \
	"$ROOT/NimbleKit/Sources/NimbleExtensions/Date/Date+timeLeft.swift" \
	"$ROOT/NimbleKit/Sources/NimbleExtensions/String/String+localized.swift" \
	"$ROOT/NimbleKit/Sources/NimbleExtensions/Color/Color+expiration.swift" \
	"$ROOT/NimbleKit/Sources/NimbleExtensions/UIApplication/UIApplication+open_private.swift" \
	"$ROOT/NimbleKit/Sources/NimbleExtensions/View/View+platformDrawerPlacement.swift" \
	"$ROOT/AltSourceKit/Sources/AltSourceKit/Extensions/Color/Color+Codable.swift" \
	"$ROOT/scripts/ZagActivityPreview/ZagActivityPreviewStubs.swift" \
	"$ROOT/scripts/ZagActivityPreview/ZagActivityPreviewApp.swift" \
	"$ROOT/scripts/ZagActivityPreview/ZagSourcesPreview.swift" \
	"$WORK/libNukeUI.a" "$WORK/libNimbleViews.a" -o "$APP/ZagActivityPreview"

cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
	<key>CFBundleExecutable</key><string>ZagActivityPreview</string>
	<key>CFBundleName</key><string>Activity Preview</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0.1</string>
	<key>CFBundleVersion</key><string>10</string>
	<key>MinimumOSVersion</key><string>16.4</string>
	<key>CFBundleSupportedPlatforms</key><array><string>iPhoneSimulator</string></array>
	<key>DTPlatformName</key><string>iphonesimulator</string>
	<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
	<key>UILaunchScreen</key><dict/>
	<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict>
	<key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationPortrait</string></array>
	<key>UISupportedInterfaceOrientations~ipad</key><array><string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
</dict></plist>
PLIST
codesign --force --sign - --timestamp=none "$APP" >/dev/null
if [ -n "${ZAG_PREVIEW_KEEP_APP:-}" ]; then rm -rf "$ZAG_PREVIEW_KEEP_APP"; cp -R "$APP" "$ZAG_PREVIEW_KEEP_APP"; fi
xcrun simctl install "$SIM" "$APP"

SCENES=${ZAG_PREVIEW_SCENES:-"page page@760 page@1500 page-375 page-320 popup account empty insights insights@750 insights-account detail sources sources-one sources-loading sources-320"}
if [ -n "${ZAG_PREVIEW_CONTENT_SIZE:-}" ]; then
	xcrun simctl ui "$SIM" content_size "$ZAG_PREVIEW_CONTENT_SIZE"
	trap 'xcrun simctl ui "$SIM" content_size medium >/dev/null 2>&1; rm -rf "$WORK"' EXIT
fi
for appearance in ${ZAG_PREVIEW_APPEARANCES:-light dark}; do
	xcrun simctl ui "$SIM" appearance "$appearance"
	for scene in $SCENES; do
		# scene@offset scrolls down that many points first, e.g. page@900.
		name=${scene%@*}; offset=""; [[ $scene == *@* ]] && offset=${scene#*@}
		SIMCTL_CHILD_ZAG_PREVIEW_SCENE=$name SIMCTL_CHILD_ZAG_PREVIEW_OFFSET=$offset \
			xcrun simctl launch --terminate-running-process "$SIM" "$BUNDLE_ID" >/dev/null
		sleep "${ZAG_PREVIEW_SETTLE:-3}"
		xcrun simctl io "$SIM" screenshot --type=png "$OUT/${scene/@/-at-}-$appearance.png" >/dev/null 2>&1
		echo "captured $scene ($appearance)"
	done
done
xcrun simctl terminate "$SIM" "$BUNDLE_ID" >/dev/null 2>&1 || true
echo "Screenshots: $OUT"
