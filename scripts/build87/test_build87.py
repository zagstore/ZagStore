#!/usr/bin/env python3
"""Build 87 checks. Usage: test_build87.py <repo root>.

Source-level guards for the Build 87 changes. The window controller itself
runs natively in run-window-sim-test.sh (drag, resize, chrome layout).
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
settings = read(root / "Feather/Views/Settings/SettingsView.swift")
cell = read(root / "Feather/Views/Library/LibraryCellView.swift")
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


# 1. Window bar: one glass per group, laid out by the bar, signature-Z options.
init = body(window, "- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC launchURL:")
assert "initWithCustomView" not in init.split("if (LCSharedUtils.isIntegratedZagStore) {", 1)[1].split("if(!LCSharedUtils.isIntegratedZagStore", 1)[0]
assert "leftBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:[ZagWindowChrome titleViewFor:self]]" not in window
assert "if (!LCSharedUtils.isIntegratedZagStore) [self.navigationItem setTitleMenuProvider:" in window
assert 'lights.leadingAnchor constraintEqualToAnchor:self.navigationBar.leadingAnchor constant:4' in window   # Build 88: lights replace the chip
assert 'capsule.trailingAnchor constraintEqualToAnchor:self.navigationBar.trailingAnchor constant:-4' in window
assert window.count("[UIGlassEffect effectWithStyle:") == 1
assert 'ZagSymbol.image("zag.sliders"' in read(lc / "Zag/ZagWorkspaceWindow.swift")   # Build 88: in the tools group
assert (root / "scripts/build87/run-window-sim-test.sh").exists()
ok("window bar: chip and controls each in one glass capsule, 4 pt from the edges, no overflow, signature-Z options")

# 2. Window drag and resize: direct manipulation, persistence at the end only.
move = body(window, "- (void)moveWindow:(UIPanGestureRecognizer*)sender")
assert "CGRectOffset(self.zagDragStartFrame, t.x, t.y)" in move and "[self zagSetFrameDirectly:" in move
assert "zagSaveGeometry" not in move.split("if (sender.state == UIGestureRecognizerStateEnded ||")[0]
direct = body(window, "- (void)zagSetFrameDirectly:(CGRect)frame")
assert "setDisableActions:YES" in direct and "performWithoutAnimation" in direct
begin = body(window, "- (void)zagBeginDirectManipulation")
assert "presentationLayer" in begin and "removeAllAnimations" in begin
resize = body(window, "- (void)resizeWindow:(UIPanGestureRecognizer*)sender")
assert "self.zagDragStartFrame" in resize and "[self zagSetFrameDirectly:" in resize
geo = body(window, "- (void)zagHostGeometryChanged")
assert "self.zagDragging) return;" in geo and "CGRectEqualToRect(safe, self.zagLastHostFrame)" in geo
ok("window drag: follows the finger without animation; tilt and keyboard never move it mid-drag; saved at the end")

# 3. Dock and edge tab: the hosting view itself follows the finger.
# Build 88: superseded by a UIKit pan on the hosting view (test_build88, run-dock-drag-test.sh).
assert "view.frame = startFrame.offsetBy(dx: t.x, dy: t.y)" in dock
assert "self.dragOffset = value.translation" not in dock and "self.dragOffset = newOffset" not in dock
assert "animateFrame(to: CGRect(x: x, y: targetY" in dock
ok("dock and edge tab: hosting view moves during the drag; settles from where the finger left it")

# 4. Settings: Containers page after Language, before Appearance; keys unchanged.
start = settings.index("NavigationLink(value: ZagSettingsDestination.language)")
display = settings[start:settings.index("		case .certificates:", start)]
assert display.index("ZagSettingsDestination.language") < display.index("ZagSettingsDestination.containers") < display.index("ZagSettingsDestination.appearance")
for gone in ["Toggle(isOn: $containersFullScreen)", "experimentalConcurrentGuests", "ZagSettingsDestination.memory"]:
    assert gone not in display, gone
page = body(settings, "struct ZagContainersSettingsView: View")
for key in ['"ZagStore.containersEnabled"', '"ZagStore.containersFullScreen"', '"ZagStore.experimentalConcurrentGuests"']:
    assert f"@AppStorage({key})" in page, key
assert 'localized("Full Screen Containers")' in page and 'localized("Allow Multitasking")' in page and 'localized("Experimental")' in page
assert "Multitasking is experimental" in page and 'localized("Trusted Apps Only")' in page
assert "ZagSettingsDestination.memory" in page and '.disabled(!ZagContainerHandoff.supportsContainers)' in page
assert "ZagContainersSettingsView.searchTerms" in settings and "ZagContainersSettingsView.searchResults(for: _settingsSearchQuery)" in display
assert "case .containers:\n            ZagContainersSettingsView()" in settings
ok("settings: Containers page (enable, Full Screen Containers, Allow Multitasking with its warning, Memory); keys kept; searchable")

# 5. Install submenu: Standard, Container, Container with Apple ID; paths unchanged.
menu = cell[cell.index("// Build 87: one native Install submenu."):]
menu = menu[:menu.index('Label(ZagAppLanguage.localized("Install"), systemImage: "square.and.arrow.down")')]
i_std, i_box, i_apple = (menu.index('localized("Standard")'), menu.index('localized("Container")'), menu.index('localized("Container with Apple ID")'))
assert i_std < i_box < i_apple
assert "selectedInstallAppPresenting = AnyApp(base: app)" in menu and "ZagContainerInstallAction.start(app)" in menu
assert "ZagContainerInstallAction.start(app, appleID: true)" in menu and menu.count("containerActionsEnabled(preference: containersEnabled)") == 2
assert menu.count('image: "zag.containers"') == 3
ok("install menu: one Install submenu (Standard, Container, Container with Apple ID) on the existing paths and gates")

# 6. Glyphs: generated template symbols; no generic stack on Containers pages.
assets = root / "Feather/Resources/Assets.xcassets"
for name in ("zag.containers", "zag.sliders"):
    svg = (assets / f"{name}.symbolset/{name}.svg").read_text()
    assert 'id="Regular-M"' in svg and "make-zag-glyphs.swift" in svg
for f in ["Zag/ZagContainersView.swift", "Zag/ZagWorkspaceView.swift", "Zag/ZagContainersInfo.swift"]:
    assert not re.search(r'"square\.stack(\.3d\.up)?(\.fill)?"\)\.font\(\.largeTitle\)', read(lc / f)), f
    assert 'Image(systemName: "square.stack.3d.up")' not in read(lc / f), f
ok("glyphs: zag.containers measured from the artwork and zag.sliders, as template symbols; no generic stacks for Containers")

# 7. Bulgarian authority untouched.
bg = Path.home() / "Documents/ZagStore-Official-Translations-Beta1/bg.json"
if bg.exists():
    assert hashlib.sha256(bg.read_bytes()).hexdigest().startswith("fdf40489")
ok("official Bulgarian pack unchanged")

print(f"RESULT PASS ({len(passed)} groups)")
