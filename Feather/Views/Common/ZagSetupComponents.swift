import SwiftUI

// Shared parts of the first-launch and signing setup sheets: one glyph and
// heading style, one right-aligned toolbar action, and the rule that the
// profile badge stays hidden while a setup sheet is in front.


/// A setup sheet's state glyph: an SF Symbol in a soft continuous squircle.
struct ZagSetupGlyph: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	enum Tone { case accent, success, warning }

	let symbol: String
	var tone: Tone = .accent
	var size: CGFloat = 64

	@AppStorage("Feather.userTintColor") private var tintHex = "#0090FF"
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	private var color: Color {
		switch tone {
		case .accent: ZagWideGamutTint.color(hex: tintHex)
		case .success: .green
		case .warning: .orange
		}
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ZStack {
			RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
				.fill(color.opacity(0.13))
			RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
				.strokeBorder(color.opacity(0.22), lineWidth: 1)
			Image(systemName: symbol)
				.font(.system(size: size * 0.44, weight: .semibold))
				.symbolRenderingMode(.hierarchical)
				.foregroundStyle(color)
				.id(symbol)
				.transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
		}
		.frame(width: size, height: size)
		.animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.72), value: symbol)
		.accessibilityHidden(true)
	}
}

/// Glyph, title and a short explanation, centred.
struct ZagSetupHeader: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let symbol: String
	var tone: ZagSetupGlyph.Tone = .accent
	let title: String
	var message: String? = nil

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		VStack(spacing: 12) {
			ZagSetupGlyph(symbol: symbol, tone: tone)
			Text(verbatim: ZagAppLanguage.localized(title))
				.font(.title2.weight(.bold))
				.multilineTextAlignment(.center)
				.accessibilityAddTraits(.isHeader)
			if let message {
				Text(verbatim: ZagAppLanguage.localized(message))
					.font(.callout)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
		.frame(maxWidth: .infinity)
	}
}

/// A setup step in progress: the native spinner and status line on a grouped
/// card, centred at about half the row's width.
struct ZagSetupProgressRow: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let title: String

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ZagSetupProgressLayout {
			ProgressView(ZagAppLanguage.localized(title))
				.multilineTextAlignment(.center)
				.frame(maxWidth: .infinity)
				.padding(.vertical, 14)
				.padding(.horizontal, 16)
				.background(Color(uiColor: .secondarySystemGroupedBackground),
							in: RoundedRectangle(cornerRadius: 12, style: .continuous))
		}
		.listRowBackground(Color.clear)
		.listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
	}
}

/// Half the available width, widened only as far as the content needs to stay
/// on one line, and never wider than the row.
struct ZagSetupProgressLayout: Layout {
	static func width(available: CGFloat, ideal: CGFloat) -> CGFloat {
		min(available, max(available * 0.5, ideal))
	}

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		guard let child = subviews.first else { return .zero }
		let ideal = child.sizeThatFits(.unspecified).width
		let available = proposal.width ?? ideal
		let width = Self.width(available: available, ideal: ideal)
		let height = child.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
		return CGSize(width: available, height: height)
	}

	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		guard let child = subviews.first else { return }
		let width = Self.width(available: bounds.width, ideal: child.sizeThatFits(.unspecified).width)
		child.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
					proposal: ProposedViewSize(width: width, height: bounds.height))
	}
}

/// The one action a setup sheet shows on the right for its current state.
enum ZagSetupToolbarAction {
	case verify(enabled: Bool, action: () -> Void)
	case cancel(enabled: Bool = true, action: () -> Void)
	case close(action: () -> Void)
	case none
}

private struct ZagSetupToolbarModifier: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let action: ZagSetupToolbarAction
	@AppStorage("Feather.userTintColor") private var tintHex = "#0090FF"

	private var tint: Color { ZagWideGamutTint.color(hex: tintHex) }

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		content.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				switch action {
				case .verify(let enabled, let perform):
					Button(ZagAppLanguage.localized("Verify"), action: perform)
						.fontWeight(.semibold)
						.foregroundStyle(enabled ? tint : Color.secondary)
						.disabled(!enabled)
				case .cancel(let enabled, let perform):
					Button(ZagAppLanguage.localized("Cancel"), action: perform)
						.foregroundStyle(enabled ? tint : Color.secondary)
						.disabled(!enabled)
				case .close(let perform):
					closeButton(perform)
				case .none:
					EmptyView()
				}
			}
		}
	}

	@ViewBuilder
	private func closeButton(_ perform: @escaping () -> Void) -> some View {
		if #available(iOS 26.0, *) {
			Button(role: .close, action: perform)
		} else {
			Button(action: perform) {
				Image(systemName: "xmark")
					.font(.system(size: 15, weight: .semibold))
					.foregroundStyle(.secondary)
					.frame(width: 30, height: 30)
					.background(Color(uiColor: .tertiarySystemFill), in: Circle())
			}
			.accessibilityLabel(ZagAppLanguage.localized("Close"))
		}
	}
}

/// Hides the profile badge with the avatar updates sheet's mechanism: the
/// same notification and fade, keyed per presenter so overlapping sheets
/// keep it hidden until the last one is dismissed.
private struct ZagProfileBadgeSuppression: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let presented: Bool?
	@State private var id = UUID().uuidString

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if let presented {
			// On the presenter: follows the presentation state, so the badge
			// fades out as the sheet opens and back in as it is dismissed.
			content
				.onAppear { if presented { post(true) } }
				.onChange(of: presented) { post($0) }
				.onDisappear { post(false) }
		} else {
			// Inside a sheet or screen that is itself the presentation.
			content
				.onAppear { post(true) }
				.onDisappear { post(false) }
		}
	}

	private func post(_ presented: Bool) {
		NotificationCenter.default.post(name: .zagUpdatesSheetVisibilityDidChange, object: nil,
										userInfo: ["id": id, "presented": presented])
	}
}

extension View {
	func zagSetupToolbar(_ action: ZagSetupToolbarAction) -> some View {
		modifier(ZagSetupToolbarModifier(action: action))
	}

	/// Hides the profile badge from when this sheet appears until it has been
	/// dismissed. The notification count itself is untouched.
	func zagSuppressesProfileBadge() -> some View {
		modifier(ZagProfileBadgeSuppression(presented: nil))
	}

	/// On a sheet's presenter: hides the profile badge while `presented`.
	func zagHidesProfileBadge(while presented: Bool) -> some View {
		modifier(ZagProfileBadgeSuppression(presented: presented))
	}

	/// A sheet sized to its content (measured by `zagMeasuredHeight`), growing
	/// to full height for accessibility text sizes.
	func zagAdaptiveSheet(contentHeight: CGFloat) -> some View {
		modifier(ZagAdaptiveSheetModifier(contentHeight: contentHeight))
	}

	func zagMeasuredHeight(_ height: Binding<CGFloat>) -> some View {
		background(GeometryReader { proxy in
			Color.clear
				.onAppear { height.wrappedValue = proxy.size.height }
				.onChange(of: proxy.size.height) { height.wrappedValue = $0 }
		})
	}
}

private struct ZagAdaptiveSheetModifier: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let contentHeight: CGFloat
	@Environment(\.dynamicTypeSize) private var typeSize

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if typeSize.isAccessibilitySize || contentHeight <= 0 {
			content.presentationDetents([.large])
		} else {
			// The navigation bar and the bottom safe area sit outside the content.
			let height = (contentHeight + 96).rounded()
			content.presentationDetents([.height(height), .large])
		}
	}
}
