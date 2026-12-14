import Foundation

/// The computer running Zag Loader, as named by `hostPlatform` in the USB
/// setup bootstrap. Wording only: it never authenticates the device, selects
/// a pairing format or relaxes a check. A Loader that sends no platform
/// (every release before this field existed) gets neutral "computer" wording.
enum ZagHostComputer: Equatable {
	case mac
	case pc
	case computer

	init(platform: String?) {
		switch platform {
		case "macos": self = .mac
		case "windows": self = .pc
		default: self = .computer
		}
	}

	/// Picks one of three complete sentences, each its own catalogue entry,
	/// so no translated sentence is assembled from fragments.
	func pick(mac: String, pc: String, computer: String) -> String {
		switch self {
		case .mac: return mac
		case .pc: return pc
		case .computer: return computer
		}
	}

	func localized(mac: String, pc: String, computer: String) -> String {
		ZagAppLanguage.localized(pick(mac: mac, pc: pc, computer: computer))
	}

	func template(mac: String, pc: String, computer: String, arguments: [String]) -> String {
		ZagAppLanguage.template(pick(mac: mac, pc: pc, computer: computer), arguments: arguments)
	}
}
