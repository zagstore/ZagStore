import Foundation
@main struct Tests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let base = root.appendingPathComponent("bg.json")
        let data = Data(#"{"Settings":"Настройки","Apps":"Приложения","%lld Apps":{"variations":{"plural":{"one":"%lld приложение","other":"%lld приложения"}}},"URL":"https://example.org","Missing":null}"#.utf8)
        try data.write(to: base)
        let english = root.appendingPathComponent("en-GB.json")
        try Data(#"{"Settings":"Settings","Missing":"Missing","%lld Apps":{"variations":{"plural":{"other":"%lld Apps"}}}}"#.utf8).write(to: english)
        let store = ZagPersonalTranslations(directory: root.appendingPathComponent("overrides"), defaultsURL: { $0 == "en-GB" ? english : base })
        func require(_ condition: Bool, _ name: String) { precondition(condition, name); print("PASS: \(name)") }
        let empty = try store.export(language: "bg")
        require(try ZagPersonalTranslations.decode(empty)["Settings"] as? String == "Настройки", "Default export")
        require(try store.install(Data(#"{"Settings":"Предпочитания"}"#.utf8), language: "bg") == 1, "Install ordinary wording")
        require(store.override("Settings", language: "bg") == "Предпочитания", "Override lookup")
        let exported = try store.export(language: "bg")
        require(try ZagPersonalTranslations.decode(exported)["Settings"] as? String == "Предпочитания", "Export includes personal wording")
        require(try store.install(exported, language: "bg") == 1, "Full JSON round-trip preserves plurals")
        for invalid in [#"{"Settings":"X","Settings":"Y"}"#, #"{"Settings":"X","Unknown":"Y"}"#, #"{"Settings":"%@"}"#, #"{"URL":"Other"}"#, #"{"%lld Apps":"bad"}"#, #"{"Settings":"\u0000"}"#] {
            do { _ = try store.install(Data(invalid.utf8), language: "bg"); fatalError("Accepted invalid input") } catch { }
            require(store.override("Settings", language: "bg") == "Предпочитания", "Invalid import preserves previous wording")
        }
        let reopened = ZagPersonalTranslations(directory: root.appendingPathComponent("overrides"), defaultsURL: { $0 == "en-GB" ? english : base })
        require(reopened.override("Settings", language: "bg") == "Предпочитания", "Persists across new store instance")
        try reopened.reload(language: "bg")
        require(reopened.override("Settings", language: "bg") == "Предпочитания", "Reload preserves wording")
        try reopened.restore(language: "bg")
        require(reopened.override("Settings", language: "bg") == nil, "Restore default wording")
        require(try reopened.install(Data(#"{"Missing":"Липсва"}"#.utf8), language: "bg") == 1, "Missing plain wording is editable")
        require(reopened.override("Missing", language: "bg") == "Липсва", "Missing wording lookup")
        try reopened.reload(language: "bg")
        require(reopened.override("Missing", language: "bg") == "Липсва", "Missing wording persists")
        let schema = String(repeating: "a", count: 64)
        let digest = String(repeating: "b", count: 64)
        require(reopened.resolved("Settings", language: "bg", schema: schema) == "Настройки", "Bundled JSON lookup")
        require(try reopened.installOfficial(Data(#"{"Settings":"Официални настройки","Missing":"Официално"}"#.utf8), language: "bg", revision: 1, schema: schema, digest: digest, updatedAt: Date()), "Install verified official wording")
        require(reopened.resolved("Settings", language: "bg", schema: schema) == "Официални настройки", "Official wording precedes bundle")
        require(reopened.resolved("Missing", language: "bg", schema: schema) == "Липсва", "Personal wording precedes official")
        require(reopened.resolved("Settings", language: "bg", schema: String(repeating: "c", count: 64)) == "Настройки", "Incompatible schema falls back to bundle")
        let officialExport = try reopened.export(language: "bg", schema: schema)
        require(try ZagPersonalTranslations.decode(officialExport)["Settings"] as? String == "Официални настройки", "Export includes official layer")
        require(try reopened.install(officialExport, language: "bg", schema: schema) == 1, "Round-trip does not turn official wording into personal overrides")
        for bad in [#"{"Unknown":"bad"}"#, #"{"Settings":"%@"}"#, #"{"Settings":"bad","Settings":"again"}"#] {
            do { _ = try reopened.installOfficial(Data(bad.utf8), language: "bg", revision: 2, schema: schema, digest: digest, updatedAt: Date()); fatalError("Accepted invalid official wording") } catch { }
            require(reopened.resolved("Settings", language: "bg", schema: schema) == "Официални настройки", "Invalid official pack retains prior working data")
        }
        require(try reopened.installOfficial(Data(#"{"Settings":"Нови настройки"}"#.utf8), language: "bg", revision: 2, schema: schema, digest: String(repeating: "c", count: 64), updatedAt: Date()), "Higher official revision installed")
        do { _ = try reopened.installOfficial(Data(#"{"Settings":"Стари настройки"}"#.utf8), language: "bg", revision: 1, schema: schema, digest: digest, updatedAt: Date()); fatalError("Rollback accepted") } catch { }
        let final = ZagPersonalTranslations(directory: root.appendingPathComponent("overrides"), defaultsURL: { $0 == "en-GB" ? english : base })
        require(final.resolved("Settings", language: "bg", schema: schema) == "Нови настройки", "Official update persists across store instances")
        require(final.resolved("Missing", language: "bg", schema: schema) == "Липсва", "Personal corrections survive official update")
        require(ZagTranslationPlural.category(1, language: "bg") == "one" && ZagTranslationPlural.category(21, language: "bg") == "other", "Bulgarian integer plurals")
        require(ZagTranslationPlural.category(1, language: "ko") == "other", "Korean integer plurals")
        require(ZagTranslationPlural.category(22, language: "ru") == "few" && ZagTranslationPlural.category(11, language: "ru") == "many", "Russian integer plurals")
        require(ZagTranslationPlural.category(2, language: "ar") == "two", "Arabic integer plurals")
        require(ZagTranslationPlural.category(Int.min, language: "pl") == "many", "Extreme negative integer safe")
        for _ in 0..<20 {
            require(final.resolved("Settings", language: "bg", schema: schema) == "Нови настройки", "Bulgarian remains Bulgarian")
            require(final.resolved("Settings", language: "en-GB", schema: schema) == "Settings", "English remains English after Bulgarian lookup")
        }
        require(final.bundled("Settings", language: "en-GB") == "Settings", "Fallback reads bundled English, not personal or official wording")
        print("SUCCESS: Personal translation store tests passed")
    }
}
