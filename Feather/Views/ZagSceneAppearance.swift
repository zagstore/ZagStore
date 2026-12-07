//
//  ZagSceneAppearance.swift
//  Feather
//

import SwiftUI
import UIKit

/// Applies the chosen interface style and tint to the window that hosts the
/// view. Each scene applies its own, so a second window (iPad multitasking,
/// or another window on a larger display) matches the first, and a change in
/// Appearance reaches every open window rather than only the key one.
private struct ZagSceneAppearance: UIViewRepresentable {
	var style: UIUserInterfaceStyle
	var tint: UIColor

	func makeUIView(context: Context) -> WindowReader {
		let view = WindowReader()
		view.isUserInteractionEnabled = false
		return view
	}

	func updateUIView(_ view: WindowReader, context: Context) {
		view.style = style
		view.tint = tint
		view.apply(animated: true)
	}

	final class WindowReader: UIView {
		var style: UIUserInterfaceStyle = .unspecified
		var tint: UIColor?

		override func didMoveToWindow() {
			super.didMoveToWindow()
			apply(animated: false)
		}

		func apply(animated: Bool) {
			guard let window else { return }
			if let tint, window.tintColor != tint {
				window.tintColor = tint
			}
			guard window.overrideUserInterfaceStyle != style else { return }
			guard animated else {
				window.overrideUserInterfaceStyle = style
				return
			}
			// Cross-fade the whole window into the new appearance, as
			// iOS Settings does when switching Light and Dark.
			UIView.transition(
				with: window,
				duration: 0.4,
				options: [.transitionCrossDissolve, .allowUserInteraction]
			) {
				window.overrideUserInterfaceStyle = self.style
			}
		}
	}
}

private struct ZagSceneAppearanceModifier: ViewModifier {
	@AppStorage("Feather.userInterfaceStyle")
	private var styleRaw: Int = UIUserInterfaceStyle.unspecified.rawValue

	@AppStorage("Feather.userTintColor")
	private var tintHex: String = "#3F8EF7"

	func body(content: Content) -> some View {
		content.background(
			ZagSceneAppearance(
				style: UIUserInterfaceStyle(rawValue: styleRaw) ?? .unspecified,
				tint: UIColor(Color(hex: tintHex))
			)
			.frame(width: 0, height: 0)
			.accessibilityHidden(true)
		)
	}
}

extension View {
	/// Keeps this scene's window in step with the Appearance settings.
	func zagSceneAppearance() -> some View {
		modifier(ZagSceneAppearanceModifier())
	}
}
