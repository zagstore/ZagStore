import Foundation

// Build 84: Apple's memory capabilities, requested only through Apple's own
// provisioning. Zag Store never writes an entitlement that the issued profile
// does not grant: `ZagFreeAccountEntitlements.resolve` keeps every key only
// when the profile allows it, and this file only decides what to *request*.
// A refused or unsupported capability never blocks ordinary signing,
// installation or refresh; the app is then signed without it.

enum ZagMemoryCapability: String, CaseIterable, Sendable, Codable {
	case increasedMemoryLimit = "com.apple.developer.kernel.increased-memory-limit"
	case extendedVirtualAddressing = "com.apple.developer.kernel.extended-virtual-addressing"

	var entitlementKey: String { rawValue }

	/// The developer-services capability type enabled on the App ID.
	var portalCapabilityID: String {
		switch self {
		case .increasedMemoryLimit: "INCREASED_MEMORY_LIMIT"
		case .extendedVirtualAddressing: "EXTENDED_VIRTUAL_ADDRESSING"
		}
	}

	var title: String {
		switch self {
		case .increasedMemoryLimit: "Increased Memory Limit"
		case .extendedVirtualAddressing: "Extended Virtual Addressing"
		}
	}

	var preferenceKey: String {
		switch self {
		case .increasedMemoryLimit: "ZagStore.memory.increasedMemoryLimit"
		case .extendedVirtualAddressing: "ZagStore.memory.extendedVirtualAddressing"
		}
	}

	/// True when the value is the boolean `true` (not a number or string).
	static func isGranted(_ value: Any?) -> Bool {
		guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
		return number.boolValue
	}
}

/// The user's choices in Settings › Memory Management. Off by default: turning
/// one on is the user's confirmation that Zag Store may enable the capability
/// on the App IDs it signs Zag Store with, at the next signing or refresh.
enum ZagMemoryPreferences {
	static let signedAppsKey = "ZagStore.memory.signedApps"

	static func isEnabled(_ capability: ZagMemoryCapability, defaults: UserDefaults = .standard) -> Bool {
		defaults.bool(forKey: capability.preferenceKey)
	}

	static func set(_ capability: ZagMemoryCapability, _ value: Bool, defaults: UserDefaults = .standard) {
		defaults.set(value, forKey: capability.preferenceKey)
	}

	/// Capabilities to request for Zag Store and its Containers runtime.
	static func storeRequests(defaults: UserDefaults = .standard) -> Set<ZagMemoryCapability> {
		Set(ZagMemoryCapability.allCases.filter { isEnabled($0, defaults: defaults) })
	}

	/// Whether other apps' own memory requests may enable the capability on
	/// their App IDs too (otherwise they are signed only with what the profile
	/// already grants, exactly as before Build 84).
	static func appliesToSignedApps(defaults: UserDefaults = .standard) -> Bool {
		defaults.bool(forKey: signedAppsKey)
	}
}

enum ZagMemoryCapabilityRequest {
	/// The app's entitlements request with each capability added as `true`.
	static func adding(_ capabilities: Set<ZagMemoryCapability>, to entitlements: ZagEntitlementSet) throws -> ZagEntitlementSet {
		guard !capabilities.isEmpty else { return entitlements }
		var values = entitlements.dictionary
		for capability in capabilities { values[capability.entitlementKey] = true }
		return try ZagEntitlementSet(values)
	}

	/// Capabilities the request asks for (`true`).
	static func requested(in entitlements: [String: Any]) -> Set<ZagMemoryCapability> {
		Set(ZagMemoryCapability.allCases.filter { ZagMemoryCapability.isGranted(entitlements[$0.entitlementKey]) })
	}

	/// Requested capabilities that the issued profile does not grant.
	static func missing(requested: [String: Any], profile: [String: Any]) -> Set<ZagMemoryCapability> {
		Self.requested(in: requested).filter { !ZagMemoryCapability.isGranted(profile[$0.entitlementKey]) }
	}
}

/// Capabilities Apple refused for an App ID recently, so a refresh does not
/// repeat the same request (and spend the request budget) every time. A
/// refusal is retried after `retryAfter`, or at once with Request Again.
struct ZagMemoryCapabilityLedger {
	static let retryAfter: TimeInterval = 24 * 60 * 60
	private let key = "ZagStore.memory.refusals"
	let defaults: UserDefaults

	init(defaults: UserDefaults = .standard) { self.defaults = defaults }

	private func id(_ capability: ZagMemoryCapability, team: String, bundle: String) -> String {
		"\(team)|\(bundle)|\(capability.portalCapabilityID)"
	}

	func recentlyRefused(_ capability: ZagMemoryCapability, team: String, bundle: String, now: Date = Date()) -> Bool {
		guard let stamp = (defaults.dictionary(forKey: key) ?? [:])[id(capability, team: team, bundle: bundle)] as? Date else { return false }
		return now.timeIntervalSince(stamp) < Self.retryAfter
	}

	func recordRefusal(_ capability: ZagMemoryCapability, team: String, bundle: String, now: Date = Date()) {
		var all = defaults.dictionary(forKey: key) ?? [:]
		all[id(capability, team: team, bundle: bundle)] = now
		// Bounded: keep the newest 64.
		if all.count > 64, let oldest = all.min(by: { ($0.value as? Date ?? .distantPast) < ($1.value as? Date ?? .distantPast) })?.key {
			all[oldest] = nil
		}
		defaults.set(all, forKey: key)
	}

	func clear() { defaults.removeObject(forKey: key) }

	var refusals: [String] { (defaults.dictionary(forKey: key) ?? [:]).keys.sorted() }
}

/// What a signed component actually has, read from the installed files.
struct ZagMemoryComponentStatus: Sendable, Equatable {
	enum State: Sendable, Equatable {
		/// The signature contains the entitlement (true).
		case active
		/// The profile grants it but the signature does not include it yet:
		/// the next signing or refresh can add it.
		case grantedNotSigned
		/// Neither the profile nor the signature has it.
		case notGranted
		/// The signature could not be read (for example a simulator build).
		case unknown
	}

	let capability: ZagMemoryCapability
	let state: State

	static func evaluate(_ capability: ZagMemoryCapability, signed: [String: Any]?, profile: [String: Any]?) -> Self {
		guard let signed else { return .init(capability: capability, state: .unknown) }
		if ZagMemoryCapability.isGranted(signed[capability.entitlementKey]) { return .init(capability: capability, state: .active) }
		if let profile, ZagMemoryCapability.isGranted(profile[capability.entitlementKey]) {
			return .init(capability: capability, state: .grantedNotSigned)
		}
		return .init(capability: capability, state: .notGranted)
	}
}
