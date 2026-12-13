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
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for (days, en, bg) in [(0, "Today", "Днес"), (1, "1 Day Ago", "Преди 1 ден"), (2, "2 Days Ago", "Преди 2 дни"), (3, "3 Days Ago", "Преди 3 дни")] {
            let date = calendar.date(byAdding: .day, value: -days, to: now)!
            check(ZagAppLanguage.rowDate(date, now: now, calendar: calendar, language: .englishUK) == en, "English relative date \(days)")
            check(ZagAppLanguage.rowDate(date, now: now, calendar: calendar, language: .bulgarian) == bg, "Bulgarian relative date \(days)")
        }
        check(ZagAppLanguage.expiryLabel(now.addingTimeInterval(1), now: now, language: .englishUK) == "1 day", "Round positive expiry up")
        check(ZagAppLanguage.expiryLabel(now.addingTimeInterval(285 * 86400), now: now, language: .englishUK) == "285 days", "English expiry count")
        check(ZagAppLanguage.expiryLabel(now.addingTimeInterval(285 * 86400), now: now, language: .bulgarian) == "285 дни", "Bulgarian expiry count")
        check(ZagAppLanguage.expiryLabel(now, now: now, language: .bulgarian) == ZagAppLanguage.localized("Expired", language: .bulgarian), "Expired uses JSON")
        check(ZagAppLanguage.localized("Manage", language: .bulgarian) != "Manage", "Manage uses JSON")
        check(ZagAppLanguage.localized("Open", language: .bulgarian) != "Open", "Open uses JSON")
        check(ZagAppLanguage.localized("Update", language: .bulgarian) != "Update", "Update uses JSON")
        check(ZagAppLanguage.formatted("Version \(11)") == "Version 11", "Legacy source interpolation")
    }
}
