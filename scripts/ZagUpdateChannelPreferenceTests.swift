import Foundation

// Stable as the default self-update channel, and the one-time move of
// existing Beta installations to it. Each "launch" opens the same defaults
// suite again, as a new process would.

@main
struct ZagUpdateChannelPreferenceTests {
    static var failures = 0

    static func check(_ condition: Bool, _ name: String) {
        print((condition ? "PASS  " : "FAIL  ") + name)
        if !condition { failures += 1 }
    }

    /// As UpdateChannel.selected resolves the stored value.
    static func channel(_ defaults: UserDefaults) -> String {
        let value = ZagUpdateChannelPreference.stored(defaults)
        return ["stable", "beta", "nightly"].contains(value) ? value : "stable"
    }

    static func launch(_ suite: String) -> UserDefaults {
        let defaults = UserDefaults(suiteName: suite)!
        ZagUpdateChannelPreference.migrateToStableDefaultIfNeeded(defaults)
        return defaults
    }

    static func installation(_ name: String, _ prepare: (UserDefaults) -> Void) -> String {
        let suite = "zag.channel-test." + name + "." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        prepare(defaults)
        return suite
    }

    static func main() {
        let key = ZagUpdateChannelPreference.key
        let marker = ZagUpdateChannelPreference.stableDefaultMigrationKey
        check(key == "ZagStore.updatePreferences.betaChannel.placeholder", "the stored preference keeps its existing key")
        check(ZagUpdateChannelPreference.defaultValue == "off", "the default is Stable, stored as the picker stores it")

        // Fresh installation.
        let fresh = installation("fresh") { _ in }
        var d = launch(fresh)
        check(channel(d) == "stable" && d.string(forKey: key) == "off", "a fresh installation uses Stable")
        check(d.bool(forKey: marker), "a fresh installation never migrates again")

        // Beta 9 installation that never chose (Beta was the default).
        let unset = installation("beta9-default") { $0.set("keep", forKey: "unrelated.setting") }
        d = launch(unset)
        check(channel(d) == "stable", "Beta 9 on the default Beta channel moves to Stable")
        check(d.string(forKey: "unrelated.setting") == "keep", "unrelated preferences are untouched")

        // Beta 9 installation with Beta stored.
        let beta = installation("beta9-beta") { $0.set("beta", forKey: key) }
        d = launch(beta)
        check(channel(d) == "stable" && d.string(forKey: key) == "off", "Beta 9 with Beta stored moves to Stable once")

        // Existing Stable and Nightly choices.
        let stable = installation("stable") { $0.set("off", forKey: key) }
        check(channel(launch(stable)) == "stable" && launch(stable).string(forKey: key) == "off", "an existing Stable choice is kept")
        let nightly = installation("nightly") { $0.set("nightly", forKey: key) }
        check(channel(launch(nightly)) == "nightly", "an existing Nightly choice is kept")

        // Beta chosen after the migration survives launches and updates.
        d = launch(beta)
        d.set("beta", forKey: key)
        for _ in 0..<3 { d = launch(beta) }
        check(channel(d) == "beta", "Beta chosen afterwards survives later launches")
        check(channel(launch(beta)) == "beta", "Beta chosen afterwards survives a later update of the app")

        // Back to Stable, then relaunch.
        d.set("off", forKey: key)
        check(channel(launch(beta)) == "stable", "Stable chosen again is kept")

        // Reading the channel performs the migration even before launch code.
        let early = installation("early-read") { $0.set("beta", forKey: key) }
        check(channel(UserDefaults(suiteName: early)!) == "stable", "the first read of the channel already sees the migration")

        for suite in [fresh, unset, beta, stable, nightly, early] {
            UserDefaults(suiteName: suite)!.removePersistentDomain(forName: suite)
        }
        if failures > 0 { print("FAIL: \(failures) update channel check(s)"); exit(1) }
        print("SUCCESS: update channel preference checks passed")
    }
}
