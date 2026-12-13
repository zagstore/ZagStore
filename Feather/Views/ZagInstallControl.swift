import SwiftUI

/// The App Store-style install control used by repository rows, Library
/// rows and App Updates rows. The row always shows this view in the same
/// place and only changes its `mode`; ZagInstallControlBody morphs between
/// pill and circle around the slot's fixed centre.
struct ZagInstallControl: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let mode: ZagInstallControlMode
	var tint: Color? = nil
	var fill: Color? = nil
	let action: () -> Void
	/// Exposed to VoiceOver as a custom action when cancellation is possible.
	var cancelAction: (() -> Void)? = nil

	@AppStorage("Feather.userTintColor") private var tintHex: String = "#3F8EF7"
	@Environment(\.colorScheme) private var colorScheme

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		ZagInstallControlBody(
			mode: mode,
			tint: tint ?? ZagWideGamutTint.color(hex: tintHex),
			fill: fill ?? (colorScheme == .dark ? Color(hex: "#1C1C1E") : Color(hex: "#EEEEF0")),
			action: action
		)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(Text(_accessibilityLabel))
		.accessibilityAddTraits(.isButton)
		.accessibilityAction { if mode.isInteractive { action() } }
		.modifier(CancelAccessibility(cancel: cancelAction))
		.onAppear { ZagMainThreadStallMonitor.shared.start() }
	}

	private var _accessibilityLabel: String {
		switch mode {
		case .pill(let pill): return pill.accessibilityLabel
		case .progress(let value, let glyph):
			let percent = ZagAppLanguage.counted("{0} percent", count: Int((min(1, max(0, value)) * 100).rounded()), fallback: "\(Int((min(1, max(0, value)) * 100).rounded())) percent")
			switch glyph {
			case .pause: return ZagAppLanguage.template("Downloading, {0}. Pause", arguments: [percent])
			case .stop: return ZagAppLanguage.template("Downloading, {0}. Stop", arguments: [percent])
			case .none: return ZagAppLanguage.template("Installing, {0}", arguments: [percent])
			}
		case .spinner: return ZagAppLanguage.localized("Preparing installation")
		}
	}
}

private struct CancelAccessibility: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let cancel: (() -> Void)?

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if let cancel {
			content.accessibilityAction(named: Text(verbatim: ZagAppLanguage.localized("Cancel Installation")), cancel)
		} else {
			content
		}
	}
}
