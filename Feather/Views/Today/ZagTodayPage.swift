import SwiftUI
import CoreData
import ImageIO
import AltSourceKit

/// Today: Zag Store News and discovery from the user's repositories, under
/// the same native large-title bar and controls Discover had. The tab keeps
/// the identifier "discover" so saved docks keep working; zagstore://today
/// is its link, and zagstore://discover still opens it.
struct ZagTodayPage: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let isSelected: Bool

	@ObservedObject private var viewModel = SourcesViewModel.shared
	@ObservedObject private var news = ZagNewsStore.shared
	@Environment(\.scenePhase) private var scenePhase
	@AppStorage("Feather.userTintColor") private var tintHex = "#0090FF"
	@AppStorage("ZagDiscover.savedAppIDs") private var savedAppIDs = ""
	@Namespace private var zoom
	@State private var path = NavigationPath()
	@State private var index: ZagTodayIndex?
	@State private var indexRevision = 0
	@State private var showSaved = false
	@State private var showFilters = false
	@State private var selectedRepository = "All"
	@State private var repositoryNames: [String] = []
	@State private var savedApps: [ZagTodayApp] = []
	@State private var heroes: [String: ZagTodayHero] = Self.warmHeroes
	@FetchRequest(
		entity: AltSource.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \AltSource.name, ascending: true)]
	) private var sources: FetchedResults<AltSource>

	/// Survives the page being recreated, so a revisit draws at once.
	@MainActor private static var warmIndex: ZagTodayIndex?
	@MainActor private static var warmHeroes: [String: ZagTodayHero] = [:]

	private var tint: Color { ZagWideGamutTint.color(hex: tintHex) }

	private var content: ZagTodayContent {
		ZagTodayContent(news: news.feed, newsPhase: news.phase, newsCacheLoaded: news.hasLoadedCache,
						discovery: index?.discovery ?? (sources.isEmpty ? ZagTodayDiscovery() : nil),
						hasRepositories: !sources.isEmpty)
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		NavigationStack(path: $path) {
			ZagTodayLayout(content: content, namespace: zoom, heroes: heroes,
						   appRow: { app, separator in AnyView(row(app, separator: separator)) },
						   loadDocument: { try await ZagNewsStore.shared.document(for: $0) },
						   refresh: refresh, addRepository: addRepository, isActive: isSelected)
				.navigationTitle(ZagAppLanguage.localized("Today"))
				.navigationBarTitleDisplayMode(.automatic)
				// The same transparent, progressively blurred header as Games, Apps and Sources.
				.modifier(ZagSoftTopEdge())
				.zagWallpaperSurface()
				.toolbarBackground(.hidden, for: .navigationBar)
				.toolbar { toolbar }
				.navigationDestination(for: ZagTodayRoute.self, destination: destination)
		}
		.environment(\.zagTodayTint, tint)
		.onAppear {
			if index == nil { index = Self.warmIndex }
			if isSelected { news.activate() }
			scheduleIndex()
		}
		.onChange(of: isSelected) { selected in
			if selected { news.activate(); scheduleIndex() }
		}
		.onChange(of: scenePhase) { phase in
			if phase == .active && isSelected { news.refreshIfStale() }
		}
		.onChange(of: viewModel.sources.count) { _ in scheduleIndex() }
		.onChange(of: viewModel.isRefreshing) { refreshing in if !refreshing { scheduleIndex() } }
		.onChange(of: sources.count) { _ in scheduleIndex() }
		.task(id: indexRevision) { await buildIndex() }
		.task(id: artworkKey) { await resolveArtwork() }
		.onChange(of: selectedRepository) { _ in scheduleIndex() }
		.sheet(isPresented: $showSaved) { savedSheet }
		.sheet(isPresented: $showFilters) { filtersSheet }
	}

	// MARK: Toolbar

	/// Discover's top bar, unchanged: Filters and Surprise Me, the Zag VPN
	/// status, Saved and the profile.
	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		ToolbarItemGroup(placement: .topBarLeading) {
			Button { showFilters = true } label: {
				ZagNavigationZSlidersGlyph()
			}
			.foregroundStyle(.primary)
			.accessibilityLabel(ZagAppLanguage.localized("Today Filters"))
			Button(action: surpriseMe) {
				Image(systemName: "shuffle")
			}
			.disabled(index?.isEmpty ?? true)
			.foregroundStyle(.primary)
			.accessibilityLabel(ZagAppLanguage.localized("Surprise Me"))
		}
		ToolbarItem(placement: .principal) { ZagLocalVPNToolbarStatus() }
		ToolbarItemGroup(placement: .topBarTrailing) {
			Button { showSaved = true } label: {
				Image(systemName: "bookmark")
					.font(.system(size: 19, weight: .regular))
					.frame(width: 24, height: 24)
			}
			.foregroundStyle(.primary)
			.accessibilityLabel(ZagAppLanguage.localized("Saved Apps"))
			ZagProfileToolbarButton()
				.tint(.primary)
				.padding(.trailing, -2)
		}
	}

	private var filtersSheet: some View {
		NavigationStack {
			Form {
				Picker(ZagAppLanguage.localized("Repository"), selection: $selectedRepository) {
					Text(verbatim: ZagAppLanguage.localized("All Repositories")).tag("All")
					ForEach(repositoryNames, id: \.self) { Text($0).tag($0) }
				}
				Button(ZagAppLanguage.localized("Clear Filters")) { selectedRepository = "All" }
			}
			.navigationTitle(ZagAppLanguage.localized("Today Filters"))
			.toolbar {
				ToolbarItem(placement: .confirmationAction) { Button(ZagAppLanguage.localized("Done")) { showFilters = false } }
			}
		}
		.presentationDetents([.medium])
	}

	// MARK: Rows

	/// The Apps and Games row, with its Get button, for a Today app.
	@ViewBuilder
	private func row(_ app: ZagTodayApp, separator: Bool) -> some View {
		if let entry = index?.entry(app.id) {
			ZagGameRow(entry: entry, subtitle: .updated, showsSeparator: separator) {
				path.append(ZagTodayRoute.app(app.id))
			}
			.contextMenu { saveButton(app.id) }
		} else {
			ZagAppRow(app: app)
		}
	}

	private func saveButton(_ id: String) -> some View {
		let saved = index?.saveKey(id).map { savedKeys.contains($0) } ?? false
		return Button(saved ? ZagAppLanguage.localized("Remove from Saved") : ZagAppLanguage.localized("Save"), systemImage: saved ? "bookmark.slash" : "bookmark") { toggleSaved(id) }
	}

	// MARK: Navigation

	@ViewBuilder
	private func destination(_ route: ZagTodayRoute) -> some View {
		switch route {
		case .article(let article):
			ZagNewsReader(article: article) { try await ZagNewsStore.shared.document(for: $0) }
				.environment(\.zagTodayTint, tint)
				.zagTodayZoomDestination(id: "news-\(article.id)", in: zoom)
		case .allNews:
			ZagAllNewsView(articles: content.articles, namespace: zoom)
				.environment(\.zagTodayTint, tint)
				.zagWallpaperSurface()
		case .app(let id):
			if let entry = index?.entry(id) {
				SourceAppsDetailView(source: entry.source, app: entry.app)
			} else {
				ContentUnavailableCompat(title: "App unavailable", symbol: "questionmark.app")
			}
		case .collection(let id):
			ZagTodayCollectionView(title: index?.collectionName(id) ?? "Collection", apps: index?.collectionApps[id] ?? [])
				.environment(\.zagTodayTint, tint)
				.zagWallpaperSurface()
		}
	}

	private func surpriseMe() {
		guard let app = (index?.discovery.fresh ?? []).randomElement() ?? index?.discovery.spotlight.randomElement() else { return }
		path.append(ZagTodayRoute.app(app.id))
	}

	private func addRepository() {
		NotificationCenter.default.post(name: .zagStoreRouteRequested, object: ZagStoreRoute.yourSources.url)
	}

	private func refresh() async {
		news.refresh()
		scheduleIndex()
		// Let the pull-to-refresh indicator reflect the request briefly.
		try? await Task.sleep(nanoseconds: 600_000_000)
	}

	// MARK: Index

	private func scheduleIndex() {
		guard isSelected || index == nil else { return }
		indexRevision += 1
	}

	/// Snapshots the loaded repositories on the main thread (dictionary
	/// lookups only), then sorts and groups them on a background task.
	private func buildIndex() async {
		guard isSelected || index == nil else { return }
		// Let the tab switch finish first; repository bursts coalesce here.
		do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
		let all = sources.compactMap { source -> (String, ASRepository)? in
			guard let repository = viewModel.sources[source] else { return nil }
			return (ZagTodayIndexBuilder.sourceKey(source), repository)
		}
		let names = Array(Set(all.map { $0.1.name ?? "Repository" })).sorted()
		if names != repositoryNames { repositoryNames = names }
		let filter = names.contains(selectedRepository) ? selectedRepository : "All"
		let snapshot = filter == "All" ? all : all.filter { ($0.1.name ?? "Repository") == filter }
		let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
		let signature = "\(filter)#\(day)#" + snapshot.map { "\($0.0):\($0.1.snapshot)" }.joined(separator: "|")
		if let index, index.signature == signature { return }
		let started = ZagPerformanceMonitor.now()
		let built = await Task.detached(priority: .utility) {
			ZagTodayIndexBuilder.build(snapshot, signature: signature, day: day)
		}.value
		guard !Task.isCancelled else { return }
		index = built
		Self.warmIndex = built
		ZagPerformanceMonitor.shared.record(.todayIndex, since: started,
											result: "repositories=\(snapshot.count), apps=\(built.count)")
	}

	// MARK: Featured artwork

	/// The apps whose cards can show artwork: the lead and Spotlight.
	private var artworkApps: [ZagTodayApp] { Array((index?.discovery.spotlight ?? []).prefix(7)) }
	private var artworkKey: String { isSelected ? artworkApps.map(\.id).joined(separator: "|") : "" }

	/// Repository promotional artwork first; otherwise screenshots verified
	/// by the Games resolver (its caches and request limits), decoded and
	/// downsampled off the main thread, three at a time. Apps with neither
	/// keep the softened-icon card.
	private func resolveArtwork() async {
		guard isSelected else { return }
		let apps = artworkApps.filter { heroes[$0.id] == nil }
		guard !apps.isEmpty else { return }
		do { try await Task.sleep(nanoseconds: 400_000_000) } catch { return }
		for start in stride(from: 0, to: apps.count, by: 3) {
			let batch = apps[start..<min(start + 3, apps.count)]
			let found = await withTaskGroup(of: (String, ZagTodayHero?).self) { group -> [(String, ZagTodayHero)] in
				for app in batch {
					group.addTask { (app.id, await Self.hero(for: app)) }
				}
				var found: [(String, ZagTodayHero)] = []
				for await (id, hero) in group { if let hero { found.append((id, hero)) } }
				return found
			}
			guard !Task.isCancelled else { return }
			if !found.isEmpty {
				var transaction = Transaction()
				transaction.animation = .easeOut(duration: 0.25)
				withTransaction(transaction) { for (id, hero) in found { heroes[id] = hero } }
				Self.warmHeroes = heroes
			}
		}
	}

	nonisolated private static func hero(for app: ZagTodayApp) async -> ZagTodayHero? {
		if let url = app.artworkURL { return .url(url) }
		guard !app.screenshots.isEmpty || app.bundleID != nil,
			  let verified = await ZagFeaturedArtworkResolver.shared.resolve(
				bundleID: app.bundleID, name: app.name, repositoryScreenshots: app.screenshots) else { return nil }
		let images = verified.images.compactMap { item -> UIImage? in
			guard let source = CGImageSourceCreateWithData(item.data as CFData, nil),
				  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
					kCGImageSourceCreateThumbnailFromImageAlways: true,
					kCGImageSourceCreateThumbnailWithTransform: true,
					kCGImageSourceThumbnailMaxPixelSize: 1200,
					kCGImageSourceShouldCacheImmediately: true,
				  ] as CFDictionary) else { return nil }
			return UIImage(cgImage: image)
		}
		guard let first = images.first else { return nil }
		switch verified.layout {
		case .landscape: return .landscape(first)
		case .portraits: return .portraits(images)
		case .landscapeStrips: return .strips(images)
		}
	}

	// MARK: Saved

	private var savedKeys: Set<String> { Set(savedAppIDs.split(separator: "\n").map(String.init)) }

	private var savedSheet: some View {
		NavigationStack {
			List(savedApps) { app in
				Button {
					showSaved = false
					path.append(ZagTodayRoute.app(app.id))
				} label: {
					HStack(spacing: 12) {
						ZagTodayAppIcon(url: app.iconURL, size: 44)
						VStack(alignment: .leading) {
							Text(app.name).font(.headline).foregroundStyle(.primary)
							Text(app.source).font(.caption).foregroundStyle(.secondary)
						}
					}
				}
				.contextMenu {
					Button(ZagAppLanguage.localized("Remove from Saved"), systemImage: "bookmark.slash") { toggleSaved(app.id) }
				}
			}
			.overlay {
				if savedApps.isEmpty {
					Text(verbatim: ZagAppLanguage.localized("No saved apps yet. Touch and hold an app in Today to save it."))
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.multilineTextAlignment(.center)
						.padding()
				}
			}
			.navigationTitle(ZagAppLanguage.localized("Saved Apps"))
			.toolbar {
				ToolbarItem(placement: .confirmationAction) { Button(ZagAppLanguage.localized("Done")) { showSaved = false } }
			}
		}
		.task(id: savedAppIDs) {
			guard let index else { savedApps = []; return }
			let keys = savedKeys
			savedApps = await Task.detached(priority: .userInitiated) { index.saved(keys) }.value
		}
	}

	private func toggleSaved(_ id: String) {
		guard let key = index?.saveKey(id) else { return }
		var keys = savedKeys
		if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
		savedAppIDs = keys.sorted().joined(separator: "\n")
	}
}

/// Apps matched to a collection by their names and descriptions.
struct ZagTodayCollectionView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let title: String
	let apps: [ZagTodayApp]

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		List(apps) { app in
			NavigationLink(value: ZagTodayRoute.app(app.id)) {
				ZagAppRow(app: app, detail: nil)
			}
			.listRowBackground(Color.clear)
		}
		.listStyle(.plain)
		.scrollContentBackground(.hidden)
		.navigationTitle(title)
	}
}

/// iOS 16-compatible empty state.
struct ContentUnavailableCompat: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let title: String
	let symbol: String

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		VStack(spacing: 12) {
			Image(systemName: symbol).font(.system(size: 40, weight: .light)).foregroundStyle(.secondary)
			Text(title).font(.headline)
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity)
	}
}

// MARK: - Index

/// The prepared discovery index: small presentation values for the page,
/// plus the repository entries needed to open an app. A reference, so
/// SwiftUI never compares or hashes the catalogue.
final class ZagTodayIndex: @unchecked Sendable {
	typealias Entry = SourceAppsView.SourceAppRoute

	let signature: String
	let discovery: ZagTodayDiscovery
	let collectionApps: [String: [ZagTodayApp]]
	private let entries: [String: Entry]
	private let all: [Entry]

	var count: Int { all.count }
	var isEmpty: Bool { all.isEmpty }

	init(signature: String, discovery: ZagTodayDiscovery, collectionApps: [String: [ZagTodayApp]],
		 entries: [String: Entry], all: [Entry]) {
		self.signature = signature
		self.discovery = discovery
		self.collectionApps = collectionApps
		self.entries = entries
		self.all = all
	}

	func entry(_ id: String) -> Entry? { entries[id] }

	func collectionName(_ id: String) -> String? { discovery.collections.first { $0.id == id }?.name }

	func saveKey(_ id: String) -> String? {
		entries[id].map { ($0.app.id ?? $0.id).lowercased() }
	}

	/// Saved apps, one per name, newest version. Off the main thread.
	func saved(_ keys: Set<String>) -> [ZagTodayApp] {
		var best: [String: Entry] = [:]
		for entry in all where keys.contains((entry.app.id ?? entry.id).lowercased()) {
			let key = entry.app.currentName.lowercased().filter { $0.isLetter || $0.isNumber }
			if let previous = best[key], (previous.app.currentDate?.date ?? .distantPast) >= (entry.app.currentDate?.date ?? .distantPast) { continue }
			best[key] = entry
		}
		return best.values.map { ZagTodayIndexBuilder.app($0) }
			.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
	}
}

enum ZagTodayIndexBuilder {
	typealias Entry = SourceAppsView.SourceAppRoute

	static func sourceKey(_ source: AltSource) -> String {
		source.identifier ?? source.sourceURL?.absoluteString ?? source.objectID.uriRepresentation().absoluteString
	}

	static func app(_ entry: Entry, sourceCount: Int = 1) -> ZagTodayApp {
		let summary = entry.app.subtitle ?? entry.app.currentDescription ?? entry.app.localizedDescription
		return ZagTodayApp(id: entry.id, name: entry.app.currentName, source: entry.source.name ?? "Repository",
						   summary: summary.map { String($0.prefix(140)).replacingOccurrences(of: "\n", with: " ") },
						   iconURL: entry.app.iconURL, updated: entry.app.currentDate?.date, sourceCount: sourceCount,
						   bundleID: entry.app.id, artworkURL: entry.app.currentPromotionalArtworkURL,
						   screenshots: Array(entry.app.currentScreenshotURLs.prefix(6)), version: entry.app.currentVersion)
	}

	/// FNV-1a: the same on every launch, unlike Hasher.
	static func stableHash(_ string: String) -> UInt64 {
		var hash: UInt64 = 0xcbf2_9ce4_8422_2325
		for byte in string.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
		return hash
	}

	private struct Interest {
		let id: String
		let name: String
		let symbol: String
		let terms: [String]
	}

	// Keyword collections, not repository genres; shown only when they match.
	private static let interests: [Interest] = [
		Interest(id: "games", name: "Games", symbol: "gamecontroller.fill", terms: ["game", "arcade", "emulator", "retro", "minecraft"]),
		Interest(id: "entertainment", name: "Entertainment", symbol: "play.rectangle.fill", terms: ["video", "movie", "stream", "music", "player", "youtube"]),
		Interest(id: "social", name: "Social", symbol: "bubble.left.and.bubble.right.fill", terms: ["social", "chat", "messenger", "instagram", "telegram"]),
		Interest(id: "utilities", name: "Utilities", symbol: "wrench.and.screwdriver.fill", terms: ["utility", "tools", "network", "vpn", "file manager"]),
		Interest(id: "developer", name: "Developer", symbol: "chevron.left.forwardslash.chevron.right", terms: ["developer", "terminal", "code editor", "github", "debug"]),
	]

	/// Pure and synchronous; call from a background task.
	static func build(_ repositories: [(String, ASRepository)], signature: String, day: Int = 0, now: Date = Date()) -> ZagTodayIndex {
		var all: [Entry] = []
		for (_, repository) in repositories {
			// A bounded preview per repository; Sources browses the rest.
			all.append(contentsOf: repository.apps.prefix(400).map { Entry(source: repository, app: $0) })
		}

		let dated = all.filter { $0.app.currentDate?.date != nil }
			.sorted { ($0.app.currentDate?.date ?? .distantPast) > ($1.app.currentDate?.date ?? .distantPast) }

		// Spotlight: recent apps with real descriptions and icons, one per repository first.
		var candidates: [Entry] = []
		var seen = Set<String>()
		for entry in dated {
			guard let id = entry.app.id?.lowercased(), !id.isEmpty, entry.app.iconURL != nil,
				  (entry.app.currentDescription ?? entry.app.localizedDescription ?? "").count > 40,
				  seen.insert(id).inserted else { continue }
			candidates.append(entry)
			if candidates.count >= 80 { break }
		}
		var spotlight: [Entry] = []
		var seenSources = Set<String>()
		for entry in candidates where seenSources.insert(entry.source.id ?? entry.source.name ?? "").inserted {
			spotlight.append(entry)
			if spotlight.count == 6 { break }
		}
		for entry in candidates where spotlight.count < 6 && !spotlight.contains(where: { $0.id == entry.id }) {
			spotlight.append(entry)
		}

		let spotlightIDs = Set(spotlight.compactMap { $0.app.id?.lowercased() })
		var freshSeen = Set<String>()
		let fresh = dated.filter {
			let id = ($0.app.id ?? $0.id).lowercased()
			return !spotlightIDs.contains(id) && freshSeen.insert(id).inserted
		}.prefix(12)

		// New Arrivals: the earliest listed version is from the last 30 days,
		// so the app itself is new, not just its latest update.
		let monthAgo = now.addingTimeInterval(-30 * 86_400)
		var shown = spotlightIDs.union(fresh.map { ($0.app.id ?? $0.id).lowercased() })
		var arrivals: [Entry] = []
		for entry in dated {
			guard let versions = entry.app.versions, !versions.isEmpty else { continue }
			let first = versions.compactMap { $0.date?.date }.min() ?? entry.app.currentDate?.date
			guard let first, first >= monthAgo, first <= now.addingTimeInterval(86_400),
				  shown.insert((entry.app.id ?? entry.id).lowercased()).inserted else { continue }
			arrivals.append(entry)
			if arrivals.count == 9 { break }
		}

		// Today's Picks: three well-described apps not shown above, ordered
		// by a hash of the day, so the choice is stable all day and new tomorrow.
		var pickSeen = Set<String>()
		let picks = all.filter { entry in
			let id = (entry.app.id ?? entry.id).lowercased()
			return entry.app.iconURL != nil && !shown.contains(id)
				&& (entry.app.currentDescription ?? entry.app.localizedDescription ?? "").count > 60
				&& pickSeen.insert(id).inserted
		}
		.map { ($0, stableHash("\(day):\(($0.app.id ?? $0.id).lowercased())")) }
		.sorted { $0.1 < $1.1 }
		.prefix(3)
		.map(\.0)

		var grouped: [String: [Entry]] = [:]
		for entry in all {
			guard let id = entry.app.id?.lowercased(), !id.isEmpty else { continue }
			grouped[id, default: []].append(entry)
		}
		let across = grouped.values.compactMap { group -> (Entry, Int)? in
			let count = Set(group.map { $0.source.id ?? $0.source.name ?? "" }).count
			guard count > 1, let newest = group.max(by: { ($0.app.currentDate?.date ?? .distantPast) < ($1.app.currentDate?.date ?? .distantPast) })
			else { return nil }
			return (newest, count)
		}
		.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.app.currentName.localizedStandardCompare($1.0.app.currentName) == .orderedAscending }
		.prefix(14)

		var collectionApps: [String: [ZagTodayApp]] = [:]
		var collections: [ZagTodayCollection] = []
		for interest in interests {
			var matchSeen = Set<String>()
			let matches = dated.filter { entry in
				let name = entry.app.currentName.lowercased()
				let text = (entry.app.currentDescription ?? entry.app.localizedDescription ?? "").lowercased()
				return interest.terms.contains { name.contains($0) || text.contains($0) }
					&& matchSeen.insert((entry.app.id ?? entry.id).lowercased()).inserted
			}
			guard !matches.isEmpty else { continue }
			let apps = matches.prefix(150).map { app($0) }
			collectionApps[interest.id] = apps
			collections.append(ZagTodayCollection(id: interest.id, name: interest.name, symbol: interest.symbol,
												  count: matches.count, icons: apps.compactMap(\.iconURL).prefix(3).map { $0 }))
		}
		collections.sort { $0.count > $1.count }

		// Every card, saved app and Surprise Me resolves by id.
		var lookup: [String: Entry] = [:]
		lookup.reserveCapacity(all.count)
		for entry in all where lookup[entry.id] == nil { lookup[entry.id] = entry }

		let discovery = ZagTodayDiscovery(
			spotlight: spotlight.map { app($0) },
			fresh: fresh.map { app($0) },
			arrivals: arrivals.map { app($0) },
			picks: picks.map { app($0) },
			across: across.map { app($0.0, sourceCount: $0.1) },
			collections: collections)
		return ZagTodayIndex(signature: signature, discovery: discovery, collectionApps: collectionApps,
							 entries: lookup, all: all)
	}
}
