import SwiftUI

// The cards Today is composed of. Each is a whole tappable surface; text
// sits on artwork only over a scrim, and every card reads as one element
// to VoiceOver.

/// Three diagonal strokes, the Z's own geometry, used as a quiet watermark
/// on typographic surfaces.
struct ZagTodayStrokeMotif: Shape {
	func path(in rect: CGRect) -> Path {
		var path = Path()
		let thickness = rect.height * 0.16
		let length = rect.width * 0.9
		for index in 0..<3 {
			let offset = CGFloat(index - 1) * thickness * 1.45
			let center = CGPoint(x: rect.midX + offset, y: rect.midY + offset * 0.2)
			let capsule = Path(roundedRect: CGRect(x: -length / 2, y: -thickness / 2, width: length, height: thickness),
							   cornerRadius: thickness / 2)
			path.addPath(capsule, transform: CGAffineTransform(translationX: center.x, y: center.y).rotated(by: -.pi / 4))
		}
		return path
	}
}

/// A tinted field for stories without artwork.
struct ZagTodayTypographicField: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let colors: [Color]

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		ZStack {
			LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
			GeometryReader { proxy in
				ZagTodayStrokeMotif()
					.fill(Color.white.opacity(0.09))
					.frame(width: proxy.size.width * 0.9, height: proxy.size.width * 0.9)
					.offset(x: proxy.size.width * 0.38, y: -proxy.size.width * 0.18)
			}
		}
	}
}

/// The bottom scrim that keeps white type legible over any artwork.
struct ZagTodayScrim: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	var strength: Double = 1

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		LinearGradient(stops: [
			.init(color: .black.opacity(0), location: 0.30),
			.init(color: .black.opacity(0.22 * strength), location: 0.55),
			.init(color: .black.opacity(0.74 * strength), location: 1),
		], startPoint: .top, endPoint: .bottom)
	}
}

struct ZagTodayAppIcon: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let url: URL?
	let size: CGFloat

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		ZagTodayArtwork(source: .url(url), size: CGSize(width: size, height: size)) {
			Image("App_Unknown").resizable().aspectRatio(contentMode: .fill)
		}
		.clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
		.overlay(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
		.accessibilityHidden(true)
	}
}

// MARK: - News

/// The magazine cover at the top of Today.
struct ZagLeadStoryCard: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let article: ZagNews.Article
	let size: CGSize
	let regular: Bool
	@Environment(\.zagTodayTint) private var tint

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let colors = ZagTodayPalette(tint: tint).colors(for: article.category)
		ZStack(alignment: .bottomLeading) {
			if article.effectiveStyle == .type {
				ZagTodayTypographicField(colors: colors)
			} else {
				ZagTodayArtwork(source: .url(article.cover?.url), size: size) {
					ZagTodayTypographicField(colors: colors)
				}
				ZagTodayScrim()
			}
			VStack(alignment: .leading, spacing: 8) {
				ZagTodayEyebrow(text: article.category.title, color: .white.opacity(0.85))
				Text(article.title)
					.font(ZagTodayType.leadTitle(regular))
					.tracking(-0.4)
					.foregroundStyle(.white)
					.lineLimit(3)
					.minimumScaleFactor(0.85)
				if let subtitle = article.subtitle {
					Text(subtitle)
						.font(.system(.body, weight: .medium))
						.foregroundStyle(.white.opacity(0.86))
						.lineLimit(2)
				}
				Text(verbatim: ZagAppLanguage.template("{0} · {1} min read", arguments: [ZagAppLanguage.argument(ZagTodayDate.relative(article.published)), ZagAppLanguage.argument(article.readingMinutes)]))
					.font(.footnote.weight(.medium))
					.foregroundStyle(.white.opacity(0.7))
					.padding(.top, 4)
			}
			.padding(regular ? 32 : 22)
			.frame(maxWidth: regular ? size.width * 0.62 : .infinity, alignment: .leading)
		}
		.frame(width: size.width, height: size.height)
		.clipShape(RoundedRectangle(cornerRadius: ZagTodayMetrics.leadRadius, style: .continuous))
		.contentShape(RoundedRectangle(cornerRadius: ZagTodayMetrics.leadRadius, style: .continuous))
		.accessibilityElement(children: .ignore)
		.accessibilityLabel("\(article.category.title). \(article.title). \(article.subtitle ?? "")")
		.accessibilityHint(ZagAppLanguage.localized("Opens the story"))
		.accessibilityAddTraits(.isButton)
	}
}

/// A story in the Latest pager; its composition follows the article's style.
struct ZagNewsCard: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let article: ZagNews.Article
	let size: CGSize
	@Environment(\.zagTodayTint) private var tint

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let colors = ZagTodayPalette(tint: tint).colors(for: article.category)
		Group {
			switch article.effectiveStyle {
			case .split: split(colors)
			case .cover: cover(colors)
			case .type, .html: typographic(colors)
			}
		}
		.frame(width: size.width, height: size.height)
		.clipShape(RoundedRectangle(cornerRadius: ZagTodayMetrics.cardRadius, style: .continuous))
		.contentShape(RoundedRectangle(cornerRadius: ZagTodayMetrics.cardRadius, style: .continuous))
		.accessibilityElement(children: .ignore)
		.accessibilityLabel("\(article.category.title). \(article.title). \(ZagTodayDate.relative(article.published))")
		.accessibilityHint(ZagAppLanguage.localized("Opens the story"))
		.accessibilityAddTraits(.isButton)
	}

	private func split(_ colors: [Color]) -> some View {
		let artHeight = (size.height * 0.54).rounded()
		return VStack(alignment: .leading, spacing: 0) {
			ZagTodayArtwork(source: .url(article.cover?.card), size: CGSize(width: size.width, height: artHeight)) {
				ZagTodayTypographicField(colors: colors)
			}
			VStack(alignment: .leading, spacing: 6) {
				ZagTodayEyebrow(text: article.category.title, color: colors[0])
				Text(article.title)
					.font(ZagTodayType.splitTitle)
					.foregroundStyle(.primary)
					.lineLimit(2)
				if let line = article.subtitle ?? article.excerpt {
					Text(line)
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.lineLimit(2)
				}
				Spacer(minLength: 0)
				Text(ZagTodayDate.relative(article.published))
					.font(.footnote)
					.foregroundStyle(.tertiary)
			}
			.padding(18)
			.frame(width: size.width, height: size.height - artHeight, alignment: .topLeading)
			.background(.regularMaterial)
		}
	}

	private func cover(_ colors: [Color]) -> some View {
		ZStack(alignment: .bottomLeading) {
			ZagTodayArtwork(source: .url(article.cover?.card), size: size) {
				ZagTodayTypographicField(colors: colors)
			}
			ZagTodayScrim()
			VStack(alignment: .leading, spacing: 7) {
				ZagTodayEyebrow(text: article.category.title, color: .white.opacity(0.85))
				Text(article.title)
					.font(ZagTodayType.cardTitle)
					.foregroundStyle(.white)
					.lineLimit(3)
				Text(ZagTodayDate.relative(article.published))
					.font(.footnote.weight(.medium))
					.foregroundStyle(.white.opacity(0.7))
			}
			.padding(20)
		}
	}

	private func typographic(_ colors: [Color]) -> some View {
		ZStack(alignment: .topLeading) {
			ZagTodayTypographicField(colors: colors)
			VStack(alignment: .leading, spacing: 10) {
				ZagTodayEyebrow(text: article.category.title, color: .white.opacity(0.85))
				Spacer(minLength: 0)
				Text(article.title)
					.font(.system(.title, weight: .bold))
					.tracking(-0.3)
					.foregroundStyle(.white)
					.lineLimit(4)
					.minimumScaleFactor(0.85)
				if let line = article.subtitle ?? article.excerpt {
					Text(line)
						.font(.subheadline.weight(.medium))
						.foregroundStyle(.white.opacity(0.82))
						.lineLimit(3)
				}
				Text(ZagTodayDate.relative(article.published))
					.font(.footnote.weight(.medium))
					.foregroundStyle(.white.opacity(0.66))
			}
			.padding(22)
		}
	}
}

/// A compact story row for All News.
struct ZagNewsRow: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let article: ZagNews.Article
	@Environment(\.zagTodayTint) private var tint

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let colors = ZagTodayPalette(tint: tint).colors(for: article.category)
		HStack(alignment: .top, spacing: 16) {
			VStack(alignment: .leading, spacing: 5) {
				ZagTodayEyebrow(text: article.category.title, color: colors[0])
				Text(article.title)
					.font(.headline)
					.foregroundStyle(.primary)
					.lineLimit(3)
				if let line = article.subtitle ?? article.excerpt {
					Text(line)
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.lineLimit(2)
				}
				Text(ZagTodayDate.long(article.published))
					.font(.footnote)
					.foregroundStyle(.tertiary)
					.padding(.top, 2)
			}
			Spacer(minLength: 0)
			Group {
				if article.cover != nil {
					ZagTodayArtwork(source: .url(article.cover?.card), size: CGSize(width: 92, height: 92)) {
						ZagTodayTypographicField(colors: colors)
					}
				} else {
					ZagTodayTypographicField(colors: colors).frame(width: 92, height: 92)
				}
			}
			.clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
		}
		.contentShape(Rectangle())
		.accessibilityElement(children: .combine)
	}
}

// MARK: - Apps

/// An app from the user's repositories. Featured artwork fills the card when
/// the repository or a verified screenshot provides it; otherwise the app's
/// own icon, softened, is the backdrop and the icon stands in the middle.
/// The bottom row matches a Games Featured card: icon, name, source, Get.
struct ZagAppSpotlightCard: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let app: ZagTodayApp
	let size: CGSize
	var hero: ZagTodayHero?
	var eyebrow: String?
	var large = false
	@Environment(\.zagTodayTint) private var tint

	private var radius: CGFloat { large ? ZagTodayMetrics.leadRadius : ZagTodayMetrics.cardRadius }

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		ZStack(alignment: .bottomLeading) {
			if let hero {
				ZagTodayHeroArtwork(hero: hero, size: size) { backdrop }
			} else {
				backdrop
				ZagTodayAppIcon(url: app.iconURL, size: large ? 112 : 84)
					.shadow(color: .black.opacity(0.28), radius: 18, y: 10)
					.frame(width: size.width, height: size.height * 0.62)
					.frame(maxHeight: .infinity, alignment: .top)
			}
			LinearGradient(stops: [.init(color: .black.opacity(0.18), location: 0), .init(color: .clear, location: 0.28),
								   .init(color: .clear, location: 0.5), .init(color: .black.opacity(0.78), location: 1)],
						   startPoint: .top, endPoint: .bottom)
			VStack(alignment: .leading, spacing: 0) {
				ZagTodayEyebrow(text: eyebrow ?? app.source, color: .white.opacity(0.85))
				Spacer(minLength: 0)
				if large {
					Text(app.name)
						.font(ZagTodayType.leadTitle(false))
						.foregroundStyle(.white)
						.lineLimit(2)
					if let summary = app.summary {
						Text(summary)
							.font(.body)
							.foregroundStyle(.white.opacity(0.82))
							.lineLimit(2)
							.padding(.top, 6)
					}
					ZagTodayCardFooter(app: app).padding(.top, 16)
				} else {
					ZagTodayCardFooter(app: app)
				}
			}
			.padding(large ? 22 : 16)
		}
		.frame(width: size.width, height: size.height)
		.compositingGroup()
		.clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
		.contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(ZagAppLanguage.template("{0}, from {1}. {2}", arguments: [String(describing: app.name), String(describing: app.source), String(describing: app.summary ?? "")]))
		.accessibilityHint(ZagAppLanguage.localized("Opens app details and installation options"))
		.accessibilityAddTraits(.isButton)
	}

	private var backdrop: some View {
		ZagTodayArtwork(source: .url(app.iconURL), size: size, blur: true) {
			LinearGradient(colors: ZagTodayPalette(tint: tint).collection(0), startPoint: .topLeading, endPoint: .bottomTrailing)
		}
		.saturation(1.25)
	}
}

/// A Games Featured card's bottom row: icon, name and source, Get.
struct ZagTodayCardFooter: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let app: ZagTodayApp

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		HStack(alignment: .center, spacing: 9) {
			ZagTodayAppIcon(url: app.iconURL, size: 36)
			VStack(alignment: .leading, spacing: 4) {
				Text(app.name)
					.font(.system(size: 16, weight: .bold))
					.foregroundStyle(.white)
					.lineLimit(1)
				Text(app.source)
					.font(.caption)
					.foregroundStyle(.white.opacity(0.82))
					.lineLimit(1)
			}
			Spacer(minLength: 4)
			ZagTodayGetPill()
		}
	}
}

/// The Get pill of a Games Featured card, over artwork: it opens the app's
/// details, where installation starts, exactly as on Games.
struct ZagTodayGetPill: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	var title = "Get"

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		Text(title)
			.font(.subheadline.weight(.bold))
			.foregroundStyle(.white)
			.padding(.horizontal, 19)
			.frame(height: 32)
			.background(.white.opacity(0.36), in: Capsule())
			.environment(\.colorScheme, .dark)
			.accessibilityHidden(true)
	}
}

/// The Apps and Games list pill (ZagActionPill's geometry and colours) as a
/// label inside a card that is itself the button.
struct ZagTodayActionPillLabel: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let title: String
	@Environment(\.colorScheme) private var colorScheme
	@Environment(\.zagTodayTint) private var tint

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		Text(title)
			.font(.system(size: 17, weight: .bold))
			.lineLimit(1)
			.padding(.horizontal, 14)
			.frame(minWidth: 88)
			.frame(height: 34)
			.foregroundStyle(tint)
			.background(colorScheme == .dark ? Color(red: 0.11, green: 0.11, blue: 0.118) : Color(red: 0.933, green: 0.933, blue: 0.941),
						in: Capsule())
			.accessibilityHidden(true)
	}
}

/// Featured artwork at a card's size: one landscape image fills it;
/// portraits sit side by side; landscape strips are stacked.
struct ZagTodayHeroArtwork<Fallback: View>: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let hero: ZagTodayHero
	let size: CGSize
	@ViewBuilder var fallback: () -> Fallback

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		ZStack {
			Color.black
			switch hero {
			case .url(let url):
				ZagTodayArtwork(source: .url(url), size: size) { fallback() }
			case .landscape(let image):
				fill(image, size)
			case .portraits(let images):
				let width = (size.width - CGFloat(images.count - 1) * 2) / CGFloat(max(images.count, 1))
				HStack(spacing: 2) {
					ForEach(images.indices, id: \.self) { fill(images[$0], CGSize(width: width, height: size.height)) }
				}
			case .strips(let images):
				let height = (size.height - CGFloat(images.count - 1) * 2) / CGFloat(max(images.count, 1))
				VStack(spacing: 2) {
					ForEach(images.indices, id: \.self) { fill(images[$0], CGSize(width: size.width, height: height)) }
				}
			}
		}
		.frame(width: size.width, height: size.height)
		.clipped()
	}

	private func fill(_ image: UIImage, _ size: CGSize) -> some View {
		Image(uiImage: image).resizable().scaledToFill().frame(width: size.width, height: size.height).clipped()
	}
}

// MARK: - Ad placements

/// One card in the ad row: a placement from WordPress, or a house card that
/// invites advertisers. Always labelled "Ad".
struct ZagTodayAdCard: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	enum Kind: Hashable {
		case placement(ZagNews.Promotion)
		case house(title: String, subtitle: String, symbol: String, link: URL?)
	}

	let kind: Kind
	let size: CGSize
	@Environment(\.zagTodayTint) private var tint
	@Environment(\.colorScheme) private var colorScheme

	private var title: String {
		switch kind {
		case .placement(let item): item.title
		case .house(let title, _, _, _): title
		}
	}
	private var subtitle: String? {
		switch kind {
		case .placement(let item): item.subtitle
		case .house(_, let subtitle, _, _): subtitle
		}
	}
	private var action: String? {
		switch kind {
		case .placement(let item): item.action
		case .house(_, _, _, let link): link == nil ? nil : "Enquire"
		}
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let shape = RoundedRectangle(cornerRadius: ZagTodayMetrics.cardRadius, style: .continuous)
		VStack(alignment: .leading, spacing: 0) {
			HStack(alignment: .center, spacing: 14) {
				icon
				VStack(alignment: .leading, spacing: 3) {
					Text(title)
						.font(.system(size: 17, weight: .semibold))
						.foregroundStyle(.primary)
						.lineLimit(1)
					if let subtitle {
						Text(subtitle)
							.font(.subheadline)
							.foregroundStyle(.secondary)
							.lineLimit(2)
							.fixedSize(horizontal: false, vertical: true)
					}
				}
				Spacer(minLength: 6)
				if let action { ZagTodayActionPillLabel(title: action) }
			}
			Spacer(minLength: 0)
			HStack(spacing: 6) {
				ZagTodayAdBadge()
				Text(kindLine)
					.font(.caption)
					.foregroundStyle(.secondary)
					.lineLimit(1)
			}
		}
		.padding(16)
		.frame(width: size.width, height: size.height, alignment: .topLeading)
		.background {
			ZStack {
				Rectangle().fill(.thinMaterial)
				LinearGradient(colors: [tint.opacity(colorScheme == .dark ? 0.22 : 0.12), .clear, tint.opacity(colorScheme == .dark ? 0.10 : 0.05)],
							   startPoint: .topLeading, endPoint: .bottomTrailing)
			}
		}
		.clipShape(shape)
		.overlay(shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), lineWidth: 0.5))
		.contentShape(shape)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(ZagAppLanguage.template("Advertisement. {0}. {1}", arguments: [String(describing: title), String(describing: subtitle ?? "")]))
	}

	private var kindLine: String {
		switch kind {
		case .placement(let item): item.url.host?.replacingOccurrences(of: "www.", with: "") ?? "Sponsored"
		case .house: "Advertising on Zag Store"
		}
	}

	@ViewBuilder
	private var icon: some View {
		switch kind {
		case .placement(let item) where item.icon != nil:
			ZagTodayAppIcon(url: item.icon, size: 60)
		case .placement:
			symbolTile("megaphone.fill")
		case .house(_, _, let symbol, _):
			symbolTile(symbol)
		}
	}

	private func symbolTile(_ symbol: String) -> some View {
		RoundedRectangle(cornerRadius: 60 * 0.2677, style: .continuous)
			.fill(LinearGradient(colors: ZagTodayPalette(tint: tint).collection(0), startPoint: .topLeading, endPoint: .bottomTrailing))
			.frame(width: 60, height: 60)
			.overlay(Image(systemName: symbol).font(.system(size: 24, weight: .semibold)).foregroundStyle(.white))
	}
}

/// The small "Ad" label, as on the App Store.
struct ZagTodayAdBadge: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		Text(verbatim: ZagAppLanguage.localized("Ad"))
			.font(.system(size: 11, weight: .bold))
			.foregroundStyle(.secondary)
			.padding(.horizontal, 6)
			.frame(height: 18)
			.overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.secondary.opacity(0.6), lineWidth: 1))
			.accessibilityHidden(true)
	}
}

/// One app row in the Latest Updates columns.
struct ZagAppRow: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let app: ZagTodayApp
	var detail: String?

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		HStack(spacing: 14) {
			ZagTodayAppIcon(url: app.iconURL, size: 56)
			VStack(alignment: .leading, spacing: 2) {
				Text(app.name)
					.font(.body.weight(.semibold))
					.foregroundStyle(.primary)
					.lineLimit(1)
				Text(app.summary ?? app.source)
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.lineLimit(1)
			}
			Spacer(minLength: 8)
			if let detail {
				Text(detail)
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
		}
		.frame(height: 72)
		.contentShape(Rectangle())
		.accessibilityElement(children: .combine)
	}
}

struct ZagCollectionTile: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let collection: ZagTodayCollection
	let colors: [Color]
	let size: CGSize
	var large = false

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		ZStack(alignment: .bottomLeading) {
			LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
			HStack(spacing: large ? -14 : -10) {
				ForEach(Array(collection.icons.prefix(large ? 3 : 2).enumerated()), id: \.offset) { index, url in
					ZagTodayAppIcon(url: url, size: large ? 54 : 38)
						.shadow(color: .black.opacity(0.2), radius: 6, y: 3)
						.zIndex(Double(3 - index))
				}
			}
			.padding(large ? 18 : 14)
			.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
			VStack(alignment: .leading, spacing: 3) {
				Image(systemName: collection.symbol)
					.font(.system(size: large ? 22 : 17, weight: .semibold))
					.padding(.bottom, large ? 6 : 2)
				Text(collection.name)
					.font(large ? .title3.weight(.bold) : .headline)
				Text(verbatim: ZagAppLanguage.template("{0} apps", arguments: [ZagAppLanguage.argument(collection.count.formatted())]))
					.font(.caption.weight(.medium))
					.opacity(0.78)
			}
			.foregroundStyle(.white)
			.padding(large ? 18 : 14)
		}
		.frame(width: size.width, height: size.height)
		.clipShape(RoundedRectangle(cornerRadius: ZagTodayMetrics.tileRadius, style: .continuous))
		.contentShape(RoundedRectangle(cornerRadius: ZagTodayMetrics.tileRadius, style: .continuous))
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(ZagAppLanguage.template("{0}, {1} apps", arguments: [ZagAppLanguage.argument(collection.name), ZagAppLanguage.argument(collection.count)]))
		.accessibilityAddTraits(.isButton)
	}
}

/// A quiet placeholder while the first stories or apps are prepared.
struct ZagTodaySkeleton: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let size: CGSize
	var radius: CGFloat = ZagTodayMetrics.leadRadius
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@State private var visible = false

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
		TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || !visible)) { context in
			let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
			shape.fill(Color.primary.opacity(0.06))
				.overlay {
					LinearGradient(colors: [.clear, Color.primary.opacity(reduceMotion ? 0 : 0.06), .clear],
								   startPoint: .leading, endPoint: .trailing)
						.frame(width: size.width * 0.6)
						.offset(x: (phase * 1.6 - 0.3) * size.width - size.width * 0.5)
				}
				.clipShape(shape)
		}
		.frame(width: size.width, height: size.height)
		.onAppear { visible = true }
		.onDisappear { visible = false }
		.accessibilityLabel(ZagAppLanguage.localized("Loading"))
	}
}

/// Today with nothing to show yet: an invitation, on the Z artwork.
struct ZagTodayWelcomeCover: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let size: CGSize
	let addRepository: () -> Void
	@Environment(\.zagTodayTint) private var tint

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		ZStack(alignment: .bottomLeading) {
			ZagTodayArtwork(source: .asset("ZagSplashFull"), size: size) { Color.black }
			ZagTodayScrim()
			VStack(alignment: .leading, spacing: 10) {
				ZagTodayEyebrow(text: "Welcome", color: .white.opacity(0.85))
				Text(verbatim: ZagAppLanguage.localized("Your Today begins with a repository"))
					.font(ZagTodayType.leadTitle(false))
					.tracking(-0.4)
					.foregroundStyle(.white)
				Text(verbatim: ZagAppLanguage.localized("Add an AltStore compatible repository in Sources, and its newest apps appear here."))
					.font(.body)
					.foregroundStyle(.white.opacity(0.84))
				Button(action: addRepository) {
					Text(verbatim: ZagAppLanguage.localized("Add a Repository"))
						.font(.body.weight(.semibold))
						.foregroundStyle(.white)
						.padding(.horizontal, 22)
						.frame(height: 48)
						.background(tint, in: Capsule())
				}
				.buttonStyle(ZagTodayPressStyle())
				.padding(.top, 8)
			}
			.padding(24)
		}
		.frame(width: size.width, height: size.height)
		.clipShape(RoundedRectangle(cornerRadius: ZagTodayMetrics.leadRadius, style: .continuous))
	}
}
