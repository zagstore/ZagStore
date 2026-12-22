import Foundation
#if canImport(LiveContainerSwiftUI)
import LiveContainerSwiftUI
#endif

/// Which configuration of a Zag Store release this installation is:
/// Standard, Zag VPN, Containers or Containers + Zag VPN. One compiled app,
/// told apart only by the extensions it carries. Updates and refreshes keep
/// the configuration; an extension is never dropped silently.
enum ZagInstalledEdition {
	static let liveProcessPath = "PlugIns/LiveProcess.appex"
	static let liveProcessSuffix = ".LiveProcess"

	/// The bundle at `app/PlugIns/LiveProcess.appex` when it is exactly the
	/// Containers runtime extension for this host: a real directory, the
	/// host's identifier plus ".LiveProcess" and executable LiveProcess.
	static func liveProcess(in app: URL) -> URL? {
		let candidate = app.appendingPathComponent(liveProcessPath, isDirectory: true)
		guard let values = try? candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
			  values.isDirectory == true, values.isSymbolicLink != true,
			  let host = info(app)?["CFBundleIdentifier"] as? String,
			  let plist = info(candidate),
			  plist["CFBundleIdentifier"] as? String == host + liveProcessSuffix,
			  plist["CFBundleExecutable"] as? String == "LiveProcess",
			  plist["NSExtension"] is [String: Any]
		else { return nil }
		return candidate
	}

	/// This installation carries the Containers runtime.
	static let includesContainers: Bool = liveProcess(in: Bundle.main.bundleURL) != nil

	/// Manifest and asset suffix for a configuration, matching the release
	/// files: "", "-vpn", "-containers", "-containers-vpn".
	static func suffix(containers: Bool, vpn: Bool) -> String {
		(containers ? "-containers" : "") + (vpn ? "-vpn" : "")
	}

	/// The runtime App Group Containers uses right now, or nil when Containers
	/// isn't operating here (no development signing or no entitled group).
	static var operatingRuntimeGroup: String? {
#if canImport(LiveContainerSwiftUI)
		guard includesContainers, ZagRuntimeSharedStorage.supportsDevelopmentContainers() else { return nil }
		return ZagRuntimeSharedStorage.entitledRuntimeGroup()
#else
		return nil
#endif
	}

	/// Whether provisioning entitlements can keep Containers operating with
	/// the group it uses now: development signing (get-task-allow) and that
	/// exact App Group. Wildcards are not accepted for App Groups by Apple.
	static func grantsContainers(_ entitlements: [String: Any]?, runtimeGroup: String) -> Bool {
		guard let entitlements,
			  (entitlements["get-task-allow"] as? Bool) == true,
			  let groups = entitlements["com.apple.security.application-groups"] as? [String]
		else { return false }
		return groups.contains(runtimeGroup)
	}

	private static func info(_ bundle: URL) -> [String: Any]? {
		guard let data = try? Data(contentsOf: bundle.appendingPathComponent("Info.plist")) else { return nil }
		return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
	}
}
