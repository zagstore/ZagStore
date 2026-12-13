//
//  ZagFoldableDisplay.swift
//  Feather
//
//  Native support for foldable iPhones (iPhone Duo) on iOS 27.1 and later:
//  the hinge posture of each scene, and the system's vertical toolbar on
//  the expanded display.
//
//  The iOS 27.1 APIs exist only in the iOS 27.1 SDK and later. The project
//  defines ZAG_FOLDABLE_SDK when it is built with such an SDK; with an older
//  SDK (Xcode 26) this file compiles to the portable fallbacks. At run time
//  each call is also guarded by #available, so iOS 16.4 through 27.0 are
//  unaffected.
//
//  Informed by Feather Duo (Haitham Ismael, GPL-3.0). Unlike Feather Duo,
//  hinge state is kept per scene in the SwiftUI environment rather than in a
//  globally observed object, so a fold change re-renders only the views that
//  read it, in the window it belongs to.
//

import SwiftUI

/// The fold of the display hosting a scene.
struct ZagHingePosture: Equatable {
	enum Status: Equatable {
		/// Not a foldable display, or no reading yet.
		case unavailable
		case closed
		case partiallyOpen
		case fullyOpen
	}

	var status: Status = .unavailable
	var angleDegrees: Double?

	/// Half open, like a book: content should not straddle the fold.
	var isBent: Bool { status == .partiallyOpen }
}

private struct ZagHingePostureKey: EnvironmentKey {
	static let defaultValue = ZagHingePosture()
}

extension EnvironmentValues {
	var zagHingePosture: ZagHingePosture {
		get { self[ZagHingePostureKey.self] }
		set { self[ZagHingePostureKey.self] = newValue }
	}
}

enum ZagFoldableDisplay {
	/// True when this build was compiled against an SDK with the foldable
	/// APIs (checked by the validation workflow and the harness).
	static var nativeAPIsCompiled: Bool {
		#if ZAG_FOLDABLE_SDK
		true
		#else
		false
		#endif
	}
}

/// Reads the hinge for this scene and publishes it to the scene's views.
private struct ZagHingePostureReader: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@State private var posture = ZagHingePosture()

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		observing(content)
			.environment(\.zagHingePosture, posture)
	}

	@ViewBuilder
	private func observing(_ content: Content) -> some View {
		#if ZAG_FOLDABLE_SDK
		if #available(iOS 27.1, *) {
			content.onHingeChange { _, context in
				guard let hinge = context.hinge else {
					posture = ZagHingePosture()
					return
				}
				let status: ZagHingePosture.Status
				switch hinge.status {
				case .closed: status = .closed
				case .partiallyOpen: status = .partiallyOpen
				case .fullyOpen: status = .fullyOpen
				default: status = .unavailable
				}
				let next = ZagHingePosture(status: status, angleDegrees: hinge.angle.degrees)
				// Angle readings arrive continuously while folding; only a
				// change of posture needs to re-render the scene.
				if next.status != posture.status { posture = next }
			}
		} else {
			content
		}
		#else
		content
		#endif
	}
}

/// Places its content in the leading pane while a book-style fold is half
/// open, so it does not straddle the hinge.
private struct ZagLeadingPaneLayout: Layout {
	var gutter: CGFloat

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		guard let content = subviews.first else { return .zero }
		let width = proposal.width ?? content.sizeThatFits(.unspecified).width
		let size = content.sizeThatFits(ProposedViewSize(width: paneWidth(width), height: proposal.height))
		return CGSize(width: width, height: size.height)
	}

	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		subviews.first?.place(
			at: bounds.origin,
			anchor: .topLeading,
			proposal: ProposedViewSize(width: paneWidth(bounds.width), height: bounds.height)
		)
	}

	private func paneWidth(_ total: CGFloat) -> CGFloat {
		max(0, (total - gutter) / 2)
	}
}

private struct ZagFoldAvoidingModifier: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagHingePosture) private var posture
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		// Unaffected displays keep their layout untouched.
		if posture.isBent && horizontalSizeClass == .regular {
			GeometryReader { proxy in
				// A book-style fold runs top to bottom while the display is
				// wider than tall; held the other way the fold is horizontal
				// and top content already sits on one side of it.
				if proxy.size.width > proxy.size.height {
					ZagLeadingPaneLayout(gutter: 32) { content }
						.frame(maxHeight: .infinity, alignment: .top)
				} else {
					content
						.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
				}
			}
		} else {
			content
		}
	}
}

/// Floats a banner against the top of the scene, or against the bottom on a
/// folded display whose status bar and tab bar sit on a side edge.
private struct ZagFloatingBannerModifier<Banner: View>: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@ViewBuilder var banner: (Edge) -> Banner
	@Environment(\.zagHingePosture) private var posture
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@Environment(\.verticalSizeClass) private var verticalSizeClass
	@State private var safeArea = EdgeInsets()

	/// Only an upright, compact foldable display is measured; every other
	/// display keeps the top edge. Width-regular folds are handled by
	/// zagFoldAvoiding, and a height-compact window keeps its tab bar along
	/// the bottom.
	private var isMeasured: Bool {
		posture.status != .unavailable && horizontalSizeClass == .compact && verticalSizeClass == .regular
	}

	private var edge: Edge {
		// With the system chrome on a side edge, nothing reserves the top:
		// the title starts there, and the free bottom edge suits the banner.
		guard isMeasured, safeArea.top < max(safeArea.leading, safeArea.trailing) else { return .top }
		return .bottom
	}

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		content
			.background {
				if isMeasured {
					GeometryReader { proxy in
						Color.clear
							.onAppear { safeArea = proxy.safeAreaInsets }
							.onChange(of: proxy.safeAreaInsets) { safeArea = $0 }
					}
				}
			}
			.overlay(alignment: edge == .top ? .top : .bottom) { banner(edge) }
	}
}

extension View {
	/// Floats `banner` over the scene without resizing it. The banner is
	/// given the edge it sits against.
	func zagFloatingBanner<Banner: View>(@ViewBuilder _ banner: @escaping (Edge) -> Banner) -> some View {
		modifier(ZagFloatingBannerModifier(banner: banner))
	}

	/// Tracks the hinge for this scene. Apply once at each scene's root.
	func zagHingePostureReader() -> some View {
		modifier(ZagHingePostureReader())
	}

	/// Keeps floating content (such as the transfer banner) in one pane
	/// while the display is half folded. Use in an overlay that fills the
	/// scene, since it measures the space it is given.
	func zagFoldAvoiding() -> some View {
		modifier(ZagFoldAvoidingModifier())
	}

	/// On an expanded foldable display, lets the system move the tab bar and
	/// toolbar to the side edge (iOS 27.1). Elsewhere it changes nothing.
	@ViewBuilder
	func zagVerticalToolbar() -> some View {
		#if ZAG_FOLDABLE_SDK
		if #available(iOS 27.1, *) {
			self
				.toolbarVerticalBehavior(.automatic)
				.toolbarVerticalCompressionBehavior(.prefersTabBar)
		} else {
			self
		}
		#else
		self
		#endif
	}
}
