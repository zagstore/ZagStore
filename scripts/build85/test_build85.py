#!/usr/bin/env python3
"""Build 85 source and behaviour checks. Usage: test_build85.py <repo root>.

Complements the compiled seal test (scripts/guest_bundle_seal_test.m, run by
test_runtime_security.py), the Build 84 suites and the native screen harness.
"""
import re
import sys
from pathlib import Path

root = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parents[2])
lc = root / "ZagContainers/LiveContainer"
zag = lc / "LiveContainerSwiftUI/Zag"
mt = lc / "LiveContainerSwiftUI/MultitaskSupport"
read = lambda p: Path(p).read_text()

workspace = read(zag / "ZagWorkspaceView.swift")
running = read(zag / "ZagWorkspaceRunning.swift")
guest = read(zag / "ZagWorkspaceGuest.swift")
window = read(zag / "ZagWorkspaceWindow.swift")
bridge = read(zag / "ZagWindowChromeBridge.swift")
memory = read(zag / "ZagWorkspaceMemory.swift")
runtime_memory = read(zag / "ZagRuntimeMemory.swift")
host = read(zag / "ZagHostLibrary.swift")
containers = read(zag / "ZagContainersView.swift")
runtime_bridge = read(zag / "ZagRuntimeWorkspaceBridge.swift")
decorated = read(mt / "DecoratedAppSceneViewController.m")
dock = read(mt / "MultitaskDockView.swift")
store_memory = read(root / "Feather/Views/Settings/ZagMemoryManagementView.swift")
passed = []


def ok(label):
    passed.append(label)
    print("PASS:", label)


# 1. Production views take real snapshots; artboard sample values live only in the harness.
for name, text in [("workspace", workspace), ("running", running), ("guest", guest), ("window", window), ("memory", memory)]:
    for sample in ["Notelet", "Pixel Forge", "Trailmap", "3.12 GB", "1.77 GB", "Airbrush"]:
        assert sample not in text, f"{name} view contains artboard sample {sample!r}"
harness = read(root / "scripts/build85/ZagScreensHarness.swift")
assert "Notelet" in harness and "Harness sample only" in harness
ok("artboard sample names and numbers appear only in the screen harness")

# 2. Measurements: comparison only with both kinds of real sample; no device RAM.
assert "if let with = snapshot.with, let without = snapshot.without" in memory
assert "A comparison appears once guests have started both with and without the increased limit." in memory
assert "physicalMemory" not in memory + store_memory + workspace + running
assert "os_proc_available_memory()" in store_memory and "bytes > 0 ? Int64(bytes) : nil" in store_memory
log = runtime_memory[runtime_memory.index("public enum ZagMemoryStartLog"):]
assert "guard bytes > 0 else { return }" in log and "LCLaunchDiagnostics.initialAvailableMemory(forPID: vc.pid)" in log
assert "if bytes > 0 { record(bytes, increasedLimit: runtimeHasIncreasedLimit); return }" in log
assert "ZagMemoryStartLog.recordLaunch(profile: folder)" in host
ok("memory: available memory from iOS, comparisons only from real guest-start samples of both kinds")

# 3. The six capability states come from files, profile and refusal ledger, not requests.
for state in ['"Requested"', '"Granted by Apple"', '"Refused by Apple"', '"Zag Store signed"', '"Runtime signed"', '"Runtime: next refresh"']:
    assert state in memory, state
assert "case .grantedNotSigned: .waiting" in store_memory and "case .active: .done" in store_memory
assert "ZagInstalledMemoryStatus.storeSignedEntitlements()" in store_memory
assert "ZagRuntimeMemory.installedRuntimeEntitlements()" in store_memory
assert "ZagMemoryCapabilityLedger().refusals" in store_memory
caps = read(root / "Feather/Utilities/FreeAccount/ZagMemoryCapabilities.swift")
assert '"INCREASED_MEMORY_LIMIT"' in caps and '"EXTENDED_VIRTUAL_ADDRESSING"' in caps
assert '"com.apple.developer.kernel.extended-virtual-addressing"' in caps
ok("memory: requested / granted / Store signed / runtime signed / awaiting refresh / refused read from real sources")

# 4. Unsafe data actions are disabled while any guest runs or starts.
assert len(re.findall(r"\.disabled\([^)]*dataLocked", guest)) >= 6
assert "snapshot.dataLocked = dataLocked" in containers
ok("guest data actions locked while a guest is running or starting")

# 5. Admission rules unchanged: at most two, different apps and profiles, memory hold.
adm = host[host.index("static func canAdmitAnother"):host.index("static func claimLaunch")]
assert "guests.count == 1" in adm and "guests[0].bundle != bundle" in adm and "guests[0].dataFolder != profile" in adm
assert "refusesAdditionalSessionNow" in adm and "concurrentMode" in adm
assert "sessionLimit: concurrent ? 2 : 1" in bridge
ok("admission: one guest, or two different apps with different profiles in concurrent mode; pressure hold kept")

# 6. Privacy: previews are drawn from the icon, never window snapshots.
for text in (workspace, running, window, bridge, runtime_bridge):
    for api in ("snapshotView", "drawHierarchy", "UIGraphicsImageRenderer", "renderInContext", "layer.render"):
        assert api not in text, api
assert "averageColor" in runtime_bridge
ok("session previews use the app icon colour; no guest screenshots are taken or kept")

# 7. Window controls: options panel, pill, snap preview, keyboard, recovery.
assert "- (void)zagShowOptions" in decorated and "ZagWindowChrome.showOptions(for: window)" in bridge   # Build 88: from the signature-Z sliders
assert "zagUpdateSnapHint:sender.state" in decorated and "[self zagSnapCandidate]" in decorated
assert "UIKeyboardWillChangeFrameNotification" in decorated and "UIKeyboardWillHideNotification" in decorated
assert "if (self.isMaximized || self.view.hidden" in decorated
assert "[ZagWindowChrome recoveryViewFor:self" in decorated
assert "lcAppUrlScheme" not in bridge or "livecontainer-launch" in bridge
ok("window: options panel, collapsible full-screen pill, snap preview, keyboard avoidance, recovery after iOS ends a guest")

# 8. Dock: integrated host draws the Zag rail with its own sizing.
assert "if dockManager.isIntegratedHost { ZagDockRailHost(dock: dockManager) } else { legacyDock }" in dock
assert "isCollapsed ? ZagDockMetrics.tabWidth : ZagDockMetrics.railWidth" in dock
assert "ZagDockMetrics.railHeight(count: apps.count)" in dock
ok("dock: expanded rail and collapsed edge tab sized by ZagDockMetrics")

# 9. Launch performance: same checks, overlapped work.
assert "early.group.wait()" in host and "defer { early.group.wait() }" in host
publish = host[host.index("private static func publish("):host.index("// MARK: Exclusive execution")]
assert publish.count("zagGuestBundleInventory(atPath: target.path") >= 2   # final re-check still runs
seal = read(lc / "LiveContainer/Tweaks/ZagGuestBundleSeal.m")
assert "now.st_dev != expected->st_dev || now.st_ino != expected->st_ino" in seal
assert "FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV" in seal and "is a symbolic link" in seal
assert "ZagSealWorkers = 4" in seal
ok("launch preparation: parallel hashing and overlapped inventories keep every integrity check")

print(f"RESULT PASS ({len(passed)} groups)")
