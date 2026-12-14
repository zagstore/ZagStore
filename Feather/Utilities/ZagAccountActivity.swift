import Foundation
import CryptoKit

// Account Activity: a versioned, provider-neutral history of what happened to
// a Zag Account (or, until accounts exist, to the local guest profile).
//
// Foundation only, so scripts/ZagAccountActivityModelTests.swift compiles it
// on the host. Nothing here talks to a server, Patreon or any membership
// provider. Future services add events through `ZagAccountActivitySource`
// and `ZagAccountActivityStore.merge(remote:)`; membership benefits must come
// from authenticated server entitlements, never from these records.
//
// Events never carry secrets: `ZagAccountActivityPayload` refuses keys and
// values that look like credentials, tokens, keys, pairing records or full
// device identifiers, and the store re-validates everything it reads.

/// Whose history a record belongs to. Each scope has its own file, so
/// switching accounts can never show another account's history.
struct ZagAccountActivityScope: Hashable, Codable, Sendable {
	/// `guest` for the local profile; `account` for a signed-in Zag Account.
	enum Kind: String, Codable, Sendable { case guest, account }

	let kind: Kind
	/// A one-way digest of the account identifier (never the identifier).
	let ownerDigest: String

	static let guest = ZagAccountActivityScope(kind: .guest, ownerDigest: "local")

	/// The scope of a Zag Account, from its server identifier.
	static func account(identifier: String) -> ZagAccountActivityScope {
		let digest = SHA256.hash(data: Data(("zag-account-activity:" + identifier).utf8))
		return ZagAccountActivityScope(kind: .account, ownerDigest: digest.prefix(16).map { String(format: "%02x", $0) }.joined())
	}

	/// File name for this scope; derived only from the digest.
	var fileName: String { "\(kind.rawValue)-\(ownerDigest).json" }
}

enum ZagAccountActivityCategory: String, Codable, CaseIterable, Sendable {
	case account, profile, preferences, backup, repositories, devices, membership, security
	/// Written by a newer version; kept and shown generically.
	case other

	init(from decoder: Decoder) throws {
		let raw = try decoder.singleValueContainer().decode(String.self)
		self = ZagAccountActivityCategory(rawValue: raw) ?? .other
	}

	var title: String {
		switch self {
		case .account: return "Account"
		case .profile: return "Profile"
		case .preferences: return "Preferences"
		case .backup: return "Backups"
		case .repositories: return "Repositories"
		case .devices: return "Devices"
		case .membership: return "Membership"
		case .security: return "Security"
		case .other: return "Other"
		}
	}
}

/// An open set of event kinds: unknown kinds written by a newer version or a
/// server decode and display generically instead of failing.
struct ZagAccountActivityKind: RawRepresentable, Hashable, Codable, Sendable {
	let rawValue: String
	init(rawValue: String) { self.rawValue = rawValue }
	init(_ rawValue: String) { self.rawValue = rawValue }

	init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
	func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		try container.encode(rawValue)
	}

	// Events Zag Store records today (guest profile, on this device).
	static let avatarChanged = Self("profile.avatar.changed")
	static let avatarRemoved = Self("profile.avatar.removed")
	static let settingsBackupExported = Self("backup.settings.exported")
	static let settingsBackupRestored = Self("backup.settings.restored")
	static let settingsBackupFailed = Self("backup.settings.failed")

	// Reserved for Zag Accounts; nothing records these yet.
	static let accountCreated = Self("account.created")
	static let profileUpdated = Self("profile.updated")
	static let preferencesUpdated = Self("preferences.updated")
	static let backupCreated = Self("backup.cloud.created")
	static let backupSynchronised = Self("backup.cloud.synchronised")
	static let backupRestored = Self("backup.cloud.restored")
	static let backupSyncFailed = Self("backup.cloud.failed")
	static let repositoryImported = Self("repositories.imported")
	static let repositoriesSynchronised = Self("repositories.synchronised")
	static let deviceLinked = Self("devices.linked")
	static let deviceRemoved = Self("devices.removed")
	static let membershipActivated = Self("membership.activated")
	static let membershipChanged = Self("membership.changed")
	static let membershipProviderLinked = Self("membership.provider.linked")
	static let membershipProviderDisconnected = Self("membership.provider.disconnected")
	static let securitySignIn = Self("security.sign-in")
	static let securityPasswordChanged = Self("security.password.changed")

	/// A readable title for known kinds; unknown kinds fall back to the
	/// category so a newer event is never shown as raw text.
	func title(category: ZagAccountActivityCategory) -> String {
		switch self {
		case .avatarChanged: return ZagAppLanguage.localized("Profile photo changed")
		case .avatarRemoved: return ZagAppLanguage.localized("Profile photo removed")
		case .settingsBackupExported: return ZagAppLanguage.localized("Settings backup exported")
		case .settingsBackupRestored: return ZagAppLanguage.localized("Settings restored from backup")
		case .settingsBackupFailed: return ZagAppLanguage.localized("Settings backup could not be restored")
		case .accountCreated: return ZagAppLanguage.localized("Account created")
		case .profileUpdated: return ZagAppLanguage.localized("Profile updated")
		case .preferencesUpdated: return ZagAppLanguage.localized("Preferences updated")
		case .backupCreated: return ZagAppLanguage.localized("Backup created")
		case .backupSynchronised: return ZagAppLanguage.localized("Backup synchronised")
		case .backupRestored: return ZagAppLanguage.localized("Backup restored")
		case .backupSyncFailed: return ZagAppLanguage.localized("Backup synchronisation failed")
		case .repositoryImported: return ZagAppLanguage.localized("Repository imported")
		case .repositoriesSynchronised: return ZagAppLanguage.localized("Repositories synchronised")
		case .deviceLinked: return ZagAppLanguage.localized("Device linked")
		case .deviceRemoved: return ZagAppLanguage.localized("Device removed")
		case .membershipActivated: return ZagAppLanguage.localized("Membership activated")
		case .membershipChanged: return ZagAppLanguage.localized("Membership changed")
		case .membershipProviderLinked: return ZagAppLanguage.localized("Membership account linked")
		case .membershipProviderDisconnected: return ZagAppLanguage.localized("Membership account disconnected")
		case .securitySignIn: return "Signed in"
		case .securityPasswordChanged: return ZagAppLanguage.localized("Password changed")
		default: return "\(category.title) activity"
		}
	}
}

enum ZagAccountActivityOutcome: String, Codable, Sendable {
	case succeeded, failed, pending, cancelled
	case unknown

	init(from decoder: Decoder) throws {
		let raw = try decoder.singleValueContainer().decode(String.self)
		self = ZagAccountActivityOutcome(rawValue: raw) ?? .unknown
	}
}

/// Where a record came from. Remote records keep the server's identifier so
/// reconciliation can replace a local copy instead of duplicating it.
enum ZagAccountActivityOrigin: Codable, Hashable, Sendable {
	case local
	case remote(serverID: String)
}

/// Small, typed, non-secret details. Values are limited to short strings,
/// numbers, booleans and dates.
struct ZagAccountActivityPayload: Codable, Equatable, Sendable {
	enum Value: Codable, Equatable, Sendable {
		case string(String), integer(Int), bool(Bool), date(Date)
	}

	static let maximumEntries = 12
	static let maximumStringLength = 200
	/// Key fragments that are never accepted: credentials, tokens, keys,
	/// pairing data and hardware identifiers.
	static let forbiddenKeyFragments = [
		"token", "password", "passcode", "secret", "credential", "cookie", "session",
		"privatekey", "private_key", "p12", "pkcs", "certificate", "pairing", "udid",
		"serial", "imei", "ecid", "email", "appleid", "apple_id", "authorization", "bearer"
	]

	private(set) var values: [String: Value] = [:]

	init() {}

	init(_ values: [String: Value]) throws {
		for (key, value) in values { try set(value, for: key) }
	}

	enum Rejection: Error, Equatable {
		case tooManyEntries, forbiddenKey(String), invalidKey(String), valueTooLong(String), sensitiveValue(String)
	}

	mutating func set(_ value: Value, for key: String) throws {
		try Self.validate(key: key, value: value)
		guard values[key] != nil || values.count < Self.maximumEntries else { throw Rejection.tooManyEntries }
		values[key] = value
	}

	subscript(key: String) -> Value? { values[key] }

	static func validate(key: String, value: Value) throws {
		guard (1...40).contains(key.count), key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") }) else {
			throw Rejection.invalidKey(key)
		}
		let lowered = key.lowercased()
		if forbiddenKeyFragments.contains(where: { lowered.contains($0) }) { throw Rejection.forbiddenKey(key) }
		if case .string(let text) = value {
			guard text.count <= maximumStringLength else { throw Rejection.valueTooLong(key) }
			if looksSensitive(text) { throw Rejection.sensitiveValue(key) }
		}
	}

	/// Values that look like PEM blocks, bearer tokens, JWTs, 40-hex UDIDs or
	/// 25-character UDIDs are refused even under an innocuous key.
	static func looksSensitive(_ text: String) -> Bool {
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		if trimmed.contains("-----BEGIN") || trimmed.lowercased().hasPrefix("bearer ") { return true }
		let parts = trimmed.split(separator: ".")
		if parts.count == 3, parts.allSatisfy({ $0.count >= 10 && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }) { return true }
		let hex = trimmed.replacingOccurrences(of: "-", with: "")
		if hex.count == 40 || hex.count == 24, hex.allSatisfy(\.isHexDigit) { return true }
		if trimmed.count >= 32, !trimmed.contains(" "), trimmed.allSatisfy({ $0.isLetter || $0.isNumber || "+/=_-".contains($0) }) { return true }
		return false
	}

	init(from decoder: Decoder) throws {
		let raw = try decoder.singleValueContainer().decode([String: Value].self)
		// A stored or remote payload that fails validation is dropped, not
		// shown: an older build or a server bug must not surface a secret.
		self = (try? ZagAccountActivityPayload(raw)) ?? ZagAccountActivityPayload()
	}

	func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		try container.encode(values)
	}
}

struct ZagAccountActivityEvent: Codable, Identifiable, Equatable, Sendable {
	static let currentSchema = 1

	var schema = ZagAccountActivityEvent.currentSchema
	/// Stable across devices and reconciliation: a UUID for local events, the
	/// server's identifier for remote ones.
	let id: String
	let occurredAt: Date
	var recordedAt: Date
	let category: ZagAccountActivityCategory
	let kind: ZagAccountActivityKind
	var outcome: ZagAccountActivityOutcome
	var origin: ZagAccountActivityOrigin
	var payload: ZagAccountActivityPayload
	/// The scope the event was recorded under; checked on every read.
	let scope: ZagAccountActivityScope

	var title: String { kind.title(category: category) }
}

/// Future services (Zag Accounts, cloud backup, memberships) deliver
/// server-side history through this interface. Nothing implements it yet.
protocol ZagAccountActivitySource: Sendable {
	func page(for scope: ZagAccountActivityScope, after cursor: String?, limit: Int) async throws -> ZagAccountActivityPage
}

struct ZagAccountActivityPage: Sendable {
	let events: [ZagAccountActivityEvent]
	/// Opaque; pass back to get the next, older page.
	let nextCursor: String?
}

/// One file per scope in Application Support/ZagAccountActivity. Bounded,
/// deduplicated by identifier and validated on every load.
final class ZagAccountActivityStore: @unchecked Sendable {
	static let maximumEvents = 300
	static let fileFormat = 1

	private struct File: Codable {
		var format: Int
		var events: [ZagAccountActivityEvent]

		init(format: Int, events: [ZagAccountActivityEvent]) {
			self.format = format
			self.events = events
		}

		/// One malformed record is skipped; it never hides the rest.
		init(from decoder: Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			format = try container.decode(Int.self, forKey: .format)
			var list = try container.nestedUnkeyedContainer(forKey: .events)
			var events: [ZagAccountActivityEvent] = []
			while !list.isAtEnd {
				if let event = try? list.decode(ZagAccountActivityEvent.self) { events.append(event) }
				else { _ = try? list.decode(Skipped.self) }
			}
			self.events = events
		}

		private struct Skipped: Decodable {}
	}

	let directory: URL
	private let lock = NSLock()

	init(directory: URL) { self.directory = directory }

	static var standard: ZagAccountActivityStore {
		let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
			?? FileManager.default.temporaryDirectory
		return ZagAccountActivityStore(directory: base.appendingPathComponent("ZagAccountActivity", isDirectory: true))
	}

	func url(for scope: ZagAccountActivityScope) -> URL { directory.appendingPathComponent(scope.fileName) }

	/// Newest first. Events stored under another scope are never returned.
	func events(for scope: ZagAccountActivityScope) -> [ZagAccountActivityEvent] {
		lock.lock(); defer { lock.unlock() }
		return load(scope)
	}

	@discardableResult
	func record(_ kind: ZagAccountActivityKind, category: ZagAccountActivityCategory,
				outcome: ZagAccountActivityOutcome = .succeeded,
				payload: ZagAccountActivityPayload = ZagAccountActivityPayload(),
				scope: ZagAccountActivityScope = .guest, at date: Date = Date()) -> ZagAccountActivityEvent {
		let event = ZagAccountActivityEvent(id: UUID().uuidString, occurredAt: date, recordedAt: date,
											category: category, kind: kind, outcome: outcome,
											origin: .local, payload: payload, scope: scope)
		lock.lock(); defer { lock.unlock() }
		// A file this version cannot read (a newer format) is never replaced.
		guard var events = loadIfWritable(scope) else { return event }
		events.append(event)
		save(Self.normalised(events), scope: scope)
		return event
	}

	/// Merges server history: a remote record replaces any record with the
	/// same identifier, and records for another scope are ignored.
	func merge(remote: [ZagAccountActivityEvent], into scope: ZagAccountActivityScope) {
		lock.lock(); defer { lock.unlock() }
		guard let local = loadIfWritable(scope) else { return }
		save(Self.reconciled(local: local, remote: remote, scope: scope), scope: scope)
	}

	/// Removes this scope's history only (account removal, user request).
	func clear(_ scope: ZagAccountActivityScope) {
		lock.lock(); defer { lock.unlock() }
		try? FileManager.default.removeItem(at: url(for: scope))
	}

	static func reconciled(local: [ZagAccountActivityEvent], remote: [ZagAccountActivityEvent],
						   scope: ZagAccountActivityScope) -> [ZagAccountActivityEvent] {
		var byID: [String: ZagAccountActivityEvent] = [:]
		for event in local where event.scope == scope { byID[event.id] = event }
		for event in remote where event.scope == scope {
			guard case .remote = event.origin else { continue }
			byID[event.id] = event
		}
		return normalised(Array(byID.values))
	}

	/// Newest first, unique identifiers, at most `maximumEvents`.
	static func normalised(_ events: [ZagAccountActivityEvent]) -> [ZagAccountActivityEvent] {
		var seen = Set<String>()
		let sorted = events.sorted { ($0.occurredAt, $0.id) > ($1.occurredAt, $1.id) }
		return Array(sorted.filter { seen.insert($0.id).inserted }.prefix(maximumEvents))
	}

	/// Decodes a stored file, migrating older formats. Unknown future formats
	/// are left untouched on disk and read as empty.
	static func decode(_ data: Data, scope: ZagAccountActivityScope) -> [ZagAccountActivityEvent]? {
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .iso8601
		guard let header = try? decoder.decode([String: AnyCodableNumber].self, from: data),
			  let format = header["format"]?.value else {
			return nil
		}
		guard format <= fileFormat else { return nil }
		// Format 1 is current; future migrations transform older formats here.
		guard let file = try? decoder.decode(File.self, from: data) else { return nil }
		return normalised(file.events.filter { $0.scope == scope && $0.schema <= ZagAccountActivityEvent.currentSchema })
	}

	private func load(_ scope: ZagAccountActivityScope) -> [ZagAccountActivityEvent] {
		loadIfWritable(scope) ?? []
	}

	/// Nil when a file exists but cannot be read by this version.
	private func loadIfWritable(_ scope: ZagAccountActivityScope) -> [ZagAccountActivityEvent]? {
		guard let data = try? Data(contentsOf: url(for: scope)) else { return [] }
		return Self.decode(data, scope: scope)
	}

	private func save(_ events: [ZagAccountActivityEvent], scope: ZagAccountActivityScope) {
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		encoder.outputFormatting = [.sortedKeys]
		guard let data = try? encoder.encode(File(format: Self.fileFormat, events: events)) else { return }
		try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		try? data.write(to: url(for: scope), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
	}
}

/// Reads only the numeric `format` field of a file header, ignoring others.
private struct AnyCodableNumber: Decodable {
	let value: Int?
	init(from decoder: Decoder) throws {
		value = try? decoder.singleValueContainer().decode(Int.self)
	}
}

extension Notification.Name {
	/// Posted on the main queue after the local account history changes.
	static let zagAccountActivityDidChange = Notification.Name("ZagStore.accountActivityDidChange")
}

/// The one place app code records account activity today.
enum ZagAccountActivityRecorder {
	static func record(_ kind: ZagAccountActivityKind, category: ZagAccountActivityCategory,
					   outcome: ZagAccountActivityOutcome = .succeeded,
					   payload: ZagAccountActivityPayload = ZagAccountActivityPayload()) {
		ZagAccountActivityStore.standard.record(kind, category: category, outcome: outcome, payload: payload)
		DispatchQueue.main.async {
			NotificationCenter.default.post(name: .zagAccountActivityDidChange, object: nil)
		}
	}
}
