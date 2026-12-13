import Foundation

// App Activity: one row per operation, showing its outcome.
//
// An operation's stages (import, signing, installation) are joined by the
// correlation keys in ZagAppOperationLog, and the row shows what the
// operation achieved:
// - Imported   an IPA was only imported;
// - Signed     signed, never installed by that operation;
// - Installed  signed and confirmed installed;
// - Updated    an installed app was confirmed updated (with its new version);
// - Refreshed  an installed app's signing validity was renewed;
// - Failed     the operation's actual failure.
// The stages stay available as the row's timeline.
//
// History from before the log started is read conservatively: an outcome
// is shown only when the old records establish it.
//
// Foundation only, so scripts/ZagDevicesActivityTests.swift compiles it on
// the host.

/// A row of the previous update/signing history (`ZagUpdateTransactionManager
/// .ActivityRecord`, "zagStore.updateActivityHistory.v1"). Read only.
struct ZagActivityLegacyRecord: Equatable, Sendable {
	let id: UUID
	let updateID: String
	let status: String
	let detail: String?
	let timestamp: Date
	var appName: String?
	var iconURL: String?
	var sourceIconURL: String? = nil
}

/// What Zag Store knows about an app it signed with an Apple Account
/// (`ZagSignedAppRecord`). Used for history from before the log started.
struct ZagActivityNativeRecord: Equatable, Sendable {
	let signedUUID: String
	let appName: String
	let bundleIdentifier: String
	let signedAt: Date
	let lastSuccessfulRefresh: Date?
	let lastFailure: (date: Date, reason: String, needsUser: Bool)?
	/// Masked Apple Account (for example "e•••@icloud.com"), if known.
	let account: String?
	let iconFile: String?
	/// The device confirmed the installation (expiry read back from it).
	var verifiedInstalled = false
	var version: String? = nil

	static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.signedUUID == rhs.signedUUID && lhs.signedAt == rhs.signedAt
			&& lhs.lastSuccessfulRefresh == rhs.lastSuccessfulRefresh
			&& lhs.lastFailure?.date == rhs.lastFailure?.date && lhs.lastFailure?.reason == rhs.lastFailure?.reason
			&& lhs.verifiedInstalled == rhs.verifiedInstalled
	}
}

/// Where a row's artwork comes from. Stored file URLs are re-rooted: iOS moves
/// the app container on every update, so an absolute path saved by an older
/// install no longer exists.
enum ZagActivityArtwork: Equatable, Hashable, Sendable {
	case localFile(URL)
	case remote(URL)
	case none

	static func resolve(stored: String?, iconsDirectory: URL, fileExists: (URL) -> Bool) -> ZagActivityArtwork {
		guard let stored, !stored.isEmpty else { return .none }
		// A bare file name (new log) or a file URL (previous history).
		if !stored.contains("/"), !stored.contains(".."), !stored.contains(":") {
			let file = iconsDirectory.appendingPathComponent(stored)
			return fileExists(file) ? .localFile(file) : .none
		}
		guard let url = URL(string: stored) else { return .none }
		switch url.scheme?.lowercased() {
		case "file":
			let name = url.lastPathComponent
			guard !name.isEmpty, name != "/", !name.contains("..") else { return .none }
			let rebased = iconsDirectory.appendingPathComponent(name)
			return fileExists(rebased) ? .localFile(rebased) : .none
		case "https":
			return .remote(url)
		default:
			return .none
		}
	}
}

enum ZagActivityOutcome: String, CaseIterable, Sendable {
	case imported, signed, installed, updated, refreshed, failed
	case sourceAdded, sourceRemoved, certificateAdded, devicePaired, pairingReplaced, storageCleaned

	/// The badge text.
	var title: String {
		switch self {
		case .imported: return zagActivityPresentationWording("Imported")
		case .signed: return zagActivityPresentationWording("Signed")
		case .installed: return zagActivityPresentationWording("Installed")
		case .updated: return zagActivityPresentationWording("Updated")
		case .refreshed: return zagActivityPresentationWording("Refreshed")
		case .failed: return zagActivityPresentationWording("Failed")
		case .sourceAdded: return zagActivityPresentationWording("Source Added")
		case .sourceRemoved: return zagActivityPresentationWording("Source Removed")
		case .certificateAdded: return zagActivityPresentationWording("Certificate Added")
		case .devicePaired: return zagActivityPresentationWording("Paired")
		case .pairingReplaced: return zagActivityPresentationWording("Pairing Replaced")
		case .storageCleaned: return zagActivityPresentationWording("Cleaned Up")
		}
	}

	var isAppOutcome: Bool { [.imported, .signed, .installed, .updated, .refreshed, .failed].contains(self) }

	/// Success outcomes rank above one another inside one operation.
	fileprivate var rank: Int {
		switch self {
		case .updated: return 5
		case .installed: return 4
		case .refreshed: return 3
		case .signed: return 2
		case .imported: return 1
		default: return 0
		}
	}

	fileprivate var closesOperation: Bool { [.installed, .updated, .refreshed].contains(self) }

	init?(_ kind: ZagAppOperationKind) {
		switch kind {
		case .imported: self = .imported
		case .signed: self = .signed
		case .installed: self = .installed
		case .updated, .storeUpdated: self = .updated
		case .refreshed: self = .refreshed
		case .failed: self = .failed
		case .sourceAdded: self = .sourceAdded
		case .sourceRemoved: self = .sourceRemoved
		case .certificateAdded: self = .certificateAdded
		case .devicePaired: self = .devicePaired
		case .pairingReplaced: self = .pairingReplaced
		case .storageCleaned: self = .storageCleaned
		default: return nil
		}
	}
}

struct ZagAppActivityItem: Identifiable, Equatable, Sendable {
	struct Milestone: Equatable, Sendable {
		let title: String
		let date: Date
		let detail: String?
		let failed: Bool
	}

	/// One app in a grouped batch row.
	struct Member: Equatable, Sendable, Identifiable {
		let id: String
		let name: String
		let version: String?
		let artwork: ZagActivityArtwork
	}

	let id: String
	let outcome: ZagActivityOutcome
	let date: Date
	/// The row's title: the app (or source, certificate) name.
	let appName: String
	var bundleIdentifier: String? = nil
	/// The version this outcome is about (for Updated, the installed one).
	var version: String? = nil
	var previousVersion: String? = nil
	var source: ZagAppOperationSource? = nil
	var artwork: ZagActivityArtwork = .none
	/// "Apple Account e•••@icloud.com" or "Certificate", when known.
	var attribution: String? = nil
	var failureMessage: String? = nil
	var failurePhase: String? = nil
	var updateID: String? = nil
	var failureNeedsUser = false
	var milestones: [Milestone] = []
	var members: [Member] = []
	var bytes: Int64? = nil
	/// Free text for Zag Store events (a source's address, certificate expiry).
	var note: String? = nil
	/// A failure a later success for the same app superseded.
	var resolved = false
	/// The Refresh All, Update All or transfer run this outcome belongs to.
	var batchID: String? = nil
	/// From history recorded before the operation log existed.
	var isLegacy = false
	var isZagStore = false

	var isFailure: Bool { outcome == .failed }
	var isProblem: Bool { isFailure && !resolved }
	/// Apps this row stands for (a batch row stands for several).
	var count: Int { members.isEmpty ? 1 : members.count }
	var title: String { outcome.title }
}

enum ZagAppActivityFilter: String, CaseIterable, Sendable {
	case all, updated, installed, signed, imported, refreshed, problems, setup

	var title: String {
		switch self {
		case .all: return zagActivityPresentationWording("All Activity")
		case .updated: return zagActivityPresentationWording("Updated")
		case .installed: return zagActivityPresentationWording("Installed")
		case .signed: return zagActivityPresentationWording("Signed")
		case .imported: return zagActivityPresentationWording("Imported")
		case .refreshed: return zagActivityPresentationWording("Refreshed")
		case .problems: return zagActivityPresentationWording("Problems")
		case .setup: return zagActivityPresentationWording("Sources, Pairing & Storage")
		}
	}

	func includes(_ item: ZagAppActivityItem) -> Bool {
		switch self {
		case .all: return true
		case .updated: return item.outcome == .updated
		case .installed: return item.outcome == .installed
		case .signed: return item.outcome == .signed
		case .imported: return item.outcome == .imported
		case .refreshed: return item.outcome == .refreshed
		case .problems: return item.isProblem
		case .setup: return !item.outcome.isAppOutcome
		}
	}
}

struct ZagAppActivitySection: Identifiable, Equatable, Sendable {
	enum Day: String, CaseIterable, Sendable { case today, yesterday, earlier }
	let day: Day
	let items: [ZagAppActivityItem]
	var id: String { day.rawValue }
	var title: String {
		switch day {
		case .today: return zagActivityPresentationWording("Today")
		case .yesterday: return zagActivityPresentationWording("Yesterday")
		case .earlier: return zagActivityPresentationWording("Earlier")
		}
	}
}

enum ZagAppActivityTimeline {
	/// Stages of one operation within this time of each other are joined.
	static let operationWindow: TimeInterval = 60 * 60
	/// Two records of the same outcome this close together are one outcome
	/// (an installation confirmed by both the installer and the coordinator).
	static let duplicateWindow: TimeInterval = 2 * 60
	/// Previous history: update milestones within this window share one update.
	static let milestoneWindow: TimeInterval = 30 * 60
	/// Previous history: a signing this long before an update's first milestone
	/// belonged to that update.
	static let legacySigningWindow: TimeInterval = 3 * 60
	/// Legacy records this close to (or after) the log's start are already in it.
	static let cutoverTolerance: TimeInterval = 5

	struct Inputs: Sendable {
		var events: [ZagAppOperationEvent] = []
		var startedAt: Date? = nil
		var legacy: [ZagActivityLegacyRecord] = []
		var native: [ZagActivityNativeRecord] = []
		var iconsDirectory: URL
		var zagStoreBundleIdentifier: String? = nil
	}

	static func items(_ inputs: Inputs, fileExists: (URL) -> Bool) -> [ZagAppActivityItem] {
		let cutover = inputs.startedAt.map { $0.addingTimeInterval(-cutoverTolerance) }
		var result = operations(inputs.events, inputs: inputs, fileExists: fileExists)
		result += legacyItems(inputs.legacy.filter { cutover == nil || $0.timestamp < cutover! },
							  iconsDirectory: inputs.iconsDirectory, fileExists: fileExists)
		result += nativeItems(inputs.native, before: cutover)
		result = grouped(result)
		result = markResolved(result)
		return result.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
	}

	// MARK: Operations from the log

	private struct Operation {
		var events: [ZagAppOperationEvent] = []
		var outcome: ZagActivityOutcome = .imported
		var last: Date = .distantPast
		var closed: Bool { outcome.closesOperation }
	}

	static func operations(_ events: [ZagAppOperationEvent], inputs: Inputs, fileExists: (URL) -> Bool) -> [ZagAppActivityItem] {
		var operations: [Operation] = []
		var latestByKey: [String: Int] = [:]
		var items: [ZagAppActivityItem] = []
		var importSources: [String: ZagAppOperationSource] = [:]

		for event in events.sorted(by: { ($0.occurredAt, $0.id) < ($1.occurredAt, $1.id) }) {
			guard let outcome = ZagActivityOutcome(event.kind) else { continue }
			guard event.kind.isAppOperation else {
				items.append(storeItem(event, outcome: outcome, inputs: inputs, fileExists: fileExists))
				continue
			}
			if event.kind == .imported, let source = event.source {
				for key in event.keys where key.hasPrefix("imported:") { importSources[key] = source }
			}
			let candidate = event.keys.compactMap { latestByKey[$0] }.max()
			let index: Int
			if let candidate, joins(operations[candidate], event: event, outcome: outcome) {
				index = candidate
				var operation = operations[candidate]
				operation.events.append(event)
				if operation.closed {
					// A duplicate confirmation can only strengthen the outcome.
					if outcome.rank > operation.outcome.rank { operation.outcome = outcome }
				} else {
					operation.outcome = outcome
				}
				operation.last = max(operation.last, event.occurredAt)
				operations[candidate] = operation
			} else {
				operations.append(Operation(events: [event], outcome: outcome, last: event.occurredAt))
				index = operations.count - 1
			}
			for key in event.keys { latestByKey[key] = index }
		}
		for (offset, operation) in operations.enumerated() {
			items.append(item(operation, offset: offset, importSources: importSources, inputs: inputs, fileExists: fileExists))
		}
		return items
	}

	private static func joins(_ operation: Operation, event: ZagAppOperationEvent, outcome: ZagActivityOutcome) -> Bool {
		let gap = event.occurredAt.timeIntervalSince(operation.last)
		if operation.closed {
			return outcome != .failed && outcome.closesOperation && gap <= duplicateWindow
		}
		switch outcome {
		case .imported:
			return false
		case .signed:
			// One signing per operation: signing the same import again is a
			// separate operation.
			return [.imported, .failed].contains(operation.outcome) && gap <= operationWindow
		case .installed, .updated:
			// Installing a signed copy completes its operation, whenever it happens.
			return operation.outcome == .signed || gap <= operationWindow
		case .refreshed:
			return operation.outcome == .failed && gap <= operationWindow
		default:
			return gap <= operationWindow
		}
	}

	private static func item(_ operation: Operation, offset: Int, importSources: [String: ZagAppOperationSource],
							 inputs: Inputs, fileExists: (URL) -> Bool) -> ZagAppActivityItem {
		let events = operation.events
		let newest = events.last!
		let outcome = operation.outcome
		// The event that established the outcome (for its version and failure).
		let deciding = events.last { ZagActivityOutcome($0.kind) == outcome } ?? newest
		let storeUpdate = events.contains { $0.kind == .storeUpdated }
		let name = deciding.name ?? events.reversed().compactMap(\.name).first
		let bundle = events.reversed().compactMap(\.bundleIdentifier).first
		let source = events.compactMap(\.source).first
			?? events.flatMap(\.keys).compactMap { importSources[$0] }.first
		var artwork = ZagActivityArtwork.none
		for event in events.reversed() where artwork == .none {
			artwork = ZagActivityArtwork.resolve(stored: event.artwork, iconsDirectory: inputs.iconsDirectory, fileExists: fileExists)
		}
		let method = events.reversed().compactMap(\.method).first
		let account = events.reversed().compactMap(\.account).first
		let attribution: String?
		switch method {
		case .appleAccount: attribution = account.map { zagActivityPresentationTemplate("Apple Account {0}", arguments: [String(describing: $0)]) } ?? zagActivityPresentationWording("Apple Account")
		case .certificate: attribution = zagActivityPresentationWording("Certificate")
		case nil: attribution = nil
		}
		let failure = outcome == .failed ? deciding : nil
		return ZagAppActivityItem(
			id: "op-" + events[0].id,
			outcome: outcome,
			date: operation.last,
			appName: name ?? bundle ?? zagActivityPresentationWording("App"),
			bundleIdentifier: bundle,
			version: deciding.version ?? (outcome == .failed ? nil : events.reversed().compactMap(\.version).first),
			previousVersion: deciding.previousVersion,
			source: source,
			artwork: artwork,
			attribution: attribution,
			failureMessage: failure.map { $0.detail ?? zagActivityPresentationWording("The operation didn't finish.") },
			failurePhase: failure?.phase,
			updateID: events.compactMap(\.updateID).first,
			milestones: milestones(events),
			batchID: events.compactMap(\.batchID).first,
			isZagStore: storeUpdate || (bundle != nil && bundle == inputs.zagStoreBundleIdentifier))
	}

	private static func milestones(_ events: [ZagAppOperationEvent]) -> [ZagAppActivityItem.Milestone] {
		var result: [ZagAppActivityItem.Milestone] = []
		for event in events {
			guard let outcome = ZagActivityOutcome(event.kind) else { continue }
			let title: String
			switch outcome {
			case .failed:
				title = event.phase.map { zagActivityPresentationTemplate("{0} failed", arguments: [zagActivityPresentationWording($0)]) } ?? zagActivityPresentationWording("Failed")
			case .updated:
				title = event.version.map { zagActivityPresentationTemplate("Updated to {0}", arguments: [String(describing: $0)]) } ?? outcome.title
			case .installed, .signed, .imported:
				title = event.version.map { "\(outcome.title) · \($0)" } ?? outcome.title
			default:
				title = outcome.title
			}
			// The same confirmation twice is shown once.
			if let previous = result.last, previous.title == title,
			   event.occurredAt.timeIntervalSince(previous.date) <= duplicateWindow { continue }
			result.append(.init(title: title, date: event.occurredAt, detail: outcome == .failed ? event.detail : nil,
								failed: outcome == .failed))
		}
		return result
	}

	private static func storeItem(_ event: ZagAppOperationEvent, outcome: ZagActivityOutcome, inputs: Inputs,
								  fileExists: (URL) -> Bool) -> ZagAppActivityItem {
		var item = ZagAppActivityItem(
			id: "event-" + event.id, outcome: outcome, date: event.occurredAt,
			appName: event.name ?? outcome.title,
			source: event.source,
			artwork: ZagActivityArtwork.resolve(stored: event.artwork ?? event.source?.iconURL,
												iconsDirectory: inputs.iconsDirectory, fileExists: fileExists),
			bytes: event.bytes,
			note: event.detail)
		item.milestones = [.init(title: outcome.title, date: event.occurredAt, detail: nil, failed: false)]
		if event.kind == .storeUpdated {
			item = ZagAppActivityItem(id: "event-" + event.id, outcome: .updated, date: event.occurredAt,
				appName: event.name ?? "Zag Store", bundleIdentifier: event.bundleIdentifier, version: event.version,
				previousVersion: event.previousVersion,
				milestones: [.init(title: event.version.map { zagActivityPresentationTemplate("Updated to {0}", arguments: [String(describing: $0)]) } ?? outcome.title,
								   date: event.occurredAt, detail: nil, failed: false)],
				isZagStore: true)
		}
		item.batchID = event.batchID
		return item
	}

	// MARK: Previous history (before the log started)

	static func legacyItems(_ legacy: [ZagActivityLegacyRecord], iconsDirectory: URL,
							fileExists: (URL) -> Bool) -> [ZagAppActivityItem] {
		var result: [ZagAppActivityItem] = []
		let sorted = legacy.sorted { $0.timestamp > $1.timestamp }
		var consumed = Set<UUID>()
		let signings = sorted.filter { $0.status == "Signed" }

		for record in sorted where !consumed.contains(record.id) && record.status != "Signed" {
			let group = sorted.filter {
				$0.status != "Signed" && !consumed.contains($0.id)
					&& $0.updateID.caseInsensitiveCompare(record.updateID) == .orderedSame
					&& record.timestamp.timeIntervalSince($0.timestamp) >= 0
					&& record.timestamp.timeIntervalSince($0.timestamp) < milestoneWindow
			}
			group.forEach { consumed.insert($0.id) }
			let bundle = bundleIdentifier(forUpdateID: record.updateID)
			// The certificate signing that produced this update's package: the
			// same app, signed moments before the update was prepared.
			let first = group.map(\.timestamp).min() ?? record.timestamp
			let signing = signings.first { signed in
				!consumed.contains(signed.id) && bundle != nil
					&& signed.detail?.caseInsensitiveCompare(bundle!) == .orderedSame
					&& first.timeIntervalSince(signed.timestamp) >= 0
					&& first.timeIntervalSince(signed.timestamp) <= legacySigningWindow
			}
			if let signing { consumed.insert(signing.id) }
			let outcome: ZagActivityOutcome
			switch record.status {
			case "Installed": outcome = .updated
			case "Failed": outcome = .failed
			// Prepared, never confirmed installed: signed only.
			default: outcome = .signed
			}
			let all = (group + [signing].compactMap { $0 }).sorted { $0.timestamp < $1.timestamp }
			let name = all.compactMap(\.appName).last ?? displayName(forUpdateID: record.updateID)
			let icon = all.compactMap(\.iconURL).last
			var item = ZagAppActivityItem(
				id: "legacy-" + record.id.uuidString, outcome: outcome, date: record.timestamp,
				appName: name, bundleIdentifier: bundle,
				artwork: .resolve(stored: icon, iconsDirectory: iconsDirectory, fileExists: fileExists),
				failureMessage: outcome == .failed ? (record.detail ?? zagActivityPresentationWording("The update didn't finish.")) : nil,
				updateID: record.updateID,
				milestones: all.map {
					.init(title: legacyMilestoneTitle($0.status), date: $0.timestamp,
						  detail: $0.status == "Failed" ? $0.detail : nil, failed: $0.status == "Failed")
				},
				isLegacy: true)
			if let sourceIcon = all.compactMap(\.sourceIconURL).last {
				item.source = ZagAppOperationSource(name: zagActivityPresentationWording("Repository"), identity: nil, iconURL: sourceIcon)
			}
			result.append(item)
		}
		for record in signings where !consumed.contains(record.id) {
			result.append(ZagAppActivityItem(
				id: "legacy-" + record.id.uuidString, outcome: .signed, date: record.timestamp,
				appName: record.appName ?? record.detail ?? zagActivityPresentationWording("App"), bundleIdentifier: record.detail,
				artwork: .resolve(stored: record.iconURL, iconsDirectory: iconsDirectory, fileExists: fileExists),
				attribution: zagActivityPresentationWording("Certificate"),
				milestones: [.init(title: legacyMilestoneTitle("Signed"), date: record.timestamp, detail: nil, failed: false)],
				isLegacy: true))
		}
		return result
	}

	/// Apple Account apps signed, refreshed or failed before the log started.
	static func nativeItems(_ native: [ZagActivityNativeRecord], before cutover: Date?) -> [ZagAppActivityItem] {
		var result: [ZagAppActivityItem] = []
		for record in native {
			let artwork: ZagActivityArtwork = record.iconFile.map { .localFile(URL(fileURLWithPath: $0)) } ?? .none
			let attribution = record.account.map { zagActivityPresentationTemplate("Apple Account {0}", arguments: [String(describing: $0)]) } ?? zagActivityPresentationWording("Apple Account")
			func early(_ date: Date) -> Bool { cutover.map { date < $0 } ?? true }
			if early(record.signedAt) {
				// Installed only when the device confirmed it.
				let outcome: ZagActivityOutcome = record.verifiedInstalled ? .installed : .signed
				result.append(ZagAppActivityItem(
					id: "native-signed-\(record.signedUUID)-\(record.signedAt.timeIntervalSince1970)", outcome: outcome,
					date: record.signedAt, appName: record.appName, bundleIdentifier: record.bundleIdentifier,
					version: record.version, artwork: artwork, attribution: attribution,
					milestones: [.init(title: outcome.title, date: record.signedAt, detail: nil, failed: false)],
					isLegacy: true))
			}
			if let refreshed = record.lastSuccessfulRefresh, refreshed > record.signedAt.addingTimeInterval(60), early(refreshed) {
				result.append(ZagAppActivityItem(
					id: "native-refresh-\(record.signedUUID)-\(refreshed.timeIntervalSince1970)", outcome: .refreshed,
					date: refreshed, appName: record.appName, bundleIdentifier: record.bundleIdentifier,
					artwork: artwork, attribution: attribution,
					milestones: [.init(title: ZagActivityOutcome.refreshed.title, date: refreshed, detail: nil, failed: false)],
					isLegacy: true))
			}
			if let failure = record.lastFailure, failure.date > (record.lastSuccessfulRefresh ?? record.signedAt), early(failure.date) {
				result.append(ZagAppActivityItem(
					id: "native-failure-\(record.signedUUID)-\(failure.date.timeIntervalSince1970)", outcome: .failed,
					date: failure.date, appName: record.appName, bundleIdentifier: record.bundleIdentifier,
					artwork: artwork, attribution: attribution, failureMessage: failure.reason,
					failurePhase: zagActivityPresentationWording("Refresh"), failureNeedsUser: failure.needsUser,
					milestones: [.init(title: zagActivityPresentationWording("Refresh failed"), date: failure.date, detail: failure.reason, failed: true)],
					isLegacy: true))
			}
		}
		return result
	}

	// MARK: Batches and resolution

	/// Rows of one batch (Refresh All, Update All, a source transfer) with the
	/// same outcome become one row listing its apps; each app still counts.
	/// Failures stay separate, each with its own reason and actions.
	static func grouped(_ items: [ZagAppActivityItem]) -> [ZagAppActivityItem] {
		var result: [ZagAppActivityItem] = []
		var buckets: [String: [ZagAppActivityItem]] = [:]
		var order: [String] = []
		for item in items {
			guard let batch = item.batchID, !item.isFailure else { result.append(item); continue }
			let key = batch + "|" + item.outcome.rawValue
			if buckets[key] == nil { order.append(key) }
			buckets[key, default: []].append(item)
		}
		for key in order {
			let group = (buckets[key] ?? []).sorted { ($0.date, $0.id) < ($1.date, $1.id) }
			guard group.count > 1, let newest = group.last else { result += group; continue }
			let noun: String
			switch newest.outcome {
			case .sourceAdded, .sourceRemoved: noun = zagActivityPresentationCount("{0} Sources", count: group.count, fallback: "\(group.count) Sources")
			default: noun = zagActivityPresentationCount("{0} Apps", count: group.count, fallback: "\(group.count) Apps")
			}
			let attributions = Set(group.compactMap(\.attribution))
			var row = ZagAppActivityItem(
				id: "batch-" + key, outcome: newest.outcome, date: newest.date, appName: noun,
				artwork: group.reversed().map(\.artwork).first { $0 != .none } ?? .none,
				attribution: attributions.count == 1 ? attributions.first : nil,
				milestones: group.map {
					.init(title: [$0.appName, $0.version].compactMap { $0 }.joined(separator: " · "), date: $0.date,
						  detail: nil, failed: false)
				},
				batchID: newest.batchID)
			row.members = group.map {
				.init(id: $0.bundleIdentifier ?? $0.id, name: $0.appName, version: $0.version, artwork: $0.artwork)
			}
			row.isLegacy = group.allSatisfy(\.isLegacy)
			result.append(row)
		}
		return result
	}

	static func markResolved(_ items: [ZagAppActivityItem]) -> [ZagAppActivityItem] {
		items.map { item in
			guard item.isFailure else { return item }
			var copy = item
			copy.resolved = items.contains { other in
				!other.isFailure && other.outcome.isAppOutcome && other.outcome != .imported && other.date > item.date
					&& ((item.updateID != nil && other.updateID == item.updateID)
						|| (item.bundleIdentifier != nil
							&& other.bundleIdentifier?.caseInsensitiveCompare(item.bundleIdentifier!) == .orderedSame)
						|| (other.members.contains { $0.id == item.bundleIdentifier }))
			}
			return copy
		}
	}

	// MARK: Filtering and grouping by day

	static func filtered(_ items: [ZagAppActivityItem], filter: ZagAppActivityFilter, query: String) -> [ZagAppActivityItem] {
		let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
		return items.filter { item in
			guard filter.includes(item) else { return false }
			guard !query.isEmpty else { return true }
			let fields: [String?] = [
				item.appName, item.title, item.version, item.previousVersion, item.bundleIdentifier,
				item.source?.name, item.failureMessage, item.attribution, item.note,
				item.version.map { zagActivityPresentationTemplate("To {0}", arguments: [String(describing: $0)]) },
			]
			return fields.contains { $0?.localizedCaseInsensitiveContains(query) ?? false }
				|| item.members.contains { $0.name.localizedCaseInsensitiveContains(query) }
		}
	}

	/// Today, Yesterday and Earlier in the given calendar's time zone, newest
	/// first; empty groups are omitted. Recomputed whenever the day, time zone
	/// or clock changes, so DST and travel regroup correctly.
	static func sections(_ items: [ZagAppActivityItem], now: Date, calendar: Calendar) -> [ZagAppActivitySection] {
		var today: [ZagAppActivityItem] = [], yesterday: [ZagAppActivityItem] = [], earlier: [ZagAppActivityItem] = []
		let startOfToday = calendar.startOfDay(for: now)
		let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
		for item in items.sorted(by: { ($0.date, $0.id) > ($1.date, $1.id) }) {
			if item.date >= startOfToday { today.append(item) }
			else if item.date >= startOfYesterday { yesterday.append(item) }
			else { earlier.append(item) }
		}
		return [(ZagAppActivitySection.Day.today, today), (.yesterday, yesterday), (.earlier, earlier)]
			.filter { !$0.1.isEmpty }
			.map { ZagAppActivitySection(day: $0.0, items: $0.1) }
	}

	static func legacyMilestoneTitle(_ status: String) -> String {
		switch status {
		case "Installed": return zagActivityPresentationWording("Installed")
		case "Ready to Install": return zagActivityPresentationWording("Prepared for installation")
		case "Failed": return zagActivityPresentationWording("Failed")
		case "Signed": return zagActivityPresentationWording("Signed")
		default: return status
		}
	}

	/// Update IDs are bundle identifiers (or repository IDs); show the last
	/// meaningful component when no name was recorded.
	static func displayName(forUpdateID id: String) -> String {
		let core = id.hasPrefix("repository-update:") ? String(id.dropFirst("repository-update:".count)) : id
		return core.split(separator: ".").last.map(String.init) ?? core
	}

	static func bundleIdentifier(forUpdateID id: String) -> String? {
		let core = id.hasPrefix("repository-update:") ? String(id.dropFirst("repository-update:".count)) : id
		return core.contains(".") && !core.contains(" ") ? core : nil
	}
}

// MARK: - Timestamps

/// Row and detail timestamps, formatted for the user's locale, calendar and
/// time zone (never hard-coded English).
enum ZagActivityTimestamp {
	/// Today and Yesterday: the time (the section gives the day). Earlier: the
	/// date and time, with the year when it isn't this year ("8 Dec · 14:32").
	static func row(_ date: Date, day: ZagAppActivitySection.Day, now: Date, calendar: Calendar, locale: Locale) -> String {
		let time = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
			.hour().minute()
		guard day == .earlier else { return date.formatted(time) }
		var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
			.day().month(.abbreviated)
		if calendar.component(.year, from: date) != calendar.component(.year, from: now) { style = style.year() }
		return date.formatted(style) + " · " + date.formatted(time)
	}

	/// The full date and time, for details and VoiceOver.
	static func full(_ date: Date, calendar: Calendar, locale: Locale) -> String {
		date.formatted(Date.FormatStyle(date: .complete, time: .shortened, locale: locale, calendar: calendar,
										timeZone: calendar.timeZone))
	}

	/// The date at the top of an entry's details. In English exactly
	/// "Thu, 10 Dec 2026 at 12:36 am"; in other languages the same parts
	/// (weekday, day, month, year, time) in that language's own order.
	static func detail(_ date: Date, calendar: Calendar, locale: Locale) -> String {
		guard locale.language.languageCode == .english else {
			return date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
				.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute())
		}
		let formatter = DateFormatter()
		// POSIX keeps the English names stable ("Sep", never "Sept").
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.calendar = Calendar(identifier: .gregorian)
		formatter.timeZone = calendar.timeZone
		formatter.dateFormat = "EEE, d MMM yyyy 'at' h:mm a"
		formatter.amSymbol = "am"
		formatter.pmSymbol = "pm"
		return formatter.string(from: date)
	}
}

// MARK: - Needs attention and summary

/// A stored signed app and the expiry the Apps page shows for it.
struct ZagActivityExpiryInput: Equatable, Sendable {
	enum Method: Equatable, Sendable { case appleAccount, certificate }
	/// What is known about the app being on the device.
	enum Installation: Equatable, Sendable {
		/// Seen in the device's app list this session.
		case verified
		/// Installed when last checked; the device has not been read since.
		case lastKnown
		/// The device's app list was read and the app isn't on it, or Zag Store
		/// has only a signed package.
		case notInstalled
	}
	let signedUUID: String
	let appName: String
	let bundleIdentifier: String
	let signedAt: Date
	let expiresAt: Date?
	let method: Method
	let revoked: Bool
	let artwork: ZagActivityArtwork
	var installation: Installation = .notInstalled
}

struct ZagActivityAttention: Identifiable, Equatable, Sendable {
	enum Severity: Int, Comparable, Sendable {
		/// Expires soon; matches the orange of the Apps page's policy.
		case soon
		/// Expires very soon or has expired or been revoked (red/grey).
		case urgent
		static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
	}
	let id: String
	let input: ZagActivityExpiryInput
	let severity: Severity
	let expired: Bool
}

enum ZagActivityAttentionPolicy {
	// The Apps page's policies, unchanged: Apple Account profiles are urgent
	// within 2 days and soon within 4 (ZagAppleIDProfileValidity); imported
	// certificates are red under 14 days (Color.expiration).
	static let appleAccountUrgent: TimeInterval = 172_800
	static let appleAccountSoon: TimeInterval = 345_600
	static let certificateUrgentDays = 14
	/// Expired copies older than this are history, not something to act on.
	static let expiredRelevance: TimeInterval = 7 * 86_400

	/// Installed apps only (verified or last known), one per bundle identifier
	/// (its newest signed copy), most urgent first. A signed package that was
	/// never installed is not an installation problem.
	static func items(_ inputs: [ZagActivityExpiryInput], now: Date) -> [ZagActivityAttention] {
		var newest: [String: ZagActivityExpiryInput] = [:]
		for input in inputs where input.installation != .notInstalled {
			let key = input.bundleIdentifier.lowercased()
			if let current = newest[key], current.signedAt >= input.signedAt { continue }
			newest[key] = input
		}
		return newest.values.compactMap { input -> ZagActivityAttention? in
			guard let severity = severity(of: input, now: now) else { return nil }
			let expired = input.revoked || (input.expiresAt.map { $0 <= now } ?? false)
			return ZagActivityAttention(id: input.signedUUID, input: input, severity: severity, expired: expired)
		}
		.sorted { lhs, rhs in
			if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
			return (lhs.input.expiresAt ?? .distantPast) < (rhs.input.expiresAt ?? .distantPast)
		}
	}

	static func severity(of input: ZagActivityExpiryInput, now: Date) -> ZagActivityAttention.Severity? {
		if input.revoked { return .urgent }
		guard let expiry = input.expiresAt else { return nil }
		let left = expiry.timeIntervalSince(now)
		if left <= 0 { return -left <= expiredRelevance ? .urgent : nil }
		switch input.method {
		case .appleAccount:
			if left <= appleAccountUrgent { return .urgent }
			if left <= appleAccountSoon { return .soon }
			return nil
		case .certificate:
			return Int(left / 86_400) < certificateUrgentDays ? .urgent : nil
		}
	}
}

/// The four figures above the history. Each is exactly the number of apps
/// the matching filter shows, so tapping a figure never surprises: an update
/// is counted once as Updated (its signing is not counted again), and a
/// problem is a failure nothing has since fixed.
struct ZagAppActivitySummary: Equatable, Sendable {
	let updated: Int
	let installed: Int
	let signed: Int
	let problems: Int
	var refreshed = 0
	var imported = 0

	static func make(items: [ZagAppActivityItem]) -> ZagAppActivitySummary {
		func count(_ filter: ZagAppActivityFilter) -> Int {
			items.filter(filter.includes).reduce(0) { $0 + $1.count }
		}
		return ZagAppActivitySummary(updated: count(.updated), installed: count(.installed),
									 signed: count(.signed), problems: count(.problems),
									 refreshed: count(.refreshed), imported: count(.imported))
	}
}

// MARK: - Period and day

/// How far back the timeline reaches. Today's start, not 24-hour steps, so
/// a week is always seven calendar days whatever the time zone or DST.
enum ZagActivityPeriod: String, CaseIterable, Sendable {
	case all, week, month

	var title: String {
		switch self {
		case .all: return zagActivityPresentationWording("All Time")
		case .week: return zagActivityPresentationWording("Last 7 Days")
		case .month: return zagActivityPresentationWording("Last 30 Days")
		}
	}

	func start(now: Date, calendar: Calendar) -> Date? {
		let today = calendar.startOfDay(for: now)
		switch self {
		case .all: return nil
		case .week: return calendar.date(byAdding: .day, value: -6, to: today)
		case .month: return calendar.date(byAdding: .day, value: -29, to: today)
		}
	}
}

/// One calendar day of the timeline.
struct ZagActivityDay: Identifiable, Equatable, Sendable {
	let start: Date
	let items: [ZagAppActivityItem]
	var id: Date { start }
}

extension ZagAppActivityTimeline {
	/// Items inside the period, or only those of one chosen day.
	static func restricted(_ items: [ZagAppActivityItem], period: ZagActivityPeriod, day: Date?,
						   now: Date, calendar: Calendar) -> [ZagAppActivityItem] {
		if let day {
			let start = calendar.startOfDay(for: day)
			guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
			return items.filter { $0.date >= start && $0.date < end }
		}
		guard let start = period.start(now: now, calendar: calendar) else { return items }
		return items.filter { $0.date >= start }
	}

	/// Newest first, split wherever the calendar day changes.
	static func days(_ items: [ZagAppActivityItem], calendar: Calendar) -> [ZagActivityDay] {
		var result: [ZagActivityDay] = []
		var current: (start: Date, items: [ZagAppActivityItem])?
		for item in items.sorted(by: { ($0.date, $0.id) > ($1.date, $1.id) }) {
			let start = calendar.startOfDay(for: item.date)
			if current?.start == start {
				current?.items.append(item)
			} else {
				if let current { result.append(ZagActivityDay(start: current.start, items: current.items)) }
				current = (start, [item])
			}
		}
		if let current { result.append(ZagActivityDay(start: current.start, items: current.items)) }
		return result
	}
}

// MARK: - Pulse

/// The last fortnight at a glance: what happened on each day, by kind. Every
/// figure counts apps (a batch counts each of its apps), as the filters do.
struct ZagActivityPulse: Equatable, Sendable {
	enum Kind: Int, CaseIterable, Sendable {
		case updated, installed, signed, refreshed, other, failed

		init(_ item: ZagAppActivityItem) {
			switch item.outcome {
			case .updated: self = .updated
			case .installed: self = .installed
			case .signed: self = .signed
			case .refreshed: self = .refreshed
			case .failed: self = .failed
			default: self = .other
			}
		}
	}

	struct Day: Identifiable, Equatable, Sendable {
		let start: Date
		var counts: [Int] = Array(repeating: 0, count: Kind.allCases.count)
		var id: Date { start }
		var total: Int { counts.reduce(0, +) }
		func count(_ kind: Kind) -> Int { counts[kind.rawValue] }
	}

	/// Oldest first; the last day is today.
	let days: [Day]
	/// Totals of the last seven days, by kind.
	let week: [Int]
	/// Unresolved failures, whenever they happened.
	let problems: Int
	let latest: Date?

	static let empty = ZagActivityPulse(days: [], week: Array(repeating: 0, count: Kind.allCases.count), problems: 0, latest: nil)

	func weekCount(_ kind: Kind) -> Int { week[kind.rawValue] }
	var weekTotal: Int { week.reduce(0, +) }
	/// The seven days before the week, from the same strip; nil when the
	/// strip doesn't reach that far back.
	func previousWeekCount(_ kind: Kind) -> Int? {
		guard days.count >= 14 else { return nil }
		return days.prefix(days.count - 7).reduce(0) { $0 + $1.count(kind) }
	}
	var busiestDay: Int { days.map(\.total).max() ?? 0 }

	static func make(_ items: [ZagAppActivityItem], now: Date, calendar: Calendar, length: Int = 14) -> ZagActivityPulse {
		let today = calendar.startOfDay(for: now)
		var days: [Day] = []
		var index: [Date: Int] = [:]
		for offset in stride(from: length - 1, through: 0, by: -1) {
			guard let start = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
			index[start] = days.count
			days.append(Day(start: start))
		}
		let weekStart = ZagActivityPeriod.week.start(now: now, calendar: calendar) ?? today
		var week = Array(repeating: 0, count: Kind.allCases.count)
		for item in items {
			let kind = Kind(item)
			if let position = index[calendar.startOfDay(for: item.date)] {
				days[position].counts[kind.rawValue] += item.count
			}
			if item.date >= weekStart { week[kind.rawValue] += item.count }
		}
		return ZagActivityPulse(days: days, week: week,
								problems: items.filter(\.isProblem).reduce(0) { $0 + $1.count },
								latest: items.map(\.date).max())
	}
}

// MARK: - Insights

/// What the history says about a period: outcomes, how often operations
/// succeeded, the apps and repositories involved, and which signed apps are
/// on the device now. Present state is reported as such, never as history.
struct ZagActivityInsights: Equatable, Sendable {
	struct Ranked: Equatable, Sendable, Identifiable {
		let name: String
		let count: Int
		/// The app's icon, or the repository's icon address, when recorded.
		var artwork: ZagActivityArtwork = .none
		var iconURL: URL? = nil
		var id: String { name }
	}

	let summary: ZagAppActivitySummary
	/// Finished app operations and failures in the period; nil without any.
	let successRate: Double?
	let operations: Int
	let failures: Int
	let topApps: [Ranked]
	let topSources: [Ranked]
	/// Signed-only records whose app is on the device now.
	let signedNowInstalled: Int
	/// Signed-only records kept by an earlier version, which never recorded
	/// installation.
	let earlierSigned: Int
	let hasEarlierRecords: Bool

	static func make(_ items: [ZagAppActivityItem], installedNow: Set<String>) -> ZagActivityInsights {
		let apps = items.filter(\.outcome.isAppOutcome)
		let failures = apps.filter(\.isFailure).reduce(0) { $0 + $1.count }
		let operations = apps.filter { $0.outcome != .imported }.reduce(0) { $0 + $1.count }
		var appCounts: [String: Int] = [:], sourceCounts: [String: Int] = [:]
		var appArtwork: [String: ZagActivityArtwork] = [:], sourceIcons: [String: URL] = [:]
		for item in apps where !item.isZagStore {
			if item.members.isEmpty {
				appCounts[item.appName, default: 0] += 1
				if appArtwork[item.appName] == nil, item.artwork != .none { appArtwork[item.appName] = item.artwork }
			} else {
				for member in item.members {
					appCounts[member.name, default: 0] += 1
					if appArtwork[member.name] == nil, member.artwork != .none { appArtwork[member.name] = member.artwork }
				}
			}
			if let source = item.source?.name, item.source?.identity != nil || !item.isLegacy {
				sourceCounts[source, default: 0] += item.count
				if sourceIcons[source] == nil, let icon = item.source?.iconURL.flatMap(URL.init(string:)),
				   icon.scheme == "https" {
					sourceIcons[source] = icon
				}
			}
		}
		func ranked(_ counts: [String: Int], artwork: [String: ZagActivityArtwork] = [:], icons: [String: URL] = [:]) -> [Ranked] {
			counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(3).map {
				Ranked(name: $0.key, count: $0.value, artwork: artwork[$0.key] ?? .none, iconURL: icons[$0.key])
			}
		}
		let signedOnly = apps.filter { $0.outcome == .signed && $0.members.isEmpty }
		return ZagActivityInsights(
			summary: .make(items: items),
			successRate: operations > 0 ? Double(operations - failures) / Double(operations) : nil,
			operations: operations, failures: failures,
			topApps: ranked(appCounts, artwork: appArtwork), topSources: ranked(sourceCounts, icons: sourceIcons),
			signedNowInstalled: signedOnly.filter { $0.bundleIdentifier.map(installedNow.contains) == true }.count,
			earlierSigned: signedOnly.filter(\.isLegacy).count,
			hasEarlierRecords: items.contains(where: \.isLegacy))
	}
}

// MARK: - Trend

/// How activity spread over a period, for Insights: a day per bar for 7 and
/// 30 days; for all time, days while the history is under a month old and
/// months after that (the last twelve). Counts are apps, as everywhere.
struct ZagActivityTrend: Equatable, Sendable {
	enum Unit: Equatable, Sendable { case day, month }

	struct Bucket: Equatable, Sendable, Identifiable {
		let start: Date
		var counts: [Int] = Array(repeating: 0, count: ZagActivityPulse.Kind.allCases.count)
		var id: Date { start }
		var total: Int { counts.reduce(0, +) }
		func count(_ kind: ZagActivityPulse.Kind) -> Int { counts[kind.rawValue] }
	}

	let unit: Unit
	/// Oldest first.
	let buckets: [Bucket]
	/// History older than the last bucket's window was left out (all time,
	/// beyond twelve months).
	let isTruncated: Bool

	var total: Int { buckets.reduce(0) { $0 + $1.total } }
	var busiest: Int { buckets.map(\.total).max() ?? 0 }

	static let maximumMonths = 12

	static func make(_ items: [ZagAppActivityItem], period: ZagActivityPeriod, now: Date,
					 calendar: Calendar) -> ZagActivityTrend {
		let today = calendar.startOfDay(for: now)
		let unit: Unit
		let length: Int
		switch period {
		case .week: unit = .day; length = 7
		case .month: unit = .day; length = 30
		case .all:
			let earliest = items.map(\.date).min().map(calendar.startOfDay(for:)) ?? today
			let days = (calendar.dateComponents([.day], from: earliest, to: today).day ?? 0) + 1
			if days <= 30 {
				unit = .day; length = max(days, 7)
			} else {
				unit = .month
				let first = calendar.dateInterval(of: .month, for: earliest)?.start ?? earliest
				let current = calendar.dateInterval(of: .month, for: today)?.start ?? today
				length = (calendar.dateComponents([.month], from: first, to: current).month ?? 0) + 1
			}
		}
		let shown = unit == .month ? min(length, maximumMonths) : length
		let component: Calendar.Component = unit == .day ? .day : .month
		let anchor = unit == .day ? today : (calendar.dateInterval(of: .month, for: today)?.start ?? today)
		var buckets: [Bucket] = []
		var index: [Date: Int] = [:]
		for offset in stride(from: shown - 1, through: 0, by: -1) {
			guard let start = calendar.date(byAdding: component, value: -offset, to: anchor) else { continue }
			index[start] = buckets.count
			buckets.append(Bucket(start: start))
		}
		for item in items {
			let start = unit == .day
				? calendar.startOfDay(for: item.date)
				: (calendar.dateInterval(of: .month, for: item.date)?.start ?? item.date)
			if let position = index[start] {
				buckets[position].counts[ZagActivityPulse.Kind(item).rawValue] += item.count
			}
		}
		return ZagActivityTrend(unit: unit, buckets: buckets, isTruncated: shown < length)
	}
}

// MARK: - Export

/// History as CSV for the user to keep or share: what the rows show, with
/// ISO 8601 dates. Accounts are already masked and errors redacted.
enum ZagActivityExport {
	static func csv(_ items: [ZagAppActivityItem]) -> String {
		let formatter = ISO8601DateFormatter()
		var lines = ["Date,Outcome,App,Version,Previous Version,Source,Signed With,Bundle ID,Apps,Details,Earlier Record"]
		for item in items.sorted(by: { $0.date > $1.date }) {
			lines.append([
				formatter.string(from: item.date), item.outcome.title, item.appName, item.version ?? "",
				item.previousVersion ?? "", item.source?.name ?? "", item.attribution ?? "",
				item.members.isEmpty ? (item.bundleIdentifier ?? "") : "",
				item.members.map(\.name).joined(separator: "; "),
				item.failureMessage ?? item.note ?? "", item.isLegacy ? "Yes" : "",
			].map(field).joined(separator: ","))
		}
		return lines.joined(separator: "\n") + "\n"
	}

	/// Account history: what each event was and when. Payloads are not
	/// exported; they stay on the device.
	static func accountCSV(_ events: [ZagAccountActivityEvent]) -> String {
		let formatter = ISO8601DateFormatter()
		var lines = ["Date,Category,Event,Outcome"]
		for event in events.sorted(by: { $0.occurredAt > $1.occurredAt }) {
			lines.append([formatter.string(from: event.occurredAt), event.category.title, event.title,
						  event.outcome.rawValue.capitalized].map(field).joined(separator: ","))
		}
		return lines.joined(separator: "\n") + "\n"
	}

	/// Quotes a field when needed. A leading formula character is escaped so
	/// spreadsheets never evaluate history text.
	static func field(_ value: String) -> String {
		var text = value
		if let first = text.first, "=+-@\t\r".contains(first) { text = "'" + text }
		guard text.contains(where: { ",\"\n\r".contains($0) }) else { return text }
		return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
	}
}

// MARK: - Row text

/// The line under a row's title, and the symbol shown when there is no
/// artwork. One place, so rows, details, search and VoiceOver agree.
enum ZagActivityRowText {
	static func detail(_ item: ZagAppActivityItem) -> String? {
		if !item.members.isEmpty {
			return ListFormatter.localizedString(byJoining: item.members.map(\.name))
		}
		switch item.outcome {
		case .updated:
			return item.version.map { zagActivityPresentationTemplate("To {0}", arguments: [String(describing: $0)]) }
		case .installed, .signed, .imported:
			return item.version.map { zagActivityPresentationTemplate("Version {0}", arguments: [String(describing: $0)]) }
		case .refreshed:
			return item.attribution
		case .failed:
			guard let message = item.failureMessage else { return nil }
			if item.resolved { return zagActivityPresentationTemplate("Resolved later · {0}", arguments: [String(describing: message)]) }
			return item.failurePhase.map { zagActivityPresentationTemplate("{0} failed: {1}", arguments: [zagActivityPresentationWording($0), zagActivityPresentationWording(message)]) } ?? message
		case .storageCleaned:
			return item.bytes.map { zagActivityPresentationTemplate("Freed {0}", arguments: [String(describing: ByteCountFormatter.string(fromByteCount: $0, countStyle: .file))]) }
		case .sourceAdded, .sourceRemoved:
			return item.note
		case .certificateAdded, .devicePaired, .pairingReplaced:
			return nil
		}
	}

	/// The detail after the outcome on a timeline entry ("Updated · To 1.2"),
	/// without repeating the outcome a failure already shows.
	static func compact(_ item: ZagAppActivityItem) -> String? {
		guard item.outcome == .failed, item.members.isEmpty, let message = item.failureMessage else { return detail(item) }
		if item.resolved { return zagActivityPresentationTemplate("Resolved later · {0}", arguments: [String(describing: message)]) }
		return item.failurePhase.map { zagActivityPresentationTemplate("{0} · {1}", arguments: [zagActivityPresentationWording($0), zagActivityPresentationWording(message)]) } ?? zagActivityPresentationWording(message)
	}

	static func symbol(_ item: ZagAppActivityItem) -> String {
		if !item.members.isEmpty { return "square.stack" }
		switch item.outcome {
		case .imported: return "square.and.arrow.down"
		case .signed: return "signature"
		case .installed: return "arrow.down.app"
		case .updated: return "arrow.up.circle"
		case .refreshed: return "arrow.clockwise"
		case .failed: return "exclamationmark.triangle"
		case .sourceAdded: return "plus.square.on.square"
		case .sourceRemoved: return "minus.square"
		case .certificateAdded: return "checkmark.seal"
		case .devicePaired: return "link"
		case .pairingReplaced: return "arrow.triangle.2.circlepath"
		case .storageCleaned: return "internaldrive"
		}
	}
}

// This helper is used only for computed presentation wording, never event IDs.
private func zagActivityPresentationWording(_ key: String) -> String {
    #if os(iOS)
    return ZagAppLanguage.localized(key)
    #else
    return key
    #endif
}

private func zagActivityPresentationTemplate(_ key: String, arguments: [String]) -> String {
    #if os(iOS)
    return ZagAppLanguage.template(key, arguments: arguments)
    #else
    var value = key
    for (index, argument) in arguments.enumerated() {
        value = value.replacingOccurrences(of: "{\(index)}", with: argument)
    }
    return value
    #endif
}

private func zagActivityPresentationCount(_ key: String, count: Int, fallback: String) -> String {
    #if os(iOS)
    return ZagAppLanguage.counted(key, count: count, fallback: fallback)
    #else
    return fallback
    #endif
}
