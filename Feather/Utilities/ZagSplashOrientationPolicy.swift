import Foundation
import CoreGraphics

/// Whether the animated splash may play in a scene. The animated splash is
/// portrait-only. On iPad portrait is requested while it plays, but the
/// system may decline (windowed multitasking, Stage Manager, iPadOS
/// windowing), so the splash plays only once the scene really is portrait and
/// is withdrawn, never rotated, if the scene turns landscape.
enum ZagSplashOrientationPolicy {
    enum SceneOrientation: Equatable {
        case portrait, landscape, unknown
    }

    enum Presentation: Equatable {
        /// Show the static launch frame (the system launch screen's image)
        /// while portrait is requested.
        case awaitingPortrait
        case animated
        /// End the splash; the app appears in the scene's own orientation.
        case skip
    }

    /// How long to wait for a requested rotation before skipping the splash.
    /// A system rotation takes about 0.4 s.
    static let portraitWait: TimeInterval = 0.8

    /// Upper bound for any splash path, including a stalled video or a
    /// rendering view that never lays out. The video is 5.04 s long.
    static let maximumDuration: TimeInterval = 12

    /// Portrait means an upright interface in a window that is at least as
    /// tall as it is wide. With no reported orientation, the shape decides.
    static func orientation(interfaceIsPortrait: Bool?, size: CGSize) -> SceneOrientation {
        guard size.width > 0, size.height > 0 else { return .unknown }
        let tall = size.height >= size.width
        switch interfaceIsPortrait {
        case .some(true): return tall ? .portrait : .landscape
        case .some(false): return .landscape
        case .none: return tall ? .portrait : .landscape
        }
    }

    /// The next presentation, given the current one. `requiresPortraitCheck`
    /// is false where Info.plist already makes every scene portrait (iPhone).
    static func next(_ current: Presentation, requiresPortraitCheck: Bool,
                     scene: SceneOrientation, waitExpired: Bool) -> Presentation {
        guard requiresPortraitCheck else { return current == .skip ? .skip : .animated }
        switch (current, scene) {
        case (.skip, _): return .skip
        case (.animated, .landscape): return .skip
        case (.animated, _): return .animated
        case (.awaitingPortrait, .portrait): return .animated
        case (.awaitingPortrait, _): return waitExpired ? .skip : .awaitingPortrait
        }
    }
}
