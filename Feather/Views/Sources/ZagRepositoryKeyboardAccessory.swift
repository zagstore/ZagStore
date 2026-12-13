import SwiftUI
import UIKit

/// Shortcuts that float above the URL keyboard for repository addresses.
/// Text goes in through the focused field, so it lands at the cursor and
/// replaces a selection, like typed text, in any keyboard language.
///
/// Paste is an ordinary button with the system clipboard glyph. The SwiftUI
/// PasteButton (UIPasteControl) drew as an empty tinted rectangle here on
/// device, so it is not used.
struct ZagRepositoryKeyboardAccessory: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let tint: Color
	let done: () -> Void

	@State private var canPaste = UIPasteboard.general.hasStrings

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		HStack(spacing: 6) {
			key("https://")
			key(".com")
			key(".json")
			Button(action: paste) {
				Image(systemName: "doc.on.clipboard")
					.font(.system(size: 16, weight: .semibold))
					.foregroundStyle(canPaste ? Color.primary : Color.secondary)
					.frame(width: 44, height: 36)
			}
			.buttonStyle(ZagKeyCapStyle())
			.disabled(!canPaste)
			.accessibilityLabel(ZagAppLanguage.localized("Paste"))
			Button(action: done) {
				Text(verbatim: ZagAppLanguage.localized("Done"))
					.font(.system(size: 16, weight: .semibold))
					.foregroundStyle(tint)
					.padding(.horizontal, 10)
					.frame(height: 36)
			}
			.buttonStyle(.plain)
		}
		.padding(6)
		.modifier(ZagAccessoryBackground())
		.fixedSize()
		.frame(maxWidth: .infinity)
		.onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
			canPaste = UIPasteboard.general.hasStrings
		}
		.onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
			canPaste = UIPasteboard.general.hasStrings
		}
	}

	private func key(_ text: String) -> some View {
		Button {
			Self.insert(text)
		} label: {
			Text(text)
				.font(.system(size: 16, weight: .medium))
				.foregroundStyle(.primary)
				.lineLimit(1)
				.padding(.horizontal, 10)
				.frame(minWidth: 44, minHeight: 36)
		}
		.buttonStyle(ZagKeyCapStyle())
		.accessibilityLabel(text == "https://" ? ZagAppLanguage.localized("Insert https colon slash slash") : ZagAppLanguage.template("Insert {0}", arguments: [String(describing: text)]))
	}

	private func paste() {
		guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
			  !text.isEmpty else { return }
		Self.insert(text)
	}

	static func insert(_ text: String) {
		UIApplication.shared.sendAction(#selector(UIKeyInput.insertText(_:)), to: nil, from: text as NSString, for: nil)
	}
}

/// Native glass on iOS 26, a material capsule before it.
private struct ZagAccessoryBackground: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if #available(iOS 26.0, *) {
			content.glassEffect(.regular, in: Capsule())
		} else {
			content
				.background(.regularMaterial, in: Capsule())
				.shadow(color: .black.opacity(0.12), radius: 8, y: 2)
		}
	}
}

/// A keyboard key: the system key colours and shadow, darker while pressed.
private struct ZagKeyCapStyle: ButtonStyle {
	private static let face = Color(uiColor: UIColor { traits in
		traits.userInterfaceStyle == .dark ? UIColor(white: 0.42, alpha: 0.85) : .white
	})
	private static let pressed = Color(uiColor: UIColor { traits in
		traits.userInterfaceStyle == .dark ? UIColor(white: 0.30, alpha: 0.9) : UIColor(white: 0.82, alpha: 1)
	})

	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.background(configuration.isPressed ? Self.pressed : Self.face,
						in: Capsule())
			.shadow(color: .black.opacity(0.22), radius: 0, x: 0, y: 1)
	}
}
