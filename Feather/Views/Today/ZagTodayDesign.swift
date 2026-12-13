import SwiftUI
import UIKit

// The Today page's editorial system: one rhythm of margins, radii and type,
// a restrained palette derived from the theme tint, and the few shared
// pieces (section heads, page indicator, press feedback) every section uses.

struct ZagTodayMetrics: Equatable {
	let width: CGFloat

	var isRegular: Bool { width >= 700 }
	/// Games' carousel geometry (ZagCarousel): every section shares the news
	/// block's leading and trailing edges.
	var margin: CGFloat { ZagCarousel.margin }
	var content: CGFloat { ZagCarousel.itemWidth(page: width) }
	/// Between regular sections: from the bottom of one section's visible
	/// content to the next heading, as on the App Store.
	var sectionSpacing: CGFloat { 48 }
	/// Between the closely grouped editorial and advertising cards at the
	/// top (the App Store's gap between an editorial card and an ad).
	var groupSpacing: CGFloat { 16 }

	/// The lead story: a portrait cover on iPhone, a wide one on iPad.
	var leadSize: CGSize {
		isRegular
			? CGSize(width: content, height: min(content * 0.5, 520))
			: CGSize(width: content, height: min(content * 1.24, 540))
	}
	/// Space between cards in a pager.
	var cardGap: CGFloat { ZagCarousel.gap }
	/// Cards in a horizontal pager: the full content width, as on Games, so
	/// only `margin - cardGap` points of the next card show.
	var pagerCardWidth: CGFloat { content }
	var newsCardHeight: CGFloat { isRegular ? 400 : 372 }
	/// Spotlight cards: the landscape proportions of a Games Featured card.
	var spotlightHeight: CGFloat { isRegular ? 280 : 250 }
	var adHeight: CGFloat { 132 }
	/// The Apps and Games compact row (ZagListLayout.compactRowHeight).
	var rowHeight: CGFloat { 84 }
	/// The empty space under a row's 62-point icon, trimmed after a
	/// section's last row so the section gap is measured from the icon.
	var rowBottomInset: CGFloat { (rowHeight - 62) / 2 }
	var blockWidth: CGFloat { content }

	static let leadRadius: CGFloat = 30
	static let cardRadius: CGFloat = 26
	static let tileRadius: CGFloat = 22
}

enum ZagTodayType {
	static func masthead(_ regular: Bool) -> Font { .system(size: regular ? 40 : 34, weight: .bold) }
	static let eyebrow = Font.system(size: 12, weight: .bold)
	static func leadTitle(_ regular: Bool) -> Font { .system(size: regular ? 38 : 30, weight: .bold) }
	static let cardTitle = Font.system(.title2, design: .default, weight: .bold)
	static let splitTitle = Font.system(.title3, design: .default, weight: .bold)
}

/// Category colours: saturated enough to carry white type, calm enough to
/// sit beside artwork. Announcements take the user's theme colour.
struct ZagTodayPalette {
	let tint: Color

	func colors(for category: ZagNews.Category) -> [Color] {
		switch category {
		case .announcement: [tint, tint.zagBlend(with: .black, by: 0.45)]
		case .release: [Color(red: 0.24, green: 0.33, blue: 0.98), Color(red: 0.50, green: 0.18, blue: 0.86)]
		case .feature: [Color(red: 0.02, green: 0.55, blue: 0.98), Color(red: 0.16, green: 0.22, blue: 0.86)]
		case .development: [Color(red: 0.07, green: 0.78, blue: 0.90), Color(red: 0.45, green: 0.24, blue: 0.88)]
		case .guide: [Color(red: 0.04, green: 0.58, blue: 0.53), Color(red: 0.03, green: 0.36, blue: 0.56)]
		case .maintenance: [Color(red: 0.89, green: 0.37, blue: 0.08), Color(red: 0.72, green: 0.15, blue: 0.33)]
		case .community: [Color(red: 0.93, green: 0.27, blue: 0.56), Color(red: 0.50, green: 0.23, blue: 0.92)]
		}
	}

	/// Collections get neighbouring hues of the theme colour, in order.
	func collection(_ index: Int) -> [Color] {
		let shifts: [Double] = [0, 0.08, -0.08, 0.16, -0.14]
		let base = tint.zagBlend(with: .black, by: 0.1)
		let shifted = base.hueShifted(by: shifts[index % shifts.count])
		return [shifted, shifted.zagBlend(with: .black, by: 0.42)]
	}
}

extension Color {
	/// iOS 16-compatible colour mixing in sRGB.
	func zagBlend(with other: Color, by amount: Double) -> Color {
		let a = UIColor(self), b = UIColor(other)
		var (r1, g1, b1, a1, r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0, 0, 0, 0, 0)
		a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
		b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
		let t = CGFloat(min(max(amount, 0), 1))
		return Color(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t, opacity: a1 + (a2 - a1) * t)
	}

	func hueShifted(by amount: Double) -> Color {
		var (h, s, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
		UIColor(self).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
		var hue = h + CGFloat(amount)
		hue -= floor(hue)
		return Color(hue: hue, saturation: s, brightness: b, opacity: a)
	}
}

private struct ZagTodayTintKey: EnvironmentKey {
	static let defaultValue = Color(red: 0, green: 0.565, blue: 1)
}

extension EnvironmentValues {
	var zagTodayTint: Color {
		get { self[ZagTodayTintKey.self] }
		set { self[ZagTodayTintKey.self] = newValue }
	}
}

/// Cards sink slightly under a finger, as native cards do. Still with Reduce Motion.
struct ZagTodayPressStyle: ButtonStyle {
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
			.opacity(configuration.isPressed && reduceMotion ? 0.85 : 1)
			.animation(.spring(response: 0.28, dampingFraction: 0.82), value: configuration.isPressed)
	}
}

/// Glass on iOS 26, a thin material before it.
struct ZagTodayGlass<S: InsettableShape>: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let shape: S

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if #available(iOS 26.0, *) {
			content.glassEffect(.regular, in: shape)
		} else {
			content.background(.ultraThinMaterial, in: shape)
				.overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
		}
	}
}

extension View {
	func zagTodayGlass<S: InsettableShape>(_ shape: S) -> some View { modifier(ZagTodayGlass(shape: shape)) }
}

/// Small eyebrow text above titles: category, repository or date.
struct ZagTodayEyebrow: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let text: String
	var color: Color

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		Text(text.uppercased())
			.font(ZagTodayType.eyebrow)
			.tracking(1.3)
			.foregroundStyle(color)
			.lineLimit(1)
	}
}

/// An understated indicator: the current page is a short capsule.
struct ZagTodayPageIndicator: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let count: Int
	let current: Int
	@Environment(\.zagTodayTint) private var tint
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		HStack(spacing: 6) {
			ForEach(0..<count, id: \.self) { index in
				Capsule()
					.fill(index == current ? tint : Color.primary.opacity(0.18))
					.frame(width: index == current ? 16 : 6, height: 6)
			}
		}
		.animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.85), value: current)
		.frame(maxWidth: .infinity)
		.accessibilityElement()
		.accessibilityLabel(ZagAppLanguage.template("Page {0} of {1}", arguments: [String(describing: current + 1), String(describing: count)]))
	}
}

enum ZagTodayDate {
	static func long(_ date: Date) -> String {
		date.formatted(.dateTime.day().month(.wide).year())
	}

	static func masthead(_ date: Date) -> String {
		date.formatted(.dateTime.weekday(.wide).day().month(.wide))
	}

	/// "Today", "Yesterday", "3 days ago", then the date.
	static func relative(_ date: Date, now: Date = Date()) -> String {
		let calendar = Calendar.current
		let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
		switch days {
		case ..<1: return "Today"
		case 1: return "Yesterday"
		case 2..<7: return "\(days) days ago"
		default: return date.formatted(.dateTime.day().month(.abbreviated))
		}
	}
}
