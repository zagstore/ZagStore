#!/usr/bin/env python3
"""Build 84: per-guest preferences, window geometry and launch timing.

Compiles the real ZagGuestPreferences.swift on macOS with a tiny LCAppModel
stub and exercises it against an isolated UserDefaults domain. Also checks,
statically, that these preferences never reach the sealed guest bundle or the
shared App Group, and that the Containers code keeps the Build 84 safety rules
(automatic backup refuses the update on failure; cache cleanup is limited to
Library/Caches and tmp and runs under profile maintenance)."""
from pathlib import Path
import subprocess, tempfile, re, os

root = Path(__file__).resolve().parent.parent
zag = root / "ZagContainers/LiveContainer/LiveContainerSwiftUI/Zag"
prefs = (zag / "ZagGuestPreferences.swift").read_text()
library = (zag / "ZagHostLibrary.swift").read_text()
chrome = (root / "ZagContainers/LiveContainer/LiveContainerSwiftUI/MultitaskSupport/DecoratedAppSceneViewController.m").read_text()

# Static: Store preferences only.
assert "UserDefaults(suiteName" not in prefs and "appGroup" not in prefs.lower(), "guest preferences must stay in Store defaults"
assert "write(to:" not in prefs and "createFile" not in prefs, "guest preferences must not write files"
print("PASS: guest preferences live only in Zag Store's own defaults")

# Static: automatic backup refuses the update when it fails.
i = library.index("backsUpBeforeUpdate(")
window = library[i:i + 2500]
assert "throw" in window, "a failed automatic backup must refuse the update"
# Static: cache cleanup scope and maintenance gate.
j = library.index("static func clearCaches(")
body = library[j:library.index("\n\t}\n", j)]
assert "beginProfileMaintenance" in body, "cache cleanup must run under profile maintenance"
assert body.count('for sub in ["Library/Caches", "tmp"] {') == 1, "cache cleanup must name exactly Library/Caches and tmp"
loop = body[body.index('for sub in ["Library/Caches", "tmp"]'):]
assert body.count("removeItem") == 1 and "removeItem" in loop, "nothing outside those folders may be removed"
assert "isSymbolicLink" in loop, "a symbolic-link cache folder must be skipped, not followed"
print("PASS: automatic backup refuses updates on failure; cache cleanup is limited and gated")

# Static: window geometry goes through the Store-side bridge only.
assert "ZagWindowGeometryBridge saveFrame:" in chrome and "NSUserDefaults" not in chrome.split("zagGeometryKey")[1][:4000]
assert "UIAccessibilityIsReduceTransparencyEnabled()" in chrome and "UIGlassEffect" in chrome and "@available(iOS 26.0, *)" in chrome
print("PASS: window chrome has glass, material and Reduce Transparency paths; geometry uses the Store bridge")

stub = '''
import Foundation
final class AppInfoStub { var relativeBundlePath: String? = "Demo.app"; func displayName() -> String? { "Demo" } }
@MainActor final class LCAppModel { let appInfo = AppInfoStub() }
'''
main = r'''
import Foundation
import CoreGraphics
// The test owns a unique defaults domain (its process name) and wipes it
// before and after, so nothing is left in the user's preferences.
let domain = ProcessInfo.processInfo.processName
UserDefaults.standard.removePersistentDomain(forName: domain)
defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
var failures = 0
func check(_ ok: Bool, _ what: String) { if ok { print("ok:", what) } else { failures += 1; print("FAIL:", what) } }

// Custom names: cleaned, bounded, removable.
ZagGuestPreferences.setCustomName("  My\nGame\u{0007}  ", for: "A.app")
check(ZagGuestPreferences.customName("A.app") == "MyGame", "control characters and newlines removed, trimmed")
ZagGuestPreferences.setCustomName(String(repeating: "x", count: 200), for: "A.app")
check(ZagGuestPreferences.customName("A.app")?.count == ZagGuestPreferences.maximumNameLength, "names are bounded")
ZagGuestPreferences.setCustomName("   ", for: "A.app")
check(ZagGuestPreferences.customName("A.app") == nil, "whitespace removes the custom name")
ZagGuestPreferences.setCustomName("x", for: "")
check(ZagGuestPreferences.customName("") == nil, "an empty bundle key is refused")

// Window frames: relative, validated, per-profile, forgettable.
let bounds = CGRect(x: 0, y: 20, width: 400, height: 800)
let frame = CGRect(x: 40, y: 120, width: 200, height: 400)
let rel = ZagGuestPreferences.WindowFrame.relative(frame, in: bounds, maximized: false)
check(rel != nil, "a frame inside the bounds converts")
let profile = UUID().uuidString
ZagGuestPreferences.setWindowFrame(rel, profile: profile)
let back = ZagGuestPreferences.windowFrame(profile: profile)?.rect(in: bounds) ?? .null
check(abs(back.minX - 40) < 0.01 && abs(back.minY - 120) < 0.01 && abs(back.width - 200) < 0.01, "a stored frame round-trips")
let rotated = ZagGuestPreferences.windowFrame(profile: profile)!.rect(in: CGRect(x: 0, y: 0, width: 800, height: 400))
check(rotated.maxX <= 800 && rotated.maxY <= 400, "a stored frame stays inside other bounds")
ZagGuestPreferences.setWindowFrame(rel, profile: "not-a-uuid")
check(ZagGuestPreferences.windowFrame(profile: "not-a-uuid") == nil, "only profile UUIDs are keys")
check(ZagGuestPreferences.WindowFrame(x: .nan, y: 0, width: 0.5, height: 0.5, maximized: false).validated() == nil, "non-finite values are refused")
check(ZagGuestPreferences.WindowFrame(x: 0.8, y: 0, width: 0.5, height: 0.5, maximized: false).validated() == nil, "frames beyond the unit square are refused")
check(ZagGuestPreferences.WindowFrame(x: 0, y: 0, width: 0.01, height: 0.5, maximized: false).validated() == nil, "degenerate frames are refused")
check(ZagGuestPreferences.WindowFrame.relative(CGRect(x: 900, y: 900, width: 10, height: 10), in: bounds, maximized: false) == nil, "a frame outside the bounds is refused")
UserDefaults.standard.set([profile: Data("garbage".utf8)], forKey: "ZagStore.containers.windowFrames")
check(ZagGuestPreferences.windowFrame(profile: profile) == nil, "corrupt stored geometry is ignored")
ZagGuestPreferences.setWindowFrame(rel, profile: profile)
ZagGuestPreferences.forgetProfile(profile)
check(ZagGuestPreferences.windowFrame(profile: profile) == nil, "deleting a profile forgets its geometry")

// Automatic backup flag.
ZagGuestPreferences.setBacksUpBeforeUpdate(true, for: "A.app")
check(ZagGuestPreferences.backsUpBeforeUpdate("A.app"), "backup before update can be enabled")
ZagGuestPreferences.forgetGuest("A.app")
check(!ZagGuestPreferences.backsUpBeforeUpdate("A.app"), "removing a guest forgets its preferences")

// Launch timing: measured samples only, bounded, median.
check(ZagLaunchTiming.median("B.app") == nil, "no samples, no figure")
for s in [3.0, 1.0, 2.0] { ZagLaunchTiming.record(s, bundle: "B.app") }
check(ZagLaunchTiming.median("B.app") == 2.0, "median of an odd count")
ZagLaunchTiming.record(4.0, bundle: "B.app")
check(ZagLaunchTiming.median("B.app") == 2.5, "median of an even count")
for bad in [-1.0, 0, .infinity, .nan, 9999] { ZagLaunchTiming.record(bad, bundle: "B.app") }
check(ZagLaunchTiming.samples("B.app").count == 4, "invalid durations are not recorded")
for _ in 0..<30 { ZagLaunchTiming.record(1.0, bundle: "B.app") }
check(ZagLaunchTiming.samples("B.app").count == ZagLaunchTiming.kept, "only the newest samples are kept")

UserDefaults.standard.removePersistentDomain(forName: domain)
print(failures == 0 ? "RESULT PASS" : "RESULT FAIL"); exit(failures == 0 ? 0 : 1)
'''
with tempfile.TemporaryDirectory() as tmp:
    Path(tmp, "stub.swift").write_text(stub)
    Path(tmp, "main.swift").write_text(main)
    import uuid
    name = "zag-guest-prefs-test-" + uuid.uuid4().hex
    exe = os.path.join(tmp, name)
    b = subprocess.run(["xcrun", "swiftc", "-swift-version", "5", str(zag / "ZagGuestPreferences.swift"), tmp + "/stub.swift", tmp + "/main.swift", "-o", exe],
                       capture_output=True, text=True)
    assert b.returncode == 0, b.stderr[-3000:]
    r = subprocess.run([exe], capture_output=True, text=True)
    left = Path.home() / "Library/Preferences" / (name + ".plist")
    subprocess.run(["defaults", "delete", name], capture_output=True)
    assert not left.exists() or left.unlink() is None
    assert r.returncode == 0 and "RESULT PASS" in r.stdout, r.stdout + r.stderr
print("PASS: custom names, per-profile window geometry, backup flag and launch timing")
