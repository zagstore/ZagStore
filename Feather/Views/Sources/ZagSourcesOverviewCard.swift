import SwiftUI
import NukeUI

// "Your Sources": the collection at a glance. The number of apps leads, with
// the page's flipping digits; under it, the spectrum shows how the apps are
// shared between repositories in each repository's own colour, the largest
// are named, and their icons are fanned out beside the number. The status
// line says only what the page knows: refreshing, couldn't load, or loaded.

struct ZagSourcesOverviewCard: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let overview: ZagSourcesOverview
	/// Each repository's own colour, from its feed, when it has one.
	let tints: [String: Color]
	/// The atom icon animates while repositories refresh, as before.
	let isRefreshing: Bool
    var catalogueAdditions: ZagCatalogueRefreshAdditions? = nil
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#3F8EF7"
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@Environment(\.dynamicTypeSize) private var typeSize
	@Environment(\.colorScheme) private var colorScheme

	private var theme: Color { ZagWideGamutTint.color(hex: themeColorHex) }
	private var isRegular: Bool { horizontalSizeClass == .regular && !typeSize.isAccessibilitySize }
	private var totalApps: Int { overview.totalApps }
	/// Nothing has loaded yet: no count to warn about.
	private var isLoading: Bool { overview.loadedCount == 0 && !overview.entries.isEmpty }

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Group {
			if isRegular {
				HStack(alignment: .top, spacing: 28) {
					VStack(alignment: .leading, spacing: 14) {
						heading
						hero
					}
					.frame(minWidth: 220, alignment: .leading)
					VStack(alignment: .leading, spacing: 12) {
						spectrum
						legend(limit: 5)
						status
					}
					.padding(.top, 6)
					.frame(maxWidth: .infinity, alignment: .leading)
					constellation(count: 5)
						.padding(.top, 2)
				}
			} else {
				VStack(alignment: .leading, spacing: 14) {
					heading
					HStack(alignment: .bottom, spacing: 12) {
						hero
						Spacer(minLength: 0)
						if !typeSize.isAccessibilitySize { constellation(count: 4) }
					}
					spectrum
					legend(limit: 3)
					status
				}
			}
		}
		.padding(isRegular ? 22 : 18)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background { pane }
		.contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(Text(accessibilityText))
		.accessibilityHint(ZagAppLanguage.localized("Shows all apps from your sources"))
		.accessibilityAddTraits(.isButton)
	}

	// MARK: Parts

	@ViewBuilder
	private var heading: some View {
		if typeSize.isAccessibilitySize {
			// The words get the full width at the largest sizes.
			VStack(alignment: .leading, spacing: 8) {
				HStack {
					atom
					Spacer(minLength: 8)
					chevron
				}
				titles
			}
		} else {
			HStack(spacing: 12) {
				atom
				titles
				Spacer(minLength: 8)
				chevron
			}
		}
	}

	private var atom: some View {
		ZagSourcesAtomIcon(animated: isRefreshing)
			.scaleEffect(44 / 62)
			.frame(width: 44, height: 44)
	}

	private var titles: some View {
		VStack(alignment: .leading, spacing: 1) {
			Text(verbatim: ZagAppLanguage.localized("Your Sources"))
				.font(.system(.title3, design: .rounded, weight: .bold))
				.foregroundStyle(.primary)
				.fixedSize(horizontal: false, vertical: true)
            Text(additionsSummary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(ZagNumericTextTransition(
                    value: catalogueAdditions?.displayCount ?? 0
                ))
		}
	}

    private var additionsSummary: String {
        guard let count = catalogueAdditions?.displayCount else {
            return ZagAppLanguage.localized("Tracking additions")
        }

        if catalogueAdditions?.isPreviousPositiveResult == true {
            return ZagAppLanguage.template("{0} added on last change", arguments: [ZagAppLanguage.argument(count)])
        }

        return ZagAppLanguage.template("{0} added on last refresh", arguments: [ZagAppLanguage.argument(count)])
    }

	private var chevron: some View {
		Image(systemName: "chevron.right")
			.font(.system(size: 14, weight: .bold))
			.foregroundStyle(.secondary)
			.frame(width: 30, height: 30)
			.background(Color.primary.opacity(0.06), in: Circle())
	}

	/// The number of apps, with the page's flipping digits.
	private var hero: some View {
		VStack(alignment: .leading, spacing: 0) {
			Text(totalApps.formatted())
				.font(.system(size: isRegular ? 60 : 52, weight: .heavy, design: .rounded))
				.monospacedDigit()
				.foregroundStyle(isLoading ? AnyShapeStyle(.tertiary) : totalApps == 0 ? AnyShapeStyle(Color.red) : AnyShapeStyle(heroStyle))
				.lineLimit(1)
				.minimumScaleFactor(0.5)
				.modifier(ZagNumericTextTransition(value: totalApps))
			Text(isLoading ? ZagAppLanguage.localized("apps loading")
				 : totalApps == 1 ? ZagAppLanguage.localized("app ready to explore") : ZagAppLanguage.localized("apps ready to explore"))
				.font(.subheadline.weight(.medium))
				.foregroundStyle(.secondary)
		}
	}

	/// The digits catch a little of the theme colour, like light through glass.
	private var heroStyle: LinearGradient {
		LinearGradient(colors: [.primary, theme.opacity(colorScheme == .dark ? 0.9 : 0.8)],
					   startPoint: .topLeading, endPoint: .bottomTrailing)
	}

	/// The apps, shared between repositories: largest first, in each
	/// repository's colour.
	private var spectrum: some View {
		GeometryReader { proxy in
			let shares = overview.shares
			// Laid out in exactly the bar's width, gaps included, so the last
			// segment ends at the card's padding (ZagSourcesOverview.segments).
			let segments = ZagSourcesOverview.segments(shares.map(\.fraction), width: proxy.size.width,
													   spacing: 2, minimum: 3)
			ZStack(alignment: .leading) {
				if shares.isEmpty {
					Capsule().fill(Color.primary.opacity(0.08))
				} else {
					ForEach(Array(zip(shares, segments).enumerated()), id: \.element.0.id) { index, item in
						Capsule()
							.fill(color(for: item.0.id, rank: index))
							.frame(width: item.1.width)
							.offset(x: item.1.x)
					}
				}
			}
			.frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
			.animation(.spring(response: 0.45, dampingFraction: 0.85), value: shares)
		}
		.frame(height: 10)
		// Only a safeguard: the segments are already sized to fit.
		.clipped()
		.accessibilityHidden(true)
	}

	/// The largest repositories, then what the rest add up to.
	private func legend(limit: Int) -> some View {
		let legend = overview.legend(limit: limit)
		let ranks = Dictionary(uniqueKeysWithValues: overview.shares.enumerated().map { ($1.id, $0) })
		return ZagFlowLayout(spacing: 6, lineSpacing: 6) {
			ForEach(legend.named) { entry in
				HStack(spacing: 6) {
					Circle()
						.fill(color(for: entry.id, rank: ranks[entry.id] ?? 0))
						.frame(width: 8, height: 8)
					Text(entry.name)
						.font(.caption.weight(.semibold))
						.foregroundStyle(.primary)
						.lineLimit(1)
					Text((entry.appCount ?? 0).formatted())
						.font(.caption.monospacedDigit())
						.foregroundStyle(.secondary)
						.modifier(ZagNumericTextTransition(value: entry.appCount ?? 0))
				}
				.padding(.horizontal, 9)
				.padding(.vertical, 5)
				.background(Color.primary.opacity(0.05), in: Capsule())
			}
			if legend.others > 0 {
				Text(legend.others == 1
					 ? ZagAppLanguage.dynamic("+1 more · {0} apps", arguments: [ZagAppLanguage.argument(legend.otherApps)], fallback: ZagAppLanguage.formatted("+1 more · \(legend.otherApps) apps"))
					 : ZagAppLanguage.dynamic("+{0} more · {1} apps", arguments: [ZagAppLanguage.argument(legend.others), ZagAppLanguage.argument(legend.otherApps)], fallback: ZagAppLanguage.formatted("+\(legend.others) more · \(legend.otherApps) apps")))
					.font(.caption.weight(.medium))
					.foregroundStyle(.secondary)
					.padding(.horizontal, 9)
					.padding(.vertical, 5)
					.background(Color.primary.opacity(0.05), in: Capsule())
			}
		}
	}

	@ViewBuilder
	private var status: some View {
		switch overview.status {
		case .refreshing(let remaining, let total):
			statusLine(symbol: "arrow.triangle.2.circlepath", tint: theme, spins: true,
					   text: ZagAppLanguage.dynamic("Refreshing {0} of {1}", arguments: [ZagAppLanguage.argument(remaining), ZagAppLanguage.argument(total)], fallback: ZagAppLanguage.formatted("Refreshing \(remaining) of \(total)")))
		case .loading:
			statusLine(symbol: "hourglass", tint: .secondary,
					   text: ZagAppLanguage.localized("Loading your repositories"))
		case .incomplete(let missing, let retained):
			if missing > 0 {
				statusLine(symbol: "exclamationmark.triangle.fill", tint: .orange,
						   text: missing == 1
						   ? ZagAppLanguage.localized("1 repository couldn't be loaded")
						   : ZagAppLanguage.dynamic("{0} repositories couldn't be loaded", arguments: [ZagAppLanguage.argument(missing)], fallback: ZagAppLanguage.formatted("\(missing) repositories couldn't be loaded")))
			} else {
				statusLine(symbol: "clock.arrow.circlepath", tint: .orange,
						   text: retained == 1
						   ? ZagAppLanguage.localized("1 repository is showing its last saved copy")
						   : ZagAppLanguage.dynamic("{0} repositories are showing their last saved copy", arguments: [ZagAppLanguage.argument(retained)], fallback: ZagAppLanguage.formatted("\(retained) repositories are showing their last saved copy")))
			}
		case .ready(_, let newest):
			statusLine(symbol: "checkmark.seal.fill", tint: .green,
					   text: newest.map { ZagAppLanguage.dynamic("All loaded · newest release {0}", arguments: [ZagAppLanguage.argument($0.formatted(.relative(presentation: .named)))], fallback: ZagAppLanguage.formatted("All loaded · newest release \($0.formatted(.relative(presentation: .named)))")) }
					   ?? ZagAppLanguage.localized("All loaded"))
		}
	}

	private func statusLine(symbol: String, tint: Color, spins: Bool = false, text: String) -> some View {
		HStack(spacing: 6) {
			ZagSourcesStatusSymbol(symbol: symbol, spins: spins)
				.foregroundStyle(tint)
			Text(text)
				.font(.footnote.weight(.medium))
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)
		}
	}

	/// Up to `count` repository icons, largest first, fanned out with the
	/// first on top.
	private func constellation(count: Int) -> some View {
		let shown = Array(ZagSourcesOverview.ranked(overview.entries).prefix(count))
		let fallback = shown.isEmpty ? Array(overview.entries.prefix(count)) : shown
		let size: CGFloat = isRegular ? 48 : 40
		let step = size * 0.52
		let extra = overview.entries.count - fallback.count
		return ZStack(alignment: .leading) {
			ForEach(Array(fallback.enumerated().reversed()), id: \.element.id) { index, entry in
				ZagSourcesOverviewIcon(url: entry.iconURL, size: size)
					.rotationEffect(.degrees(Double(index) * 5 - 4))
					.offset(x: CGFloat(index) * step, y: CGFloat(index % 2) * 4)
					.shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.16), radius: 5, y: 3)
			}
			if extra > 0 {
				Text("+\(extra)")
					.font(.caption.weight(.bold).monospacedDigit())
					.foregroundStyle(.primary)
					.padding(.horizontal, 7)
					.padding(.vertical, 3)
					.background(.regularMaterial, in: Capsule())
					.overlay { Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5) }
					.offset(x: CGFloat(max(fallback.count - 1, 0)) * step + size - 14, y: size - 12)
			}
		}
		.frame(width: size + CGFloat(max(fallback.count - 1, 0)) * step + (extra > 0 ? 18 : 0),
			   height: size + 8, alignment: .leading)
		.accessibilityHidden(true)
	}

	/// Frosted glass with the theme colour behind it, a light edge along the
	/// top and a hairline all round.
	private var pane: some View {
		let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
		return shape
			.fill(.regularMaterial)
			.overlay {
				shape.fill(
					RadialGradient(colors: [theme.opacity(colorScheme == .dark ? 0.26 : 0.16), .clear],
								   center: .topLeading, startRadius: 0, endRadius: 320))
			}
			.overlay {
				shape.strokeBorder(
					LinearGradient(colors: [.white.opacity(colorScheme == .dark ? 0.2 : 0.75), .white.opacity(0)],
								   startPoint: .top, endPoint: .center),
					lineWidth: 0.75)
			}
			.overlay { shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75) }
	}

	// MARK: Colour

	/// The repository's own colour, or the theme colour, lighter for each
	/// smaller share.
	private func color(for id: String, rank: Int) -> Color {
		if let tint = tints[id] { return tint }
		let opacities: [Double] = [1, 0.72, 0.52, 0.38, 0.28]
		return theme.opacity(opacities[min(rank, opacities.count - 1)])
	}

	private var accessibilityText: String {
		var parts = [ZagAppLanguage.localized("Your Sources"),
					 totalApps == 1 ? ZagAppLanguage.localized("1 app") : ZagAppLanguage.counted("{0} apps", count: totalApps, fallback: ZagAppLanguage.formatted("\(totalApps) apps")),
					 overview.entries.count == 1 ? ZagAppLanguage.localized("1 repository")
					 : ZagAppLanguage.counted("{0} repositories", count: overview.entries.count, fallback: ZagAppLanguage.formatted("\(overview.entries.count) repositories"))]
		parts.append(additionsSummary)
		let named = overview.legend(limit: 3).named
		if !named.isEmpty {
			parts.append(ListFormatter.localizedString(byJoining: named.map { "\($0.name) \($0.appCount ?? 0)" }))
		}
		switch overview.status {
		case .refreshing(let remaining, let total): parts.append(ZagAppLanguage.dynamic("Refreshing {0} of {1}", arguments: [ZagAppLanguage.argument(remaining), ZagAppLanguage.argument(total)], fallback: ZagAppLanguage.formatted("Refreshing \(remaining) of \(total)")))
		case .loading: parts.append(ZagAppLanguage.localized("Loading your repositories"))
		case .incomplete(let missing, _) where missing > 0:
			parts.append(missing == 1 ? ZagAppLanguage.localized("1 repository couldn't be loaded")
						 : ZagAppLanguage.dynamic("{0} repositories couldn't be loaded", arguments: [ZagAppLanguage.argument(missing)], fallback: ZagAppLanguage.formatted("\(missing) repositories couldn't be loaded")))
		default: break
		}
		return parts.joined(separator: ", ")
	}
}

/// A status symbol; the refresh arrows turn while repositories refresh,
/// unless Reduce Motion is on.
private struct ZagSourcesStatusSymbol: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let symbol: String
	let spins: Bool
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@State private var angle = 0.0

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Image(systemName: symbol)
			.font(.footnote.weight(.semibold))
			.rotationEffect(.degrees(angle))
			.task(id: spins && !reduceMotion) {
				guard spins, !reduceMotion else { angle = 0; return }
				withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { angle = 360 }
			}
	}
}

/// A repository icon as the Sources rows load it (the same cached image).
private struct ZagSourcesOverviewIcon: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let url: URL?
	let size: CGFloat

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let shape = RoundedRectangle(cornerRadius: size * 0.2677, style: .continuous)
		Group {
			if let url {
				LazyImage(url: url) { state in
					if let image = state.image {
						image.resizable().scaledToFill()
					} else {
						Image("App_Unknown").resizable().scaledToFill()
					}
				}
			} else {
				Image("App_Unknown").resizable().scaledToFill()
			}
		}
		.frame(width: size, height: size)
		.clipShape(shape)
		.overlay { shape.strokeBorder(Color.primary.opacity(0.16), lineWidth: 1) }
	}
}

/// A slight press for the whole card.
struct ZagSourcesCardButtonStyle: ButtonStyle {
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
			.opacity(configuration.isPressed ? 0.92 : 1)
			.animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
	}
}

/// Lays chips out in rows, wrapping as needed.
struct ZagFlowLayout: Layout {
	var spacing: CGFloat = 6
	var lineSpacing: CGFloat = 6

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		let width = proposal.width ?? .infinity
		var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
		for subview in subviews {
			let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
			if x > 0, x + size.width > width {
				y += line + lineSpacing
				x = 0
				line = 0
			}
			x += size.width + spacing
			line = max(line, size.height)
			widest = max(widest, x - spacing)
		}
		return CGSize(width: min(widest, width), height: y + line)
	}

	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
		for subview in subviews {
			let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
			if x > bounds.minX, x + size.width > bounds.maxX {
				y += line + lineSpacing
				x = bounds.minX
				line = 0
			}
			subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
			x += size.width + spacing
			line = max(line, size.height)
		}
	}
}
