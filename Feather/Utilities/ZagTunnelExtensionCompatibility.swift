import Foundation

/// Zag VPN's extension (PlugIns/ZagTunnel.appex) only runs under a profile
/// that grants Packet Tunnel. Free Apple ID profiles never do, and their
/// signing would otherwise provision it as a separate App ID it can't use
/// (or refuse the app outright). Before a signing identity without that
/// capability enumerates components, the extension is removed from the
/// private staging copy only. Nothing else is touched: other extensions,
/// frameworks and the verified original IPA stay as they are.
enum ZagTunnelExtensionCompatibility {
	static let relativePath = "PlugIns/ZagTunnel.appex"
	static let extensionPoint = "com.apple.networkextension.packet-tunnel"
	static let entitlementKey = "com.apple.developer.networking.networkextension"

	enum ProfileCapability: Equatable {
		case absent
		case unreadable
		case granted
		case denied
	}

	/// Distinguish an intentionally profile-free installation from
	/// a present profile whose entitlements cannot be established.
	static func profileCapability(at url: URL) -> ProfileCapability {
		guard FileManager.default.fileExists(atPath: url.path) else {
			return .absent
		}

		guard let data = try? Data(contentsOf: url),
		      let entitlements = profileEntitlements(in: data) else {
			return .unreadable
		}

		return grantsPacketTunnel(entitlements) ? .granted : .denied
	}

	static func profileEntitlements(in data: Data) -> [String: Any]? {
		guard let start = data.range(of: Data("<?xml".utf8)),
		      let end = data.range(
		        of: Data("</plist>".utf8),
		        in: start.lowerBound..<data.endIndex
		      ),
		      let plist = try? PropertyListSerialization.propertyList(
		        from: data[start.lowerBound..<end.upperBound],
		        format: nil
		      ),
		      let dictionary = plist as? [String: Any] else {
			return nil
		}

		return dictionary["Entitlements"] as? [String: Any]
	}

	/// Whether provisioning entitlements grant Packet Tunnel.
	static func grantsPacketTunnel(_ entitlements: [String: Any]?) -> Bool {
		(entitlements?[entitlementKey] as? [String])?.contains("packet-tunnel-provider") == true
	}

	/// The bundle at `app/PlugIns/ZagTunnel.appex` when it is exactly Zag
	/// VPN's extension for this host: a real directory, the host's identifier
	/// plus ".Tunnel", executable ZagTunnel, the packet-tunnel extension point.
	static func zagTunnel(in app: URL) -> URL? {
		let candidate = app.appendingPathComponent(relativePath, isDirectory: true)
		guard let values = try? candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
			  values.isDirectory == true, values.isSymbolicLink != true,
			  let host = info(app)?["CFBundleIdentifier"] as? String,
			  let plist = info(candidate),
			  plist["CFBundleIdentifier"] as? String == host + ".Tunnel",
			  plist["CFBundleExecutable"] as? String == "ZagTunnel",
			  (plist["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String == extensionPoint
		else { return nil }
		return candidate
	}

	/// Removes Zag VPN's extension from a staging copy. Returns whether it
	/// was present. Call only on a private copy, never the verified IPA.
	@discardableResult
	static func removeUnsupported(from app: URL) throws -> Bool {
		guard let tunnel = zagTunnel(in: app) else { return false }
		try FileManager.default.removeItem(at: tunnel)
		return true
	}

	private static func info(_ bundle: URL) -> [String: Any]? {
		guard let data = try? Data(contentsOf: bundle.appendingPathComponent("Info.plist")) else { return nil }
		return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
	}
}
