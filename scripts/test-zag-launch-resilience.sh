#!/bin/bash
# Launch history, Duo-crash fallback and portrait-only splash checks.
# Usage: bash scripts/test-zag-launch-resilience.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/Feather/FeatherApp.swift"
VIDEO="$ROOT/Feather/Views/TabView/Bars/ZagCinematicSplashView.swift"
WORK=$(mktemp -d "${TMPDIR:-/tmp/}zag-launch-resilience.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

xcrun swiftc -parse-as-library "$ROOT/Feather/Utilities/ZagLaunchHistory.swift" \
	"$ROOT/Feather/Utilities/ZagSplashOrientationPolicy.swift" \
	"$ROOT/scripts/ZagLaunchResilienceTests.swift" -o "$WORK/tests"
"$WORK/tests"

python3 - "$APP" "$VIDEO" "$ROOT/Feather/Resources/Info.plist" "$ROOT/Feather/Backend/Storage/Storage.swift" "$ROOT/Feather.xcodeproj/project.pbxproj" <<'PY'
import plistlib, sys
app, video = open(sys.argv[1]).read(), open(sys.argv[2]).read()
info = plistlib.loads(open(sys.argv[3], "rb").read())
storage, project = open(sys.argv[4]).read(), open(sys.argv[5]).read()
checks = {
    "malformed boolean UILaunchScreen removed; storyboard kept": "UILaunchScreen" not in info
        and project.count('INFOPLIST_KEY_UILaunchStoryboardName = "Launch Screen.storyboard";') == 2,
    "iPhone stays portrait-only": project.count("INFOPLIST_KEY_UISupportedInterfaceOrientations = UIInterfaceOrientationPortrait;") == 2,
    "no UIRequiresFullScreen (iPad multitasking kept)": "UIRequiresFullScreen" not in info,
    "startup markers persist to the launch history": "ZagLaunchHistory.shared.record(stage)" in storage,
    "previous early end is written to the logs": "ZagLaunchHistory.shared.previousLaunchSummary" in app and 'ZagLogger.shared.warning("Startup", summary)' in app,
    "video path marks playback": 'ZagStartupDiagnostics.mark("splash.video-playing")' in video,
    "repeated video failures use the Core Animation splash": "!Self.videoAvoided" in app,
    "global splash watchdog": "ZagSplashOrientationPolicy.maximumDuration" in app and 'mark("splash.watchdog")' in app,
    "scene disconnect releases the gate": ".onDisappear { complete() }" in app,
    "animation only after the portrait check": "if presentation != .animated {" in app and "guard presentation == .animated else { return }" in app,
    "skip withdraws without rotating": "opacity = 0\n            complete()" in app,
    "geometry requests are de-duplicated per scene": "guard requested[key] != allowed.rawValue else { continue }" in app,
    "probe never mutates state during layout": "DispatchQueue.main.async { [weak self] in self?.changed?(orientation) }" in app,
    "background is recorded": 'mark("app.background")' in app,
    "every activation re-applies the current mask (release after a backgrounded splash)": "// Requests are sent only when a scene's mask changes.\n                    ZagLaunchOrientation.refresh()" in app,
    "the still frame cannot enlarge the root stack": "Color.clear\n                            .overlay {\n                                Image(\"ZagSplashVideoFirstFrame\")" in app,
    "every exit still releases orientation": "completed = true\n        // All normal/skip/disabled/fallback exits share this release.\n        ZagLaunchOrientation.refresh()" in app,
    "no private orientation mutation": "UIDevice.current.setValue" not in app and "setValue(" not in app,
}
failed = [name for name, ok in checks.items() if not ok]
for name, ok in checks.items():
    print(("PASS  " if ok else "FAIL  ") + name)
sys.exit(1 if failed else 0)
PY
echo "PASS: launch resilience and portrait-only splash"
