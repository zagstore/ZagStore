#!/usr/bin/env python3
"""Build 16 Picture in Picture checks (source level). Usage: test_pip.py <repo root>.

PiP itself needs a physical device (the simulator doesn't run the system PiP
window for guest scenes); these guards keep the integration on LiveContainer's
PiPManager and inside the existing boundaries.
"""
import json, plistlib, re, sys
from pathlib import Path

root = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parents[2])
lc = root / "ZagContainers/LiveContainer"
ui = lc / "LiveContainerSwiftUI"
r = lambda p: Path(p).read_text()
pip_m, pip_h = r(ui / "MultitaskSupport/PiPManager.m"), r(ui / "MultitaskSupport/PiPManager.h")
window = r(ui / "MultitaskSupport/DecoratedAppSceneViewController.m")
dock = r(ui / "MultitaskSupport/MultitaskDockView.swift")
coord = r(ui / "Zag/ZagPictureInPicture.swift")
panel = r(ui / "Zag/ZagWorkspaceWindow.swift")
bridge = r(ui / "Zag/ZagWindowChromeBridge.swift")
dash = r(ui / "Zag/ZagWorkspaceDashboard.swift")
n = 0


def check(cond, label):
    global n
    if not cond:
        raise SystemExit("FAIL: " + label)
    n += 1
    print("PASS:", label)


# Reuse, not a new architecture
check("AVPictureInPictureVideoCallViewController" in pip_m and "initWithActiveVideoCallSourceView" in pip_m,
      "PiP uses LiveContainer's PiPManager video-call content source")
check("AVPictureInPictureController" not in coord.replace("AVPictureInPictureController.isPictureInPictureSupported", ""),
      "Zag coordinator creates no second PiP controller")
check(coord.count("PiPManager.shared") >= 4, "Zag coordinator drives PiPManager")

# Entry points
check("togglePiP" in panel and "pipRow" in panel and '"zag-window-pip"' in panel, "options panel has the Picture in Picture action")
check("ZagPictureInPicture.toggle(vc)" in bridge and "otherActiveTitle" in bridge, "options panel wired to the window and to competing sessions")
check("ZagAutomaticPiPToggle()" in dash and "ZagPictureInPicture.isSupported" in dash, "Containers setting for automatic PiP (only where supported)")
check('static let automaticKey = "ZagContainersAutomaticPiP"' in coord and '@"ZagContainersAutomaticPiP"' in pip_m,
      "one setting key in Swift and Objective-C")
check("bool(forKey: automaticKey)" in coord, "automatic PiP is off unless chosen (bool default false)")

# Lifecycle
check("restoreUserInterfaceForPictureInPictureStopWithCompletionHandler" in pip_m and "completionHandler(YES)" in pip_m,
      "restore brings the same window back")
check("[PiPManager.shared guestEnded:vc]" in window, "PiP ends when the guest ends")
check("ZagPictureInPicture windowBecameFront:self" in window and "ZagPictureInPicture.windowBecameFront(decorated)" in dock,
      "front window prepares automatic PiP")
check(re.search(r"prepareAutomaticPiPWithVC:.*?\n\s*if \(self\.pipController\.isPictureInPictureActive", pip_m, re.S) is not None,
      "a prepared session never replaces an active one")
check("isPiP(withDecoratedVC:" in dock and "unminimizeWindowPiP" in pip_m, "dock and window restore paths kept")

# Boundaries
check(re.search(r"- \(instancetype\)init \{.*?isIntegratedZagStore\) \[self activateAudioSession\]", pip_m, re.S) is not None,
      "no audio session activation just by asking about PiP in Zag Store")
check("AVAudioSessionCategoryOptionMixWithOthers" in pip_m, "Zag Store's PiP audio session mixes with the user's audio")
info = plistlib.loads((root / "Feather/Resources/Info.plist").read_bytes()) if (root / "Feather/Resources/Info.plist").exists() else {}
modes = info.get("UIBackgroundModes", [])
check(set(modes) <= {"audio", "fetch"}, f"no new background modes in the host ({modes})")
lp = plistlib.loads((lc / "LiveProcess/Info.plist").read_bytes())
check("NSExtension" in lp, "guest still runs in the LiveProcess extension")
for f in (ui / "Zag/ZagPictureInPicture.swift", ui / "MultitaskSupport/PiPManager.m"):
    s = r(f)
    check(not re.search(r"beginBackgroundTask|silence|AVAudioPlayer|setKeepAlive|UIBackgroundTask", s),
          f"{f.name}: no background-execution workaround")
check("interactive" not in coord.lower() or "presentation only" in coord.lower(), "described as presentation only")

strings = json.loads((root / "Feather/Resources/Localizable.xcstrings").read_text())["strings"]
for t in ("Stop Picture in Picture", "Picture in Picture When Leaving"):
    check(t in strings, f"catalogue has '{t}'")
print(f"RESULT: PASS ({n} checks)")
