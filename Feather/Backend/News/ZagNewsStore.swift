import Foundation
import UIKit

/// The Today page's news. The last good feed is read from disk off the main
/// thread and shown at once; refreshes are conditional (ETag), coalesced,
/// at most every few minutes, and never block the page or launch. A failed
/// refresh keeps what is shown. Articles load only when opened.
@MainActor
final class ZagNewsStore: ObservableObject {
	static let shared = ZagNewsStore()

	enum Phase: Equatable {
		case idle, loading, offline, failed
	}

	/// nil until the disk cache has been read (or found empty).
	@Published private(set) var feed: ZagNews.Feed?
	@Published private(set) var phase: Phase = .idle
	@Published private(set) var hasLoadedCache = false

	private var refreshTask: Task<Void, Never>?
	/// Keyed by article and revision, so a request for a newer revision never
	/// joins (or is answered by) one still loading an older revision.
	private var documentTasks: [ZagNews.Article: Task<ZagNews.Document, Error>] = [:]
	/// Whether this launch has asked the server yet. The first activation
	/// always revalidates (a conditional request, usually a 304), so a cold
	/// start never shows a feed that is only recent by the 10-minute rule.
	private var revalidatedThisLaunch = false
	private let documents = NSCache<NSNumber, DocumentBox>()
	private var observer: NSObjectProtocol?
	private static let minimumInterval: TimeInterval = 10 * 60

	private final class DocumentBox {
		let document: ZagNews.Document
		init(_ document: ZagNews.Document) { self.document = document }
	}

	private static let session: URLSession = {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.urlCache = nil
		configuration.httpCookieStorage = nil
		configuration.httpShouldSetCookies = false
		configuration.timeoutIntervalForRequest = 20
		configuration.timeoutIntervalForResource = 40
		configuration.waitsForConnectivity = false
		configuration.httpAdditionalHeaders = ["Accept": "application/json"]
		return URLSession(configuration: configuration)
	}()

	nonisolated private static var directory: URL {
		URL.cachesDirectory.appendingPathComponent("ZagNews", isDirectory: true)
	}
	nonisolated private static var feedFile: URL { directory.appendingPathComponent("feed.json") }
	nonisolated private static func documentFile(_ id: Int) -> URL { directory.appendingPathComponent("article-\(id).json") }

	private init() {
		documents.countLimit = 8
	}

	/// Shows the cached feed, then refreshes if it is old. Called when Today
	/// appears and when the app returns to the foreground; cheap otherwise.
	func activate() {
		if observer == nil {
			observer = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
															  object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated { self?.refreshIfStale() }
			}
		}
		guard !hasLoadedCache else { return refreshIfStale() }
		Task {
			let cached = await Task.detached(priority: .userInitiated) { () -> ZagNews.Feed? in
				guard let data = try? Data(contentsOf: Self.feedFile) else { return nil }
				return try? JSONDecoder().decode(ZagNews.Feed.self, from: data)
			}.value
			if feed == nil { feed = cached }
			hasLoadedCache = true
			refreshIfStale()
		}
	}

	func refreshIfStale() {
		guard hasLoadedCache else { return }
		if revalidatedThisLaunch, let feed, Date().timeIntervalSince(feed.fetchedAt) < Self.minimumInterval { return }
		refresh()
	}

	/// Pull to refresh, or a stale feed. Concurrent calls share one request.
	func refresh() {
		guard refreshTask == nil else { return }
		revalidatedThisLaunch = true
		phase = .loading
		let previous = feed
		refreshTask = Task {
			defer { refreshTask = nil }
			var request = URLRequest(url: ZagNews.feedURL)
			if let etag = previous?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
			do {
				let (data, response) = try await Self.session.data(for: request)
				guard let http = response as? HTTPURLResponse else { throw ZagNews.Invalid.payload }
				let next: ZagNews.Feed
				if http.statusCode == 304, let previous {
					next = ZagNews.Feed(enabled: previous.enabled, articles: previous.articles, total: previous.total,
										fetchedAt: Date(), etag: previous.etag, promotions: previous.promotions)
				} else if http.statusCode == 200, !data.isEmpty {
					let etag = http.value(forHTTPHeaderField: "ETag")
					next = try await Task.detached(priority: .utility) { try ZagNews.decodeFeed(data, etag: etag) }.value
				} else {
					throw ZagNews.Invalid.payload
				}
				feed = next
				phase = .idle
				Task.detached(priority: .background) { Self.persist(next) }
			} catch {
				phase = (error as? URLError).map { [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
													.cannotConnectToHost, .dataNotAllowed].contains($0.code) } == true ? .offline : .failed
			}
		}
	}

	nonisolated private static func persist(_ feed: ZagNews.Feed) {
		try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		if let data = try? JSONEncoder().encode(feed) { try? data.write(to: feedFile, options: .atomic) }
		// Remove saved articles that are no longer published.
		let keep = Set(feed.articles.map { "article-\($0.id).json" })
		for file in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
		where file.hasPrefix("article-") && !keep.contains(file) {
			try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
		}
	}

	/// The article's sanitised HTML: memory, then disk (if still current),
	/// then the network. Concurrent requests for one article share a task.
	func document(for article: ZagNews.Article) async throws -> ZagNews.Document {
		if let box = documents.object(forKey: article.id as NSNumber), box.document.isCurrent(for: article) {
			return box.document
		}
		if let running = documentTasks[article] { return try await running.value }
		let task = Task<ZagNews.Document, Error> {
			let saved = await Task.detached(priority: .userInitiated) { () -> ZagNews.Document? in
				guard let data = try? Data(contentsOf: Self.documentFile(article.id)) else { return nil }
				return try? JSONDecoder().decode(ZagNews.Document.self, from: data)
			}.value
			// A saved copy counts only for this revision, sanitised by this
			// build: after an app update or a server change it is fetched again.
			if let saved, saved.isCurrent(for: article) { return saved }
			var request = URLRequest(url: ZagNews.articleURL(article.id))
			// Revalidate only a copy this build sanitised; an older one is
			// replaced outright, never confirmed by a 304.
			let reusable = saved?.renderer == ZagNewsHTML.renderer ? saved : nil
			if let etag = reusable?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
			do {
				let (data, response) = try await Self.session.data(for: request)
				let status = (response as? HTTPURLResponse)?.statusCode ?? 0
				// 304: the body is unchanged, so the saved copy is kept and
				// stamped with this revision, so it counts as current next time.
				if status == 304, var kept = reusable {
					kept.article = article
					let stamped = kept
					Task.detached(priority: .utility) {
						if let encoded = try? JSONEncoder().encode(stamped) {
							try? encoded.write(to: Self.documentFile(article.id), options: .atomic)
						}
					}
					return kept
				}
				guard status == 200, !data.isEmpty else { throw ZagNews.Invalid.payload }
				let etag = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag")
				let document = try await Task.detached(priority: .userInitiated) { () -> ZagNews.Document in
					let document = try ZagNews.decodeDocument(data, etag: etag)
					try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
					if let encoded = try? JSONEncoder().encode(document) {
						try? encoded.write(to: Self.documentFile(article.id), options: .atomic)
					}
					return document
				}.value
				return document
			} catch {
				// Offline: an older saved copy beats nothing.
				if let saved { return saved }
				throw error
			}
		}
		documentTasks[article] = task
		defer { documentTasks[article] = nil }
		let document = try await task.value
		documents.setObject(DocumentBox(document), forKey: article.id as NSNumber)
		return document
	}

	#if DEBUG
	/// Screenshots and previews only.
	func useFixture(_ feed: ZagNews.Feed?, phase: Phase = .idle) {
		self.feed = feed
		self.phase = phase
		hasLoadedCache = true
	}
	#endif
}
