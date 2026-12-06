import Foundation
import OSLog

/// Zag Featured repositories for Add Source. The list shows at once from the
/// last refreshed details (or the bundled ones on a first launch) and is
/// refreshed in the background at most once a day. Only each repository's
/// name, identifier and icon are kept; adding one needs no manifest download.
@MainActor
final class ZagFeaturedSourcesStore: ObservableObject {
	struct Item: Codable, Hashable, Identifiable {
		let url: URL
		var identifier: String?
		var name: String?
		var iconURL: URL?
		/// The repository's own subtitle or description.
		var subtitle: String?
		/// The identifier Storage records for an added source.
		var id: String { identifier ?? url.absoluteString }
		var title: String { name ?? url.host ?? url.absoluteString }

		/// This item, with any detail it lacks taken from `other`.
		func filled(from other: Item?) -> Item {
			guard let other else { return self }
			return Item(url: url, identifier: identifier ?? other.identifier, name: name ?? other.name,
						iconURL: iconURL ?? other.iconURL, subtitle: subtitle ?? other.subtitle)
		}
	}

	enum Phase: Equatable {
		case idle, refreshing, offline, failed
	}

	static let shared = ZagFeaturedSourcesStore()
	static let refreshInterval: TimeInterval = 24 * 60 * 60

	@Published private(set) var items: [Item]
	@Published private(set) var phase: Phase = .idle
	private var lastRefresh: Date?
	private var refresh: Task<Void, Never>?

	private struct Snapshot: Codable {
		let refreshedAt: Date
		let items: [Item]
	}

	nonisolated private static var cacheURL: URL {
		URL.applicationSupportDirectory.appendingPathComponent("ZagStore/FeaturedSources.json")
	}

	private init() {
		let cached = (try? Data(contentsOf: Self.cacheURL)).flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
		let bundled = Bundle.main.url(forResource: "ZagFeaturedSources", withExtension: "json")
			.flatMap { try? Data(contentsOf: $0) }
			.flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
		var details: [URL: Item] = [:]
		for item in bundled { details[item.url] = item }
		for item in cached?.items ?? [] { details[item.url] = item.filled(from: details[item.url]) }
		items = SourcesAddView.zagFeaturedSourceURLs.map { details[$0] ?? Item(url: $0) }
		lastRefresh = cached?.refreshedAt
	}

	/// Cheap to call on every presentation: it never blocks and at most one
	/// refresh runs at a time.
	func refreshIfStale(force: Bool = false) {
		guard refresh == nil else { return }
		if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < Self.refreshInterval { return }
		phase = .refreshing
		refresh = Task { [weak self] in
			await self?.performRefresh(retries: 1)
			self?.refresh = nil
		}
	}

	private func performRefresh(retries: Int) async {
		// Only each manifest's first bytes are read. Once every repository's
		// details are known, refreshes still wait for Wi-Fi.
		let complete = items.allSatisfy { $0.name != nil }
		let configuration = URLSessionConfiguration.ephemeral
		configuration.timeoutIntervalForRequest = 15
		configuration.timeoutIntervalForResource = 45
		configuration.allowsExpensiveNetworkAccess = !complete
		configuration.allowsConstrainedNetworkAccess = !complete
		let session = URLSession(configuration: configuration)
		defer { session.invalidateAndCancel() }

		let started = ContinuousClock.now
		var succeeded = 0
		var offline = 0
		await withTaskGroup(of: (URL, Result<Item, Error>).self) { group in
			for url in items.map(\.url) {
				group.addTask { (url, await Self.fetch(url, session: session)) }
			}
			for await (url, result) in group {
				switch result {
				case .success(let item):
					succeeded += 1
					if let index = items.firstIndex(where: { $0.url == url }) {
						let merged = item.filled(from: items[index])
						if items[index] != merged { items[index] = merged }
					}
				case .failure(let error):
					if let error = error as? URLError,
					   [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .timedOut].contains(error.code) {
						offline += 1
					}
				}
			}
		}
		Logger.misc.info("Featured sources refreshed \(succeeded)/\(self.items.count) in \(ContinuousClock.now - started)")
		if succeeded > 0 {
			lastRefresh = Date()
			persist()
			phase = .idle
		} else if retries > 0 && !Task.isCancelled {
			try? await Task.sleep(for: .seconds(4))
			await performRefresh(retries: retries - 1)
		} else {
			phase = offline > 0 ? .offline : .failed
		}
	}

	/// Reads only the start of the manifest (at most `ZagManifestHeader.byteLimit`)
	/// and stops: the details precede the catalogue, which is never downloaded.
	nonisolated private static func fetch(_ url: URL, session: URLSession) async -> Result<Item, Error> {
		do {
			var request = URLRequest(url: url)
			request.cachePolicy = .reloadIgnoringLocalCacheData
			let (stream, response) = try await session.bytes(for: request)
			guard (response as? HTTPURLResponse).map({ 200..<300 ~= $0.statusCode }) ?? false else {
				throw URLError(.badServerResponse)
			}
			var bytes: [UInt8] = []
			bytes.reserveCapacity(64 * 1024)
			for try await byte in stream {
				bytes.append(byte)
				if bytes.count >= ZagManifestHeader.byteLimit { break }
			}
			let fields = ZagManifestHeader.fields(in: bytes, keys: ["name", "identifier", "iconURL", "subtitle", "description",
																	ZagManifestHeader.firstAppIconKey])
			// The repository's icon, else its first app's (as the full repository
			// view shows it); relative paths resolve against the manifest.
			let icon = (fields["iconURL"] ?? fields[ZagManifestHeader.firstAppIconKey])
				.flatMap { URL(string: $0.trimmingCharacters(in: .whitespaces), relativeTo: url)?.absoluteURL }
				.flatMap { ["https", "http"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
			guard let name = fields["name"], !name.isEmpty else { throw URLError(.cannotParseResponse) }
			let subtitle = (fields["subtitle"] ?? fields["description"])?
				.split(whereSeparator: \.isWhitespace).joined(separator: " ")
			return .success(Item(url: url, identifier: fields["identifier"], name: name,
				iconURL: icon,
				subtitle: subtitle?.isEmpty == false ? String(subtitle!.prefix(300)) : nil))
		} catch {
			return .failure(error)
		}
	}

	private func persist() {
		let snapshot = Snapshot(refreshedAt: lastRefresh ?? Date(), items: items)
		Task.detached(priority: .utility) {
			let url = Self.cacheURL
			try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
			try? JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
		}
	}
}
