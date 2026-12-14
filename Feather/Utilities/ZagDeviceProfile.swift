import Foundation
import Darwin

// What Devices shows about this device, and where each value comes from.
// Only public interfaces: sysctl (hw.machine, kern.osversion, hw.cputype),
// ProcessInfo and values the UI layer passes in from UIKit. No MobileGestalt,
// UDID, serial number or other hardware identifier is read.
//
// Foundation and Darwin only, so scripts/ZagDeviceProfileTests.swift compiles
// it on the host.

struct ZagDeviceFact: Identifiable, Equatable, Sendable {
	enum Source: Equatable, Sendable {
		/// Read from the system on this device.
		case measured
		/// From Zag Store's model list for this hardware identifier.
		case modelList
	}
	var id: String { title }
	let title: String
	let value: String
	let source: Source
}

struct ZagDeviceModel: Equatable, Sendable {
	enum Family: String, Sendable { case iPhone, iPad, iPod, mac, simulator, unknown }
	enum Artwork: String, Sendable {
		// SF Symbols available on iOS 16.
		case homeButtonPhone = "iphone.gen1"
		case notchPhone = "iphone.gen2"
		case islandPhone = "iphone.gen3"
		case homeButtonPad = "ipad.gen1"
		case modernPad = "ipad.gen2"
		case genericPhone = "iphone"
		case genericPad = "ipad"
		case genericDevice = "display"
	}
	let identifier: String
	let family: Family
	/// Nil when the identifier is not in the model list.
	let marketingName: String?
	let chip: String?
	let artwork: Artwork

	var displayName: String { marketingName ?? (family == .unknown ? "Unknown Device" : family.rawValue) }
}

enum ZagDeviceModelCatalogue {
	private struct Entry { let name: String; let chip: String; let artwork: ZagDeviceModel.Artwork }

	// iPhones supported by iOS 16.4 and later. Unknown or future identifiers
	// fall back to the family alone.
	private static let phones: [String: Entry] = {
		var table: [String: Entry] = [:]
		func add(_ ids: [String], _ name: String, _ chip: String, _ art: ZagDeviceModel.Artwork) {
			for id in ids { table[id] = Entry(name: name, chip: chip, artwork: art) }
		}
		add(["iPhone10,1", "iPhone10,4"], "iPhone 8", "A11 Bionic", .homeButtonPhone)
		add(["iPhone10,2", "iPhone10,5"], "iPhone 8 Plus", "A11 Bionic", .homeButtonPhone)
		add(["iPhone10,3", "iPhone10,6"], "iPhone X", "A11 Bionic", .notchPhone)
		add(["iPhone11,2"], "iPhone XS", "A12 Bionic", .notchPhone)
		add(["iPhone11,4", "iPhone11,6"], "iPhone XS Max", "A12 Bionic", .notchPhone)
		add(["iPhone11,8"], "iPhone XR", "A12 Bionic", .notchPhone)
		add(["iPhone12,1"], "iPhone 11", "A13 Bionic", .notchPhone)
		add(["iPhone12,3"], "iPhone 11 Pro", "A13 Bionic", .notchPhone)
		add(["iPhone12,5"], "iPhone 11 Pro Max", "A13 Bionic", .notchPhone)
		add(["iPhone12,8"], "iPhone SE (2nd generation)", "A13 Bionic", .homeButtonPhone)
		add(["iPhone13,1"], "iPhone 12 mini", "A14 Bionic", .notchPhone)
		add(["iPhone13,2"], "iPhone 12", "A14 Bionic", .notchPhone)
		add(["iPhone13,3"], "iPhone 12 Pro", "A14 Bionic", .notchPhone)
		add(["iPhone13,4"], "iPhone 12 Pro Max", "A14 Bionic", .notchPhone)
		add(["iPhone14,4"], "iPhone 13 mini", "A15 Bionic", .notchPhone)
		add(["iPhone14,5"], "iPhone 13", "A15 Bionic", .notchPhone)
		add(["iPhone14,2"], "iPhone 13 Pro", "A15 Bionic", .notchPhone)
		add(["iPhone14,3"], "iPhone 13 Pro Max", "A15 Bionic", .notchPhone)
		add(["iPhone14,6"], "iPhone SE (3rd generation)", "A15 Bionic", .homeButtonPhone)
		add(["iPhone14,7"], "iPhone 14", "A15 Bionic", .notchPhone)
		add(["iPhone14,8"], "iPhone 14 Plus", "A15 Bionic", .notchPhone)
		add(["iPhone15,2"], "iPhone 14 Pro", "A16 Bionic", .islandPhone)
		add(["iPhone15,3"], "iPhone 14 Pro Max", "A16 Bionic", .islandPhone)
		add(["iPhone15,4"], "iPhone 15", "A16 Bionic", .islandPhone)
		add(["iPhone15,5"], "iPhone 15 Plus", "A16 Bionic", .islandPhone)
		add(["iPhone16,1"], "iPhone 15 Pro", "A17 Pro", .islandPhone)
		add(["iPhone16,2"], "iPhone 15 Pro Max", "A17 Pro", .islandPhone)
		add(["iPhone17,3"], "iPhone 16", "A18", .islandPhone)
		add(["iPhone17,4"], "iPhone 16 Plus", "A18", .islandPhone)
		add(["iPhone17,1"], "iPhone 16 Pro", "A18 Pro", .islandPhone)
		add(["iPhone17,2"], "iPhone 16 Pro Max", "A18 Pro", .islandPhone)
		add(["iPhone17,5"], "iPhone 16e", "A18", .notchPhone)
		return table
	}()

	static func model(identifier raw: String, simulatorIdentifier: String? = nil) -> ZagDeviceModel {
		let isSimulator = raw == "x86_64" || raw == "arm64" || raw == "i386"
		let identifier = isSimulator ? (simulatorIdentifier ?? raw) : raw
		if let entry = phones[identifier] {
			return ZagDeviceModel(identifier: identifier, family: .iPhone, marketingName: entry.name, chip: entry.chip, artwork: entry.artwork)
		}
		let family: ZagDeviceModel.Family
		let artwork: ZagDeviceModel.Artwork
		if identifier.hasPrefix("iPhone") { family = .iPhone; artwork = .genericPhone }
		else if identifier.hasPrefix("iPad") { family = .iPad; artwork = .genericPad }
		else if identifier.hasPrefix("iPod") { family = .iPod; artwork = .genericPhone }
		else if identifier.hasPrefix("Mac") || identifier.hasPrefix("iMac") { family = .mac; artwork = .genericDevice }
		else if isSimulator { family = .simulator; artwork = .genericPhone }
		else { family = .unknown; artwork = .genericDevice }
		return ZagDeviceModel(identifier: identifier, family: family, marketingName: nil, chip: nil, artwork: artwork)
	}
}

enum ZagDeviceSystem {
	static func sysctlString(_ name: String) -> String? {
		var size = 0
		guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0, size < 4096 else { return nil }
		var bytes = [CChar](repeating: 0, count: size)
		guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
		let value = String(cString: bytes).trimmingCharacters(in: .whitespacesAndNewlines)
		return value.isEmpty ? nil : value
	}

	static func sysctlInt32(_ name: String) -> Int32? {
		var value: Int32 = 0
		var size = MemoryLayout<Int32>.size
		guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
		return value
	}

	/// The hardware identifier ("iPhone14,5"), from hw.machine.
	static var hardwareIdentifier: String { sysctlString("hw.machine") ?? "Unknown" }

	/// The OS build ("22C152"), from kern.osversion.
	static var osBuild: String? { sysctlString("kern.osversion") }

	/// arm64e when the CPU reports that subtype, else arm64; nil if unknown.
	static var architecture: String? {
		guard let type = sysctlInt32("hw.cputype") else { return nil }
		let arm64: Int32 = 0x0100_000C // CPU_TYPE_ARM | CPU_ARCH_ABI64
		guard type == arm64 else { return type == 7 || type == 0x0100_0007 ? "x86_64" : nil }
		return sysctlInt32("hw.cpusubtype") == 2 ? "arm64e" : "arm64"
	}

	/// Marketed memory: the measured physical memory rounded up to a whole
	/// gigabyte (the OS reserves a little, so the raw figure is slightly lower).
	static func memoryDescription(physicalMemory: UInt64) -> String {
		let gibibyte = 1_073_741_824.0
		let value = Double(physicalMemory) / gibibyte
		guard value > 0 else { return "Unknown" }
		return "\(Int(value.rounded(.up))) GB"
	}
}

/// What the UI layer reads from UIKit for the profile.
struct ZagDeviceDisplayInfo: Equatable, Sendable {
	let pixelWidth: Int
	let pixelHeight: Int
	let scale: Double
}

enum ZagDeviceProfile {
	/// The device facts in display order; nothing is invented when a value is
	/// unavailable.
	static func facts(model: ZagDeviceModel, systemName: String, systemVersion: String, build: String?,
					  architecture: String?, physicalMemory: UInt64, volumeTotal: Int64?,
					  display: ZagDeviceDisplayInfo?, byteFormatter: (Int64) -> String) -> [ZagDeviceFact] {
		var facts: [ZagDeviceFact] = []
		if let name = model.marketingName { facts.append(.init(title: "Model", value: name, source: .modelList)) }
		facts.append(.init(title: "Model Identifier", value: model.identifier, source: .measured))
		if let chip = model.chip { facts.append(.init(title: "Chip", value: chip, source: .modelList)) }
		facts.append(.init(title: "Software", value: "\(systemName) \(systemVersion)" + (build.map { " (\($0))" } ?? ""), source: .measured))
		if physicalMemory > 0 {
			facts.append(.init(title: "Memory", value: ZagDeviceSystem.memoryDescription(physicalMemory: physicalMemory), source: .measured))
		}
		if let volumeTotal, volumeTotal > 0 {
			facts.append(.init(title: "Capacity", value: byteFormatter(volumeTotal), source: .measured))
		}
		if let display, display.pixelWidth > 0, display.pixelHeight > 0 {
			let scale = display.scale.rounded() == display.scale ? "\(Int(display.scale))" : String(format: "%.2f", display.scale)
			facts.append(.init(title: "Display", value: "\(min(display.pixelWidth, display.pixelHeight)) × \(max(display.pixelWidth, display.pixelHeight)) pixels @\(scale)x", source: .measured))
		}
		if let architecture { facts.append(.init(title: "Architecture", value: architecture, source: .measured)) }
		return facts
	}
}

// MARK: - Readiness

/// Whether Zag Store can sign and install on this device right now, from the
/// existing pairing and link services. A capability that is not needed is
/// never shown as an error.
struct ZagDeviceReadiness: Equatable, Sendable {
	enum Level: Int, Comparable, Sendable {
		case ready, attention, actionRequired
		static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
	}

	enum Pairing: Equatable, Sendable {
		case missing
		case cleanupPending
		case saved
		case verified(Date)
		case invalid
		case unverified(String)
	}

	enum Connection: Equatable, Sendable {
		case notChecked, checking, connected(Date?), problem(String), disconnected
	}

	let pairing: Pairing
	let connection: Connection
	/// Signing readiness for the selected Signing Method, from the
	/// authoritative Apple ID catalog and certificates.
	let signing: ZagSigningReadiness
	/// Zag VPN connects by itself when a device operation needs it, so a
	/// disconnected tunnel is not a problem.
	var connectsAutomatically = false

	/// Usable signing methods ("Apple ID (name)", "2 certificates").
	var signingMethods: [String] { signing.usableMethods }

	var level: Level {
		switch pairing {
		case .missing, .cleanupPending, .invalid: return .actionRequired
		default: break
		}
		if !signing.isReady { return .actionRequired }
		switch connection {
		case .connected: return .ready
		case .problem: return .attention
		case .notChecked, .disconnected: return connectsAutomatically ? .ready : .attention
		case .checking: return .attention
		}
	}

	/// One line for the overview; the rows below give the details.
	var headline: String {
		switch pairing {
		case .missing: return ZagAppLanguage.localized("Pair this device to install apps")
		case .cleanupPending: return ZagAppLanguage.localized("Finish removing the old pairing")
		case .invalid: return ZagAppLanguage.localized("Pairing needs to be renewed")
		default: break
		}
		if !signing.isReady {
			return signing.usableMethods.isEmpty ? "Add a signing method to sign apps" : "Signing needs attention"
		}
		switch connection {
		case .connected: return "Ready to sign and install"
		case .checking: return ZagAppLanguage.localized("Checking connection…")
		case .problem: return ZagAppLanguage.localized("Connection needs attention")
		case .notChecked, .disconnected:
			return connectsAutomatically ? "Ready to sign and install" : "Ready to sign · connect Zag VPN to install"
		}
	}

	var pairingText: String {
		switch pairing {
		case .missing: return ZagAppLanguage.localized("Not paired")
		case .cleanupPending: return ZagAppLanguage.localized("Cleanup required")
		case .saved: return "Saved"
		case .verified: return "Verified"
		case .invalid: return ZagAppLanguage.localized("Needs renewal")
		case .unverified: return ZagAppLanguage.localized("Saved, not verified")
		}
	}

	var connectionText: String {
		switch connection {
		case .notChecked: return "Not checked"
		case .checking: return "Checking…"
		case .connected: return "Reachable"
		case .problem: return ZagAppLanguage.localized("Not responding")
		case .disconnected: return connectsAutomatically ? "On demand" : "Not connected"
		}
	}

	/// "Checked 3 min ago"-style freshness; nil when there is no evidence.
	static func freshness(of date: Date?, now: Date) -> String? {
		guard let date else { return nil }
		let seconds = max(0, now.timeIntervalSince(date))
		if seconds < 60 { return "just now" }
		if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
		if seconds < 86_400 { return "\(Int(seconds / 3600)) h ago" }
		return "\(Int(seconds / 86_400)) d ago"
	}
}
