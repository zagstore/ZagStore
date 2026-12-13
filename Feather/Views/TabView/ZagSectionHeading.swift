import SwiftUI
import UIKit

/// A Games section title as on the App Store ("Must-Play Games >"): bold
/// Title 2 with a chevron, the whole title opening the section's page.
struct ZagGamesSectionTitle: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let title: String
	/// Shown in the count badge between the title and the chevron.
	var count: Int? = nil
	/// Opens the section's page; without one the title has no chevron.
	var action: (() -> Void)? = nil
	/// Shows the chevron without a button of its own, for a title that a
	/// NavigationLink already wraps (Today's sections).
	var chevron = false

	/// Between a Featured card or shelf column and the next.
	static let columnGap: CGFloat = ZagCarousel.gap

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if let action {
			Button(action: action) { label(chevron: true) }
				.buttonStyle(.plain)
				.accessibilityLabel(title)
				.accessibilityHint(ZagAppLanguage.localized("Shows all"))
		} else {
			label(chevron: chevron)
				.accessibilityAddTraits(.isHeader)
		}
	}

	private func label(chevron: Bool) -> some View {
		// Title 2, so it follows the reader's text size like the App Store.
		HStack(spacing: 5) {
			Text(title)
				.font(.title2.weight(.bold))
				.foregroundStyle(.primary)
				.lineLimit(1)
			if let count {
				ZagCountBadge(count: count)
			}
			if chevron {
				Image(systemName: "chevron.forward")
					.font(.title2.weight(.bold))
					.imageScale(.small)
					.foregroundStyle(.secondary)
			}
		}
		.contentShape(Rectangle())
	}
}

/// The section heading Games and Today share: the Games title, with an
/// optional subtitle under it as on the App Store. A chevron appears only
/// when the section opens a page of its own.
struct ZagSectionHeading: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let title: String
	var subtitle: String? = nil
	var count: Int? = nil
	var action: (() -> Void)? = nil
	var chevron = false

	/// Heading to a row of cards (Featured, Spotlight, Collections).
	static let cardSpacing: CGFloat = 12
	/// Heading to app rows, which carry their own top inset.
	static let rowSpacing: CGFloat = 2

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		VStack(alignment: .leading, spacing: 1) {
			ZagGamesSectionTitle(title: title, count: count, action: action, chevron: chevron)
			if let subtitle {
				Text(subtitle)
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.lineLimit(1)
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}
}

/// What a Get button sits on: the page, or a raised card (Today's Picks),
/// where the pill is a step lighter so it stays distinct from the card.
enum ZagSurface { case page, card }

private struct ZagSurfaceKey: EnvironmentKey { static let defaultValue = ZagSurface.page }

extension EnvironmentValues {
	var zagSurface: ZagSurface {
		get { self[ZagSurfaceKey.self] }
		set { self[ZagSurfaceKey.self] = newValue }
	}
}

/// Raised-card colours, sampled from the App Store's app cards (sRGB):
/// a neutral surface, and a Get pill a clear step away from it.
enum ZagSurfaceTokens {
	/// Dark #1C1C1E (the system's secondary grouped surface); light white.
	static let card = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
		? UIColor(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255, alpha: 1) : .white })
	/// Dark #313135 (lighter charcoal); light #EEEEEF.
	static let pillOnCard = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
		? UIColor(red: 0x31 / 255, green: 0x31 / 255, blue: 0x35 / 255, alpha: 1)
		: UIColor(red: 0xEE / 255, green: 0xEE / 255, blue: 0xEF / 255, alpha: 1) })
}

extension View {
	/// A raised card: the neutral card surface, a soft shadow that adapts to
	/// the appearance, and Get pills drawn for a card.
	func zagRaisedCard(cornerRadius: CGFloat) -> some View {
		modifier(ZagRaisedCard(cornerRadius: cornerRadius))
	}
}

private struct ZagRaisedCard: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let cornerRadius: CGFloat
	@Environment(\.colorScheme) private var colorScheme

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
		content
			.environment(\.zagSurface, .card)
			.background {
				shape.fill(ZagSurfaceTokens.card)
					// As under the App Store's cards: a wide, soft shadow cast
					// mostly downwards with no outline. Light mode carries it
					// clearly; dark keeps a subtle, deeper one.
					.shadow(color: .black.opacity(colorScheme == .dark ? 0.32 : 0.13),
							radius: colorScheme == .dark ? 20 : 26, y: colorScheme == .dark ? 10 : 14)
					.shadow(color: .black.opacity(colorScheme == .dark ? 0.18 : 0.05),
							radius: 8, y: 4)
			}
	}
}

extension View {
	/// The room below a main page's last content, above the floating dock.
	/// Sources set it first: the system's bottom safe area (which the dock
	/// already contributes) plus 48 points, as an inset rather than padding,
	/// so it is never counted twice. Every main page uses this one value.
	func zagDockClearance() -> some View {
		safeAreaInset(edge: .bottom) {
			Color.clear.frame(height: 48)
		}
	}
}
