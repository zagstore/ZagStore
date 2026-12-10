import Foundation

/// Zag Store News, as the app accepts it from /wp-json/zag/v1/news.
/// WordPress supplies content and a few presentation values; every value is
/// validated here, and anything unknown falls back to a safe default.
enum ZagNews {
	static let feedURL = URL(string: "https://zagstore.app/wp-json/zag/v1/news?per_page=20")!
	static func articleURL(_ id: Int) -> URL {
		URL(string: "https://zagstore.app/wp-json/zag/v1/news/\(id)")!
	}

	enum Category: String, Codable, Sendable, CaseIterable {
		case announcement, release, feature, development, guide, maintenance, community

		var title: String {
			switch self {
			case .announcement: "Announcement"
			case .release: "Release"
			case .feature: "Feature"
			case .development: "Development"
			case .guide: "Guide"
			case .maintenance: "Maintenance"
			case .community: "Community"
			}
		}
	}

	/// The card compositions WordPress may ask for. The app owns their layout.
	/// `html` shows the article's own (sanitised) HTML as a block on Today.
	enum Style: String, Codable, Sendable {
		case cover, split, type, html
	}

	struct Cover: Codable, Hashable, Sendable {
		let url: URL
		let card: URL
		let width: Int
		let height: Int
		let alt: String
	}

	struct CallToAction: Codable, Hashable, Sendable {
		let label: String
		let url: URL
	}

	/// A feed entry. Equality is identity and revision, so SwiftUI never
	/// compares article text. `revision` is the server's content revision
	/// (sanitised HTML and renderer, News 1.3.1 and later): it changes when
	/// the article's output changes even though `modified` does not, as after
	/// a plugin upgrade. Optional, so older feeds and caches still decode.
	struct Article: Codable, Identifiable, Sendable, Hashable {
		let id: Int
		let title: String
		let subtitle: String?
		let excerpt: String?
		let category: Category
		let style: Style
		let pinned: Bool
		let lead: Bool
		let published: Date
		let modified: Date
		let readingMinutes: Int
		let cover: Cover?
		let cta: CallToAction?
		var revision: String? = nil

		/// Cover and Split need artwork; without it the card is typographic.
		var effectiveStyle: Style { style == .html || cover != nil ? style : .type }

		static func == (lhs: Self, rhs: Self) -> Bool {
			lhs.id == rhs.id && lhs.modified == rhs.modified && lhs.revision == rhs.revision
		}
		func hash(into hasher: inout Hasher) {
			hasher.combine(id)
			hasher.combine(modified)
			hasher.combine(revision)
		}
	}

	/// A sponsored card on Today, managed in WordPress (News › Ad Placements).
	struct Promotion: Codable, Identifiable, Hashable, Sendable {
		let id: Int
		let title: String
		let subtitle: String?
		let action: String
		let url: URL
		let icon: URL?
	}

	/// The ad row under the news block: published placements, and whether
	/// empty slots show house cards inviting advertisers.
	struct Promotions: Codable, Hashable, Sendable {
		var enabled = false
		var items: [Promotion] = []
		/// Where "Advertise here" leads, when the site gives one.
		var advertiseURL: URL?
	}

	struct Feed: Codable, Sendable {
		let enabled: Bool
		let articles: [Article]
		let total: Int
		let fetchedAt: Date
		let etag: String?
		/// Optional so feeds cached by earlier builds still decode.
		var promotions: Promotions? = nil

		/// HTML announcements appear as blocks of their own, never as cards.
		private var cards: [Article] { articles.filter { $0.style != .html } }
		var blocks: [Article] { Array(articles.filter { $0.style == .html }.prefix(3)) }

		/// The lead story: the first card marked Lead, else the first card in feed order.
		var lead: Article? { cards.first(where: \.lead) ?? cards.first }
		var rest: [Article] {
			guard let lead else { return cards }
			return cards.filter { $0.id != lead.id }
		}
	}

	struct Document: Codable, Sendable {
		var article: Article
		let html: String
		let etag: String?
		/// The `ZagNewsHTML.renderer` that sanitised `html`; nil for documents
		/// saved by builds before it existed.
		var renderer: Int? = nil

		/// Whether this is the current rendering of `article`: same revision,
		/// sanitised by this build's renderer.
		func isCurrent(for article: Article) -> Bool {
			self.article == article && renderer == ZagNewsHTML.renderer
		}
	}
}

// MARK: - Validation

extension ZagNews {
	enum Invalid: Error { case payload }

	private struct RawFeed: Decodable {
		let version: Int?
		let enabled: Bool?
		let total: Int?
		let articles: [RawArticle]?
		let promotions: RawPromotions?
	}

	private struct RawPromotions: Decodable {
		let enabled: Bool?
		let advertiseUrl: String?
		let items: [RawPromotion]?
	}

	private struct RawPromotion: Decodable {
		let id: Int?
		let title: String?
		let subtitle: String?
		let action: String?
		let url: String?
		let icon: String?
	}

	struct RawArticle: Decodable {
		let id: Int?
		let title: String?
		let subtitle: String?
		let excerpt: String?
		let category: String?
		let style: String?
		let pinned: Bool?
		let lead: Bool?
		let published: String?
		let modified: String?
		let readingMinutes: Int?
		let cover: RawCover?
		let cta: RawCTA?
		let html: String?
		let revision: String?
	}

	struct RawCover: Decodable {
		let url: String?
		let card: String?
		let width: Int?
		let height: Int?
		let alt: String?
	}

	struct RawCTA: Decodable {
		let label: String?
		let url: String?
	}

	/// An absolute HTTPS URL with a host and no credentials, else nil.
	static func httpsURL(_ string: String?) -> URL? {
		guard let string, string.count <= 2048,
			  let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
			  url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
			  url.user == nil, url.password == nil else { return nil }
		return url
	}

	static func text(_ value: String?, limit: Int) -> String? {
		guard let value else { return nil }
		let cleaned = value.components(separatedBy: .controlCharacters).joined()
			.trimmingCharacters(in: .whitespacesAndNewlines)
		return cleaned.isEmpty ? nil : String(cleaned.prefix(limit))
	}

	private static func date(_ value: String?) -> Date? {
		guard let value else { return nil }
		let formatter = ISO8601DateFormatter()
		formatter.formatOptions = [.withInternetDateTime]
		return formatter.date(from: value)
	}

	static func article(_ raw: RawArticle) -> Article? {
		guard let id = raw.id, id > 0, let title = text(raw.title, limit: 200),
			  let published = date(raw.published) else { return nil }
		let cover = raw.cover.flatMap { cover -> Cover? in
			guard let url = httpsURL(cover.url) else { return nil }
			return Cover(url: url, card: httpsURL(cover.card) ?? url,
						 width: max(0, min(cover.width ?? 0, 10_000)), height: max(0, min(cover.height ?? 0, 10_000)),
						 alt: text(cover.alt, limit: 200) ?? "")
		}
		let cta = raw.cta.flatMap { cta -> CallToAction? in
			guard let label = text(cta.label, limit: 40), let url = httpsURL(cta.url) else { return nil }
			return CallToAction(label: label, url: url)
		}
		return Article(
			id: id, title: title,
			subtitle: text(raw.subtitle, limit: 160), excerpt: text(raw.excerpt, limit: 400),
			category: raw.category.flatMap(Category.init(rawValue:)) ?? .announcement,
			style: raw.style.flatMap(Style.init(rawValue:)) ?? .cover,
			pinned: raw.pinned ?? false, lead: raw.lead ?? false,
			published: published, modified: date(raw.modified) ?? published,
			readingMinutes: max(1, min(raw.readingMinutes ?? 1, 120)),
			cover: cover, cta: cta,
			revision: raw.revision.flatMap { $0.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil ? $0 : nil })
	}

	/// Decodes and validates a feed; drops invalid or duplicate articles. Off the main thread.
	static func decodeFeed(_ data: Data, etag: String?, now: Date = Date()) throws -> Feed {
		guard data.count <= 2_000_000 else { throw Invalid.payload }
		let raw = try JSONDecoder().decode(RawFeed.self, from: data)
		guard raw.version == 1 else { throw Invalid.payload }
		var seen = Set<Int>()
		let articles = (raw.articles ?? []).prefix(60).compactMap(article)
			.filter { seen.insert($0.id).inserted }
		let enabled = raw.enabled ?? false
		var promotionSeen = Set<Int>()
		let promotions = raw.promotions.map { raw in
			Promotions(
				enabled: raw.enabled ?? false,
				items: (raw.items ?? []).prefix(4).compactMap { item -> Promotion? in
					guard let id = item.id, id > 0, promotionSeen.insert(id).inserted,
						  let title = text(item.title, limit: 60), let url = httpsURL(item.url) else { return nil }
					return Promotion(id: id, title: title, subtitle: text(item.subtitle, limit: 90),
									 action: text(item.action, limit: 20) ?? "Learn More", url: url, icon: httpsURL(item.icon))
				},
				advertiseURL: httpsURL(raw.advertiseUrl))
		}
		return Feed(enabled: enabled, articles: enabled ? Array(articles) : [],
					total: max(raw.total ?? articles.count, articles.count), fetchedAt: now, etag: etag,
					promotions: promotions)
	}

	static func decodeDocument(_ data: Data, etag: String?) throws -> Document {
		guard data.count <= 2_000_000 else { throw Invalid.payload }
		let raw = try JSONDecoder().decode(RawArticle.self, from: data)
		guard let article = article(raw), let html = raw.html, html.utf8.count <= 1_000_000 else { throw Invalid.payload }
		return Document(article: article, html: ZagNewsHTML.defended(html), etag: etag, renderer: ZagNewsHTML.renderer)
	}
}
