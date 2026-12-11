import Foundation
import NetworkExtension
import Darwin
import Security

// Zag VPN's packet tunnel provider. A local reflector only: no remote server,
// no DNS settings, no IPv6 settings and no default route. Packets from the
// tunnel address to the device network are reflected back into this
// iPhone's own network stack; everything else is dropped.
//
// Derived from the physically validated Zag Probe 0.3.6 provider
// (research/transport-probe/tunnel, commit 7caefdc7). At the standard
// configuration the network settings and reflection rule are identical:
// 10.7.0.0/32 to 10.7.0.1/32, default route excluded, MTU 1500.
final class PacketTunnelProvider: NEPacketTunnelProvider {
	private let queue = DispatchQueue(label: "app.zagstore.vpn.packet-tunnel")
	private var generation: UInt64 = 0
	private var running = false
	private var reflector = ZagVPNReflector(.standard)
	private var statistics = ZagVPNProviderStatistics()

	// The provider bundle is inside the containing app's PlugIns directory.
	private var containingAppURL: URL {
		Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
	}
	private var containingAppID: String? {
		guard let id = Bundle.main.bundleIdentifier, id.hasSuffix(".Tunnel") else { return nil }
		return String(id.dropLast(".Tunnel".count))
	}

	override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
		queue.async {
			// A new tunnel session supersedes all previous update evidence.
			if let id = self.containingAppID { _ = ZagVPNUpdateReceipt.clear(appID: id) }
			self.generation &+= 1
			let token = self.generation
			self.running = false
			let saved = (self.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration
			guard let configuration = ZagVPNConfiguration(providerConfiguration: saved),
				  configuration.validate().isValid else {
				completionHandler(Self.error(2, "The Zag VPN configuration is invalid. Reset it in Zag Store."))
				return
			}
			// The anchor may come from the start options (a one-off adaptation)
			// or the saved configuration; anything unknown falls back to the
			// validated default.
			let anchorText = (options?[ZagVPNConfiguration.anchorKey] as? String)
				?? (saved?[ZagVPNConfiguration.anchorKey] as? String)
			let anchor = anchorText.flatMap(ZagVPNAnchor.init(rawValue:)) ?? .device

			let settings = NEPacketTunnelNetworkSettings(
				tunnelRemoteAddress: anchor == .loopback ? "127.0.0.1" : configuration.device.address)
			let ipv4 = NEIPv4Settings(addresses: [configuration.interface.address],
									  subnetMasks: [configuration.interface.mask])
			ipv4.includedRoutes = [NEIPv4Route(destinationAddress: configuration.device.network,
											   subnetMask: configuration.device.mask)]
			if configuration.route == .excludeDefault { ipv4.excludedRoutes = [.default()] }
			settings.ipv4Settings = ipv4
			if let mtu = configuration.mtu.value { settings.mtu = NSNumber(value: mtu) }

			var stats = ZagVPNProviderStatistics()
			stats.configuration = configuration.providerConfiguration
			stats.configuration[ZagVPNConfiguration.anchorKey] = anchor.rawValue
			self.statistics = stats
			self.reflector = ZagVPNReflector(configuration)

			self.setTunnelNetworkSettings(settings) { error in
				self.queue.async {
					guard token == self.generation else {
						completionHandler(Self.error(1, "Zag VPN start was cancelled."))
						return
					}
					if let error { completionHandler(error); return }
					self.running = true
					self.statistics.running = true
					self.statistics.startedAt = Date()
					completionHandler(nil)
					self.read(token)
				}
			}
		}
	}

	override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
		queue.async {
			let wasRunning = self.running
			self.running = false
			self.statistics.running = false
			self.generation &+= 1
			if let id = self.containingAppID {
				if reason == .appUpdate, wasRunning {
					ZagVPNUpdateReceipt.write(.init(bundlePath: self.containingAppURL.path, stoppedAt: Date()), appID: id)
				} else {
					// Includes a manual disconnect from the iOS Settings app.
					_ = ZagVPNUpdateReceipt.clear(appID: id)
				}
			}
			completionHandler()
		}
	}

	/// Answers every recognised request, running or not, so Zag Store can
	/// tell "stopped" from "no answer".
	override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)? = nil) {
		queue.async {
			guard messageData == ZagVPNProviderStatistics.request
					|| messageData == ZagVPNProviderStatistics.legacyRequest else {
				completionHandler?(nil)
				return
			}
			let encoder = JSONEncoder()
			encoder.dateEncodingStrategy = .secondsSince1970
			completionHandler?(try? encoder.encode(self.statistics))
		}
	}

	private func read(_ token: UInt64) {
		guard running, token == generation else { return }
		packetFlow.readPackets { [weak self] packets, protocols in
			guard let self else { return }
			self.queue.async {
				guard self.running, token == self.generation else { return }
				var output: [Data] = []
				var families: [NSNumber] = []
				var reflected: [(size: Int, proto: UInt8)] = []
				for (packet, family) in zip(packets, protocols) where family.int32Value == AF_INET {
					if let result = self.reflector.reflect(Array(packet)) {
						output.append(Data(result.packet))
						families.append(NSNumber(value: AF_INET))
						reflected.append((result.packet.count, result.proto))
					}
				}
				let written = output.isEmpty || self.packetFlow.writePackets(output, withProtocols: families)
				self.statistics.record(received: packets.map(\.count), reflected: reflected,
									   writeSucceeded: written, at: Date())
				self.read(token)
			}
		}
	}

	private static func error(_ code: Int, _ message: String) -> NSError {
		NSError(domain: "ZagTunnel", code: code, userInfo: [NSLocalizedDescriptionKey: message])
	}
}

// One-shot, local-only evidence of an iOS-requested application update.
// The existing signing identity must allow the host and provider to share
// this Keychain item. No new entitlement or access group is requested.
private struct ZagVPNUpdateReceipt: Codable {
	let bundlePath: String
	let stoppedAt: Date

	private static func query(appID: String) -> [String: Any] {
		[kSecClass as String: kSecClassGenericPassword,
		 kSecAttrService as String: appID + ".zag-vpn-update-receipt.v1",
		 kSecAttrAccount as String: "provider-stop"]
	}

	static func clear(appID: String) -> Bool {
		let result = SecItemDelete(query(appID: appID) as CFDictionary)
		return result == errSecSuccess || result == errSecItemNotFound
	}

	static func write(_ receipt: Self, appID: String) {
		guard clear(appID: appID), let data = try? JSONEncoder().encode(receipt) else { return }
		var item = query(appID: appID)
		item[kSecValueData as String] = data
		item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
		_ = SecItemAdd(item as CFDictionary, nil)
	}

}
