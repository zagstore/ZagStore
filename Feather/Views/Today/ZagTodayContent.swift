import Foundation
import UIKit

// Lightweight presentation values for Today. Built off the main thread from
// the repositories Sources already loaded; never the catalogues themselves,
// so SwiftUI compares small values only.

struct ZagTodayApp: Identifiable, Hashable, Sendable {
	let id: String
	let name: String
	let source: String
	let summary: String?
	let iconURL: URL?
	let updated: Date?
	var sourceCount: Int = 1
	/// For featured artwork: the repository's promotional image, else
	/// screenshots checked by the Games artwork resolver.
	var bundleID: String? = nil
	var artworkURL: URL? = nil
	var screenshots: [URL] = []
	var version: String? = nil
}

/// Featured artwork for an app card, prepared off the main thread.
enum ZagTodayHero {
	/// The repository's own promotional artwork, loaded by Nuke.
	case url(URL)
	/// Verified screenshots, already decoded and downsampled.
	case landscape(UIImage)
	case portraits([UIImage])
	case strips([UIImage])
}

struct ZagTodayCollection: Identifiable, Hashable, Sendable {
	let id: String
	let name: String
	let symbol: String
	let count: Int
	let icons: [URL]
}

struct ZagTodayDiscovery: Sendable, Equatable {
	var spotlight: [ZagTodayApp] = []
	var fresh: [ZagTodayApp] = []
	/// First published recently (their oldest version is recent).
	var arrivals: [ZagTodayApp] = []
	/// A daily selection: stable for the day, different tomorrow.
	var picks: [ZagTodayApp] = []
	var across: [ZagTodayApp] = []
	var collections: [ZagTodayCollection] = []

	var isEmpty: Bool { spotlight.isEmpty && fresh.isEmpty && arrivals.isEmpty && picks.isEmpty }
}

/// Everything the page shows, in one value.
struct ZagTodayContent {
	var date = Date()
	/// nil until the saved feed has been read.
	var news: ZagNews.Feed?
	var newsPhase: ZagNewsStore.Phase = .idle
	var newsCacheLoaded = false
	/// nil while the first index is prepared.
	var discovery: ZagTodayDiscovery?
	var hasRepositories = false

	var articles: [ZagNews.Article] { (news?.enabled ?? false) ? news?.articles ?? [] : [] }
	var leadArticle: ZagNews.Article? { (news?.enabled ?? false) ? news?.lead : nil }
	var otherArticles: [ZagNews.Article] { (news?.enabled ?? false) ? news?.rest ?? [] : [] }
	var htmlBlocks: [ZagNews.Article] { (news?.enabled ?? false) ? news?.blocks ?? [] : [] }
	/// The ad row: shown once the feed is known and WordPress has it on.
	/// Published placements first; house cards fill the remaining slots.
	var promotions: ZagNews.Promotions? {
		guard let promotions = news?.promotions, promotions.enabled else { return nil }
		return promotions
	}
	/// The first launch, before either the saved feed or a first response.
	var newsPending: Bool { !newsCacheLoaded || (news == nil && newsPhase == .loading) }
}

enum ZagTodayRoute: Hashable {
	case article(ZagNews.Article)
	case allNews
	case app(String)
	case collection(String)
}
