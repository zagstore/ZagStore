// Minimal stand-ins for the app types ZagGuestLaunchCopy uses, so its real
// source can be compiled and exercised on the Mac. The seal functions are the
// real ZagGuestBundleSeal.m, imported through the bridging header.
import Foundation

struct LCPath {
	static let docPath = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("zag-unused-documents")
	static let bundlePath = docPath.appendingPathComponent("Applications")
}

final class LCSharedUtils {
	nonisolated(unsafe) static var running: [String: String] = [:]
	static func zagRuntimeGuestBundleRoot() -> URL? { nil }
    nonisolated(unsafe) static var mainProfileReady = true
    static func zagMainProfileCredentialBoundaryReady() -> Bool {
        mainProfileReady
    }

	static func zagGuestBundleInventory(atPath path: String, reason: AutoreleasingUnsafeMutablePointer<NSString?>) -> [AnyHashable: Any]? {
		ZagGuestBundleInventory(path, reason)
	}
	static func zagGuestBundleRecordMismatch(forFiles files: [String: String], recorded: [String: String]) -> String? {
		ZagGuestBundleRecordMismatch(files, recorded)
	}
	static func zagRunningGuests() -> [String: String]? { running }
	static func zagSetPreparedGuestDigest(_ digest: String?, forBundle bundle: String) {}
	static func zagPublishRuntimeStrings() -> Bool { true }
}

enum LCLaunchDiagnostics {
	static func record(_ stage: String, detail: String?) {}
	static func finish(withOutcome outcome: String) {}
}

// Guest switching (ZagGuestSwitch): scene controllers, dock and app models.
extension LCSharedUtils {
	static func zagSetRuntimeStringTranslator(_ translate: @escaping (String?) -> String) {}
}

final class AppSceneViewController {
	nonisolated(unsafe) static var all: [AppSceneViewController] = []
	var bundleId: String?
	var dataUUID: String?
	var pid: Int32
	var active = true
    var zagReadyForConcurrentLaunch = false
	var closeCalls = 0
	/// Seconds after zagClose until the process is gone; nil never exits.
	var exitsAfter: TimeInterval?
	init(bundle: String, data: String, pid: Int32, exitsAfter: TimeInterval?) {
		bundleId = bundle; dataUUID = data; self.pid = pid; self.exitsAfter = exitsAfter
		if pid > 0 { LCSharedUtils.running[String(pid)] = bundle }
		Self.all.append(self)
	}
	static func zagActiveControllers() -> [AppSceneViewController] { all.filter(\.active) }
	func zagClose() {
		closeCalls += 1
		guard let delay = exitsAfter else { return }
		DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
			self.active = false
			LCSharedUtils.running[String(self.pid)] = nil
		}
	}
}

final class MultitaskDockManager {
	nonisolated(unsafe) static let shared = MultitaskDockManager()
	var front: [String] = []
	var canBringToFront = true
	func bringMultitaskViewToFront(uuid: String, from center: CGPoint? = nil) -> Bool { front.append(uuid); return canBringToFront }
}

final class LCContainer {
	let folderName: String, name: String
	init(_ folderName: String, _ name: String) { self.folderName = folderName; self.name = name }
}

final class LCAppInfoShim {
	let relativeBundlePath: String?, name: String
	init(_ path: String, _ name: String) { relativeBundlePath = path; self.name = name }
	func displayName() -> String? { name }
}

final class LCAppModel {
	let appInfo: LCAppInfoShim
	var uiContainers: [LCContainer]
	var uiSelectedContainer: LCContainer?
	var uiDefaultDataFolder: String?
	init(_ path: String, _ name: String, _ containers: [LCContainer]) {
		appInfo = LCAppInfoShim(path, name); uiContainers = containers
		uiSelectedContainer = containers.first; uiDefaultDataFolder = containers.first?.folderName
	}
}

@MainActor enum ZagHostLibrary {
    static var profileMaintenanceActive = false
	static var guests: [LCAppModel] = []
	static func purgeSigningMaterial() -> Bool { true }
}

enum ZagRuntimeSharedStorage { static func containersHostAllowed() -> Bool { true } }
/// Build 84: memory-pressure admission gate (set by the test).
/// Build 84: launch timing (recording is not under test here).
enum ZagLaunchTiming { static func record(_ seconds: Double, bundle: String) {} }
enum ZagRuntimeMemoryPressure { nonisolated(unsafe) static var refusesAdditionalSessionNow = false }

// Build 85 hooks called after a successful launch (no effect in this test).
enum ZagGuestPreferences { static func recordOpened(profile: String, at date: Date = Date()) {} }
enum ZagMemoryStartLog { @MainActor static func recordLaunch(profile: String?) {} }
