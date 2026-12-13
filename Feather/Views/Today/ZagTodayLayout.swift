import SwiftUI

/// The Today page under its native large-title bar: the news block first,
/// the ad row under it, a lead story, Latest News, then discovery from the
/// user's repositories. Sections without content are left out entirely, so
/// the page closes up rather than showing gaps. Cards navigate with
/// ZagTodayRoute values; the hosting stack supplies the destinations.
struct ZagTodayLayout: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let content: ZagTodayContent
	let namespace: Namespace.ID
	/// Featured artwork already prepared for Spotlight apps, by app id.
	var heroes: [String: ZagTodayHero] = [:]
	/// A list row with the Apps and Games Get button (supplied by the page,
	/// which can resolve repository entries). The flag shows a separator.
	var appRow: (ZagTodayApp, Bool) -> AnyView = { app, _ in AnyView(ZagAppRow(app: app)) }
	/// Loads an article body; HTML announcements use it when they come into view.
	var loadDocument: (ZagNews.Article) async throws -> ZagNews.Document = { _ in throw CancellationError() }
	var refresh: () async -> Void = {}
	var addRepository: () -> Void = {}
	/// False while another page is shown: announcements pause their motion.
	var isActive = true
	@Environment(\.zagTodayTint) private var tint
	@Environment(\.openURL) private var openURL

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		GeometryReader { proxy in
			let metrics = ZagTodayMetrics(width: proxy.size.width)
			ScrollView {
				VStack(alignment: .leading, spacing: 0) {
					// Never lazy: a lazy stack discards rows scrolled well out of
					// view, which destroyed the announcement's web view and
					// state; on the way back it was rebuilt at skeleton height,
					// reloaded and re-measured (the page jumped by the
					// difference and the animation restarted). These stay alive
					// for as long as the page does.
					VStack(alignment: .leading, spacing: metrics.groupSpacing) {
						offlineNote(metrics)
						// News first (the announcement, then a lead story), then ads.
						htmlBlocks(metrics)
						lead(metrics)
						ads(metrics)
					}
					LazyVStack(alignment: .leading, spacing: metrics.sectionSpacing) {
						sections(metrics)
					}
					// Without news or ads above, the sections start at the top.
					.padding(.top, hasTopGroup ? metrics.sectionSpacing : 0)
				}
				.padding(.top, 6)
			}
			.zagDockClearance()
			.refreshable { await refresh() }
		}
	}

	/// News announcement, ads, Spotlight, Latest Updates, New Arrivals,
	/// Today's Picks, Collections. Latest News (story cards) and In Several
	/// Repositories follow when they have content.
	@ViewBuilder
	private func sections(_ metrics: ZagTodayMetrics) -> some View {
		spotlight(metrics)
		latestUpdates(metrics)
		arrivals(metrics)
		picks(metrics)
		collections(metrics)
		latestNews(metrics)
		across(metrics)
	}

	/// Whether anything shows above the sections (the top group).
	private var hasTopGroup: Bool {
		!content.htmlBlocks.isEmpty || content.promotions != nil || content.leadArticle != nil
			|| content.discovery == nil || !content.hasRepositories
			|| (content.newsPhase == .offline && content.news != nil && !content.articles.isEmpty)
	}

	@ViewBuilder
	private func offlineNote(_ m: ZagTodayMetrics) -> some View {
		if content.newsPhase == .offline, let fetched = content.news?.fetchedAt, !content.articles.isEmpty {
			Label(ZagAppLanguage.template("Offline · stories saved {0}", arguments: [String(describing: ZagTodayDate.relative(fetched).lowercased())]), systemImage: "wifi.slash")
				.font(.footnote)
				.foregroundStyle(.secondary)
				.padding(.horizontal, m.margin)
		}
	}

	// MARK: News block and ads

	/// HTML announcements lead the page: nothing else comes before them.
	@ViewBuilder
	private func htmlBlocks(_ m: ZagTodayMetrics) -> some View {
		let blocks = content.htmlBlocks
		if !blocks.isEmpty {
			VStack(alignment: .leading, spacing: 16) {
				ForEach(blocks) { article in
					ZagNewsHTMLBlock(article: article, width: m.blockWidth, isActive: isActive, load: loadDocument)
				}
			}
			.padding(.horizontal, m.margin)
		}
	}

	/// The ad row: WordPress placements, then house cards up to two slots.
	@ViewBuilder
	private func ads(_ m: ZagTodayMetrics) -> some View {
		if let promotions = content.promotions {
			let cards = Self.adCards(promotions)
			ZagTodayPager(items: cards, metrics: m, cardWidth: m.pagerCardWidth, showsIndicator: false) { card in
				let view = ZagTodayAdCard(kind: card.kind, size: CGSize(width: m.pagerCardWidth, height: m.adHeight))
				if let url = card.url {
					Button { openURL(url) } label: { view }
						.buttonStyle(ZagTodayPressStyle())
						.accessibilityHint(ZagAppLanguage.localized("Opens in Safari"))
				} else {
					view
				}
			}
		}
	}

	struct AdCard: Identifiable, Hashable {
		let id: String
		let kind: ZagTodayAdCard.Kind
		let url: URL?
	}

	static func adCards(_ promotions: ZagNews.Promotions) -> [AdCard] {
		var cards = promotions.items.map { AdCard(id: "ad-\($0.id)", kind: .placement($0), url: $0.url) }
		let house: [(String, String, String)] = [
			("Your ad here", "Reach people discovering apps on Today.", "sparkles"),
			("Advertise here", "Premium placements beside Zag Store News.", "megaphone.fill"),
		]
		for (index, item) in house.enumerated() where cards.count < 2 {
			cards.append(AdCard(id: "house-\(index)",
								kind: .house(title: item.0, subtitle: item.1, symbol: item.2, link: promotions.advertiseURL),
								url: promotions.advertiseURL))
		}
		return cards
	}

	// MARK: Lead

	@ViewBuilder
	private func lead(_ m: ZagTodayMetrics) -> some View {
		Group {
			if let article = content.leadArticle {
				NavigationLink(value: ZagTodayRoute.article(article)) {
					ZagLeadStoryCard(article: article, size: m.leadSize, regular: m.isRegular)
				}
				.buttonStyle(ZagTodayPressStyle())
				.zagTodayZoomSource(id: "news-\(article.id)", in: namespace)
			} else if content.discovery == nil {
				ZagTodaySkeleton(size: m.leadSize)
			} else if !content.hasRepositories {
				ZagTodayWelcomeCover(size: m.leadSize, addRepository: addRepository)
			}
		}
		.padding(.horizontal, m.margin)
	}

	// MARK: News

	@ViewBuilder
	private func latestNews(_ m: ZagTodayMetrics) -> some View {
		let stories = Array(content.otherArticles.prefix(6))
		if !stories.isEmpty {
			VStack(alignment: .leading, spacing: ZagSectionHeading.cardSpacing) {
				header("Latest News", subtitle: "From the Zag Store team",
					   seeAll: content.articles.count > stories.count + 1 ? .allNews : nil, m)
				if stories.count == 1, let story = stories.first {
					storyLink(story, size: CGSize(width: m.content, height: m.newsCardHeight - (m.isRegular ? 0 : 20)))
						.padding(.horizontal, m.margin)
				} else {
					ZagTodayPager(items: stories, metrics: m, cardWidth: m.pagerCardWidth, showsIndicator: !m.isRegular) { story in
						storyLink(story, size: CGSize(width: m.pagerCardWidth, height: m.newsCardHeight))
					}
				}
			}
		}
	}

	private func storyLink(_ story: ZagNews.Article, size: CGSize) -> some View {
		NavigationLink(value: ZagTodayRoute.article(story)) {
			ZagNewsCard(article: story, size: size)
		}
		.buttonStyle(ZagTodayPressStyle())
		.zagTodayZoomSource(id: "news-\(story.id)", in: namespace)
	}

	// MARK: Discovery

	/// Spotlight comes straight after the ads; there is no separate hero.
	private var spotlightApps: [ZagTodayApp] { content.discovery?.spotlight ?? [] }

	@ViewBuilder
	private func spotlight(_ m: ZagTodayMetrics) -> some View {
		let apps = spotlightApps
		if !apps.isEmpty {
			VStack(alignment: .leading, spacing: ZagSectionHeading.cardSpacing) {
				header("Spotlight", subtitle: "Recently updated in your repositories", seeAll: nil, m)
				ZagTodayPager(items: apps, metrics: m, cardWidth: m.pagerCardWidth, showsIndicator: false) { app in
					NavigationLink(value: ZagTodayRoute.app(app.id)) {
						ZagAppSpotlightCard(app: app, size: CGSize(width: m.pagerCardWidth, height: m.spotlightHeight),
											hero: heroes[app.id])
					}
					.buttonStyle(ZagTodayPressStyle())
				}
			}
		}
	}

	@ViewBuilder
	private func latestUpdates(_ m: ZagTodayMetrics) -> some View {
		rowColumns("Latest Updates", subtitle: "Across your repositories", apps: content.discovery?.fresh ?? [], m)
	}

	@ViewBuilder
	private func arrivals(_ m: ZagTodayMetrics) -> some View {
		rowColumns("New Arrivals", subtitle: "First released in the last month", apps: content.discovery?.arrivals ?? [], m)
	}

	/// Rows of three with Get buttons, paged sideways.
	@ViewBuilder
	private func rowColumns(_ title: String, subtitle: String, apps: [ZagTodayApp], _ m: ZagTodayMetrics) -> some View {
		if !apps.isEmpty {
			let columns = stride(from: 0, to: apps.count, by: 3).map { Column(apps: Array(apps[$0..<min($0 + 3, apps.count)])) }
			VStack(alignment: .leading, spacing: ZagSectionHeading.rowSpacing) {
				header(title, subtitle: subtitle, seeAll: nil, m)
				ZagTodayPager(items: columns, metrics: m, cardWidth: m.pagerCardWidth, showsIndicator: false) { column in
					VStack(spacing: 0) {
						ForEach(Array(column.apps.enumerated()), id: \.element.id) { index, app in
							appRow(app, index < column.apps.count - 1)
						}
						Spacer(minLength: 0)
					}
					// As tall as the fullest column, so short sections leave no gap.
					.frame(height: m.rowHeight * CGFloat(min(apps.count, 3)) - m.rowBottomInset, alignment: .top)
				}
			}
		}
	}

	/// Three apps for today, on a card of their own.
	@ViewBuilder
	private func picks(_ m: ZagTodayMetrics) -> some View {
		let apps = content.discovery?.picks ?? []
		if !apps.isEmpty {
			VStack(alignment: .leading, spacing: ZagSectionHeading.cardSpacing) {
				header("Today\u{2019}s Picks", subtitle: "Three apps worth a look, chosen fresh each day", seeAll: nil, m)
				VStack(spacing: 0) {
					ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
						appRow(app, index < apps.count - 1)
					}
				}
				.padding(.horizontal, 14)
				.padding(.vertical, 6)
				.frame(width: m.isRegular ? min(m.content, 680) : m.content)
				.zagRaisedCard(cornerRadius: ZagTodayMetrics.cardRadius)
				.padding(.horizontal, m.margin)
			}
		}
	}

	private struct Column: Identifiable, Hashable {
		let apps: [ZagTodayApp]
		var id: String { apps.first?.id ?? "" }
	}

	@ViewBuilder
	private func collections(_ m: ZagTodayMetrics) -> some View {
		let items = content.discovery?.collections ?? []
		if !items.isEmpty {
			let palette = ZagTodayPalette(tint: tint)
			let gap: CGFloat = 12
			VStack(alignment: .leading, spacing: ZagSectionHeading.cardSpacing) {
				header("Collections", subtitle: "Grouped by app names and descriptions", seeAll: nil, m)
				Group {
					if items.count >= 3 {
						let wide = ((m.content - gap) * 0.54).rounded()
						let narrow = m.content - gap - wide
						let tall = m.isRegular ? 260.0 : 236.0
						VStack(spacing: gap) {
							HStack(spacing: gap) {
								tile(items[0], palette.collection(0), CGSize(width: wide, height: tall), large: true)
								VStack(spacing: gap) {
									tile(items[1], palette.collection(1), CGSize(width: narrow, height: (tall - gap) / 2))
									tile(items[2], palette.collection(2), CGSize(width: narrow, height: (tall - gap) / 2))
								}
							}
							let rest = Array(items.dropFirst(3))
							ForEach(Array(stride(from: 0, to: rest.count, by: 2)), id: \.self) { start in
								let pair = Array(rest[start..<min(start + 2, rest.count)])
								let width = pair.count == 2 ? (m.content - gap) / 2 : m.content
								HStack(spacing: gap) {
									ForEach(Array(pair.enumerated()), id: \.element.id) { offset, item in
										tile(item, palette.collection(3 + start + offset), CGSize(width: width, height: 112))
									}
								}
							}
						}
					} else if items.count == 2 {
						let wide = ((m.content - gap) * 0.58).rounded()
						HStack(spacing: gap) {
							tile(items[0], palette.collection(0), CGSize(width: wide, height: 176), large: true)
							tile(items[1], palette.collection(1), CGSize(width: m.content - gap - wide, height: 176))
						}
					} else {
						tile(items[0], palette.collection(0), CGSize(width: m.content, height: 140), large: true)
					}
				}
				.padding(.horizontal, m.margin)
			}
		}
	}

	private func tile(_ item: ZagTodayCollection, _ colors: [Color], _ size: CGSize, large: Bool = false) -> some View {
		NavigationLink(value: ZagTodayRoute.collection(item.id)) {
			ZagCollectionTile(collection: item, colors: colors, size: size, large: large)
		}
		.buttonStyle(ZagTodayPressStyle())
	}

	@ViewBuilder
	private func across(_ m: ZagTodayMetrics) -> some View {
		let apps = content.discovery?.across ?? []
		if !apps.isEmpty {
			VStack(alignment: .leading, spacing: ZagSectionHeading.cardSpacing) {
				header("In Several Repositories", subtitle: "The same app from more than one source", seeAll: nil, m)
				ScrollView(.horizontal, showsIndicators: false) {
					LazyHStack(alignment: .top, spacing: 16) {
						ForEach(apps) { app in
							NavigationLink(value: ZagTodayRoute.app(app.id)) {
								VStack(alignment: .leading, spacing: 7) {
									ZagTodayAppIcon(url: app.iconURL, size: 68)
									Text(app.name)
										.font(.footnote.weight(.semibold))
										.foregroundStyle(.primary)
										.lineLimit(2)
										.multilineTextAlignment(.leading)
									Text(verbatim: ZagAppLanguage.template("{0} sources", arguments: [ZagAppLanguage.argument(app.sourceCount)]))
										.font(.caption)
										.foregroundStyle(.secondary)
								}
								.frame(width: 78, alignment: .leading)
								.accessibilityElement(children: .combine)
							}
							.buttonStyle(ZagTodayPressStyle())
						}
					}
					.padding(.horizontal, m.margin)
				}
			}
		}
	}

	private func header(_ title: String, subtitle: String?, seeAll: ZagTodayRoute?, _ m: ZagTodayMetrics) -> some View {
		// The Games section heading; a section with a page of its own opens
		// it from the title and chevron, as on Games.
		Group {
			if let seeAll {
				NavigationLink(value: seeAll) {
					ZagSectionHeading(title: title, subtitle: subtitle, chevron: true)
				}
				.buttonStyle(.plain)
			} else {
				ZagSectionHeading(title: title, subtitle: subtitle)
			}
		}
		.padding(.horizontal, m.margin)
	}
}

/// A horizontal pager: cards snap into place on iOS 17 and later, with an
/// optional indicator. It never moves on its own.
struct ZagTodayPager<Item: Identifiable & Hashable, Card: View>: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let items: [Item]
	let metrics: ZagTodayMetrics
	let cardWidth: CGFloat
	let showsIndicator: Bool
	@ViewBuilder let card: (Item) -> Card
	@State private var position: Item.ID?

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if #available(iOS 17.0, *) {
			VStack(spacing: 14) {
				ScrollView(.horizontal, showsIndicators: false) {
					LazyHStack(alignment: .top, spacing: metrics.cardGap) {
						ForEach(items) { item in
							card(item).frame(width: cardWidth).id(item.id)
						}
					}
					.scrollTargetLayout()
				}
				.contentMargins(.horizontal, metrics.margin, for: .scrollContent)
				.scrollTargetBehavior(.viewAligned)
				.scrollPosition(id: $position)
				if showsIndicator, items.count > 1 {
					ZagTodayPageIndicator(count: items.count,
										  current: items.firstIndex { $0.id == position } ?? 0)
				}
			}
		} else {
			ScrollView(.horizontal, showsIndicators: false) {
				LazyHStack(alignment: .top, spacing: metrics.cardGap) {
					ForEach(items) { item in card(item).frame(width: cardWidth) }
				}
				.padding(.horizontal, metrics.margin)
			}
		}
	}
}

extension View {
	/// The card a story zooms out of (iOS 18 and later; a push before that).
	@ViewBuilder
	func zagTodayZoomSource(id: String, in namespace: Namespace.ID) -> some View {
		if #available(iOS 18.0, *) {
			matchedTransitionSource(id: id, in: namespace) { $0.clipShape(RoundedRectangle(cornerRadius: ZagTodayMetrics.cardRadius, style: .continuous)) }
		} else {
			self
		}
	}

	@ViewBuilder
	func zagTodayZoomDestination(id: String, in namespace: Namespace.ID) -> some View {
		if #available(iOS 18.0, *) {
			navigationTransition(.zoom(sourceID: id, in: namespace))
		} else {
			self
		}
	}
}
