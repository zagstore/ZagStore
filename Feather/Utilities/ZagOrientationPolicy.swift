//
//  ZagOrientationPolicy.swift
//  Feather
//

import UIKit

/// The orientations a window may use. iPhone screens keep Zag Store's
/// portrait layout; a near-square iPhone display, such as the inner display
/// of a foldable like iPhone Duo, may rotate, and iPad may use any.
/// Info.plist declares landscape for iPhone so the system treats the app as
/// orientation-flexible; this policy narrows it per display.
enum ZagOrientationPolicy {
	/// Ordinary iPhone displays are 16:9 (1.78) or taller; a foldable's
	/// inner display is far squarer. The outer display of iPhone Duo is
	/// 1290 x 2796 (2.17) and stays portrait.
	static let squareDisplayAspectLimit: CGFloat = 1.6

	static func supportedOrientations(
		idiom: UIUserInterfaceIdiom,
		screenSize: CGSize
	) -> UIInterfaceOrientationMask {
		switch idiom {
		case .phone:
			let short = min(screenSize.width, screenSize.height)
			let long = max(screenSize.width, screenSize.height)
			guard short > 0, long / short < squareDisplayAspectLimit else { return .portrait }
			return .allButUpsideDown
		default:
			return .all
		}
	}

	static func supportedOrientations(for window: UIWindow?) -> UIInterfaceOrientationMask {
		let screenSize = window?.windowScene?.screen.bounds.size ?? .zero
		return supportedOrientations(idiom: UIDevice.current.userInterfaceIdiom, screenSize: screenSize)
	}

	/// A scene moved to a differently shaped display (folding or unfolding):
	/// ask UIKit to read the policy again for its windows.
	@MainActor
	static func sceneGeometryDidChange(_ windowScene: UIWindowScene) {
		for window in windowScene.windows {
			window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
		}
	}
}
