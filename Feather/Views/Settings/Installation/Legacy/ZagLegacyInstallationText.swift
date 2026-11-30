import Foundation

/// Copy shared by the legacy Installation screens (pure text; tested).
enum ZagLegacyInstallationText {
	static let rejected = "This device no longer trusts the imported pairing file. Create a new pairing file on your computer and import it. Your apps and Apple IDs are not affected."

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
