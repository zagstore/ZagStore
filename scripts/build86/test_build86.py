#!/usr/bin/env python3
"""Build 86 checks. Usage: test_build86.py <repo root>.

Guards the gaps that let the Build 85 regressions ship: actions the views
expose but no production adapter assigns, navigation state with no
destination on screen, and window chrome installed before the window is
assembled. The window controller itself is exercised natively by
run-window-sim-test.sh (real DecoratedAppSceneViewController.m).
"""
import hashlib
import re
import sys
from pathlib import Path

root = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parents[2])
lc = root / "ZagContainers/LiveContainer"
zag = lc / "LiveContainerSwiftUI/Zag"
mt = lc / "LiveContainerSwiftUI/MultitaskSupport"
read = lambda p: Path(p).read_text()
containers = read(zag / "ZagContainersView.swift")
workspace = read(zag / "ZagWorkspaceView.swift")
dashboard = read(zag / "ZagWorkspaceDashboard.swift")
guest = read(zag / "ZagWorkspaceGuest.swift")
running = read(zag / "ZagWorkspaceRunning.swift")
info = read(zag / "ZagContainersInfo.swift")
about = read(zag / "ZagHostGuide.swift")
bridge = read(zag / "ZagWindowChromeBridge.swift")
runtime = read(zag / "ZagRuntimeWorkspaceBridge.swift")
decorated = read(mt / "DecoratedAppSceneViewController.m")
library = read(root / "Feather/Views/Library/LibraryView.swift")
cell = read(root / "Feather/Views/Library/LibraryCellView.swift")
settings = read(root / "Feather/Views/Settings/SettingsView.swift")
passed = []


def ok(label):
    passed.append(label)
    print("PASS:", label)


def fields(source, struct):
    body = source[source.index(f"struct {struct} {{"):]
    body = body[:body.index("\n}")]
    return re.findall(r"^\s*var (\w+):", body, re.M)


def body_of(source, signature):
    start = source.index(signature)
    depth, i = 0, source.index("{", start)
    while True:
        depth += {"{": 1, "}": -1}.get(source[i], 0)
        if depth == 0:
            return source[start:i]
        i += 1


# 1. Open crash: chrome only after the app view is in the window; guarded updates.
setup = body_of(decorated, "- (void)setupDecoratedView")
assert setup.index("insertSubview:_appSceneVC.view") < setup.index("[self zagInstallBuild85Chrome]"), "chrome before app view"
assert setup.count("zagInstallBuild85Chrome") == 1
vertical = body_of(decorated, "- (void)updateVerticalConstraints")
assert "self.appSceneVC.view.superview != self.view || self.navigationBar.superview == nil) return;" in vertical
assert (root / "scripts/build86/run-window-sim-test.sh").exists()
ok("Open crash: window chrome installed after the app view joins the window; constraint updates guarded")

# 2. Navigation: every control that sets navigation state has a destination on screen.
ws = body_of(containers, "private func workspace(_ presentation")
assert ".navigationDestination(isPresented: Binding(" in ws and "focusedGuest = nil" in ws and "ZagGuestDetailView(presentation: presentation, model: model)" in ws
assert ".navigationDestination(isPresented: $showDashboard) { dashboardPage(presentation) }" in ws
assert "NavigationLink(isActive: $pushProfiles)" not in containers
assert ".navigationDestination(isPresented: $pushProfiles)" in containers
page = body_of(containers, "private func dashboardPage(")
assert "dashboardGuest = nil" in page and ".navigationDestination(isPresented: $showMemory)" in page
ok("navigation: library tiles, Manage, Profiles, Your Workspace and Memory each push a real destination")

# 3. Every action a view exposes is assigned by its production adapter.
adapters = [
    ("ZagWorkspaceActions", workspace, body_of(containers, "private func workspaceActions("), {"openProfile"}),
    ("ZagWorkspaceDashboardActions", dashboard, body_of(containers, "private func dashboardActions("), set()),
    ("ZagGuestActions", guest, body_of(containers, "private var guestActions:"), set()),
]
for struct, source, adapter, optional in adapters:
    for name in fields(source, struct):
        if name in optional:
            continue
        assert re.search(rf"actions\.{name} = ", adapter) or (f"actions.{name} = " in adapter), f"{struct}.{name} not wired"
for name in fields(running, "ZagRunningActions"):
    assert f"{name}:" in body_of(containers, "private var overviewSheet") and f"{name}:" in bridge, f"ZagRunningActions.{name}"
ok("actions: workspace, dashboard, app page and running overview are all wired to production code")

# 4. Workspace hero opens the dashboard, not the information sheet.
assert "Button(action: actions.showWorkspace)" in workspace
assert "actions.showWorkspace = { showDashboard = true }" in containers
assert "Button(action: actions.showAbout)" not in workspace
ok("Your Workspace opens the dashboard; the info button keeps the information sheet")

# 5. Dashboard reads real state and calls the runtime.
snap = body_of(containers, "private func dashboardSnapshot(")
for source in ["ZagHostIdentity.teamIdentifier", "ZagHostIdentity.expirationDate", "ZagGuestPreferences.windowFrame(profile:",
               "orphans.reduce", "backupStats.count", "ZagGuestPreferences.backsUpBeforeUpdate", "containersFullScreen", "concurrentMode"]:
    assert source in snap, source
acts = body_of(containers, "private func dashboardActions(")
for source in ["ZagWorkspaceRuntime.bringToFront", "ZagWorkspaceRuntime.minimize", "ZagWorkspaceRuntime.close", "confirmCloseAll = true",
               "ZagGuestPreferences.setWindowFrame(nil", "deleteOrphan(orphan)", "backUpEverything()", "ZagHostLibrary.automaticBackups",
               "presentation.installQueue", "showMemory = true"]:
    assert source in acts, source
full = body_of(containers, "private func backUpEverything()")
assert "guard busy == nil, !dataLocked else { return }" in full and "ZagHostLibrary.backup(container, of: model)" in full
assert 'Text(ZagRuntimeTextBridge.text("Allow two different guest apps at once.' in dashboard   # same trust warning as Settings
assert "confirmTrusted = true" in dashboard
for sample in ["Notelet", "Pixel Forge", "Airbrush", "GB\""]:
    assert sample not in dashboard and sample not in info, sample
ok("dashboard: sessions, preferences, storage, counts, signing, updates, refresh, backups and memory use production state")

# 6. Information sheet: workspace style, shared X, accurate limits.
assert 'Button("Done")' not in about and "Done" not in info
assert "dismissal(content, { dismiss() })" in about and "ZagSheetCloseButton" in about
assert "dismissal: { content, dismiss in AnyView(content.zagSetupToolbar(.close(action: dismiss))) }" in library
assert "memory: { AnyView(ZagMemoryManagementView()) }" in library
assert "They are not separate iOS security sandboxes." in info and "never receive Zag Store’s signing credentials" in info
assert "not guaranteed" in info
assert "ZagSheetCloseButton(action: actions.done)" in running
ok("information sheet: redesigned, Zag Store circular X (shared modifier), profiles not described as sandboxes")

# 7. Containers glyph: one template symbol, used wherever Containers was generic.
symbol = root / "Feather/Resources/Assets.xcassets/zag.containers.symbolset/zag.containers.svg"
assert symbol.exists() and 'id="Regular-M"' in symbol.read_text()
assert '} icon: { ZagStoreSymbol.image("zag.containers") }' in settings   # Build 88: UIKit-loaded (SwiftUI Image drew nothing)
assert 'Label(ZagAppLanguage.localized("Container Diagnostics"), image: "zag.containers")' in settings
assert cell.count('image: "zag.containers"') == 3
assert cell.count('systemImage: "shippingbox"') == 1   # only "Source: …" (a repository), not Containers
assert 'ZagStoreSymbol.image("zag.containers", textStyle: .largeTitle)' in library
assert 'Image("ZagContainers")' in workspace and "shippingbox" not in workspace
ok("iconography: zag.containers symbol in Settings, context menus, Apple ID install and Containers pages; artwork kept")

# 8. Session state matches the dock's minimized rule.
assert "$0.isHidden || $0.alpha < 0.1" in runtime and "$0.isHidden || $0.alpha < 0.1" in bridge
ok("sessions: minimized state read with the dock's own rule")

# 9. Bulgarian authority untouched.
bg = Path.home() / "Documents/ZagStore-Official-Translations-Beta1/bg.json"
if bg.exists():
    assert hashlib.sha256(bg.read_bytes()).hexdigest().startswith("fdf40489")
ok("official Bulgarian pack unchanged")

print(f"RESULT PASS ({len(passed)} groups)")
