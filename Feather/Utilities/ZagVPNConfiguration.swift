import Foundation

// Zag VPN's tunnel configuration, shared by Zag Store, the ZagTunnel packet
// tunnel provider and the host tests. Foundation only.
//
// The tunnel is a local reflector: Zag Store connects to the device address,
// iOS routes that one destination into the tunnel, and the provider swaps
// the IPv4 source and destination so the packet re-enters this iPhone's own
// network stack. Nothing leaves the device. The default route is excluded
// and only the device network is routed, so unrelated traffic never enters
// the tunnel.
//
// Physically validated baseline (11 December 2026, iOS 27.3): interface
// 10.7.0.0/32, device 10.7.0.1/32, default route excluded, MTU 1500.

/// An IPv4 address with a prefix length, written "10.7.0.1/32".
struct ZagIPv4CIDR: Equatable, Hashable, Codable, CustomStringConvertible {
	let octets: [UInt8]
	let prefix: Int

	init?(octets: [UInt8], prefix: Int) {
		guard octets.count == 4, (0...32).contains(prefix) else { return nil }
		self.octets = octets
		self.prefix = prefix
	}

	/// Parses "a.b.c.d/p", or "a.b.c.d" with `defaultPrefix`. Strict: no
	/// leading zeros, no spaces inside, every octet 0–255.
	init?(_ text: String, defaultPrefix: Int? = nil) {
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
		guard parts.count == 1 || parts.count == 2 else { return nil }
		guard let octets = ZagIPv4CIDR.parseAddress(String(parts[0])) else { return nil }
		let prefix: Int
		if parts.count == 2 {
			let digits = String(parts[1])
			guard !digits.isEmpty, digits.count <= 2, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
				  !(digits.count > 1 && digits.hasPrefix("0")), let value = Int(digits) else { return nil }
			prefix = value
		} else {
			guard let defaultPrefix else { return nil }
			prefix = defaultPrefix
		}
		self.init(octets: octets, prefix: prefix)
	}

	static func parseAddress(_ text: String) -> [UInt8]? {
		let fields = text.split(separator: ".", omittingEmptySubsequences: false)
		guard fields.count == 4 else { return nil }
		var result: [UInt8] = []
		for field in fields {
			guard !field.isEmpty, field.count <= 3, field.allSatisfy({ $0.isASCII && $0.isNumber }),
				  !(field.count > 1 && field.hasPrefix("0")), let value = Int(field), value <= 255 else { return nil }
			result.append(UInt8(value))
		}
		return result
	}

	var address: String { octets.map(String.init).joined(separator: ".") }
	var description: String { "\(address)/\(prefix)" }

	var value: UInt32 { octets.reduce(0) { $0 << 8 | UInt32($1) } }
	var maskValue: UInt32 { prefix == 0 ? 0 : UInt32.max << UInt32(32 - prefix) }
	var mask: String { ZagIPv4CIDR.dotted(maskValue) }
	var networkValue: UInt32 { value & maskValue }
	var network: String { ZagIPv4CIDR.dotted(networkValue) }
	/// The address is the network's base address (always true for /32).
	var isCanonical: Bool { value == networkValue }

	func contains(_ address: UInt32) -> Bool { address & maskValue == networkValue }
	func overlaps(_ other: ZagIPv4CIDR) -> Bool {
		let mask = prefix < other.prefix ? maskValue : other.maskValue
		return value & mask == other.value & mask
	}

	static func dotted(_ value: UInt32) -> String {
		[24, 16, 8, 0].map { String((value >> UInt32($0)) & 0xFF) }.joined(separator: ".")
	}

	var isPrivate: Bool {
		let a = octets[0], b = octets[1]
		return a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
	}
	var isLoopback: Bool { octets[0] == 127 }
	var isMulticast: Bool { (224...239).contains(octets[0]) }
	var isReserved: Bool { octets[0] == 0 || octets[0] >= 240 }
	var isLinkLocal: Bool { octets[0] == 169 && octets[1] == 254 }
}

struct ZagVPNConfiguration: Equatable, Codable {
	enum RoutePolicy: String, Codable, CaseIterable {
		/// Route the device network and explicitly exclude the default route.
		case excludeDefault
		/// Route the device network only, leaving iOS's default route alone.
		case deviceRouteOnly
	}

	enum MTU: Equatable, Codable {
		/// iOS decides.
		case system
		case fixed(Int)

		static let recommended = MTU.fixed(1500)
		static let range = 1280...9000

		var value: Int? {
			if case .fixed(let value) = self { return value }
			return nil
		}
	}

	var interface: ZagIPv4CIDR
	var device: ZagIPv4CIDR
	/// Allows a device address that is not its network's base address (for
	/// example 10.7.0.5/24), the intermediate-address option.
	var allowIntermediateAddresses: Bool
	var route: RoutePolicy
	var mtu: MTU

	static let standard = ZagVPNConfiguration(
		interface: ZagIPv4CIDR(octets: [10, 7, 0, 0], prefix: 32)!,
		device: ZagIPv4CIDR(octets: [10, 7, 0, 1], prefix: 32)!,
		allowIntermediateAddresses: true,
		route: .excludeDefault,
		mtu: .recommended
	)

	var isStandard: Bool { self == .standard }

	// MARK: Provider configuration

	static let interfaceKey = "interface"
	static let deviceKey = "device"
	static let intermediateKey = "allowIntermediate"
	static let routeKey = "routeMode"
	static let mtuKey = "mtuMode"
	static let versionKey = "version"
	/// Optional. A diagnostic or adaptation variant of the tunnel anchor; see
	/// ZagVPNAnchor.
	static let anchorKey = "anchor"

	/// Strings only, so the dictionary is a valid NETunnelProviderProtocol
	/// providerConfiguration and survives saveToPreferences unchanged.
	var providerConfiguration: [String: String] {
		[
			Self.versionKey: "2",
			Self.interfaceKey: interface.description,
			Self.deviceKey: device.description,
			Self.intermediateKey: allowIntermediateAddresses ? "1" : "0",
			Self.routeKey: route == .excludeDefault ? "excludeDefault" : "baseline",
			Self.mtuKey: mtu.value.map { "fixed\($0)" } ?? "system",
		]
	}

	/// Reads a provider configuration. Missing keys keep the standard
	/// values, so the version-1 dictionaries written by earlier builds
	/// ("routeMode", "mtuMode" only) decode to the validated baseline.
	/// Anything present but malformed is rejected rather than guessed.
	init?(providerConfiguration config: [String: Any]?) {
		var result = ZagVPNConfiguration.standard
		let config = config ?? [:]
		func text(_ key: String) -> String?? {
			guard let raw = config[key] else { return .some(nil) }
			guard let string = raw as? String else { return nil }
			return .some(string)
		}
		guard let interfaceText = text(Self.interfaceKey), let deviceText = text(Self.deviceKey),
			  let intermediateText = text(Self.intermediateKey), let routeText = text(Self.routeKey),
			  let mtuText = text(Self.mtuKey) else { return nil }
		if let interfaceText {
			guard let value = ZagIPv4CIDR(interfaceText) else { return nil }
			result.interface = value
		}
		if let deviceText {
			guard let value = ZagIPv4CIDR(deviceText) else { return nil }
			result.device = value
		}
		if let intermediateText {
			guard intermediateText == "1" || intermediateText == "0" else { return nil }
			result.allowIntermediateAddresses = intermediateText == "1"
		}
		if let routeText {
			switch routeText {
			case "excludeDefault": result.route = .excludeDefault
			case "baseline": result.route = .deviceRouteOnly
			default: return nil
			}
		}
		if let mtuText {
			if mtuText == "system" {
				result.mtu = .system
			} else if mtuText.hasPrefix("fixed"), let value = Int(mtuText.dropFirst(5)), MTU.range.contains(value) {
				result.mtu = .fixed(value)
			} else {
				return nil
			}
		}
		self = result
	}

	init(interface: ZagIPv4CIDR, device: ZagIPv4CIDR, allowIntermediateAddresses: Bool, route: RoutePolicy, mtu: MTU) {
		self.interface = interface
		self.device = device
		self.allowIntermediateAddresses = allowIntermediateAddresses
		self.route = route
		self.mtu = mtu
	}

	// MARK: Validation

	struct Issue: Equatable, Hashable {
		enum Field: Equatable, Hashable { case interface, device, mtu, route, general }
		let field: Field
		let message: String
	}

	struct Validation: Equatable {
		var errors: [Issue] = []
		var warnings: [Issue] = []
		var isValid: Bool { errors.isEmpty }
	}

	/// The context the configuration has to work in.
	struct Environment: Equatable {
		/// iOS 16's lockdown transport: its pinned transport library only
		/// accepts the standard 10.7.0.1 device address.
		var legacyTransport = false
		/// IPv4 networks currently attached to physical interfaces.
		var physicalNetworks: [ZagIPv4CIDR] = []
	}

	/// Narrowest network allowed to be routed into the tunnel. Anything
	/// broader could capture unrelated traffic.
	static let minimumDevicePrefix = 16
	static let minimumInterfacePrefix = 16

	func validate(in environment: Environment = Environment()) -> Validation {
		var result = Validation()
		func error(_ field: Issue.Field, _ message: String) { result.errors.append(Issue(field: field, message: message)) }
		func warning(_ field: Issue.Field, _ message: String) { result.warnings.append(Issue(field: field, message: message)) }

		for (field, cidr, name, minimum) in [(Issue.Field.interface, interface, "Tunnel address", Self.minimumInterfacePrefix),
											 (Issue.Field.device, device, "Device address", Self.minimumDevicePrefix)] {
			if cidr.isLoopback || cidr.isMulticast || cidr.isReserved || cidr.isLinkLocal {
				error(field, "\(name) must be an ordinary unicast address, not loopback, link-local, multicast or reserved.")
			} else if !cidr.isPrivate {
				error(field, "\(name) must be in a private range (10.0.0.0/8, 172.16.0.0/12 or 192.168.0.0/16) so no internet address is redirected.")
			}
			if cidr.prefix < minimum {
				error(field, "\(name) prefix must be /\(minimum) or narrower.")
			}
			if cidr.prefix <= 30, cidr.value & ~cidr.maskValue == ~cidr.maskValue {
				error(field, "\(name) is the network's broadcast address.")
			}
		}
		if interface.value == device.value {
			error(.device, "Device address must differ from the tunnel address.")
		}
		if !device.isCanonical && !allowIntermediateAddresses {
			error(.device, "\(device.address) is not the base of \(device.network)/\(device.prefix). Use \(device.network), a /32 prefix, or allow intermediate addresses.")
		}
		if device.prefix < 32, device.contains(interface.value) {
			warning(.device, "The device network includes the tunnel address. Traffic to other addresses in it is reflected too.")
		}
		if device.prefix < 24 {
			warning(.device, "A /\(device.prefix) device network routes \(1 << (32 - device.prefix)) addresses into Zag VPN. /32 is recommended.")
		}
		for network in environment.physicalNetworks where network.overlaps(device) || network.overlaps(interface) {
			error(.general, "These addresses overlap your current network (\(network.network)/\(network.prefix)). Devices on that network would become unreachable.")
			break
		}
		if environment.legacyTransport, device.address != ZagVPNConfiguration.standard.device.address {
			error(.device, "iOS 16 device services require the standard device address \(ZagVPNConfiguration.standard.device.address).")
		}
		if environment.legacyTransport, !(interface.octets[0] == 10 && interface.octets[1] == 7) {
			error(.interface, "iOS 16 device services require a tunnel address in 10.7.0.0/16.")
		}
		switch mtu {
		case .system:
			warning(.mtu, "System MTU has not been physically validated. 1500 is recommended.")
		case .fixed(let value):
			if !MTU.range.contains(value) {
				error(.mtu, "MTU must be between \(MTU.range.lowerBound) and \(MTU.range.upperBound).")
			} else if value != 1500 {
				warning(.mtu, "MTU \(value) has not been physically validated. 1500 is recommended.")
			}
		}
		if route == .deviceRouteOnly {
			warning(.route, "Without the explicit default-route exclusion, iOS failed to reach device services on one validated device.")
		}
		return result
	}
}

/// What the provider uses as NEPacketTunnelNetworkSettings' tunnel remote
/// address. `.device` is the validated default. `.loopback` is a measured
/// adaptation tried only when iOS refuses device services over Mobile Data;
/// see ZagVPNCellularAdaptation.
enum ZagVPNAnchor: String, Codable, Equatable {
	case device
	case loopback
}

// MARK: - Provider messages and diagnostics

/// Aggregate counters only: no payloads, addresses or identifiers.
struct ZagVPNProviderStatistics: Codable, Equatable {
	static let request = Data("zag-vpn-stats-v2".utf8)
	/// The original Probe request, still answered.
	static let legacyRequest = Data("zag-probe-tunnel-stats-v1".utf8)

	var running = false
	var startedAt: Date?
	var configuration: [String: String] = [:]
	var batches: UInt64 = 0
	var packetsIn: UInt64 = 0
	var packetsReflected: UInt64 = 0
	var packetsDropped: UInt64 = 0
	var bytesIn: UInt64 = 0
	var bytesReflected: UInt64 = 0
	var rejectedWrites: UInt64 = 0
	var tcpPackets: UInt64 = 0
	var udpPackets: UInt64 = 0
	var lastPacketAt: Date?

	mutating func record(received: [Int], reflected: [(size: Int, proto: UInt8)], writeSucceeded: Bool, at now: Date) {
		batches &+= 1
		packetsIn &+= UInt64(received.count)
		bytesIn &+= UInt64(received.reduce(0, +))
		packetsReflected &+= UInt64(reflected.count)
		packetsDropped &+= UInt64(received.count - reflected.count)
		bytesReflected &+= UInt64(reflected.reduce(0) { $0 + $1.size })
		tcpPackets &+= UInt64(reflected.filter { $0.proto == 6 }.count)
		udpPackets &+= UInt64(reflected.filter { $0.proto == 17 }.count)
		if !reflected.isEmpty && !writeSucceeded { rejectedWrites &+= 1 }
		if !received.isEmpty { lastPacketAt = now }
	}
}

/// The reflection rule. Only IPv4 TCP and UDP from the tunnel address to the
/// device network, unfragmented, with a consistent header, is reflected.
/// Swapping the two addresses leaves every checksum valid, because the
/// one's-complement sums are unchanged.
struct ZagVPNReflector {
	let interface: UInt32
	let device: ZagIPv4CIDR

	init(_ configuration: ZagVPNConfiguration) {
		interface = configuration.interface.value
		device = configuration.device
	}

	/// The reflected packet and its transport protocol, or nil to drop.
	func reflect(_ packet: [UInt8]) -> (packet: [UInt8], proto: UInt8)? {
		guard packet.count >= 20, packet[0] >> 4 == 4 else { return nil }
		let headerLength = Int(packet[0] & 15) * 4
		let totalLength = Int(packet[2]) << 8 | Int(packet[3])
		let proto = packet[9]
		guard headerLength >= 20, headerLength <= totalLength, totalLength == packet.count,
			  packet[6] & 0xBF == 0, packet[7] == 0,
			  (proto == 6 && totalLength >= headerLength + 20) || (proto == 17 && totalLength >= headerLength + 8)
		else { return nil }
		let source = Self.word(packet, 12), destination = Self.word(packet, 16)
		guard source == interface, destination != interface, device.contains(destination) else { return nil }
		var result = packet
		for index in 0..<4 {
			result[12 + index] = packet[16 + index]
			result[16 + index] = packet[12 + index]
		}
		return (result, proto)
	}

	private static func word(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
		UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
	}
}

// MARK: - Stored configurations (Zag Store side)

/// The configuration Zag VPN was last started with. Device services use its
/// device address, so they always target what the running tunnel routes.
/// Recorded only when Zag Store starts its own tunnel.
enum ZagVPNAppliedConfiguration {
	static let key = "ZagStore.vpn.appliedConfiguration.v1"

	static var current: ZagVPNConfiguration { load(UserDefaults.standard) }

	static func load(_ defaults: UserDefaults) -> ZagVPNConfiguration {
		guard let stored = defaults.dictionary(forKey: key),
			  let configuration = ZagVPNConfiguration(providerConfiguration: stored),
			  configuration.validate().isValid else { return .standard }
		return configuration
	}

	static func record(_ configuration: ZagVPNConfiguration, in defaults: UserDefaults = .standard) {
		if configuration == .standard {
			defaults.removeObject(forKey: key)
		} else {
			defaults.set(configuration.providerConfiguration, forKey: key)
		}
	}
}

/// The configuration the user saved, applied the next time Zag VPN starts.
enum ZagVPNSavedConfiguration {
	static let key = "ZagStore.vpn.configuration.v1"

	static func load(_ defaults: UserDefaults = .standard) -> ZagVPNConfiguration {
		guard let stored = defaults.dictionary(forKey: key),
			  let configuration = ZagVPNConfiguration(providerConfiguration: stored) else { return .standard }
		return configuration
	}

	static func save(_ configuration: ZagVPNConfiguration, in defaults: UserDefaults = .standard) {
		if configuration == .standard {
			defaults.removeObject(forKey: key)
		} else {
			defaults.set(configuration.providerConfiguration, forKey: key)
		}
	}
}
