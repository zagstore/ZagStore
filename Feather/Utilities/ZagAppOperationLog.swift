import Foundation

// App Activity's structured history: one event per confirmed outcome
// (imported, signed, installed, updated, refreshed, failed) and a few
// Zag Store events (sources, certificates, pairing, self-updates, storage
// cleanup). Events carry correlation keys, so the timeline can join the
// stages of one operation (an update's import, signing and installation)
// without guessing from app names.
//
// Correlation keys:
// - "imported:<uuid>"     an Imported record (the IPA Zag Store unpacked);
// - "signed:<uuid>"       a Signed record (certificate or Apple Account copy);
// - "transaction:<uuid>"  one attempt of the update coordinator;
// - "self-update:<sha>"   a Zag Store self-update, by expected executable digest.
//
// Only outcomes are recorded, never probes, repository refreshes or
// intermediate stages. Nothing here is sent anywhere.
//
// Foundation only, so scripts/ZagDevicesActivityTests.swift compiles it on
// the host.

struct ZagAppOperationKind: RawRepresentable, Codable, Hashable, Sendable {
	let rawValue: String
	init(rawValue: String) { self.rawValue = rawValue }
	init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
	func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		try container.encode(rawValue)
	}

	static let imported = Self(rawValue: "app.imported")
	static let signed = Self(rawValue: "app.signed")
	static let installed = Self(rawValue: "app.installed")
	static let updated = Self(rawValue: "app.updated")
	static let refreshed = Self(rawValue: "app.refreshed")
	static let failed = Self(rawValue: "app.failed")
	static let storeUpdated = Self(rawValue: "store.updated")
	static let sourceAdded = Self(rawValue: "source.added")
	static let sourceRemoved = Self(rawValue: "source.removed")
	static let certificateAdded = Self(rawValue: "certificate.added")
	static let devicePaired = Self(rawValue: "device.paired")
	static let pairingReplaced = Self(rawValue: "device.pairingReplaced")
	static let storageCleaned = Self(rawValue: "storage.cleaned")

	/// Outcomes of an app operation, joined by correlation keys.
	var isAppOperation: Bool { [.imported, .signed, .installed, .updated, .refreshed, .failed].contains(self) }
}

/// The repository an operation came from, captured when it happened, so a
/// later rename, removal or a second repository offering the same app never
/// changes what history says.
struct ZagAppOperationSource: Codable, Hashable, Sendable {
	var name: String
	var identity: String?
	var iconURL: String?
}

struct ZagAppOperationEvent: Codable, Identifiable, Hashable, Sendable {
	enum Method: String, Codable, Sendable { case appleAccount, certificate }

	static let schema = 1
	static let detailLimit = 300

	var schema = Self.schema
	let id: String
	let occurredAt: Date
	let kind: ZagAppOperationKind
	var keys: [String]
	/// App, source or certificate name as shown to the user.
	var name: String?
	var bundleIdentifier: String?
	/// The version of the package this outcome is about (for an update, the
	/// installed package's own version, not the repository's listing).
	var version: String?
	var build: String?
	var previousVersion: String?
	var source: ZagAppOperationSource?
	/// An https artwork URL, or the file name of an icon in ZagActivityIcons.
	var artwork: String?
	var method: Method?
	/// Already-masked Apple Account label ("e•••@icloud.com"); never an address.
	var account: String?
	var detail: String?
	var phase: String?
	var updateID: String?
	var batchID: String?
	var bytes: Int64?

	init(id: String = UUID().uuidString, occurredAt: Date = Date(), kind: ZagAppOperationKind, keys: [String] = [],
		 name: String? = nil, bundleIdentifier: String? = nil, version: String? = nil, build: String? = nil,
		 previousVersion: String? = nil, source: ZagAppOperationSource? = nil, artwork: String? = nil,
		 method: Method? = nil, account: String? = nil, detail: String? = nil, phase: String? = nil,
		 updateID: String? = nil, batchID: String? = nil, bytes: Int64? = nil) {
		self.id = id
		self.occurredAt = occurredAt
		self.kind = kind
		self.keys = keys
		self.name = name
		self.bundleIdentifier = bundleIdentifier
		self.version = version
		self.build = build
		self.previousVersion = previousVersion
		self.source = source
		self.artwork = artwork
		self.method = method
		self.account = account
		self.detail = detail
		self.phase = phase
		self.updateID = updateID
		self.batchID = batchID
		self.bytes = bytes
		sanitise()
	}

	/// Keeps stored history free of identifiers and secrets: failure text is
	/// shortened and device identifiers and tokens in it are masked, account
	/// labels must already be masked, artwork must be https or a bare file name.
	mutating func sanitise() {
		keys = Array(Set(keys.filter { !$0.isEmpty && $0.count <= 120 })).sorted()
		detail = detail.map(Self.redacted).flatMap { $0.isEmpty ? nil : $0 }
		if let label = account, label.contains("@") && !label.contains("•") { account = nil }
		if let value = artwork {
			if let url = URL(string: value), url.scheme?.lowercased() == "https" {
				artwork = value
			} else if value.contains("/") || value.contains("..") || value.isEmpty {
				artwork = nil
			}
		}
		if let icon = source?.iconURL, URL(string: icon)?.scheme?.lowercased() != "https" { source?.iconURL = nil }
	}

	static func redacted(_ text: String) -> String {
		var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
		let patterns = [
			#"(?i)\b[0-9a-f]{8}-[0-9a-f]{16}\b"#,                // modern UDID
			#"(?i)\b[0-9a-f]{40}\b"#,                            // legacy UDID
			#"(?i)bearer\s+[A-Za-z0-9._~+/=-]+"#,                // tokens
			#"\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#, // JWT
			#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,  // email addresses
		]
		for pattern in patterns {
			value = value.replacingOccurrences(of: pattern, with: "•••", options: .regularExpression)
		}
		if value.count > detailLimit { value = String(value.prefix(detailLimit - 1)) + "…" }
		return value
	}

	init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		schema = try container.decode(Int.self, forKey: .schema)
		id = try container.decode(String.self, forKey: .id)
		occurredAt = try container.decode(Date.self, forKey: .occurredAt)
		kind = try container.decode(ZagAppOperationKind.self, forKey: .kind)
		keys = try container.decodeIfPresent([String].self, forKey: .keys) ?? []
		name = try container.decodeIfPresent(String.self, forKey: .name)
		bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
		version = try container.decodeIfPresent(String.self, forKey: .version)
		build = try container.decodeIfPresent(String.self, forKey: .build)
		previousVersion = try container.decodeIfPresent(String.self, forKey: .previousVersion)
		source = try container.decodeIfPresent(ZagAppOperationSource.self, forKey: .source)
		artwork = try container.decodeIfPresent(String.self, forKey: .artwork)
		method = try? container.decodeIfPresent(Method.self, forKey: .method)
		account = try container.decodeIfPresent(String.self, forKey: .account)
		detail = try container.decodeIfPresent(String.self, forKey: .detail)
		phase = try container.decodeIfPresent(String.self, forKey: .phase)
		updateID = try container.decodeIfPresent(String.self, forKey: .updateID)
		batchID = try container.decodeIfPresent(String.self, forKey: .batchID)
		bytes = try container.decodeIfPresent(Int64.self, forKey: .bytes)
		sanitise()
	}
}

extension Notification.Name {
	static let zagAppOperationLogDidChange = Notification.Name("ZagAppOperationLogDidChange")
}

/// The persisted log: Application Support/ZagAppActivity/operations.json,
/// bounded, newest first, written atomically off the caller's thread.
/// Not in UserDefaults, which settings backups export.
final class ZagAppOperationLog: @unchecked Sendable {
	static let maximumEvents = 400
	static let fileFormat = 1

	static let shared = ZagAppOperationLog(directory:
		(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
			?? FileManager.default.temporaryDirectory).appendingPathComponent("ZagAppActivity", isDirectory: true))

	struct Snapshot: Sendable {
		/// When this log started; older legacy records are read from the
		/// previous history, newer ones are already here.
		let startedAt: Date?
		let events: [ZagAppOperationEvent]
	}

	private struct File: Codable {
		var format: Int
		var startedAt: Date
		var events: [ZagAppOperationEvent]

		init(format: Int, startedAt: Date, events: [ZagAppOperationEvent]) {
			self.format = format
			self.startedAt = startedAt
			self.events = events
		}

		init(from decoder: Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			format = try container.decode(Int.self, forKey: .format)
			startedAt = try container.decode(Date.self, forKey: .startedAt)
			var list = try container.nestedUnkeyedContainer(forKey: .events)
			var events: [ZagAppOperationEvent] = []
			while !list.isAtEnd {
				if let event = try? list.decode(ZagAppOperationEvent.self), event.schema <= ZagAppOperationEvent.schema {
					events.append(event)
				} else { _ = try? list.decode(Skipped.self) }
			}
			self.events = events
		}

		private struct Skipped: Decodable {}
	}

	let directory: URL
	private let lock = NSLock()
	private let writer = DispatchQueue(label: "app.zagstore.activity.log", qos: .utility)
	private var cache: File?
	/// A file this version cannot read is left untouched.
	private var readOnly = false
	private var loaded = false

	init(directory: URL) {
		self.directory = directory
	}

	var url: URL { directory.appendingPathComponent("operations.json") }

	func snapshot() -> Snapshot {
		lock.lock()
		defer { lock.unlock() }
		loadIfNeeded()
		return Snapshot(startedAt: cache?.startedAt, events: cache?.events ?? [])
	}

	/// Starts the log if it has not started (so earlier legacy history and
	/// new events never overlap). Called at launch.
	func begin(now: Date = Date()) {
		lock.lock()
		loadIfNeeded()
		guard cache == nil, !readOnly else { lock.unlock(); return }
		cache = File(format: Self.fileFormat, startedAt: now, events: [])
		let file = cache
		lock.unlock()
		persist(file)
	}

	/// Adds an event unless one with the same ID exists. Returns whether the
	/// log changed.
	@discardableResult
	func record(_ event: ZagAppOperationEvent) -> Bool {
		lock.lock()
		loadIfNeeded()
		guard !readOnly else { lock.unlock(); return false }
		var file = cache ?? File(format: Self.fileFormat, startedAt: event.occurredAt, events: [])
		guard !file.events.contains(where: { $0.id == event.id }) else { lock.unlock(); return false }
		file.events = Self.normalised(file.events + [event])
		cache = file
		lock.unlock()
		persist(file)
		return true
	}

	/// Newest first, unique by ID, bounded.
	static func normalised(_ events: [ZagAppOperationEvent]) -> [ZagAppOperationEvent] {
		var seen = Set<String>()
		return events
			.sorted { ($0.occurredAt, $0.id) > ($1.occurredAt, $1.id) }
			.filter { seen.insert($0.id).inserted }
			.prefix(maximumEvents)
			.map { $0 }
	}

	/// Nil for a file from a newer version or one that cannot be read.
	static func decode(_ data: Data) -> Snapshot? {
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .iso8601
		guard let file = try? decoder.decode(File.self, from: data), file.format <= fileFormat else { return nil }
		return Snapshot(startedAt: file.startedAt, events: normalised(file.events))
	}

	func waitForWrites() { writer.sync {} }

	private func loadIfNeeded() {
		guard !loaded else { return }
		loaded = true
		guard let data = try? Data(contentsOf: url) else { return }
		if let snapshot = Self.decode(data), let startedAt = snapshot.startedAt {
			cache = File(format: Self.fileFormat, startedAt: startedAt, events: snapshot.events)
		} else {
			readOnly = true
		}
	}

	private func persist(_ file: File?) {
		guard let file else { return }
		let directory = directory, url = url
		writer.async {
			let encoder = JSONEncoder()
			encoder.dateEncodingStrategy = .iso8601
			guard let data = try? encoder.encode(file) else { return }
			try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
			#if os(iOS)
			try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
			#else
			try? data.write(to: url, options: .atomic)
			#endif
		}
	}
}

/// Context the coordinators set around a run, so events recorded deep inside
/// (signing, installing) carry the run's batch and correlation keys.
enum ZagAppOperationContext {
	@TaskLocal static var batchID: String?
	@TaskLocal static var keys: [String] = []
}

enum ZagAppOperationRecorder {
	/// Records an outcome with the current context and notifies observers on
	/// the main queue.
	static func record(_ event: ZagAppOperationEvent, log: ZagAppOperationLog = .shared) {
		var event = event
		event.keys += ZagAppOperationContext.keys
		if event.batchID == nil { event.batchID = ZagAppOperationContext.batchID }
		event.sanitise()
		guard log.record(event) else { return }
		DispatchQueue.main.async {
			NotificationCenter.default.post(name: .zagAppOperationLogDidChange, object: nil)
		}
	}

	/// The Imported record a path belongs to ("…/Unsigned/<uuid>/…").
	static func importedKey(forPath path: String) -> String? {
		let parts = path.split(separator: "/").map(String.init)
		guard let index = parts.firstIndex(of: "Unsigned"), index + 1 < parts.count,
			  UUID(uuidString: parts[index + 1]) != nil else { return nil }
		return "imported:" + parts[index + 1]
	}
}

/// Repository attribution for downloads in flight: registered when the user
/// gets an app from a repository, consumed when that download is imported.
/// Manually imported IPAs never get one.
enum ZagAppOperationAttribution {
	private static let lock = NSLock()
	private static var pending: [String: ZagAppOperationSource] = [:]

	static func register(downloadID: String, source: ZagAppOperationSource) {
		lock.lock(); defer { lock.unlock() }
		pending[downloadID] = source
		if pending.count > 50 { pending.removeValue(forKey: pending.keys.first!) }
	}

	static func take(downloadID: String) -> ZagAppOperationSource? {
		lock.lock(); defer { lock.unlock() }
		return pending.removeValue(forKey: downloadID)
	}
}
