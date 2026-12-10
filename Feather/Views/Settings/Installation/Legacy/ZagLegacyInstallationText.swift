import Foundation

/// Copy shared by the legacy Installation screens (pure text; tested).
enum ZagLegacyInstallationText {
	static let rejected = "This device no longer trusts the imported pairing file. Create a new pairing file on your computer and import it. Your apps and Apple IDs are not affected."

	enum SelfRenewal: Equatable {
		case verified
		case pairingOnly
		case notApplicable

		var text: String {
			switch self {
			case .verified: return "Ready"
			case .pairingOnly: return "Not Verified"
			case .notApplicable: return "Not Needed"
			}
		}
	}

	/// A pairing alone does not make this copy renewable: its signing
	/// ownership must also be verified on the device.
	static func selfRenewal(freeAppleIDCopy: Bool, ownershipVerified: Bool) -> SelfRenewal {
		guard freeAppleIDCopy else { return .notApplicable }
		return ownershipVerified ? .verified : .pairingOnly
	}

	static func troubleshooting(hasPairing: Bool, pairingRejected: Bool, tunnelUp: Bool, servicesVerified: Bool, developerMode: Bool?) -> String {
		if !hasPairing {
			return "Import a pairing file created on a computer for this device, then connect LocalDevVPN."
		}
		if pairingRejected { return rejected }
		if !tunnelUp {
			return "Connect LocalDevVPN to reach this device's services, then tap Reconnect."
		}
		if !servicesVerified {
			return "LocalDevVPN is connected. Tap Reconnect to check the device services."
		}
		if developerMode == false {
			return "Apps signed with an Apple ID need Developer Mode: Settings → Privacy & Security → Developer Mode."
		}
		return "Ready to install. Keep LocalDevVPN connected while apps install or renew."
	}
}
