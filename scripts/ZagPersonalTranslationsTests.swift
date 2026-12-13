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
        try Data(#"{"Missing":"Missing","%lld Apps":{"variations":{"plural":{"other":"%lld Apps"}}}}"#.utf8).write(to: english)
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
        print("SUCCESS: Personal translation store tests passed")
    }
}
