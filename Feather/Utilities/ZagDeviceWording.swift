import Foundation

/// The user-facing name of the running device: "iPhone", "iPad", or the
/// generic "device" when the hardware is not recognised. Uses the hardware
/// model, so an iPhone build running on an iPad still says "iPad".
///
/// Only for user-visible text. Protocol identifiers, client-info strings and
/// internal constants keep their own fixed spelling.
enum ZagDeviceWording {
	static let noun: String = name(for: ZagDeviceFamilyPolicy.currentDevice())

	static func name(for device: ZagDeviceFamilyPolicy.Device) -> String {
		switch device {
		case .phone: "iPhone"
		case .pad: "iPad"
		case .unknown: "device"
		}
	}
}
