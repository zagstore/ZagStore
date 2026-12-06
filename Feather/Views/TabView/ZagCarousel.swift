import SwiftUI

/// The horizontal carousel geometry Games established and Today shares, so
/// the pages cannot drift apart: a column or card is as wide as the page
/// less its margins, cards sit `gap` apart, and only `margin - gap` points
/// of the next one show (10 on every device).
enum ZagCarousel {
	/// The page's side margin; every section's leading and trailing edge.
	static let margin: CGFloat = 20
	/// Between one card or column and the next.
	static let gap: CGFloat = 10

	/// A card or column for a page `width` wide.
	static func itemWidth(page width: CGFloat) -> CGFloat {
		max(width - margin * 2, 260)
	}
}

extension View {
	/// Cards settle at the leading margin after a swipe (iOS 17 and later).
	@ViewBuilder
	func zagCarouselSnapping() -> some View {
		if #available(iOS 17.0, *) {
			scrollTargetBehavior(.viewAligned)
		} else {
			self
		}
	}

	/// Marks the stack whose children `zagCarouselSnapping` aligns.
	@ViewBuilder
	func zagCarouselTargets() -> some View {
		if #available(iOS 17.0, *) {
			scrollTargetLayout()
		} else {
			self
		}
	}
}
