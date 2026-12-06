import Foundation

/// The shared Magnifier URL scheme cannot prove TrollStore is installed.
/// Require explicit activation instead of claiming automatic detection.
enum ZagTrollStorePreference {
    static let key = "zagStore.trollStoreEnabled"
    static var supportedPlatform: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }
    static var enabled: Bool {
        supportedPlatform && UserDefaults.standard.bool(forKey: key)
    }
    static func allowsHandoff(enabled: Bool, signed: Bool, knownInstalled: Bool) -> Bool {
        enabled && !signed && !knownInstalled
    }
}
