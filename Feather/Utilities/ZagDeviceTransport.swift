import Foundation

/// The one decision about how Zag Store talks to this device's services.
/// Every installation, inventory, profile, pairing and heartbeat path asks
/// this value; nothing else checks the OS version for transport.
///
/// - iOS/iPadOS 17 and newer: RemotePairing (RPPairing) through Zag VPN.
///   `remotepairingd` and its pairing protocol first shipped in iOS 17.
/// - iOS/iPadOS 16: the classic lockdown transport (lockdownd on port 62078)
///   with an imported lockdown pairing file, kept alive by the heartbeat.
enum ZagDeviceTransport: String, Sendable, CaseIterable {
	case legacyLockdown
	case rpPairing

	/// First major version with RemotePairing.
	static let rpPairingMinimumMajorVersion = 17

	static func select(operatingSystemMajorVersion major: Int) -> ZagDeviceTransport {
		major >= rpPairingMinimumMajorVersion ? .rpPairing : .legacyLockdown
	}

	/// Fixed for the life of the process.
	static let current: ZagDeviceTransport = {
		if #available(iOS 17.0, *) { return .rpPairing }
		return .legacyLockdown
	}()

	/// The device itself, as seen through Zag VPN (ZagDeviceLink.peerAddress).
	static let peerAddress = "10.7.0.1"
	static let lockdownPort: UInt16 = 62078
	static let remotePairingPort: UInt16 = 49152

	var isLegacy: Bool { self == .legacyLockdown }

	var displayName: String {
		switch self {
		case .legacyLockdown: return ZagAppLanguage.localized("Lockdown Pairing File")
		case .rpPairing: return "RPPairing"
		}
	}

	/// The port whose acceptance shows the device services are reachable.
	var servicePort: UInt16 {
		switch self {
		case .legacyLockdown: return Self.lockdownPort
		case .rpPairing: return Self.remotePairingPort
		}
	}

	/// Operations the transport cannot perform. Callers show the reason
	/// rather than attempting them.
	func unsupportedReason(_ operation: ZagDeviceOperation) -> String? {
		switch (self, operation) {
		case (.legacyLockdown, .createPairing):
			return "iOS 16 cannot create a pairing on this device. Generate a pairing file on a computer and import it."
		case (.legacyLockdown, .sharedDocuments), (.legacyLockdown, .sideStorePairingTransfer):
			return ZagAppLanguage.localized("This diagnostic is available only with RPPairing on iOS 17 or later.")
		default:
			return nil
		}
	}
}

enum ZagDeviceOperation: Sendable {
	case createPairing
	case install
	case uninstall
	case installedApps
	case appIcons
	case readProfiles
	case installProfiles
	case healthCheck
	case sharedDocuments
	case sideStorePairingTransfer
}
