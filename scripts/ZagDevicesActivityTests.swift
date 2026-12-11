import Foundation
import Darwin

// Host tests for the Activity and Devices models, compiled with the
// production files by scripts/test-zag-devices-activity.sh.

@main
enum ZagDevicesActivityTests {
	static var failures = 0
	static var passes = 0

	static func check(_ condition: Bool, _ label: String) {
		if condition { passes += 1; print("PASS  \(label)") }
		else { failures += 1; print("FAIL  \(label)") }
	}

	static func main() {
		accountActivity()
		appActivity()
		attention()
		storage()
		device()
		print(failures == 0 ? "All \(passes) Devices and Activity checks passed" : "\(failures) check(s) failed")
		exit(failures == 0 ? 0 : 1)
	}

	static func temporaryDirectory(_ name: String) -> URL {
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("zag-da-\(name)-\(UUID().uuidString)", isDirectory: true)
		try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
		return url
	}

	// MARK: Account Activity

	static func accountActivity() {
		typealias Payload = ZagAccountActivityPayload
		for key in ["authToken", "password", "deviceUDID", "pairingRecord", "privateKey", "serialNumber", "appleID", "sessionCookie"] {
			check((try? Payload([key: .string("x")])) == nil, "payload refuses key \(key)")
		}
		let pem = "-----BEGIN PRIVATE KEY-----MIIB"
		let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
		let udid = "00008110-001A2B3C4D5E801E"
		for (label, value) in [("PEM", pem), ("JWT", jwt), ("UDID", udid), ("40-hex UDID", String(repeating: "a1", count: 20)), ("bearer", "Bearer abc")] {
			check((try? Payload(["note": .string(value)])) == nil, "payload refuses a \(label) value under an innocuous key")
		}
		check((try? Payload(["settings": .integer(12), "photo.source": .string("Photos")])) != nil, "payload accepts ordinary details")
		var many = Payload()
		for index in 0..<Payload.maximumEntries { try? many.set(.integer(index), for: "k\(index)") }
		check((try? many.set(.integer(0), for: "extra")) == nil, "payload is bounded")

		// A stored payload that fails validation decodes as empty.
		let leaked = #"{"token":{"string":{"_0":"secret"}}}"#
		let decoded = try? JSONDecoder().decode(Payload.self, from: Data(leaked.utf8))
		check(decoded?.values.isEmpty == true, "a stored payload carrying a secret is dropped on read")

		let directory = temporaryDirectory("account")
		let store = ZagAccountActivityStore(directory: directory)
		let alice = ZagAccountActivityScope.account(identifier: "alice-server-id")
		let bob = ZagAccountActivityScope.account(identifier: "bob-server-id")
		check(!alice.fileName.contains("alice") && alice.fileName != bob.fileName, "scope files never contain the account identifier")
		store.record(.avatarChanged, category: .profile)
		store.record(.backupCreated, category: .backup, scope: alice)
		check(store.events(for: .guest).count == 1 && store.events(for: .guest)[0].kind == .avatarChanged, "guest history records locally")
		check(store.events(for: bob).isEmpty, "another account never sees Alice's history")
		check(store.events(for: alice).count == 1, "Alice sees her own history")

		// A file copied into the wrong scope's name is still filtered by scope.
		try? FileManager.default.copyItem(at: store.url(for: alice), to: store.url(for: bob))
		check(store.events(for: bob).isEmpty, "records stored under another scope are ignored on read")

		// Bounded, newest first, deduplicated.
		let base = Date(timeIntervalSince1970: 1_800_000_000)
		for index in 0..<(ZagAccountActivityStore.maximumEvents + 20) {
			store.record(.profileUpdated, category: .profile, at: base.addingTimeInterval(Double(index)))
		}
		let bounded = store.events(for: .guest)
		check(bounded.count == ZagAccountActivityStore.maximumEvents, "history is bounded to \(ZagAccountActivityStore.maximumEvents)")
		check(bounded.first?.occurredAt == base.addingTimeInterval(Double(ZagAccountActivityStore.maximumEvents + 19)), "newest first")
		check(Set(bounded.map(\.id)).count == bounded.count, "identifiers are unique")

		// Reconciliation: remote replaces a local record with the same ID;
		// local-origin "remote" records and other scopes are ignored.
		let local = ZagAccountActivityEvent(id: "evt-1", occurredAt: base, recordedAt: base, category: .backup,
											kind: .backupCreated, outcome: .pending, origin: .local,
											payload: Payload(), scope: alice)
		var remote = local
		remote.outcome = .succeeded
		remote.origin = .remote(serverID: "evt-1")
		var foreign = remote
		foreign = ZagAccountActivityEvent(id: "evt-2", occurredAt: base, recordedAt: base, category: .backup, kind: .backupCreated,
										  outcome: .succeeded, origin: .remote(serverID: "evt-2"), payload: Payload(), scope: bob)
		var spoofed = remote
		spoofed = ZagAccountActivityEvent(id: "evt-3", occurredAt: base, recordedAt: base, category: .membership, kind: .membershipActivated,
										  outcome: .succeeded, origin: .local, payload: Payload(), scope: alice)
		let merged = ZagAccountActivityStore.reconciled(local: [local], remote: [remote, foreign, spoofed], scope: alice)
		check(merged.count == 1 && merged[0].outcome == .succeeded, "server record replaces the local copy without duplicating")
		check(!merged.contains { $0.id == "evt-2" }, "server records for another account are ignored")
		check(!merged.contains { $0.id == "evt-3" }, "a 'remote' batch cannot inject local-origin records")

		// Forward compatibility.
		let future = #"{"format":1,"events":[{"schema":1,"id":"x","occurredAt":"2027-01-01T00:00:00Z","recordedAt":"2027-01-01T00:00:00Z","category":"rewards","kind":"rewards.granted","outcome":"partial","origin":{"local":{}},"payload":{},"scope":{"kind":"guest","ownerDigest":"local"}}]}"#
		let futureEvents = ZagAccountActivityStore.decode(Data(future.utf8), scope: .guest)
		check(futureEvents?.count == 1 && futureEvents?.first?.category == .other && futureEvents?.first?.outcome == .unknown,
			  "unknown categories and outcomes decode generically")
		check(futureEvents?.first?.title == "Other activity", "unknown kinds get a readable title")
		let mixed = #"{"format":1,"events":[{"broken":true},{"schema":1,"id":"y","occurredAt":"2027-01-01T00:00:00Z","recordedAt":"2027-01-01T00:00:00Z","category":"profile","kind":"profile.updated","outcome":"succeeded","origin":{"local":{}},"payload":{},"scope":{"kind":"guest","ownerDigest":"local"}}]}"#
		check(ZagAccountActivityStore.decode(Data(mixed.utf8), scope: .guest)?.map(\.id) == ["y"], "one malformed record never hides the rest")
		let newerFile = #"{"format":9,"events":[]}"#
		check(ZagAccountActivityStore.decode(Data(newerFile.utf8), scope: .guest) == nil, "a newer file format is not interpreted")
		let guestURL = store.url(for: .guest)
		try? Data(newerFile.utf8).write(to: guestURL)
		store.record(.avatarChanged, category: .profile)
		check((try? String(contentsOf: guestURL, encoding: .utf8)) == newerFile, "a newer file is never overwritten by an older version")
		try? FileManager.default.removeItem(at: directory)
	}

	// MARK: App Activity

	typealias Event = ZagAppOperationEvent

	static func ev(_ kind: ZagAppOperationKind, _ offset: TimeInterval, _ keys: [String], name: String = "Sample",
				   bundle: String? = "com.example.sample", version: String? = nil, previous: String? = nil,
				   source: ZagAppOperationSource? = nil, detail: String? = nil, phase: String? = nil,
				   batch: String? = nil, updateID: String? = nil, id: String? = nil) -> Event {
		Event(id: id ?? UUID().uuidString, occurredAt: base.addingTimeInterval(offset), kind: kind, keys: keys, name: name,
			  bundleIdentifier: bundle, version: version, previousVersion: previous, source: source, detail: detail,
			  phase: phase, updateID: updateID, batchID: batch)
	}

	static let base = Date(timeIntervalSince1970: 1_800_000_000)

	static func timeline(_ events: [Event], legacy: [ZagActivityLegacyRecord] = [], native: [ZagActivityNativeRecord] = [],
						 startedAt: Date? = base.addingTimeInterval(-86_400 * 30), icons: URL = URL(fileURLWithPath: "/nonexistent")) -> [ZagAppActivityItem] {
		ZagAppActivityTimeline.items(.init(events: events, startedAt: startedAt, legacy: legacy, native: native,
										   iconsDirectory: icons, zagStoreBundleIdentifier: "app.zagstore"),
									 fileExists: { FileManager.default.fileExists(atPath: $0.path) })
	}

	static func appActivity() {
		let icons = temporaryDirectory("icons")
		let iconFile = icons.appendingPathComponent("ABC.png")
		FileManager.default.createFile(atPath: iconFile.path, contents: Data([1]))
		let exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
		let oldContainer = "file:///var/mobile/Containers/Data/Application/OLD-UUID/Library/Application%20Support/ZagActivityIcons/ABC.png"
		check(ZagActivityArtwork.resolve(stored: oldContainer, iconsDirectory: icons, fileExists: exists) == .localFile(iconFile),
			  "an icon saved by an earlier install is found in the current container")
		check(ZagActivityArtwork.resolve(stored: "ABC.png", iconsDirectory: icons, fileExists: exists) == .localFile(iconFile),
			  "the log's bare icon file names resolve in the icons folder")
		check(ZagActivityArtwork.resolve(stored: "../ABC.png", iconsDirectory: icons, fileExists: exists) == .none, "no path traversal")
		check(ZagActivityArtwork.resolve(stored: "file:///old/ZagActivityIcons/missing.png", iconsDirectory: icons, fileExists: exists) == .none,
			  "a missing icon file falls back instead of showing broken artwork")
		check(ZagActivityArtwork.resolve(stored: "http://example.com/a.png", iconsDirectory: icons, fileExists: exists) == .none, "insecure artwork URLs are not loaded")
		check(ZagActivityArtwork.resolve(stored: "https://example.com/a.png", iconsDirectory: icons, fileExists: exists) == .remote(URL(string: "https://example.com/a.png")!), "repository artwork stays remote")

		let repo = ZagAppOperationSource(name: "Zag Repo", identity: "https://repo.example/apps.json", iconURL: "https://repo.example/icon.png")
		let other = ZagAppOperationSource(name: "Other Repo", identity: "https://other.example/apps.json", iconURL: "https://other.example/icon.png")

		// A repository Get: import, sign, install = one Installed row.
		let get = timeline([
			ev(.imported, 0, ["imported:U1"], version: "1.2.3", source: repo),
			ev(.signed, 5, ["signed:S1", "imported:U1"], version: "1.2.3"),
			ev(.installed, 30, ["signed:S1"], version: "1.2.3"),
		])
		check(get.count == 1 && get[0].outcome == .installed, "imported, signed and installed is one Installed row")
		check(get.first?.milestones.count == 3, "its stages remain as the row's steps")
		check(get.first.map(ZagActivityRowText.detail) == "Version 1.2.3", "an installed row shows its version")
		check(get.first?.source == repo, "the repository from the import is kept through signing and installing")

		// An update: one Updated row with the installed package's version,
		// even when both the installer and the coordinator confirmed it.
		let update = timeline([
			ev(.imported, 0, ["imported:U2"], version: "2.0"),
			ev(.signed, 4, ["signed:S2", "imported:U2"], version: "2.0"),
			ev(.installed, 40, ["signed:S2"], version: "2.0"),
			ev(.updated, 41, ["update:com.example.sample", "signed:S2", "imported:U2"], version: "2.0", previous: "1.0", source: repo),
		])
		check(update.count == 1 && update[0].outcome == .updated, "an update's signing is not shown again as Signed")
		check(update.first.map(ZagActivityRowText.detail) == "To 2.0" && update.first?.previousVersion == "1.0", "Updated shows the destination version")

		// Outcomes are never inferred.
		let signedOnly = timeline([ev(.imported, 0, ["imported:U3"]), ev(.signed, 5, ["signed:S3", "imported:U3"])])
		check(signedOnly.map(\.outcome) == [.signed], "signing alone is Signed, never Installed")
		check(timeline([ev(.imported, 0, ["imported:U4"])]).map(\.outcome) == [.imported], "an import alone is Imported")
		let failedAfterSigning = timeline([
			ev(.imported, 0, ["imported:U9"]), ev(.signed, 5, ["signed:S9", "imported:U9"]),
			ev(.failed, 60, ["update:com.example.sample", "imported:U9"], detail: "Device busy", phase: "Installation", updateID: "com.example.sample"),
		])
		check(failedAfterSigning.map(\.outcome) == [.failed] && failedAfterSigning[0].failurePhase == "Installation",
			  "a signed package that failed to install is Failed, not Updated")
		check(failedAfterSigning.first.map(ZagActivityRowText.detail) == "Installation failed: Device busy", "the failure says where and why")

		// Installing a signed copy days later completes the same operation.
		let later = timeline([ev(.signed, 0, ["signed:S5"]), ev(.installed, 3 * 86_400, ["signed:S5"])])
		check(later.count == 1 && later[0].outcome == .installed && later[0].date == base.addingTimeInterval(3 * 86_400),
			  "a signed copy installed later becomes Installed, dated when it was installed")

		// Independent operations stay independent.
		let twice = timeline([
			ev(.imported, 0, ["imported:U6"]),
			ev(.signed, 10, ["signed:S6a", "imported:U6"]),
			ev(.signed, 600, ["signed:S6b", "imported:U6"]),
		])
		check(twice.count == 2 && twice.allSatisfy { $0.outcome == .signed }, "signing the same import twice is two operations")
		let weekApart = timeline([
			ev(.installed, -7 * 86_400, ["signed:S7a"], version: "1.0"),
			ev(.updated, 0, ["update:com.example.sample", "signed:S7b"], version: "1.1"),
		])
		check(weekApart.map(\.outcome) == [.updated, .installed], "installed last week and updated today are both kept")
		let refreshedLater = timeline([ev(.installed, 0, ["signed:S8"]), ev(.refreshed, 5 * 86_400, ["signed:S8"])])
		check(refreshedLater.map(\.outcome) == [.refreshed, .installed], "a later refresh is its own outcome")

		// A retry that succeeds finishes the operation; the failure stays a step.
		let retried = timeline([
			ev(.signed, 0, ["signed:S10"]),
			ev(.failed, 30, ["signed:S10"], detail: "Lost connection", phase: "Installation"),
			ev(.installed, 600, ["signed:S10"]),
		])
		check(retried.count == 1 && retried[0].outcome == .installed && retried[0].milestones.contains { $0.failed },
			  "a failed install retried successfully is one Installed row with the failure in its steps")

		// Problems: unresolved failures only.
		let problems = timeline([
			ev(.failed, 0, ["update:a"], name: "Alpha", bundle: "com.example.alpha", detail: "x", updateID: "a"),
			ev(.failed, 0, ["update:b"], name: "Beta", bundle: "com.example.beta", detail: "y", updateID: "b"),
			ev(.updated, 7200, ["update:b", "signed:SB"], name: "Beta", bundle: "com.example.beta", version: "2"),
		])
		check(problems.filter(\.isProblem).map(\.appName) == ["Alpha"], "a failure fixed by a later success is resolved")
		check(problems.first { $0.appName == "Beta" && $0.isFailure }.map(ZagActivityRowText.detail)??.hasPrefix("Resolved later") == true,
			  "a resolved failure says so")

		// Batches: one row per batch outcome, every app still counted.
		let batch = timeline([
			ev(.refreshed, 0, ["signed:R1"], name: "One", bundle: "com.example.one", batch: "B1"),
			ev(.refreshed, 5, ["signed:R2"], name: "Two", bundle: "com.example.two", batch: "B1"),
			ev(.failed, 6, ["signed:R3"], name: "Three", bundle: "com.example.three", detail: "No slot", phase: "Refresh", batch: "B1"),
		])
		check(batch.count == 2, "a Refresh All shows one row for its refreshes and one per failure")
		check(batch.first { $0.outcome == .refreshed }?.count == 2 && batch.first { $0.outcome == .refreshed }?.appName == "2 Apps",
			  "the batch row lists its apps")
		let batchUpdates = timeline([
			ev(.updated, 0, ["signed:X1"], name: "One", bundle: "com.example.one", version: "2", batch: "B2"),
			ev(.updated, 9, ["signed:X2"], name: "Two", bundle: "com.example.two", version: "3", batch: "B2"),
		])
		check(ZagAppActivitySummary.make(items: batchUpdates).updated == 2, "an Update All counts each app once, with no extra summary")

		// Zag Store events and self-updates.
		let store = timeline([
			ev(.storeUpdated, 0, ["self-update:abc"], name: "Zag Store", bundle: "app.zagstore", version: "1.0.1", previous: "1.0"),
			ev(.sourceAdded, 10, [], name: "Zag Repo", bundle: nil, source: repo, detail: "repo.example"),
			ev(.storageCleaned, 20, [], name: "Temporary Files", bundle: nil),
		])
		let zag = store.first { $0.isZagStore }
		check(zag?.outcome == .updated && zag.map(ZagActivityRowText.detail) == "To 1.0.1", "a verified Zag Store update shows Updated To 1.0.1")
		check(ZagAppActivityTimeline.filtered(store, filter: .setup, query: "").count == 2, "sources and storage appear under their own filter")
		check(ZagAppActivitySummary.make(items: store).installed == 0, "Zag Store events are not app installs")

		// Search: names, outcomes, versions, sources.
		let all = get + update + problems + store
		check(!ZagAppActivityTimeline.filtered(all, filter: .all, query: "To 2.0").isEmpty, "search finds destination versions")
		check(ZagAppActivityTimeline.filtered(all, filter: .all, query: "Zag Repo").count >= 2, "search finds source names")
		check(ZagAppActivityTimeline.filtered(all, filter: .all, query: "Updated").allSatisfy { $0.outcome == .updated || $0.appName.contains("Updated") },
			  "search finds outcomes")

		// Summary semantics: each figure is exactly what its filter shows.
		let summary = ZagAppActivitySummary.make(items: all)
		for (filter, value) in [(ZagAppActivityFilter.updated, summary.updated), (.installed, summary.installed),
								(.signed, summary.signed), (.problems, summary.problems)] {
			let shown = ZagAppActivityTimeline.filtered(all, filter: filter, query: "").reduce(0) { $0 + $1.count }
			check(shown == value, "\(filter.rawValue) figure equals what its filter shows")
		}

		// Attribution is a snapshot: a second repository offering the same app
		// does not change history.
		let snapshot = timeline([ev(.imported, 0, ["imported:U11"], source: repo), ev(.imported, 50, ["imported:U12"], source: other)])
		check(Set(snapshot.compactMap(\.source?.name)) == ["Zag Repo", "Other Repo"], "each operation keeps the repository it came from")
		check(timeline([ev(.imported, 0, ["imported:U13"])]).first?.source == nil, "a manual import has no repository")

		// History from before the log: conservative.
		let cut = base.addingTimeInterval(-3600)
		func legacy(_ id: String, _ status: String, _ offset: TimeInterval, name: String? = "Old", detail: String? = nil) -> ZagActivityLegacyRecord {
			ZagActivityLegacyRecord(id: UUID(), updateID: id, status: status, detail: detail, timestamp: cut.addingTimeInterval(offset), appName: name, iconURL: nil)
		}
		let old = timeline([], legacy: [
			legacy("op-1", "Signed", -1000, detail: "com.example.old"),
			legacy("com.example.old", "Ready to Install", -990),
			legacy("com.example.old", "Installed", -900),
			legacy("op-2", "Signed", -50_000, detail: "com.example.other"),
			legacy("com.example.third", "Ready to Install", -40_000),
			legacy("op-3", "Signed", 600, detail: "com.example.after"),
		], startedAt: cut)
		check(old.filter { $0.bundleIdentifier == "com.example.old" }.map(\.outcome) == [.updated],
			  "an old update and the signing that produced it are one Updated row")
		check(old.first { $0.bundleIdentifier == "com.example.other" }?.outcome == .signed, "an old signing alone stays Signed")
		check(old.first { $0.bundleIdentifier == "com.example.third" }?.outcome == .signed, "an old prepared update never confirmed is Signed")
		check(!old.contains { $0.bundleIdentifier == "com.example.after" }, "old-format records after the log started are not shown twice")
		check(old.allSatisfy(\.isLegacy) && old.allSatisfy { $0.version == nil }, "old history never invents versions")
		let nativeOld = timeline([], native: [
			ZagActivityNativeRecord(signedUUID: "n1", appName: "Verified", bundleIdentifier: "com.example.v", signedAt: cut.addingTimeInterval(-500),
									lastSuccessfulRefresh: nil, lastFailure: nil, account: "e•••@icloud.com", iconFile: nil, verifiedInstalled: true),
			ZagActivityNativeRecord(signedUUID: "n2", appName: "Staged", bundleIdentifier: "com.example.s", signedAt: cut.addingTimeInterval(-500),
									lastSuccessfulRefresh: nil, lastFailure: nil, account: nil, iconFile: nil, verifiedInstalled: false),
			ZagActivityNativeRecord(signedUUID: "n3", appName: "New", bundleIdentifier: "com.example.n", signedAt: cut.addingTimeInterval(500),
									lastSuccessfulRefresh: nil, lastFailure: nil, account: nil, iconFile: nil, verifiedInstalled: true),
		], startedAt: cut)
		check(nativeOld.first { $0.appName == "Verified" }?.outcome == .installed, "an Apple Account app the device verified is Installed")
		check(nativeOld.first { $0.appName == "Staged" }?.outcome == .signed, "an unverified Apple Account copy is only Signed")
		check(!nativeOld.contains { $0.appName == "New" }, "Apple Account history after the log started comes from the log")

		sectionsAndTimestamps()
		operationLog()
		pulseAndInsights()
		try? FileManager.default.removeItem(at: icons)
	}

	static func pulseAndInsights() {
		var london = Calendar(identifier: .gregorian)
		london.timeZone = TimeZone(identifier: "Europe/London")!
		// Noon on 30 March 2026, the day after the clocks went forward.
		let now = ISO8601DateFormatter().date(from: "2026-03-30T11:00:00Z")!
		func item(_ id: String, _ outcome: ZagActivityOutcome, daysAgo: Int, hour: Int = 10, bundle: String? = nil,
				  legacy: Bool = false, members: Int = 0, resolved: Bool = false) -> ZagAppActivityItem {
			let day = london.date(byAdding: .day, value: -daysAgo, to: london.startOfDay(for: now))!
			var value = ZagAppActivityItem(id: id, outcome: outcome, date: london.date(bySettingHour: hour, minute: 0, second: 0, of: day)!,
										   appName: members > 0 ? "\(members) Apps" : id, bundleIdentifier: bundle ?? "com.example.\(id)")
			value.isLegacy = legacy
			value.resolved = resolved
			if outcome == .failed { value.failureMessage = "Lost connection"; value.failurePhase = "Installation" }
			value.members = (0..<members).map { .init(id: "\(id)-\($0)", name: "\(id) \($0)", version: nil, artwork: .none) }
			return value
		}
		let items = [
			item("today-update", .updated, daysAgo: 0),
			item("dst-install", .installed, daysAgo: 1, hour: 0),
			item("batch", .refreshed, daysAgo: 3, members: 3),
			item("failure", .failed, daysAgo: 6),
			item("old-sign", .signed, daysAgo: 7, legacy: true),
			item("older", .signed, daysAgo: 13),
			item("ancient", .updated, daysAgo: 40),
		]
		let pulse = ZagActivityPulse.make(items, now: now, calendar: london)
		check(pulse.days.count == 14 && pulse.days.last?.start == london.startOfDay(for: now), "the pulse ends today and covers 14 days")
		check(pulse.days.first?.count(.signed) == 1 && pulse.days.last?.count(.updated) == 1, "each day counts its own outcomes")
		check(pulse.days[12].count(.installed) == 1, "an event just after midnight on the DST day lands on that day")
		check(pulse.weekCount(.refreshed) == 3, "a batch counts each of its apps")
		check(pulse.weekCount(.failed) == 1 && pulse.weekCount(.signed) == 0, "the week is exactly the last seven calendar days")
		check(pulse.problems == 1 && pulse.busiestDay == 3, "problems and the busiest day are counted")
		check(pulse.latest == items[0].date, "the latest activity is known")
		check(ZagActivityPulse.make([], now: now, calendar: london).weekTotal == 0, "an empty history has an empty pulse")

		let week = ZagAppActivityTimeline.restricted(items, period: .week, day: nil, now: now, calendar: london)
		check(Set(week.map(\.id)) == ["today-update", "dst-install", "batch", "failure"], "Last 7 Days keeps exactly those days")
		check(ZagAppActivityTimeline.restricted(items, period: .month, day: nil, now: now, calendar: london).count == 6, "Last 30 Days leaves out older entries")
		check(ZagAppActivityTimeline.restricted(items, period: .week, day: items[4].date, now: now, calendar: london).map(\.id) == ["old-sign"],
			  "a chosen day overrides the period")
		let days = ZagAppActivityTimeline.days(items, calendar: london)
		check(days.count == 7 && days.first?.items.map(\.id) == ["today-update"] && days.flatMap(\.items).count == items.count,
			  "the timeline splits at each calendar day, newest first, keeping every entry")

		// The tiles compare with the seven days before, only once those are
		// fully covered.
		check(pulse.previousWeekCount(.signed) == 2 && pulse.previousWeekCount(.updated) == 0,
			  "the previous week counts days 8 to 14 only")
		check(ZagActivityPulse(days: Array(pulse.days.suffix(7)), week: pulse.week, problems: pulse.problems, latest: pulse.latest).previousWeekCount(.signed) == nil,
			  "no previous week is claimed without its days")

		let weekTrend = ZagActivityTrend.make(items, period: .week, now: now, calendar: london)
		check(weekTrend.unit == .day && weekTrend.buckets.count == 7 && weekTrend.buckets.last?.start == london.startOfDay(for: now),
			  "7 Days trend: a bar per day ending today")
		check(weekTrend.total == pulse.weekTotal && !weekTrend.isTruncated, "the 7 Days trend agrees with the pulse")
		let monthTrend = ZagActivityTrend.make(items, period: .month, now: now, calendar: london)
		check(monthTrend.buckets.count == 30 && monthTrend.total == 1 + 1 + 3 + 1 + 1 + 1, "30 Days trend: 30 bars, each app counted")
		let allTrend = ZagActivityTrend.make(items, period: .all, now: now, calendar: london)
		check(allTrend.unit == .month && allTrend.buckets.count == 2 && allTrend.total == 1 + 1 + 3 + 1 + 1 + 1 + 1,
			  "All Time over more than 30 days is shown by month, with nothing left out")
		let shortTrend = ZagActivityTrend.make(Array(items.prefix(2)), period: .all, now: now, calendar: london)
		check(shortTrend.unit == .day && shortTrend.buckets.count == 7, "a short history is shown by day, at least a week")
		check(ZagActivityTrend.make([], period: .all, now: now, calendar: london).total == 0, "an empty history has an empty trend")

		// The detail date: exactly "Thu, 10 Dec 2026 at 12:36 am" in English,
		// in the device's time zone; localised elsewhere.
		var sydney = Calendar(identifier: .gregorian)
		sydney.timeZone = TimeZone(identifier: "Australia/Sydney")!
		let moment = ISO8601DateFormatter().date(from: "2026-12-09T13:36:00Z")!
		check(ZagActivityTimestamp.detail(moment, calendar: sydney, locale: Locale(identifier: "en_GB")) == "Thu, 10 Dec 2026 at 12:36 am",
			  "the detail date reads exactly as specified, in local time")
		check(ZagActivityTimestamp.detail(moment, calendar: sydney, locale: Locale(identifier: "en_US")) == "Thu, 10 Dec 2026 at 12:36 am",
			  "every English locale uses the specified format")
		let afternoon = ISO8601DateFormatter().date(from: "2026-12-10T04:05:00Z")!
		check(ZagActivityTimestamp.detail(afternoon, calendar: sydney, locale: Locale(identifier: "en_GB")) == "Thu, 10 Dec 2026 at 3:05 pm",
			  "afternoons are pm, without a leading zero")
		let german = ZagActivityTimestamp.detail(moment, calendar: sydney, locale: Locale(identifier: "de_DE"))
		check(german.contains("2026") && german.contains("10") && !german.contains(" at ") && !german.contains("am"),
			  "other languages get their own form of the date")

		sourcesOverview()

		let insights = ZagActivityInsights.make(items, installedNow: ["com.example.old-sign"])
		check(insights.summary.refreshed == 3 && insights.summary.updated == 2 && insights.summary.problems == 1, "Insights counts apps per outcome")
		check(insights.operations == 9 && insights.failures == 1, "operations and failures are counted per app")
		check(abs((insights.successRate ?? 0) - 8.0 / 9.0) < 0.0001, "the success rate is successes over operations")
		check(insights.signedNowInstalled == 1 && insights.earlierSigned == 1 && insights.hasEarlierRecords,
			  "signed apps on the device now are reported as present state, apart from history")
		check(insights.topApps.count == 3, "the most active apps are ranked")
		check(ZagActivityInsights.make([], installedNow: []).successRate == nil, "no operations means no success rate")

		let failure = items[3]
		check(ZagActivityRowText.compact(failure) == "Installation · Lost connection", "a timeline failure names the phase once")
		var resolved = failure
		resolved.resolved = true
		check(ZagActivityRowText.compact(resolved) == "Resolved later · Lost connection", "a resolved failure says so")
		check(ZagActivityRowText.compact(items[0]) == ZagActivityRowText.detail(items[0]), "other entries use the usual detail")

		var hostile = ZagAppActivityItem(id: "hostile", outcome: .failed, date: now, appName: "=HYPERLINK(\"https://example.com\")")
		hostile.failureMessage = "Line one\nline, two"
		let csv = ZagActivityExport.csv([hostile])
		check(csv.hasPrefix("Date,Outcome,App,Version"), "the export has a header")
		check(csv.contains("\"'=HYPERLINK(\"\"https://example.com\"\")\""), "a formula is never left for a spreadsheet to run")
		check(csv.contains("\"Line one\nline, two\""), "fields with commas and line breaks are quoted")
		check(ZagActivityExport.field("@cmd") == "'@cmd" && ZagActivityExport.field("plain") == "plain", "leading formula characters are escaped")
	}

	static func sectionsAndTimestamps() {
		var london = Calendar(identifier: .gregorian)
		london.timeZone = TimeZone(identifier: "Europe/London")!
		// 29 March 2026: clocks went forward at 01:00 GMT.
		let now = ISO8601DateFormatter().date(from: "2026-03-29T12:00:00Z")!
		func at(_ iso: String, _ id: String) -> ZagAppActivityItem {
			ZagAppActivityItem(id: id, outcome: .installed, date: ISO8601DateFormatter().date(from: iso)!, appName: id)
		}
		let items = [at("2026-03-29T00:30:00Z", "early-today"), at("2026-03-28T23:30:00Z", "late-yesterday"),
					 at("2026-03-27T22:59:00Z", "earlier"), at("2026-03-29T11:00:00Z", "today")]
		let sections = ZagAppActivityTimeline.sections(items, now: now, calendar: london)
		check(sections.map(\.title) == ["Today", "Yesterday", "Earlier"], "history groups into Today, Yesterday and Earlier")
		check(sections.first?.items.map(\.id) == ["today", "early-today"], "the day boundary follows the local calendar across DST")
		var losAngeles = Calendar(identifier: .gregorian)
		losAngeles.timeZone = TimeZone(identifier: "America/Los_Angeles")!
		let moved = ZagAppActivityTimeline.sections(items, now: now, calendar: losAngeles)
		// 05:00 in Los Angeles: 00:30 UTC was still the 28th there.
		check(moved.first { $0.day == .today }?.items.map(\.id) == ["today"]
			  && moved.first { $0.day == .yesterday }?.items.map(\.id) == ["early-today", "late-yesterday"]
			  && moved.first { $0.day == .earlier }?.items.map(\.id) == ["earlier"],
			  "changing time zone regroups the same moments")
		check(sections.flatMap(\.items).count == items.count, "grouping keeps every item exactly once")

		let uk = Locale(identifier: "en_GB"), us = Locale(identifier: "en_US")
		let dec8 = ISO8601DateFormatter().date(from: "2026-12-08T14:32:00Z")!
		var utc = Calendar(identifier: .gregorian)
		utc.timeZone = TimeZone(identifier: "UTC")!
		let later = ISO8601DateFormatter().date(from: "2026-12-20T09:00:00Z")!
		check(ZagActivityTimestamp.row(dec8, day: .today, now: later, calendar: utc, locale: uk) == "14:32", "Today shows only the time")
		check(ZagActivityTimestamp.row(dec8, day: .earlier, now: later, calendar: utc, locale: uk) == "8 Dec · 14:32", "Earlier shows the date and time")
		let american = ZagActivityTimestamp.row(dec8, day: .earlier, now: later, calendar: utc, locale: us)
		check(american.hasPrefix("Dec 8 · ") && american.contains("2:32"), "the format follows the locale (\(american))")
		let nextYear = ISO8601DateFormatter().date(from: "2027-02-01T09:00:00Z")!
		check(ZagActivityTimestamp.row(dec8, day: .earlier, now: nextYear, calendar: utc, locale: uk).contains("2026"), "older years include the year")
		check(ZagActivityTimestamp.full(dec8, calendar: utc, locale: uk).contains("2026"), "details show the full date")
	}

	static func operationLog() {
		let directory = temporaryDirectory("oplog")
		let log = ZagAppOperationLog(directory: directory)
		log.begin(now: base)
		let started = log.snapshot().startedAt
		check(started == base, "the log records when it started")
		log.begin(now: base.addingTimeInterval(100))
		check(log.snapshot().startedAt == base, "starting again keeps the original start")
		let event = ev(.installed, 0, ["signed:A"], id: "fixed")
		check(log.record(event) && !log.record(event), "an event is recorded once")
		for index in 0..<(ZagAppOperationLog.maximumEvents + 10) {
			log.record(ev(.signed, Double(index), ["signed:\(index)"]))
		}
		check(log.snapshot().events.count == ZagAppOperationLog.maximumEvents, "the log is bounded")
		log.waitForWrites()
		let reread = ZagAppOperationLog(directory: directory).snapshot()
		check(reread.events.count == ZagAppOperationLog.maximumEvents && reread.startedAt == base, "the log survives relaunch")

		let leaky = Event(kind: .failed, keys: ["signed:A"], artwork: "/var/mobile/x.png", account: "someone@example.com",
						  detail: "Device 00008110-001A2B3C4D5E801E rejected bearer abc.def and mailed a@b.com")
		check(leaky.account == nil, "an unmasked account address is never stored")
		check(leaky.detail?.contains("00008110") == false && leaky.detail?.contains("abc.def") == false && leaky.detail?.contains("a@b.com") == false,
			  "identifiers, tokens and addresses in error text are masked")
		check(leaky.artwork == nil, "artwork must be https or a bare file name")
		check(Event(kind: .failed, detail: String(repeating: "x", count: 900)).detail?.count == ZagAppOperationEvent.detailLimit, "error text is bounded")

		let newer = directory.appendingPathComponent("newer", isDirectory: true)
		try? FileManager.default.createDirectory(at: newer, withIntermediateDirectories: true)
		let future = #"{"format":9,"startedAt":"2027-01-01T00:00:00Z","events":[]}"#
		try? Data(future.utf8).write(to: newer.appendingPathComponent("operations.json"))
		let newerLog = ZagAppOperationLog(directory: newer)
		check(!newerLog.record(event), "a log from a newer version is not written to")
		newerLog.waitForWrites()
		check((try? String(contentsOf: newer.appendingPathComponent("operations.json"), encoding: .utf8)) == future, "and is left untouched")
		let mixed = #"{"format":1,"startedAt":"2027-01-01T00:00:00Z","events":[{"broken":true},{"schema":1,"id":"ok","occurredAt":"2027-01-01T00:00:00Z","kind":"app.future-kind","keys":[]}]}"#
		check(ZagAppOperationLog.decode(Data(mixed.utf8))?.events.map(\.id) == ["ok"], "one malformed event never hides the rest")
		check(timeline([ZagAppOperationLog.decode(Data(mixed.utf8))!.events[0]]).isEmpty, "unknown future kinds are ignored, not misread")
		check(ZagAppOperationRecorder.importedKey(forPath: "/var/mobile/Containers/Data/Application/X/Documents/Feather/Unsigned/6F9619FF-8B86-D011-B42D-00CF4FC964FF/Payload/A.app") == "imported:6F9619FF-8B86-D011-B42D-00CF4FC964FF",
			  "an Apple Account signing is joined to the import it came from")
		check(ZagAppOperationRecorder.importedKey(forPath: "/tmp/Signed.app") == nil, "other paths have no import")
		try? FileManager.default.removeItem(at: directory)
	}

	static func attention() {
		let now = Date(timeIntervalSince1970: 1_800_000_000)
		func input(_ id: String, bundle: String, days: Double?, method: ZagActivityExpiryInput.Method, signedAt: Double = 0,
				   revoked: Bool = false, installation: ZagActivityExpiryInput.Installation = .verified) -> ZagActivityExpiryInput {
			ZagActivityExpiryInput(signedUUID: id, appName: id, bundleIdentifier: bundle, signedAt: now.addingTimeInterval(signedAt),
								   expiresAt: days.map { now.addingTimeInterval($0 * 86_400) }, method: method, revoked: revoked,
								   artwork: .none, installation: installation)
		}
		let items = ZagActivityAttentionPolicy.items([
			input("apple-1d", bundle: "a", days: 1, method: .appleAccount),
			input("apple-3d", bundle: "b", days: 3, method: .appleAccount, installation: .lastKnown),
			input("apple-6d", bundle: "c", days: 6, method: .appleAccount),
			input("cert-10d", bundle: "d", days: 10, method: .certificate),
			input("cert-20d", bundle: "e", days: 20, method: .certificate),
			input("expired-recent", bundle: "f", days: -2, method: .certificate),
			input("expired-old", bundle: "g", days: -30, method: .appleAccount),
			input("revoked", bundle: "h", days: 200, method: .certificate, revoked: true),
			input("older-copy", bundle: "i", days: 1, method: .appleAccount, signedAt: -1000),
			input("newer-copy", bundle: "I", days: 6, method: .appleAccount, signedAt: 0),
			input("unknown", bundle: "j", days: nil, method: .certificate),
			input("never-installed", bundle: "k", days: -1, method: .certificate, installation: .notInstalled),
			input("package-only", bundle: "l", days: 1, method: .appleAccount, installation: .notInstalled),
		], now: now)
		let ids = Set(items.map(\.id))
		check(ids == ["apple-1d", "apple-3d", "cert-10d", "expired-recent", "revoked"], "needs attention follows the Apps page's expiry policies")
		check(!ids.contains("never-installed") && !ids.contains("package-only"), "a signed package that isn't installed is not an installation problem")
		check(items.first { $0.id == "apple-3d" }?.input.installation == .lastKnown, "last-known installs stay distinguishable from verified ones")
		check(items.first { $0.id == "apple-3d" }?.severity == .soon && items.first { $0.id == "apple-1d" }?.severity == .urgent, "Apple Account thresholds: 2 days urgent, 4 days soon")
		check(!ids.contains("older-copy"), "only the newest signed copy of an app is considered")
		check(items.first?.severity == .urgent, "most urgent first")
	}

	// MARK: Storage

	static func storage() {
		let root = temporaryDirectory("storage")
		let container = root.appendingPathComponent("Container", isDirectory: true)
		let bundle = root.appendingPathComponent("Bundle.app", isDirectory: true)
		let outside = root.appendingPathComponent("Outside", isDirectory: true)
		let manager = FileManager.default
		func write(_ relative: String, _ bytes: Int, in base: URL = container) {
			let url = base.appendingPathComponent(relative)
			try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
			manager.createFile(atPath: url.path, contents: Data(repeating: 7, count: bytes))
		}
		write("Documents/Unsigned/A/Payload/A.app/A", 300_000)
		write("Documents/Signed/B/Payload/B.app/B", 200_000)
		write("Documents/Archives/B.ipa", 50_000)
		write("Documents/Certificates/C/cert.p12", 4_000)
		write("tmp/FeatherDownloads/part", 70_000)
		write("Library/Caches/ZagNews/n.json", 9_000)
		write("Library/Caches/thewonderofyou.Feather.datacache/x", 30_000)
		write("Library/Caches/app.zagstore.ios/Cache.db", 12_000)
		write("Library/Caches/Other/y", 5_000)
		write("Library/Application Support/ZagStore/zag-store.log", 8_000)
		write("Library/Application Support/ZagStore/rppairing-device.plist", 3_000)
		write("Library/Application Support/Feather.sqlite", 40_000)
		write("Library/Preferences/app.plist", 2_000)
		write("Feather", 120_000, in: bundle)
		write("huge.bin", 5_000_000, in: outside)
		// A symbolic link to data outside the container is never followed,
		// and a hard link to an existing file is counted once.
		try? manager.createSymbolicLink(at: container.appendingPathComponent("Documents/link-out"), withDestinationURL: outside)
		try? manager.linkItem(at: container.appendingPathComponent("Documents/Signed/B/Payload/B.app/B"),
							  to: container.appendingPathComponent("Documents/Signed/B/hardlink"))

		let layout = ZagStorageLayout.standard(container: container, bundle: bundle, bundleIdentifier: "app.zagstore.ios")
		guard let report = try? ZagStorageScanner.measure(layout: layout, volume: ZagStorageScanner.volumeCapacity(at: root), isCancelled: { false }) else {
			check(false, "storage scan completes"); return
		}
		// Independent expectation: allocated sizes of unique regular files.
		func allocated(_ relative: String, in base: URL = container) -> Int64 {
			var info = stat()
			return lstat(base.appendingPathComponent(relative).path, &info) == 0 ? Int64(info.st_blocks) * 512 : -1
		}
		check(report.amount(.importedApps).bytes == allocated("Documents/Unsigned/A/Payload/A.app/A"), "downloaded apps measured by allocated size")
		check(report.amount(.signedApps).bytes == allocated("Documents/Signed/B/Payload/B.app/B") && report.amount(.signedApps).files == 1, "a hard-linked file is counted once")
		check(report.amount(.exportedPackages).bytes == allocated("Documents/Archives/B.ipa"), "exported packages are their own category")
		check(report.amount(.temporary).bytes == allocated("tmp/FeatherDownloads/part"), "temporary files")
		check(report.amount(.artworkCaches).bytes == allocated("Library/Caches/thewonderofyou.Feather.datacache/x"), "image pipeline cache counts as artwork")
		check(report.amount(.repositoryCaches).bytes == allocated("Library/Caches/ZagNews/n.json") + allocated("Library/Caches/app.zagstore.ios/Cache.db"), "network and news caches")
		check(report.amount(.otherCaches).bytes == allocated("Library/Caches/Other/y"), "other caches are separate from rebuildable ones")
		check(report.amount(.logs).bytes == allocated("Library/Application Support/ZagStore/zag-store.log"), "the log file is not counted as pairing data")
		check(report.amount(.signingAndPairing).bytes == allocated("Documents/Certificates/C/cert.p12") + allocated("Library/Application Support/ZagStore/rppairing-device.plist"), "certificates and pairing")
		check(report.amount(.appData).bytes == allocated("Library/Application Support/Feather.sqlite") + allocated("Library/Preferences/app.plist"), "databases and preferences")
		check(report.amount(.appBundle).bytes == allocated("Feather", in: bundle), "the bundle is measured separately")
		let containerFiles: [String] = [
			"Documents/Unsigned/A/Payload/A.app/A", "Documents/Signed/B/Payload/B.app/B", "Documents/Archives/B.ipa",
			"Documents/Certificates/C/cert.p12", "tmp/FeatherDownloads/part", "Library/Caches/ZagNews/n.json",
			"Library/Caches/thewonderofyou.Feather.datacache/x", "Library/Caches/app.zagstore.ios/Cache.db", "Library/Caches/Other/y",
			"Library/Application Support/ZagStore/zag-store.log", "Library/Application Support/ZagStore/rppairing-device.plist",
			"Library/Application Support/Feather.sqlite", "Library/Preferences/app.plist",
		]
		var expectedTotal: Int64 = allocated("Feather", in: bundle)
		for file in containerFiles { expectedTotal += allocated(file) }
		check(report.total == expectedTotal, "categories add up to the total with no overlap, and the symbolic link target is excluded")
		check(report.total < 5_000_000, "data outside Zag Store is never attributed to it")

		if let volume = report.volume, let parts = report.deviceSegments() {
			check(parts.zagStore + parts.other == volume.used && parts.available == volume.available, "the device bar's parts match the volume")
			check(volume.total >= volume.available && (volume.availableForImportantUse ?? volume.available) >= 0, "capacity figures are consistent")
		} else {
			check(false, "volume capacity is reported")
		}
		let tight = ZagStorageReport(measuredAt: Date(), duration: 0, volume: ZagVolumeCapacity(total: 100, available: 90, availableForImportantUse: 95),
									 categories: [.appData: ZagStorageAmount(bytes: 50, files: 1)], skippedEntries: 0)
		check(tight.deviceSegments()?.zagStore == 10 && tight.deviceSegments()?.other == 0, "Zag Store's share never exceeds used space")
		check(tight.volume?.purgeableEstimate == 5, "purgeable space is reported separately, not added to available")

		// Unreadable folders are skipped, not fatal.
		write("Library/Locked/secret", 1000)
		chmod(container.appendingPathComponent("Library/Locked").path, 0)
		let locked = try? ZagStorageScanner.measure(layout: layout, volume: nil, isCancelled: { false })
		chmod(container.appendingPathComponent("Library/Locked").path, 0o755)
		check(locked != nil && (locked?.skippedEntries ?? 0) >= 1, "unreadable folders are skipped and counted")

		// Cancellation.
		for index in 0..<600 { write("tmp/many/\(index)", 10) }
		var cancelled = false
		do {
			_ = try ZagStorageScanner.measure(layout: layout, volume: nil, isCancelled: { true })
		} catch is ZagStorageScanner.Cancelled { cancelled = true } catch {}
		check(cancelled, "a scan stops when cancelled")

		// Files disappearing mid-scan do not fail it.
		var deleted = false
		let vanishing = try? ZagStorageScanner.measure(layout: layout, volume: nil, isCancelled: {
			if !deleted { deleted = true; try? manager.removeItem(at: container.appendingPathComponent("tmp/many")) }
			return false
		})
		check(vanishing != nil, "files removed during a scan do not fail it")

		// Cleanup policy.
		for category in [ZagStorageCategory.signingAndPairing, .appData, .appBundle, .otherCaches] {
			if case .protected = ZagStorageCleanupPolicy.treatment(of: category) { check(true, "\(category.rawValue) is protected") }
			else { check(false, "\(category.rawValue) is protected") }
		}
		if case .managedElsewhere = ZagStorageCleanupPolicy.treatment(of: .signedApps) { check(true, "signed apps are never bulk-deleted here") }
		else { check(false, "signed apps are never bulk-deleted here") }
		check(ZagStorageCleanupPolicy.treatment(of: .importedApps) == .confirm, "downloaded apps need confirmation")

		let tmp = temporaryDirectory("tmp")
		write("old/file", 10, in: tmp)
		write("fresh/file", 10, in: tmp)
		write("mixed/old", 10, in: tmp)
		write("mixed/new", 10, in: tmp)
		let old = Date().addingTimeInterval(-ZagStorageCleanupPolicy.abandonedAge - 600)
		for path in ["old", "old/file", "mixed", "mixed/old"] {
			try? manager.setAttributes([.modificationDate: old], ofItemAtPath: tmp.appendingPathComponent(path).path)
		}
		let abandoned = Set(ZagStorageCleanupPolicy.abandonedTemporaryEntries(in: tmp, now: Date(), operationsActive: false).map(\.lastPathComponent))
		check(abandoned == ["old"], "only temporary entries untouched for hours are abandoned, including everything inside them")
		check(ZagStorageCleanupPolicy.abandonedTemporaryEntries(in: tmp, now: Date(), operationsActive: true).isEmpty, "nothing is abandoned while an operation runs")
		try? manager.removeItem(at: tmp)
		try? manager.removeItem(at: root)
	}

	// MARK: Device

	static func device() {
		let eight = ZagDeviceModelCatalogue.model(identifier: "iPhone10,1")
		check(eight.marketingName == "iPhone 8" && eight.chip == "A11 Bionic" && eight.artwork == .homeButtonPhone, "iPhone 8 is recognised")
		let fifteen = ZagDeviceModelCatalogue.model(identifier: "iPhone16,2")
		check(fifteen.marketingName == "iPhone 15 Pro Max" && fifteen.artwork == .islandPhone, "a modern iPhone is recognised")
		let future = ZagDeviceModelCatalogue.model(identifier: "iPhone99,9")
		check(future.marketingName == nil && future.chip == nil && future.displayName == "iPhone", "a future iPhone is not guessed")
		let pad = ZagDeviceModelCatalogue.model(identifier: "iPad16,3")
		check(pad.family == .iPad && pad.marketingName == nil && pad.artwork == .genericPad, "iPads fall back to the family")
		let duo = ZagDeviceModelCatalogue.model(identifier: "Duo1,1")
		check(duo.family == .unknown && duo.displayName == "Unknown Device", "an unrecognised environment is shown as unknown")
		let simulator = ZagDeviceModelCatalogue.model(identifier: "arm64", simulatorIdentifier: "iPhone15,2")
		check(simulator.marketingName == "iPhone 14 Pro", "the simulator reports its simulated model")

		let facts = ZagDeviceProfile.facts(model: duo, systemName: "iOS", systemVersion: "27.3", build: "25D50", architecture: "arm64e",
										   physicalMemory: 3_900_000_000, volumeTotal: 128_000_000_000,
										   display: ZagDeviceDisplayInfo(pixelWidth: 1170, pixelHeight: 2532, scale: 3), byteFormatter: { "\($0 / 1_000_000_000) GB" })
		check(!facts.contains { $0.source == .modelList }, "unknown hardware shows measured facts only")
		check(facts.first { $0.title == "Memory" }?.value == "4 GB", "memory rounds up to the marketed size")
		check(facts.first { $0.title == "Software" }?.value == "iOS 27.3 (25D50)", "software includes the build")
		check(facts.first { $0.title == "Display" }?.value == "1170 × 2532 pixels @3x", "display resolution and scale")
		let known = ZagDeviceProfile.facts(model: eight, systemName: "iOS", systemVersion: "16.7", build: nil, architecture: nil,
										   physicalMemory: 0, volumeTotal: nil, display: nil, byteFormatter: { _ in "" })
		check(known.filter { $0.source == .modelList }.map(\.title) == ["Model", "Chip"], "model-list facts are marked as such")
		check(!known.contains { $0.title == "Memory" || $0.title == "Architecture" }, "unavailable values are omitted, not invented")
		check(ZagDeviceSystem.hardwareIdentifier != "Unknown" && ZagDeviceSystem.osBuild != nil, "hardware identifier and OS build come from sysctl")

		typealias R = ZagDeviceReadiness
		typealias S = ZagSigningReadiness
		func signing(_ preference: S.Preference = .appleID, signedIn: Int = 0, usable: Int = 0, active: Bool = false,
					 certificates: Int = 0, selected: Bool = false, appleID: Bool = true) -> S {
			S(preference: preference,
			  appleIDs: .init(signedIn: signedIn, usable: usable, activeUsable: active, activeLabel: active ? "p•••@icloud.com" : nil),
			  certificates: .init(valid: certificates, selectedValid: selected, selectedName: selected ? "Team" : nil),
			  appleIDSigningAvailable: appleID)
		}
		let activeAppleID = signing(signedIn: 1, usable: 1, active: true)
		let ready = R(pairing: .verified(Date()), connection: .connected(Date()), signing: activeAppleID)
		check(ready.level == .ready && ready.headline == "Ready to sign and install", "verified pairing, connection and signing are ready")
		check(R(pairing: .missing, connection: .connected(nil), signing: activeAppleID).level == .actionRequired, "missing pairing needs action")
		check(R(pairing: .saved, connection: .connected(nil), signing: signing()).headline == "Add a signing method to sign apps", "no signing method needs action")
		let offline = R(pairing: .saved, connection: .disconnected, signing: activeAppleID)
		check(offline.level == .attention && offline.headline == "Ready to sign · connect Zag VPN to install", "a disconnected tunnel without automatic connection is attention")
		var standby = offline; standby.connectsAutomatically = true
		check(standby.level == .ready && standby.connectionText == "On demand", "Zag VPN on demand: a disconnected tunnel is not a problem")
		check(R(pairing: .saved, connection: .notChecked, signing: activeAppleID).level != .actionRequired, "an unchecked connection is never alarming")

		// Regression: an active, authenticated Apple ID is ready to sign
		// (the page read an empty bridge registry and stayed red).
		check(activeAppleID.isReady && activeAppleID.state == .ready("Apple ID: p•••@icloud.com"), "Active Apple ID with a usable session is ready")
		check(R(pairing: .verified(Date()), connection: .connected(nil), signing: activeAppleID).level == .ready, "Devices is green with an authenticated Active Apple ID")
		// Accurate warnings remain.
		check(signing(signedIn: 2, usable: 2).state == .needsAction("Choose an Active Apple ID in Apple IDs."), "signed in without an Active Apple ID asks to choose one")
		check(signing(signedIn: 1).state == .needsAction("Your Apple ID session expired. Sign in again in Apple IDs."), "expired session is reported")
		check(signing().state == .needsAction("Sign in to an Apple ID in Settings."), "no Apple ID asks to sign in")
		check(!signing(signedIn: 1, usable: 1, active: true, appleID: false).isReady, "Apple ID signing missing from the build is not ready")
		check(R(pairing: .verified(Date()), connection: .connected(nil), signing: signing(signedIn: 1)).level == .actionRequired, "expired session keeps Devices red")
		// Switching the Active Apple ID to an expired account loses readiness.
		check(!signing(signedIn: 2, usable: 1, active: false).isReady, "Active Apple ID without a session is not ready, even with another usable account")
		// Certificates.
		check(signing(.certificate, certificates: 1, selected: true).state == .ready("Certificate: Team"), "selected valid certificate is ready")
		check(signing(.certificate, certificates: 2).state == .needsAction("Select a valid certificate in Settings."), "valid certificates without a valid selection need action")
		check(signing(.certificate).state == .needsAction("Import a certificate, or switch Signing Method to Apple ID."), "no certificate needs action")
		check(!signing(.certificate, signedIn: 1, usable: 1, active: true).isReady, "Certificate method ignores Apple IDs")
		// Always Ask.
		check(signing(.askEveryTime, certificates: 1).isReady && signing(.askEveryTime, signedIn: 1, usable: 1, active: true).isReady, "Always Ask is ready with either method")
		check(signing(.askEveryTime, signedIn: 1).state == .needsAction("Your Apple ID session expired. Sign in again in Apple IDs."), "Always Ask reports the expired Apple ID")
		check(signing(.askEveryTime).state == .needsAction("Sign in to an Apple ID or import a certificate in Settings."), "Always Ask with nothing needs action")
		check(signing(.external).isReady, "an external installer needs no signing identity")
		check(signing(.askEveryTime, signedIn: 1, usable: 1, active: true, certificates: 2).usableMethods == ["Apple ID (p•••@icloud.com)", "2 certificates"], "usable methods are listed")
		let now = Date()
		check(R.freshness(of: now.addingTimeInterval(-30), now: now) == "just now" && R.freshness(of: now.addingTimeInterval(-600), now: now) == "10 min ago", "freshness is shown")
		check(R.freshness(of: nil, now: now) == nil, "no evidence shows no freshness")
	}

	static func sourcesOverview() {
		typealias O = ZagSourcesOverview
		func entry(_ id: String, _ apps: Int?, refreshing: Bool = false, updated: Date? = nil) -> O.Entry {
			O.Entry(id: id, name: id.capitalized, iconURL: nil, appCount: apps, lastUpdated: updated, isRefreshing: refreshing)
		}
		let newest = Date(timeIntervalSince1970: 2_000_000_000)
		let many = O.make([entry("a", 10), entry("b", 640, updated: newest), entry("c", 0), entry("d", 30, updated: newest.addingTimeInterval(-60))])
		check(many.totalApps == 680 && many.loadedCount == 4, "Your Sources adds up every loaded repository")
		check(many.shares.map(\.id) == ["b", "d", "a"] && abs(many.shares.map(\.fraction).reduce(0, +) - 1) < 1e-9,
			  "the spectrum is largest first, leaves out empty repositories and sums to the whole")
		let legend = many.legend(limit: 2)
		check(legend.named.map(\.id) == ["b", "d"] && legend.others == 1 && legend.otherApps == 10, "the legend names the largest and sums the rest")
		check(many.status == .ready(repositories: 4, newest: newest), "loaded repositories show the newest release")
		check(O.make([entry("a", 3), entry("b", 2, refreshing: true)]).status == .refreshing(remaining: 1, of: 2), "refreshing is counted")
		check(O.make([entry("a", nil), entry("b", nil)]).status == .loading && O.make([entry("a", nil)]).totalApps == 0,
			  "nothing loaded is loading, not an empty collection")
		check(O.make([entry("a", 3), entry("b", nil)]).status == .incomplete(missing: 1, retained: 0), "a repository without data is reported")
		check(O.make([entry("a", 3)], refresh: .init(missing: 0, retained: 1)).status == .incomplete(missing: 0, retained: 1),
			  "saved copies from the last refresh are reported")
		check(O.make([]).totalApps == 0 && O.make([]).shares.isEmpty, "no repositories, nothing invented")
		// The spectrum always fits its bar. The owner's device: 29,299 apps in
		// 12 repositories; 18,314, 10,757 and 210, then 18 between the rest.
		let device = O.make([18_314, 10_757, 210, 6, 4, 3, 2, 1, 1, 1, 0, 0].enumerated().map { entry("r\($0)", $1) })
		check(device.totalApps == 29_299 && device.shares.count == 10, "the owner's distribution: 10 repositories with apps")
		for width in [0.0, 1, 12, 30, 200.5, 244, 299, 335, 720] {
			let parts = O.segments(device.shares.map(\.fraction), width: width, spacing: 2, minimum: 3)
			let end = parts.last.map { $0.x + $0.width } ?? 0
			check(parts.count == device.shares.count && parts.allSatisfy { $0.width >= 0 && $0.x >= 0 },
				  "spectrum at \(width) pt: a segment per repository, none negative")
			check(end <= width + 1e-9, "spectrum at \(width) pt never extends past the bar")
			check(width < 1 || abs(end - width) < 1e-9, "spectrum at \(width) pt ends exactly at the bar's edge")
			check(zip(parts, parts.dropFirst()).allSatisfy { $1.x >= $0.x + $0.width - 1e-9 }, "spectrum at \(width) pt: segments never overlap")
		}
		let wide = O.segments(device.shares.map(\.fraction), width: 299, spacing: 2, minimum: 3)
		check(wide.dropFirst(2).allSatisfy { abs($0.width - 3) < 1e-9 }, "small repositories keep the minimum width")
		check(abs(wide[0].width / wide[1].width - 18_314.0 / 10_757) < 1e-9, "the space left is shared in proportion")
		check(abs(wide[1].x - (wide[0].width + 2)) < 1e-9, "each gap is exactly the spacing")
		let one = O.segments([1], width: 299, spacing: 2, minimum: 3)
		check(one == [O.Segment(x: 0, width: 299)], "one repository fills the bar")
		check(O.segments([], width: 299, spacing: 2, minimum: 3).isEmpty && O.make([entry("a", 0)]).shares.isEmpty,
			  "zero apps draw no segments")
		let even = O.segments([0.5, 0.5], width: 100, spacing: 2, minimum: 3)
		check(even == [O.Segment(x: 0, width: 49), O.Segment(x: 51, width: 49)], "equal shares split the bar around the gap")

		let tie = O.make([entry("x", 5), entry("y", 5)])
		check(tie.shares.map(\.id) == ["x", "y"], "equal repositories keep the list's order")
	}
}
