import SwiftUI

/// Native digit rolling for a changing count, shared by the Sources app count
/// and the update percentage. iOS 16 falls back to a short ease; Reduce Motion
/// replaces digits without rolling them.
struct ZagNumericTextTransition: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let value: Int
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	@ViewBuilder
	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if reduceMotion {
			content
		} else if #available(iOS 17.0, *) {
			content
				.contentTransition(.numericText(value: Double(value)))
				.animation(.snappy(duration: 0.35), value: value)
		} else {
			content
				.animation(.easeInOut(duration: 0.2), value: value)
		}
	}
}
