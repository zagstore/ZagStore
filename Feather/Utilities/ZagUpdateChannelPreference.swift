import Foundation

/// The stored self-update channel. Stable is the default; Beta and Nightly
/// are opt-in. The value is shared with the Release Channel picker, which
/// writes "off" for Stable, "beta" or "nightly".
enum ZagUpdateChannelPreference {
    /// Unchanged key: existing installations keep their stored choice.
    static let key = "ZagStore.updatePreferences.betaChannel.placeholder"
    /// Stable, as the picker stores it.
    static let defaultValue = "off"
    /// Set once Beta stopped being the default for this installation.
    static let stableDefaultMigrationKey = "ZagStore.updatePreferences.stableDefault.v1"

    /// Runs once per installation. Up to Beta 9 an installation without a
    /// stored choice followed Beta, and the picker could not tell a chosen
    /// Beta from the default one, so both become Stable. Stable and Nightly
    /// are kept. Beta chosen after this has run is never changed again.
    static func migrateToStableDefaultIfNeeded(_ defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: stableDefaultMigrationKey) else { return }
        if (defaults.string(forKey: key) ?? "beta") == "beta" {
            defaults.set(defaultValue, forKey: key)
        }
        defaults.set(true, forKey: stableDefaultMigrationKey)
    }

    /// The stored value, after the one-time migration.
    static func stored(_ defaults: UserDefaults = .standard) -> String {
        migrateToStableDefaultIfNeeded(defaults)
        return defaults.string(forKey: key) ?? defaultValue
    }
}
