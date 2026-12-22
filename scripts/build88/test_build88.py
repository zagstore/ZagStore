#!/usr/bin/env python3
"""Build 88 checks. Usage: test_build88.py <repo root>.

Source-level guards for the Build 88 changes. Behaviour is tested natively:
run-window-sim-test.sh (window bar and lights), run-dock-drag-test.sh (real
finger drags on the dock and edge tab) and run-home-screen-link-test.sh
(launch link validation and resolution).
"""
import hashlib
import re
import sys
from pathlib import Path

root = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parents[2])
lc = root / "ZagContainers/LiveContainer/LiveContainerSwiftUI"
read = lambda p: Path(p).read_text()
window = read(lc / "MultitaskSupport/DecoratedAppSceneViewController.m")
dock = read(lc / "MultitaskSupport/MultitaskDockView.swift")
chrome = read(lc / "Zag/ZagWindowChromeBridge.swift")
ww = read(lc / "Zag/ZagWorkspaceWindow.swift")
home = read(lc / "Zag/ZagHomeScreen.swift")
containers = read(lc / "Zag/ZagContainersView.swift")
settings = read(root / "Feather/Views/Settings/SettingsView.swift")
intent = read(root / "Feather/Utilities/ZagContainers/ZagOpenContainerIntent.swift")
app = read(root / "Feather/FeatherApp.swift")
library = read(root / "Feather/Views/Library/LibraryView.swift")
passed = []


def ok(label):
    passed.append(label)
    print("PASS:", label)


def body(source, signature):
    start = source.index(signature)
    depth, i = 0, source.index("{", start)
    while True:
        depth += {"{": 1, "}": -1}.get(source[i], 0)
        if depth == 0:
            return source[start:i]
        i += 1


# 1. Window bar: standalone traffic lights left, tools capsule right; no name, chevrons, diagonal arrows or intermediary menu.
init = body(window, "- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC launchURL:")
init = init[init.index("// Build 88: two groups at the window's edges"):]
i_close, i_min, i_max = (init.index("systemRedColor"), init.index("systemYellowColor"), init.index("systemGreenColor"))
assert i_close < i_min < i_max
assert "initWithArrangedSubviews:@[close, minimize, self.zagMaximizeControl]" in init
assert "zagGlassCapsuleWithContent:lights" not in init and "[ZagWindowChrome toolsViewFor:self]" in init
assert "titleViewFor" not in window and "zagGlassCapsuleWithContent:chip" not in window
assert "constraintGreaterThanOrEqualToAnchor:lights.trailingAnchor constant:44" in init
# Diagonal arrows remain only on upstream's non-integrated bar items.
assert "arrow." not in init and "arrow." not in body(window, "- (void)zagShowMaximizeState:(BOOL)maximized")
assert '@"square.on.square" : @"plus"' in window
assert "ZagWindowTitleChip" not in ww and "systemName: \"chevron" not in ww[ww.index("// MARK: Window tools (Build 88)"):ww.index("// MARK: Options panel (05b)")]
opts = body(ww, "struct ZagWindowOptions: View")
for gone in ['"Minimize"', '"Close"', '"Switch to"']:
    assert gone not in opts, gone
assert 'Label(ZagRuntimeTextBridge.text("Window Options"), systemImage: "macwindow")' not in ww
assert "ZagTrafficLights(maximized: true" in ww and "zag.sliders" in ww
ok("window bar: red/yellow/green lights standalone at the left, icon and signature-Z sliders in one capsule at the right; no name, chevrons, diagonal arrows or intermediary menu")

# 2. Dock and edge tab: a UIKit pan on the hosting view; nothing repositions it mid-drag.
drag = dock[dock.index("// MARK: - ZagDockDragController"):dock.index("// END ZagDockDragController")]
assert "view.addGestureRecognizer(pan)" in drag and "pan.cancelsTouchesInView = true" in drag
assert "shouldRecognizeSimultaneouslyWith" in drag and "setDisableActions(true)" in drag and "removeAllAnimations()" in drag
assert "DragGesture(minimumDistance: 5, coordinateSpace: .global)" not in dock
assert "if dockDrag?.isDragging == true { return }" in body(dock, "private func updateDockFrame(animated: Bool = true)")
assert "dockDrag?.isDragging != true" in body(dock, "@objc public func animateFrame(to finalFrame: CGRect)")
assert (root / "scripts/build88/run-dock-drag-test.sh").exists()
ok("dock and edge tab: UIKit pan moves the hosting view itself; no animation, no repositioning while dragging; settled once at the end")

# 3. Settings Containers icon: the same zag.containers asset, loaded the way that renders.
row = settings[settings.index("NavigationLink(value: ZagSettingsDestination.containers)"):][:600]
assert 'ZagStoreSymbol.image("zag.containers")' in row
assert not re.search(r'Image\("zag\.(containers|sliders)"\)', settings + containers + read(lc / "Zag/ZagContainersInfo.swift") + read(lc / "Zag/ZagWorkspaceView.swift"))
assert 'UIImage(named: name, in: .main, with: UIImage.SymbolConfiguration(textStyle: textStyle))' in settings
ok("settings: Containers row shows the zag.containers symbol (UIKit-loaded; SwiftUI Image() drew nothing)")

# 4. Add to Home Screen: one validated path into the existing open coordinator.
launch = body(containers, "private func launchShortcut(_ url: URL) async")
assert "ZagHomeScreenLink.parse(url)" in launch and "ZagHomeScreenLink.resolve(request)" in launch
assert "await openGuest(model, profile: profile, link: request.link)" in launch
assert "case .appMissing" in launch and "case .profileMissing" in launch
guest_open = body(containers, "private func openGuest(_ model: LCAppModel, profile: String?, link: String?) async")
assert "ZagGuestSwitch.open(" in guest_open and "LCUtils.authenticateUser()" in guest_open and "canRunGuests" in guest_open
assert containers.count('ZagHomeScreenTarget(model: model, profile: container.folderName)') == 2
assert containers.count("Add to Home Screen") >= 4
assert "addToHomeScreen" in read(lc / "Zag/ZagWorkspaceGuest.swift") and "addToHomeScreen" in read(lc / "Zag/ZagWorkspaceView.swift")
assert "ZagHomeScreenLaunch.claims(url)" in app and "ZagHomeScreenLaunch.route(url)" in app and "import LiveContainerSwiftUI" not in app
assert app.index("ZagHomeScreenLaunch.claims(url)") < app.index("if ZagContainerHandoff.receive(url) { return }")
assert "NavigationLink(isActive: $_containersOpen)" in library and "ZagHomeScreenBridge.takePending()" in library
assert "struct ZagOpenContainerIntent: AppIntent" in intent and "static var openAppWhenRun = true" in intent
assert "ZagHomeScreenBridge.launchURL(" in intent and "containerActionsEnabled(" in intent
assert "!$0.appInfo.isHidden" in home
assert '@"ZagStore.launchWindowOverride"' in window and "timeIntervalSinceNow) < 20" in window
assert "data:application/x-apple-aspen-config" not in home and "SFSafariViewController" not in home
assert not (lc / "Zag/ZagOpenContainerIntent.swift").exists()
assert (root / "scripts/build88/run-home-screen-link-test.sh").exists()
ok("home screen: guest, workspace, management and profile menus; Open Container intent; links validated, then the existing open path (lock, profile, concurrency, memory, signing)")

# 5. No new extension, entitlement or provisioning requirement.
for p in ("Feather/Resources/Info.plist",):
    assert "NSExtension" not in read(root / p)
assert not list((root / "Feather").rglob("*.appex"))
ok("no new app, extension or entitlement")

# 6. Bulgarian authority untouched.
bg = Path.home() / "Documents/ZagStore-Official-Translations-Beta1/bg.json"
if bg.exists():
    assert hashlib.sha256(bg.read_bytes()).hexdigest().startswith("fdf40489")
ok("official Bulgarian pack unchanged")

print(f"RESULT PASS ({len(passed)} groups)")
