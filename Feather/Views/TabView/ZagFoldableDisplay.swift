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
	@State private var posture = ZagHingePosture()

	func body(content: Content) -> some View {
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
	@Environment(\.zagHingePosture) private var posture
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass

	func body(content: Content) -> some View {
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

extension View {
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
