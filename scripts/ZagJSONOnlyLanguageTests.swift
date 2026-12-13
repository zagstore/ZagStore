import Foundation
@main struct Tests {
    static func main() {
        let name = "ZagStore.JSONLanguageTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        func check(_ condition: @autoclosure () -> Bool, _ name: String) {
            precondition(condition(), name); print("PASS: " + name)
        }
        check(ZagAppLanguage.available.count == 16 && !ZagAppLanguage.available.contains(.system), "16 concrete beta languages")
        check(ZagAppLanguage.initialize(defaults: defaults, preferredLanguages: ["bg-BG"]) == .bulgarian, "Fresh Bulgarian selection")
        check(defaults.string(forKey: ZagAppLanguage.preferenceKey) == "bg", "First launch saved")
        check(ZagAppLanguage.initialize(defaults: defaults, preferredLanguages: ["en-US"]) == .bulgarian, "Device language change does not replace choice")
        ZagAppLanguage.select(.englishUS, defaults: defaults)
        check(ZagAppLanguage.initialize(defaults: defaults, preferredLanguages: ["bg"]) == .englishUS, "Manual choice persists")
        defaults.set("system", forKey: ZagAppLanguage.preferenceKey)
        check(ZagAppLanguage.initialize(defaults: defaults, preferredLanguages: ["ko-KR"]) == .korean, "Legacy system preference migrated")
        defaults.removeObject(forKey: ZagAppLanguage.preferenceKey)
        check(ZagAppLanguage.initialize(defaults: defaults, preferredLanguages: ["ja-JP"]) == .englishUK, "Unsupported language uses UK English")
        check(ZagAppLanguage.resolve(.system, preferredLanguages: ["zh-Hant", "de-DE"]) == .german, "Unsupported Traditional Chinese follows preference order")
        check(ZagAppLanguage.resolve(.system, preferredLanguages: ["en-US"]) == .englishUS, "US English distinguished")
        check(ZagAppLanguage.resolve(.system, preferredLanguages: ["zh-Hans-CN"]) == .simplifiedChinese, "Simplified Chinese recognized")
        check(ZagAppLanguage.localized("Language", language: .bulgarian) == "Език", "Bundled Bulgarian JSON")
        check(ZagAppLanguage.localized("Language", language: .englishUK) == "Language", "English JSON isolated")
        check(ZagAppLanguage.localized("Language", language: .korean) == "언어", "Bundled Korean JSON")
        check(ZagAppLanguage.localized("__test_missing__", fallback: "Fallback", language: .bulgarian) == "Fallback", "Missing key fallback")
        check(ZagAppLanguage.formatted("Version \(11)") == "Version 11", "Legacy source interpolation")
    }
}
