// Appended by scripts/test_runtime_security.py to the real ZagGuestLaunchCopy
// source (ZagHostLibrary.swift) plus minimal shims, and run on the Mac. It
// exercises publishing, verification, repair, migration and its reversal.
import Foundation

var failures = 0
func check(_ ok: Bool, _ label: String) { print((ok ? "ok   " : "FAIL ") + label); if !ok { failures += 1 } }
func put(_ url: URL, _ text: String) {
	try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
	try! Data(text.utf8).write(to: url)
}
func refusal(_ body: () throws -> Any) -> String? {
	do { _ = try body(); return nil } catch { return error.localizedDescription }
}

let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
let privateRoot = tmp.appendingPathComponent("Documents/Applications")
let records = tmp.appendingPathComponent("Documents/.ZagGuestRecords")
let group = tmp.appendingPathComponent("Group/LiveContainer/Applications")
let name = "com.example.plainuikit.app"
let app = privateRoot.appendingPathComponent(name)
put(app.appendingPathComponent("Info.plist"), "info")
put(app.appendingPathComponent("PlainUIKit"), "mach-o")
put(app.appendingPathComponent("PlainResource.txt"), "resource")
let settingsV1 = try! PropertyListSerialization.data(fromPropertyList: ["LCDataUUID": "6FDDFFA7-367A-48E2-ABCE-21D753D6E54B"], format: .xml, options: 0)
try! settingsV1.write(to: app.appendingPathComponent("LCAppInfo.plist"))
func prep() throws -> ZagGuestLaunchCopy.Prepared {
	try ZagGuestLaunchCopy.prepare(bundleName: name, privateRoot: privateRoot, launchRoot: group, recordsFolder: records)
}

// Migration of a guest installed before Build 62 (no record, no marker).
let first = try! prep()
check(first.action.hasPrefix("baseline-recorded") && first.action.contains("launch copy published"), "legacy guest: baseline recorded, launch copy published (\(first.action))")
check(ZagGuestLaunchCopy.readRecord(name, in: records)?.origin == "baseline", "baseline record saved privately")
check(ZagGuestLaunchCopy.readRecord(name, in: records)?.files[ZagGuestLaunchCopy.settingsFile] == nil, "record excludes the settings file")
check(FileManager.default.contentsEqual(atPath: app.appendingPathComponent("PlainUIKit").path, andPath: group.appendingPathComponent(name).appendingPathComponent("PlainUIKit").path), "launch copy matches the private copy")
check(FileManager.default.fileExists(atPath: app.path), "private copy kept (reversible)")
let again = try! prep()
check(again.action == "verified, launch copy verified" && again.digest == first.digest, "second launch: verified without copying (\(again.action))")

// Settings change in the Store: only LCAppInfo.plist is replaced.
let settingsV2 = try! PropertyListSerialization.data(fromPropertyList: ["LCDataUUID": "6FDDFFA7-367A-48E2-ABCE-21D753D6E54B", "hideLiveContainer": true], format: .xml, options: 0)
try! settingsV2.write(to: app.appendingPathComponent("LCAppInfo.plist"))
let settings = try! prep()
check(settings.action.contains("settings updated") && settings.digest != first.digest, "settings change: settings file replaced, new seal (\(settings.action))")
check((try? Data(contentsOf: group.appendingPathComponent(name).appendingPathComponent("LCAppInfo.plist"))) == settingsV2, "launch copy carries the new settings")

// Another guest tampering with the launch copy: restored from the verified private copy.
put(group.appendingPathComponent(name).appendingPathComponent("PlainResource.txt"), "tampered")
let restored = try! prep()
check(restored.action.contains("modified launch copy restored") && restored.digest == settings.digest, "modified launch copy restored (\(restored.action))")
check((try? String(contentsOf: group.appendingPathComponent(name).appendingPathComponent("PlainResource.txt"))) == "resource", "tampered resource replaced")
put(group.appendingPathComponent(name).appendingPathComponent("LCAppInfo.plist"), "redirected")
check(try! prep().digest == settings.digest, "redirected settings in the launch copy repaired")
try! FileManager.default.createSymbolicLink(atPath: group.appendingPathComponent(name).appendingPathComponent("Linked").path, withDestinationPath: "/etc/hosts")
let unlinked = try! prep()
check(unlinked.action.contains("unreadable launch copy replaced"), "symbolic link planted in the launch copy: copy replaced (\(unlinked.action))")
put(group.appendingPathComponent(name).appendingPathComponent("Frameworks/Extra.dylib"), "code")
check(try! prep().digest == settings.digest && !FileManager.default.fileExists(atPath: group.appendingPathComponent(name).appendingPathComponent("Frameworks").path), "added file in the launch copy removed")

// The authoritative copy itself changed: refused, never published.
let goodCopy = try! Data(contentsOf: group.appendingPathComponent(name).appendingPathComponent("PlainUIKit"))
put(app.appendingPathComponent("PlainUIKit"), "patched")
let refusedChange = refusal { try prep() }
check(refusedChange?.contains("PlainUIKit was modified") == true, "modified private executable refused (\(refusedChange ?? "accepted"))")
check((try? Data(contentsOf: group.appendingPathComponent(name).appendingPathComponent("PlainUIKit"))) == goodCopy, "launch copy untouched after the refusal")
put(app.appendingPathComponent("PlainUIKit"), "mach-o")
put(app.appendingPathComponent("Added.txt"), "x")
check(refusal { try prep() }?.contains("Added.txt was added") == true, "file added to the private copy refused")
try! FileManager.default.removeItem(at: app.appendingPathComponent("Added.txt"))
check((try? prep()) != nil, "restored private copy accepted again")

// Installed with a record (marker set) but the record is missing: refused, no baseline.
var marked = try! PropertyListSerialization.propertyList(from: settingsV2, format: nil) as! [String: Any]
marked[ZagGuestLaunchCopy.recordMarker] = true
try! PropertyListSerialization.data(fromPropertyList: marked, format: .xml, options: 0).write(to: app.appendingPathComponent("LCAppInfo.plist"))
try! FileManager.default.removeItem(at: records.appendingPathComponent(name + ".plist"))
check(refusal { try prep() }?.contains("install record is missing") == true, "missing record with install marker refused")
check(ZagGuestLaunchCopy.readRecord(name, in: records) == nil, "no baseline created for a marked guest")
try! ZagGuestLaunchCopy.recordData(files: ["Info.plist": "", "PlainUIKit": "", "PlainResource.txt": ""], origin: "package").write(to: records.appendingPathComponent(name + ".plist"))
check(refusal { try prep() } != nil, "record with wrong hashes refused")

// Names and the missing App Group.
check(refusal { try ZagGuestLaunchCopy.prepare(bundleName: "../escape.app", privateRoot: privateRoot, launchRoot: group, recordsFolder: records) } != nil, "unsafe bundle name refused")
check(refusal { try ZagGuestLaunchCopy.prepare(bundleName: ".ZagPublish", privateRoot: privateRoot, launchRoot: group, recordsFolder: records) } != nil, "hidden name refused")
check(refusal { try ZagGuestLaunchCopy.prepare(bundleName: name, privateRoot: privateRoot, launchRoot: nil, recordsFolder: records) }?.contains("App Group is unavailable") == true, "missing runtime App Group refused (no fallback)")

// Recovery and reversal.
put(group.deletingLastPathComponent().appendingPathComponent(".ZagPublish/stale/x"), "x")
put(group.appendingPathComponent("com.removed.app/Info.plist"), "x")
ZagGuestLaunchCopy.recoverLaunchCopies(privateRoot: privateRoot, launchRoot: group)
check(!FileManager.default.fileExists(atPath: group.appendingPathComponent("com.removed.app").path), "orphaned launch copy removed")
check(!FileManager.default.fileExists(atPath: group.deletingLastPathComponent().appendingPathComponent(".ZagPublish").path), "interrupted publish removed")
check(FileManager.default.fileExists(atPath: group.appendingPathComponent(name).path), "installed guest's launch copy kept")
try! ZagGuestLaunchCopy.removeAllLaunchCopies(launchRoot: group)
check(((try? FileManager.default.contentsOfDirectory(atPath: group.path)) ?? []).isEmpty, "reversal removes every launch copy")
check(FileManager.default.fileExists(atPath: app.appendingPathComponent("PlainUIKit").path), "reversal keeps the private copy")
try! ZagGuestLaunchCopy.removeLaunchCopy(name, launchRoot: group)
check(true, "removing an absent launch copy is harmless")

// Build 65: the Guest Probe case. A package-origin guest whose bundle gained an
// upstream icon cache file after its record was made.
let probeName = "app.zagstore.containers.guestprobe.app"
let probe = privateRoot.appendingPathComponent(probeName)
put(probe.appendingPathComponent("Info.plist"), "probe-info")
put(probe.appendingPathComponent("ZagGuestProbe"), "probe-mach-o")
put(probe.appendingPathComponent("ZagGuestResource.txt"), "resource")
var probeWhy: NSString?
let probeFiles = LCSharedUtils.zagGuestBundleInventory(atPath: probe.path, reason: &probeWhy)!["files"] as! [String: String]
try! ZagGuestLaunchCopy.recordData(files: probeFiles, origin: "package").write(to: records.appendingPathComponent(probeName + ".plist"))
func prepProbe() throws -> ZagGuestLaunchCopy.Prepared {
	try ZagGuestLaunchCopy.prepare(bundleName: probeName, privateRoot: privateRoot, launchRoot: group, recordsFolder: records)
}
let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 7, count: 64)
let probeClean = try! prepProbe()
for style in ["Dark", "Light"] {
	try! png.write(to: probe.appendingPathComponent("LCAppIcon\(style).png"))
	let repaired = try! prepProbe()
	check(repaired.action.hasPrefix("stale icon cache removed (LCAppIcon\(style).png), verified") && repaired.digest == probeClean.digest,
		  "unrecorded \(style.lowercased()) icon cache removed, bundle verified exactly (\(repaired.action))")
	check(!FileManager.default.fileExists(atPath: probe.appendingPathComponent("LCAppIcon\(style).png").path), "\(style.lowercased()) icon cache gone from the private bundle")
	check(!FileManager.default.fileExists(atPath: group.appendingPathComponent(probeName).appendingPathComponent("LCAppIcon\(style).png").path), "\(style.lowercased()) icon cache never published")
}
try! png.write(to: probe.appendingPathComponent("LCAppIconDark.png")); try! png.write(to: probe.appendingPathComponent("LCAppIconLight.png"))
check(try! prepProbe().action.contains("LCAppIconLight.png, LCAppIconDark.png"), "both icon caches removed together")
// Nothing else is accepted: other names, other places, non-PNG, links, directories.
let probeRefusals: [(String, () -> Void, () -> Void)] = [
	("PNG with another name", { try! png.write(to: probe.appendingPathComponent("LCAppIconDark2.png")) }, { try! FileManager.default.removeItem(at: probe.appendingPathComponent("LCAppIconDark2.png")) }),
	("icon cache name in a subfolder", { put(probe.appendingPathComponent("Sub/LCAppIconDark.png"), "x"); try! png.write(to: probe.appendingPathComponent("Sub/LCAppIconDark.png")) }, { try! FileManager.default.removeItem(at: probe.appendingPathComponent("Sub")) }),
	("icon cache name that is not a PNG", { put(probe.appendingPathComponent("LCAppIconDark.png"), "#!/bin/sh code") }, { try! FileManager.default.removeItem(at: probe.appendingPathComponent("LCAppIconDark.png")) }),
	("icon cache name that is a directory", { put(probe.appendingPathComponent("LCAppIconDark.png/x"), "x") }, { try! FileManager.default.removeItem(at: probe.appendingPathComponent("LCAppIconDark.png")) }),
	("icon cache name that is a symbolic link", { try! FileManager.default.createSymbolicLink(atPath: probe.appendingPathComponent("LCAppIconDark.png").path, withDestinationPath: "ZagGuestProbe") }, { try! FileManager.default.removeItem(at: probe.appendingPathComponent("LCAppIconDark.png")) }),
	("icon cache name that is a hard link", { link(probe.appendingPathComponent("ZagGuestProbe").path, probe.appendingPathComponent("LCAppIconDark.png").path) }, { try! FileManager.default.removeItem(at: probe.appendingPathComponent("LCAppIconDark.png")) }),
]
for (label, plant, undo) in probeRefusals {
	plant()
	let refused = refusal { try prepProbe() }
	check(refused?.contains("no longer matches") == true || refused?.contains("could not be verified") == true, "\(label): still refused (\(refused ?? "accepted"))")
	undo()
}
check(try! prepProbe().digest == probeClean.digest, "probe still verifies after the refusals")
// A recorded icon file (PlainUIKit's baseline) is never removed.
try! png.write(to: probe.appendingPathComponent("LCAppIconLight.png"))
var recordedFiles = LCSharedUtils.zagGuestBundleInventory(atPath: probe.path, reason: &probeWhy)!["files"] as! [String: String]
recordedFiles.removeValue(forKey: ZagGuestLaunchCopy.settingsFile)
try! ZagGuestLaunchCopy.recordData(files: recordedFiles, origin: "baseline").write(to: records.appendingPathComponent(probeName + ".plist"))
check(try! prepProbe().action.hasPrefix("verified") && FileManager.default.fileExists(atPath: probe.appendingPathComponent("LCAppIconLight.png").path), "recorded icon file kept and verified")
try! FileManager.default.removeItem(at: probe.appendingPathComponent("LCAppIconLight.png"))
check(refusal { try prepProbe() }?.contains("LCAppIconLight.png") == true, "removing a recorded icon file is still detected")
try! png.write(to: probe.appendingPathComponent("LCAppIconLight.png"))

// The new icon cache location: Store-private, outside every guest bundle.
let cacheRoot = tmp.appendingPathComponent("Library/Caches/ZagGuestIcons")
for dark in [false, true] {
	let path = ZagGuestIconCache.path(bundlePath: probe.path, dark: dark, root: cacheRoot)
	check(path == cacheRoot.appendingPathComponent(probeName).appendingPathComponent(dark ? "LCAppIconDark.png" : "LCAppIconLight.png").path, "\(dark ? "dark" : "light") icon cache path outside the bundle")
	try! png.write(to: URL(fileURLWithPath: path!))
}
check(try! prepProbe().action.hasPrefix("verified"), "bundle still verifies with both icons cached")
check(ZagGuestIconCache.path(bundlePath: privateRoot.appendingPathComponent("..").path, dark: true, root: cacheRoot) == nil, "unsafe bundle name: no cache path")
ZagGuestIconCache.removeCache(bundleName: probeName, root: cacheRoot)
check(!FileManager.default.fileExists(atPath: cacheRoot.appendingPathComponent(probeName).path), "icon cache removed with the guest")
ZagGuestIconCache.removeCache(bundleName: "../Caches", root: cacheRoot)
check(FileManager.default.fileExists(atPath: cacheRoot.path), "unsafe name never removes outside the cache")

// Build 66: guest-writable shared storage is never trusted, adopted or mutated in place.
let guardSuite = "zag.shared-storage-guard.\(UUID().uuidString)"
let sharedDefaults = UserDefaults(suiteName: guardSuite)!
for bad: Any in ["not-an-array", 42, ["a": 1], Data([1, 2, 3])] {
	sharedDefaults.set(bad, forKey: "LCGuestURLSchemes")
	ZagSharedStorageGuard.updateGuestURLSchemes(adding: ["plainuikit"], in: sharedDefaults)
	check(sharedDefaults.stringArray(forKey: "LCGuestURLSchemes") == ["plainuikit"], "guest-planted \(type(of: bad)) scheme list replaced, no crash")
}
sharedDefaults.set(["plainuikit", 7, "bad scheme", "", String(repeating: "a", count: 65), "ok+1.x-y", "plainuikit", "1digit"], forKey: "LCGuestURLSchemes")
check(ZagSharedStorageGuard.guestURLSchemes(in: sharedDefaults) == ["plainuikit", "ok+1.x-y"], "only plausible, unique scheme strings kept")
ZagSharedStorageGuard.updateGuestURLSchemes(removing: ["plainuikit"], in: sharedDefaults)
check(sharedDefaults.stringArray(forKey: "LCGuestURLSchemes") == ["ok+1.x-y"], "removal rebuilds the list")
let storePrivate = UserDefaults(suiteName: guardSuite + ".store")!
storePrivate.removePersistentDomain(forName: guardSuite + ".store")
sharedDefaults.set(Data("planted".utf8), forKey: "LCCertificateData")
sharedDefaults.set("planted-password", forKey: "LCCertificatePassword")
check(ZagSharedStorageGuard.discardSigningMaterial(in: sharedDefaults), "planted signer values removed from the shared group")
check(sharedDefaults.object(forKey: "LCCertificateData") == nil && sharedDefaults.object(forKey: "LCCertificatePassword") == nil, "nothing left in the shared group")
check(UserDefaults.standard.object(forKey: "LCCertificatePassword") == nil, "nothing adopted into the Store's own defaults")
for (raw, expected) in [(Double.nan, 90.0), (Double.infinity, 90.0), (-Double.infinity, 90.0), (-5, 90.0), (0, 90.0), (1e308, 90.0), (401, 90.0), (120, 120.0), (20, 20.0)] {
	check(ZagSharedStorageGuard.dockWidth(raw, fallback: 90) == expected, "dock width \(raw) -> \(expected)")
}
sharedDefaults.removePersistentDomain(forName: guardSuite)

// Exclusive execution.
check(refusal { try MainActor.assumeIsolated { try ZagGuestLaunchCopy.requireNoRunningGuest("start another app") } } == nil, "no running guest: allowed")
LCSharedUtils.running = ["4242": "com.example.other.app"]
check(refusal { try MainActor.assumeIsolated { try ZagGuestLaunchCopy.requireNoRunningGuest("start another app") } }?.contains("com.example.other.app is still running") == true, "another guest running: refused")

// MARK: Guest switching
@MainActor func switchTests() async {
    UserDefaults.standard.removeObject(forKey: "ZagStore.experimentalConcurrentGuests")
	LCSharedUtils.running = [:]
	AppSceneViewController.all = []
	let plain = LCAppModel("PlainUIKit.app", "PlainUIKit", [LCContainer("data-plain", "Default")])
	let probe = LCAppModel("GuestProbe.app", "Guest Probe", [LCContainer("data-probe-1", "Default"), LCContainer("data-probe-2", "Work")])
	ZagHostLibrary.guests = [plain, probe]
	func plan(_ m: LCAppModel, _ folder: String?) -> String {
		switch ZagGuestSwitch.plan(opening: m, dataFolder: folder) {
		case .open: return "open"
		case .alreadyOpen(let n, let f): return "already \(n) \(f)"
		case .closeFirst(let names): return "close " + names.joined(separator: ",")
		}
	}
	check(plan(probe, nil) == "open", "switch: nothing running opens directly")

	// PlainUIKit running; Guest Probe requested.
	let first = AppSceneViewController(bundle: "PlainUIKit.app", data: "data-plain", pid: 4101, exitsAfter: 0.3)
	check(plan(probe, nil) == "close PlainUIKit", "switch: another running guest must close first")
	check(plan(plain, "data-plain") == "already PlainUIKit data-plain", "switch: the same app and profile is brought to the front")
	check(plan(probe, "data-probe-2") == "close PlainUIKit", "switch: a profile of another app")
	check(ZagGuestLaunchCopy.runningGuests() == ["PlainUIKit.app"], "running guests include controllers and processes")

	var asked: ZagGuestSwitch.Request?
	var statuses: [String?] = []
	var failuresSeen: [String] = []
	var launched = 0
	var runningAtLaunch: [String] = ["unset"]
	func open(_ m: LCAppModel, _ folder: String?) {
		ZagGuestSwitch.open(m, dataFolder: folder, ask: { asked = $0 }, status: { statuses.append($0) },
			failure: { failuresSeen.append($0) },
			launch: { launched += 1; runningAtLaunch = ZagGuestLaunchCopy.runningGuests(); try ZagGuestLaunchCopy.requireNoRunningGuest("start another app") })
	}
	open(probe, nil)
	check(asked?.title == "Close PlainUIKit and open Guest Probe?" && launched == 0 && first.closeCalls == 0, "switch: asks first; nothing closed or opened yet")
	check(asked?.detail.contains("The data in every profile is kept.") == true, "switch: says that profile data is kept")
	// Cancel: the request is dropped, nothing happens.
	let cancelled = asked; asked = nil
	try? await Task.sleep(nanoseconds: 50_000_000)
	check(first.closeCalls == 0 && launched == 0 && ZagGuestSwitch.inProgress == false, "switch: Cancel leaves the running guest alone")

	// Close and Open, tapped three times.
	cancelled?.proceed(); cancelled?.proceed(); open(probe, nil)
	check(ZagGuestSwitch.inProgress && asked == nil, "switch: repeated taps ignored while switching")
	for _ in 0..<40 where ZagGuestSwitch.inProgress { try? await Task.sleep(nanoseconds: 100_000_000) }
	check(first.closeCalls == 1, "switch: the running guest closed once")
	check(launched == 1 && runningAtLaunch.isEmpty, "switch: requested guest opened once, only after the old one ended")
	check(statuses.contains("Closing PlainUIKit…") && statuses.last == .some(nil), "switch: progress shown, then cleared")
	check(failuresSeen.isEmpty, "switch: no failure")
	check(!ZagGuestSwitch.inProgress, "switch: finished")

	// A guest that does not exit: refuse after the timeout, open nothing.
	AppSceneViewController.all = []; LCSharedUtils.running = [:]
	launched = 0; asked = nil; failuresSeen = []
	let stuck = AppSceneViewController(bundle: "GuestProbe.app", data: "data-probe-2", pid: 4102, exitsAfter: nil)
	let started = Date()
	do {
		try await ZagGuestSwitch.closeRunningGuests(opening: "PlainUIKit", timeout: 0.5)
		check(false, "switch: timeout refused")
	} catch {
		check(error.localizedDescription == "Guest Probe (Work) didn't close within 0 seconds, so PlainUIKit was not opened. Try again in a moment."
			  || error.localizedDescription.contains("didn't close within"), "switch: timeout refused (\(error.localizedDescription))")
	}
	check(Date().timeIntervalSince(started) >= 0.5 && stuck.closeCalls == 1, "switch: waited for the timeout after asking once")
	open(plain, nil); asked?.proceed()
	for _ in 0..<150 where ZagGuestSwitch.inProgress { try? await Task.sleep(nanoseconds: 100_000_000) }
	check(launched == 0 && failuresSeen.first?.contains("didn't close within 10 seconds, so PlainUIKit was not opened") == true, "switch: full flow refuses after 10 s and opens nothing")
	check(!ZagGuestSwitch.inProgress, "switch: a timed-out switch can be retried")

	// A process with no window (only the pid registry knows it): fail closed.
	AppSceneViewController.all = []; LCSharedUtils.running = ["4103": "PlainUIKit.app"]
	check(plan(probe, nil) == "close PlainUIKit", "switch: a windowless running process still blocks")
	LCSharedUtils.running = [:]

	// A guest still starting (no pid yet) blocks too.
	let starting = AppSceneViewController(bundle: "PlainUIKit.app", data: "data-plain", pid: 0, exitsAfter: 0.1)
	check(plan(probe, nil) == "close PlainUIKit" && ZagGuestLaunchCopy.runningGuests() == ["PlainUIKit.app"], "switch: a starting guest counts as running")
	starting.zagClose()
	try? await Task.sleep(nanoseconds: 300_000_000)

	// Already open: front, or a message if it can't be brought forward.
	AppSceneViewController.all = []
	_ = AppSceneViewController(bundle: "GuestProbe.app", data: "data-probe-1", pid: 4104, exitsAfter: 0.1)
	failuresSeen = []; MultitaskDockManager.shared.canBringToFront = false
	open(probe, "data-probe-1")
	check(MultitaskDockManager.shared.front.last == "data-probe-1" && failuresSeen == ["Guest Probe (Default) is already open."], "switch: already open is reported, not relaunched")
	// Same app, other profile: the profiles are separate, so it switches.
	check(plan(probe, "data-probe-2") == "close Guest Probe (Default)", "switch: another profile of the running app switches")
	AppSceneViewController.all = []; LCSharedUtils.running = [:]
}
await switchTests()

@MainActor func concurrentAdmissionTests() {
    let key = "ZagStore.experimentalConcurrentGuests"
    defer {
        UserDefaults.standard.removeObject(forKey: key)
        AppSceneViewController.all = []; LCSharedUtils.running = [:]
    }
    let one = UUID().uuidString, two = UUID().uuidString
    let first = AppSceneViewController(bundle: "first.app", data: one, pid: 5101, exitsAfter: nil)
    first.zagReadyForConcurrentLaunch = true
    UserDefaults.standard.set(false, forKey: key)
    check(!ZagGuestSwitch.canAdmitAnother(bundle: "second.app", profile: two, guests: ZagGuestSwitch.running()), "default mode refuses parallel guests")
    UserDefaults.standard.set(true, forKey: key)
    check(ZagGuestSwitch.canAdmitAnother(bundle: "second.app", profile: two, guests: ZagGuestSwitch.running()), "opt-in admits a distinct verified guest")
    ZagRuntimeMemoryPressure.refusesAdditionalSessionNow = true
    check(!ZagGuestSwitch.canAdmitAnother(bundle: "second.app", profile: two, guests: ZagGuestSwitch.running()), "critical memory pressure refuses a second guest")
    check(ZagGuestSwitch.canAdmitAnother(bundle: "second.app", profile: two, guests: []), "memory pressure never blocks a first guest")
    ZagRuntimeMemoryPressure.refusesAdditionalSessionNow = false
    check(!ZagGuestSwitch.canAdmitAnother(bundle: "first.app", profile: two, guests: ZagGuestSwitch.running()), "same bundle refused")
    check(!ZagGuestSwitch.canAdmitAnother(bundle: "second.app", profile: one, guests: ZagGuestSwitch.running()), "same profile refused")
    first.zagReadyForConcurrentLaunch = false
    check(!ZagGuestSwitch.canAdmitAnother(bundle: "second.app", profile: two, guests: ZagGuestSwitch.running()), "starting guest blocks")
    first.zagReadyForConcurrentLaunch = true
    do {
        let claim = try ZagGuestSwitch.claimLaunch(bundle: "second.app", profile: two)
        defer { ZagGuestSwitch.releaseLaunch(claim) }
        check(refusal { try ZagGuestSwitch.requireAdmission(bundle: "second.app") } == nil, "claimed guest can prepare")
        check(refusal { try ZagGuestSwitch.requireAdmission(bundle: "third.app") } != nil, "unclaimed guest refused")
        check(refusal { _ = try ZagGuestSwitch.claimLaunch(bundle: "third.app", profile: UUID().uuidString) } != nil, "second simultaneous startup refused")
        _ = AppSceneViewController(bundle: "second.app", data: two, pid: 5102, exitsAfter: nil)
        check(!ZagGuestSwitch.canAdmitAnother(bundle: "third.app", profile: UUID().uuidString, guests: ZagGuestSwitch.running()), "two-session limit")
    } catch { check(false, "admission claim failed: \(error)") }
}
await concurrentAdmissionTests()

@MainActor func credentialBoundaryTest() async {
    LCSharedUtils.mainProfileReady = false
    defer { LCSharedUtils.mainProfileReady = true }

    do {
        let claim = try ZagGuestSwitch.claimLaunch(
            bundle: name, profile: UUID().uuidString)
        defer { ZagGuestSwitch.releaseLaunch(claim) }

        try ZagGuestSwitch.requireAdmission(bundle: name)
        check(true, "credential test has valid launch reservation")

        do {
            try await ZagGuestLaunchCopy.prepareForLaunch(bundleName: name)
            check(false, "unverified credential boundary accepted")
        } catch {
            check(error.localizedDescription.contains("Containers are locked"),
                  "unverified credential boundary correctly refused")
        }
    } catch {
        check(false, "credential test could not establish admission: \(error)")
    }
}
await credentialBoundaryTest()

try? FileManager.default.removeItem(at: tmp)
print(failures == 0 ? "RESULT PASS" : "RESULT FAIL")
exit(failures == 0 ? 0 : 1)
