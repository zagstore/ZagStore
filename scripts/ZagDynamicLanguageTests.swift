import Foundation
import CryptoKit

// Acceptance tests for dynamic over-the-air languages. Everything runs against
// local fixtures signed with a throwaway key; nothing touches the network.
@main struct DynamicLanguageTests {
    nonisolated(unsafe) static var failures = 0
    static func check(_ condition: Bool, _ name: String) {
        if condition { print("PASS: " + name) } else { print("FAIL: " + name); failures += 1 }
    }
    static func refuses(_ name: String, _ expected: ZagLanguageCatalogue.Failure? = nil, _ body: () throws -> Void) {
        do { try body(); check(false, name) }
        catch let failure as ZagLanguageCatalogue.Failure where expected != nil { check(failure == expected, name + " (\(failure))") }
        catch { check(expected == nil, name + " (\(error))") }
    }
    static func refusesAsync(_ name: String, _ body: () async throws -> Void) async {
        do { try await body(); check(false, name) } catch { check(true, name) }
    }

    // MARK: Fixtures

    static let key = Curve25519.Signing.PrivateKey()
    static let rogue = Curve25519.Signing.PrivateKey()
    static let keys = ["zag-test": key.publicKey.rawRepresentation]
    static let now = Date()
    static func stamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f.string(from: date)
    }
    static func json(_ object: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    static func envelope(_ payload: Data, domain: Data, signer: Curve25519.Signing.PrivateKey = key, keyID: String = "zag-test") -> Data {
        json(["keyID": keyID, "payload": payload.base64EncodedString(),
              "signature": try! signer.signature(for: domain + payload).base64EncodedString()])
    }
    static func entry(_ id: String, _ native: String, _ english: String, _ region: String?, _ direction: String = "ltr",
                      _ plural: String = "one", completeness: Any = 80, contributors: [[String: String]] = []) -> [String: Any] {
        var e: [String: Any] = ["id": id, "nativeName": native, "englishName": english, "direction": direction,
                                "plural": plural, "completeness": completeness]
        if let region { e["region"] = region }
        if !contributors.isEmpty { e["contributors"] = contributors }
        return e
    }
    static func cataloguePayload(_ revision: Int, _ languages: [[String: Any]], schema: String,
                                 issued: Date = now.addingTimeInterval(-60), expires: Date = now.addingTimeInterval(7 * 86_400),
                                 version: Int = 1, extra: [String: Any] = [:]) -> Data {
        var root: [String: Any] = ["schemaVersion": version, "kind": "zagstore-language-catalogue", "schema": schema,
                                   "revision": revision, "issuedAt": stamp(issued), "expiresAt": stamp(expires), "languages": languages]
        for (k, v) in extra { root[k] = v }
        return json(root)
    }
    static func catalogue(_ revision: Int, _ languages: [[String: Any]], schema: String, signer: Curve25519.Signing.PrivateKey = key,
                          issued: Date = now.addingTimeInterval(-60), expires: Date = now.addingTimeInterval(7 * 86_400),
                          version: Int = 1, extra: [String: Any] = [:]) -> Data {
        envelope(cataloguePayload(revision, languages, schema: schema, issued: issued, expires: expires, version: version, extra: extra),
                 domain: ZagLanguageCatalogue.domain, signer: signer)
    }
    static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func manifest(_ language: String, revision: Int, pack: Data, schema: String,
                         signer: Curve25519.Signing.PrivateKey = key) -> Data {
        let body = json(["schemaVersion": 1, "language": language, "schema": schema, "revision": revision,
                         "sha256": sha(pack), "byteCount": pack.count,
                         "updatedAt": stamp(now.addingTimeInterval(-60)), "expiresAt": stamp(now.addingTimeInterval(20 * 86_400))])
        return envelope(body, domain: ZagTranslationManifest.domain, signer: signer)
    }

    final class Server: @unchecked Sendable {
        var files: [String: Data] = [:]
        var offline = false
        var requests: [String] = []
        func fetch(_ url: URL, _ limit: Int) async throws -> Data {
            requests.append(url.absoluteString)
            if offline { throw URLError(.notConnectedToInternet) }
            guard let data = files[url.absoluteString] else { throw URLError(.networkConnectionLost) }
            guard data.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
            return data
        }
    }

    // MARK: Run

    static func main() async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("zag-dynamic-languages-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: work) }
        let suite = "zag-dynamic-languages-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func boot() {
            // A cold start: fresh objects reading only what is on disk.
            ZagLanguageRegistry.shared = ZagLanguageRegistry(directory: work.appendingPathComponent("Languages"), keys: keys)
            ZagPersonalTranslations.shared = ZagPersonalTranslations(directory: work.appendingPathComponent("Translations"))
        }
        boot()
        guard let schema = ZagAppLanguage.translationSchema else { fatalError("bundled UK English defaults are missing") }
        let server = Server()
        let feed = ZagLanguageFeed { url, limit in try await server.fetch(url, limit) }
        func publish(_ data: Data) { server.files[feed.catalogueURL(schema: schema).absoluteString] = data }
        func publishPack(_ language: String, revision: Int, _ wording: [String: String],
                         signer: Curve25519.Signing.PrivateKey = key, corrupt: Bool = false, drop: Bool = false) {
            let pack = json(wording)
            let dir = feed.languageURL(language, schema: schema)
            server.files[dir.appendingPathComponent("manifest.json").absoluteString] = manifest(language, revision: revision, pack: pack, schema: schema, signer: signer)
            var served = pack
            if corrupt { served[served.count / 2] ^= 0x01 }
            server.files[dir.appendingPathComponent(sha(pack) + ".json").absoluteString] = drop ? nil : served
        }
        func install(_ language: String) async throws {
            try await feed.install(language, registry: .shared, translations: .shared, schema: schema, keys: keys)
        }
        let bundleFiles = try FileManager.default.contentsOfDirectory(at: Bundle.main.resourceURL!, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("ZagTranslationDefaults-") }
        let bundledBefore = Dictionary(uniqueKeysWithValues: try bundleFiles.map { ($0.lastPathComponent, sha(try Data(contentsOf: $0))) })

        // MARK: Backward compatibility of the 16 bundled languages
        let legacy: [(String, String)] = [("en-GB", "English (UK)"), ("en-US", "English (US)"), ("bg", "Български"), ("ar", "العربية"),
            ("cs", "Čeština"), ("de", "Deutsch"), ("es", "Español"), ("fr", "Français"), ("id", "Bahasa Indonesia"), ("it", "Italiano"),
            ("ko", "한국어"), ("pl", "Polski"), ("ru", "Русский"), ("tr", "Türkçe"), ("vi", "Tiếng Việt"), ("zh-Hans", "中文（简体）")]
        check(ZagAppLanguage.available.map(\.rawValue) == legacy.map(\.0), "16 bundled identifiers unchanged and in order")
        check(ZagAppLanguage.available.map(\.nativeName) == legacy.map(\.1), "Bundled native names unchanged")
        check(ZagAppLanguage.arabic.isRightToLeft && ZagAppLanguage.available.filter(\.isRightToLeft) == [.arabic], "Only Arabic is RTL among bundled languages")
        check(ZagAppLanguage(rawValue: "system") == .system && ZagAppLanguage.defaultLanguage == .englishUK, "System Default and UK English default retained")
        let legacyPlural: [(String, Int, String)] = [("bg", 21, "other"), ("ko", 1, "other"), ("ru", 22, "few"), ("ru", 11, "many"),
            ("ar", 2, "two"), ("ar", 0, "zero"), ("pl", Int.min, "many"), ("cs", 3, "few"), ("fr", 0, "one"), ("fr", 2_000_000, "many"),
            ("es", 1_000_000, "many"), ("it", 0, "other"), ("de", 1, "one"), ("zh-Hans", 1, "other"), ("xx-unknown", 1, "one")]
        check(legacyPlural.allSatisfy { ZagTranslationPlural.category($0.1, language: $0.0) == $0.2 }, "Bundled plural rules unchanged")

        // Existing preference and personal correction, set before any discovery.
        defaults.set("bg", forKey: ZagAppLanguage.preferenceKey)
        try ZagPersonalTranslations.shared.install(Data(#"{"Language":"Език (лично)"}"#.utf8), language: "bg", schema: schema)
        check(ZagAppLanguage.localized("Language", language: .bulgarian) == "Език (лично)", "Personal Bulgarian correction in effect")

        // MARK: Discovery
        check(!ZagLanguageRegistry.builtInIDs.contains("pt-BR") && ZagAppLanguage(rawValue: "pt-BR") == nil
              && !bundleFiles.contains { $0.lastPathComponent.contains("pt-BR") }, "pt-BR is absent from the compiled language list and bundle")
        let credits = [["name": "Ana Souza", "role": "translator"], ["name": "Bruno Lima", "role": "reviewer"]]
        let r1: [[String: Any]] = [
            entry("pt-BR", "Português (Brasil)", "Portuguese (Brazil)", "BR", "ltr", "french", completeness: 80, contributors: credits),
            entry("he", "עברית", "Hebrew", "IL", "rtl", "hebrew", completeness: 40),
            entry("uk", "Українська", "Ukrainian", "UA", "ltr", "east-slavic", completeness: 60),
            entry("sw", "Kiswahili", "Swahili", "KE", "ltr", "one", completeness: 10),
            entry("bg", "Hacked", "Bulgarian", "BG", "ltr", "one", completeness: 1),           // may never redefine a bundled language
            entry("eo", "Esperanto", "Esperanto", nil, "ltr", "future-family", completeness: 5), // needs an app update
        ]
        publish(catalogue(1, r1, schema: schema))
        check(ZagAppLanguage.downloadable().isEmpty, "Nothing offered before the catalogue is fetched")
        check(try await feed.refreshCatalogue(registry: .shared, schema: schema), "Signed catalogue accepted without restart")
        check(ZagAppLanguage.downloadable().map(\.rawValue) == ["pt-BR", "he", "uk", "sw"], "New languages appear for initial download")
        check(ZagAppLanguage.available.count == 16, "Offered languages are not selectable until downloaded")
        check(ZagAppLanguage.bulgarian.nativeName == "Български", "Catalogue cannot redefine a bundled language")
        check(ZagAppLanguage(rawValue: "eo") == nil, "Unknown plural family is skipped until an app update")
        ZagAppLanguage.select(ZagAppLanguage(rawValue: "pt-BR")!, defaults: defaults)
        check(defaults.string(forKey: ZagAppLanguage.preferenceKey) == "bg", "An undownloaded language cannot be selected")

        // MARK: Pack download failures leave nothing behind
        let ptWording = ["Language": "Idioma", "Cancel": "Cancelar",
                         "{0} days [plural:one]": "{0} dia", "{0} days [plural:many]": "{0} de dias", "{0} days [plural:other]": "{0} dias"]
        publishPack("pt-BR", revision: 1, ptWording, drop: true)
        await refusesAsync("Interrupted pack download refused") { try await install("pt-BR") }
        publishPack("pt-BR", revision: 1, ptWording, corrupt: true)
        await refusesAsync("Corrupted pack refused") { try await install("pt-BR") }
        publishPack("pt-BR", revision: 1, ptWording, signer: rogue)
        await refusesAsync("Pack manifest with an invalid signature refused") { try await install("pt-BR") }
        publishPack("pt-BR", revision: 1, ["Language": "Idioma\u{202E}"])
        await refusesAsync("Pack with a bidirectional override refused") { try await install("pt-BR") }
        publishPack("pt-BR", revision: 1, ["Language": "Idioma", "%@ apps": "%@ apps"])
        await refusesAsync("Pack with a format specifier refused") { try await install("pt-BR") }
        check(!ZagLanguageRegistry.shared.isInstalled("pt-BR") && ZagPersonalTranslations.shared.officialInfo(language: "pt-BR") == nil,
              "Failed downloads install nothing")
        await refusesAsync("A language absent from the catalogue cannot be installed") { try await install("ja") }

        // MARK: Successful download, name, flag, selection, rendering
        publishPack("pt-BR", revision: 1, ptWording)
        try await install("pt-BR")
        let pt = ZagAppLanguage(rawValue: "pt-BR")!
        check(ZagAppLanguage.available.contains(pt) && !ZagAppLanguage.downloadable().contains(pt), "Downloaded language becomes selectable")
        check(pt.nativeName == "Português (Brasil)", "Correct native name")
        check(pt.descriptor?.region == "BR" && ZagLanguageFlagArtwork.regions.contains("BR"), "Compiled Brazilian flag selected by region")
        check(!ZagLanguageFlagArtwork.regions.contains("KE"), "Region without compiled artwork falls back to the globe")
        check(pt.descriptor?.contributors.map(\.name) == ["Ana Souza", "Bruno Lima"] && pt.descriptor?.completeness == 80, "Credits and completeness recorded")
        check(defaults.string(forKey: ZagAppLanguage.preferenceKey) == "bg"
              && ZagAppLanguage.localized("Language", language: .bulgarian) == "Език (лично)", "Existing preference and correction untouched by downloads")
        ZagAppLanguage.select(pt, defaults: defaults)
        let selected = ZagAppLanguage.preference(defaults: defaults)
        check(selected == pt, "Downloaded language selected")
        check(ZagAppLanguage.localized("Language", language: selected) == "Idioma", "Application renders in the new language")
        check(ZagAppLanguage.localized("Today", language: selected) == "Today", "Missing wording falls back to UK English")

        // MARK: Regional formatting and pluralisation
        check(pt.locale.identifier == "pt-BR", "Regional locale")
        check(1_234_567.formatted(.number.locale(pt.locale)) == "1.234.567", "Brazilian number grouping")
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let december = utc.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 12))!
        check(ZagAppLanguage.calendarDate(december, language: pt).contains("dez"), "Brazilian month name")
        check(ZagAppLanguage.counted("{0} days", count: 1, language: pt, fallback: "") == "1 dia"
              && ZagAppLanguage.counted("{0} days", count: 0, language: pt, fallback: "") == "0 dia"
              && ZagAppLanguage.counted("{0} days", count: 5, language: pt, fallback: "") == "5 dias"
              && ZagAppLanguage.counted("{0} days", count: 1_000_000, language: pt, fallback: "") == "1.000.000 de dias", "French-family plurals")
        publishPack("uk", revision: 1, ["Language": "Мова", "{0} days [plural:one]": "{0} день", "{0} days [plural:few]": "{0} дні", "{0} days [plural:many]": "{0} днів"])
        try await install("uk")
        let uk = ZagAppLanguage(rawValue: "uk")!
        let ukDays = [1, 3, 5, 11, 21, 22, 25].map { ZagAppLanguage.counted("{0} days", count: $0, language: uk, fallback: "") }
        check(ukDays == ["1 день", "3 дні", "5 днів", "11 днів", "21 день", "22 дні", "25 днів"], "East Slavic plurals for Ukrainian")
        publishPack("he", revision: 1, ["Language": "שפה", "{0} days [plural:one]": "יום {0}", "{0} days [plural:two]": "{0} יומיים", "{0} days [plural:other]": "{0} ימים"])
        try await install("he")
        let he = ZagAppLanguage(rawValue: "he")!
        check(he.isRightToLeft && he.descriptor?.region == "IL" && ZagLanguageFlagArtwork.regions.contains("IL"), "Hebrew is right-to-left with a compiled flag")
        check(ZagAppLanguage.counted("{0} days", count: 2, language: he, fallback: "") == "2 יומיים"
              && ZagAppLanguage.localized("Language", language: he) == "שפה", "Hebrew dual plural and wording")
        check(!pt.isRightToLeft && !uk.isRightToLeft, "Left-to-right languages stay left-to-right")

        // MARK: Personal JSON for a downloaded language
        let exported = try ZagPersonalTranslations.decode(ZagPersonalTranslations.shared.export(language: "pt-BR", schema: schema))
        check(exported["Language"] as? String == "Idioma" && exported["Today"] is NSNull && exported.count > 2_000, "Export uses the full key set with official wording")
        try ZagPersonalTranslations.shared.install(Data(#"{"Today":"Hoje","Language":null}"#.utf8), language: "pt-BR", schema: schema)
        check(ZagAppLanguage.localized("Today", language: pt) == "Hoje" && ZagAppLanguage.localized("Language", language: pt) == "Idioma", "Personal correction imported")
        refuses("Unsafe personal wording refused") { try ZagPersonalTranslations.shared.install(Data("{\"Today\":\"Ho\u{200B}je\"}".utf8), language: "pt-BR", schema: schema) }
        refuses("Unknown personal key refused") { try ZagPersonalTranslations.shared.install(Data(#"{"__not_a_key__":"x"}"#.utf8), language: "pt-BR", schema: schema) }

        // MARK: Restart and offline
        boot()
        check(ZagAppLanguage.initialize(defaults: defaults, preferredLanguages: ["en-GB"]) == pt, "Selection preserved across restart")
        check(ZagAppLanguage.localized("Language", language: pt) == "Idioma" && ZagAppLanguage.localized("Today", language: pt) == "Hoje", "Wording and correction preserved across restart")
        check(ZagAppLanguage.localized("Language", language: .bulgarian) == "Език (лично)", "Bulgarian correction preserved across restart")
        server.offline = true
        await refusesAsync("Offline catalogue refresh fails safely") { try await feed.refreshCatalogue(registry: .shared, schema: schema) }
        await refusesAsync("Offline pack download fails safely") { try await install("sw") }
        boot()
        check(ZagAppLanguage.initialize(defaults: defaults) == pt && ZagAppLanguage.localized("Language", language: pt) == "Idioma", "Works offline after restart")
        let later = now.addingTimeInterval(40 * 86_400)
        check(ZagLanguageRegistry.shared.offered(now: later).isEmpty && ZagLanguageRegistry.shared.isInstalled("pt-BR"),
              "Expired catalogue offers nothing; installed languages remain")
        server.offline = false

        // MARK: Revision protection and removed languages
        check(try ZagLanguageRegistry.shared.accept(catalogue(1, r1, schema: schema)) == false, "Same catalogue is idempotent")
        let r2 = [entry("he", "עברית", "Hebrew", "IL", "rtl", "hebrew", completeness: 45),
                  entry("uk", "Українська", "Ukrainian", "UA", "ltr", "east-slavic", completeness: 90),
                  entry("sw", "Kiswahili", "Swahili", "KE", "ltr", "one", completeness: 10)]
        publish(catalogue(2, r2, schema: schema))
        check(try await feed.refreshCatalogue(registry: .shared, schema: schema), "Newer catalogue accepted")
        check(ZagLanguageRegistry.shared.isInstalled("pt-BR") && !ZagLanguageRegistry.shared.isStillOffered("pt-BR")
              && ZagAppLanguage.available.contains(pt) && ZagAppLanguage.localized("Language", language: pt) == "Idioma",
              "Language removed remotely stays installed and usable")
        check(uk.descriptor?.completeness == 90, "Installed metadata refreshed by a newer catalogue")
        refuses("Catalogue rollback refused", .rollback) { try ZagLanguageRegistry.shared.accept(catalogue(1, r1, schema: schema)) }
        refuses("Same revision with different content refused", .equivocation) { try ZagLanguageRegistry.shared.accept(catalogue(2, r1, schema: schema)) }
        boot()
        refuses("Rollback still refused after restart", .rollback) { try ZagLanguageRegistry.shared.accept(catalogue(1, r1, schema: schema)) }
        publishPack("uk", revision: 1, ["Language": "Мова!"])
        await refusesAsync("Pack revision equivocation refused") { try await install("uk") }
        check(ZagAppLanguage.localized("Language", language: uk) == "Мова", "Installed pack unchanged after refusal")

        // MARK: Catalogue signature, schema and content validation
        let registry = ZagLanguageRegistry.shared
        let good = cataloguePayload(3, r2, schema: schema)
        var tampered = good; tampered[tampered.count - 3] ^= 0x01
        let goodSignature = try key.signature(for: ZagLanguageCatalogue.domain + good).base64EncodedString()
        let tamperedEnvelope = json(["keyID": "zag-test", "payload": tampered.base64EncodedString(), "signature": goodSignature])
        refuses("Tampered catalogue refused", .signature) { try registry.accept(tamperedEnvelope) }
        refuses("Catalogue signed by an unknown key refused", .signature) { try registry.accept(catalogue(3, r2, schema: schema, signer: rogue)) }
        refuses("Unknown key ID refused", .untrustedKey) { try registry.accept(envelope(good, domain: ZagLanguageCatalogue.domain, keyID: "other")) }
        refuses("Manifest-domain signature refused", .signature) { try registry.accept(envelope(good, domain: ZagTranslationManifest.domain)) }
        refuses("Incompatible schema version refused", .unsupported) { try registry.accept(catalogue(3, r2, schema: schema, version: 2)) }
        refuses("Catalogue for another app schema refused", .schemaMismatch) { try registry.accept(catalogue(3, r2, schema: String(repeating: "0", count: 64))) }
        refuses("Expired catalogue refused", .expired) { try registry.accept(catalogue(3, r2, schema: schema, issued: now.addingTimeInterval(-9 * 86_400), expires: now.addingTimeInterval(-60))) }
        refuses("Catalogue from the future refused", .notYetValid) { try registry.accept(catalogue(3, r2, schema: schema, issued: now.addingTimeInterval(3_600), expires: now.addingTimeInterval(9 * 86_400))) }
        refuses("Overlong catalogue lifetime refused", .malformed) { try registry.accept(catalogue(3, r2, schema: schema, expires: now.addingTimeInterval(40 * 86_400))) }
        refuses("Unexpected top-level field refused", .malformed) { try registry.accept(catalogue(3, r2, schema: schema, extra: ["script": "x"])) }
        let badEntries: [(String, [String: Any])] = [
            ("Executable or image field", entry("ja", "日本語", "Japanese", "JP").merging(["flagURL": "https://example.com/f.png"]) { $1 }),
            ("Bidirectional override in name", entry("ja", "日本\u{202E}語", "Japanese", "JP")),
            ("Zero-width space in name", entry("ja", "日本\u{200B}語", "Japanese", "JP")),
            ("Link in name", entry("ja", "https://example.com", "Japanese", "JP")),
            ("Placeholder in name", entry("ja", "日本語 {0}", "Japanese", "JP")),
            ("Reserved region", entry("ja", "日本語", "Japanese", "XX")),
            ("Lowercase region", entry("ja", "日本語", "Japanese", "jp")),
            ("Region contradicting tag", entry("pt-PT", "Português", "Portuguese", "BR")),
            ("Wrong text direction", entry("fa", "فارسی", "Persian", "IR", "ltr")),
            ("Deprecated code", entry("iw", "עברית", "Hebrew", "IL", "rtl", "hebrew")),
            ("Non-canonical tag", entry("pt-br", "Português", "Portuguese", "BR")),
            ("Reserved code", entry("und", "Unknown", "Unknown", nil)),
            ("Reserved app identifier", entry("system", "System", "System", nil)),
            ("Fractional completeness", entry("ja", "日本語", "Japanese", "JP", completeness: 80.5)),
            ("Boolean completeness", entry("ja", "日本語", "Japanese", "JP", completeness: true)),
            ("Completeness over 100", entry("ja", "日本語", "Japanese", "JP", completeness: 101)),
            ("Unknown contributor role", entry("ja", "日本語", "Japanese", "JP", contributors: [["name": "A", "role": "admin"]])),
            ("Non-Latin English name", entry("ja", "日本語", "日本語", "JP")),
        ]
        for (name, bad) in badEntries {
            refuses(name + " refused") { try registry.accept(catalogue(3, r2 + [bad], schema: schema)) }
        }
        refuses("Duplicate language refused") { try registry.accept(catalogue(3, r2 + [entry("nb", "Norsk bokmål", "Norwegian", "NO"), entry("no", "Norsk", "Norwegian", "NO")], schema: schema)) }
        let duplicateKey = Data(String(decoding: good, as: UTF8.self).replacingOccurrences(of: "\"revision\":3", with: "\"revision\":3,\"revision\":4").utf8)
        refuses("Duplicate JSON key refused", .malformed) { try registry.accept(envelope(duplicateKey, domain: ZagLanguageCatalogue.domain)) }
        refuses("Oversized catalogue refused", .tooLarge) { try registry.accept(Data(count: ZagLanguageCatalogue.envelopeLimit + 1)) }
        check(registry.catalogueRevision == 2, "Rejected catalogues change nothing")

        // MARK: Coverage of Zag Loader's 40 languages
        let loader: [(String, String, String, String, String, String)] = [
            ("en", "English", "English", "GB", "ltr", "one"), ("en-US", "English (US)", "English (United States)", "US", "ltr", "one"),
            ("de", "Deutsch", "German", "DE", "ltr", "one"), ("fr", "Français", "French", "FR", "ltr", "french"),
            ("es", "Español", "Spanish", "ES", "ltr", "romance-millions"), ("bg", "Български", "Bulgarian", "BG", "ltr", "one"),
            ("it", "Italiano", "Italian", "IT", "ltr", "romance-millions"), ("pt-PT", "Português (Portugal)", "Portuguese (Portugal)", "PT", "ltr", "romance-millions"),
            ("pt-BR", "Português (Brasil)", "Portuguese (Brazil)", "BR", "ltr", "french"), ("nl", "Nederlands", "Dutch", "NL", "ltr", "one"),
            ("pl", "Polski", "Polish", "PL", "ltr", "polish"), ("uk", "Українська", "Ukrainian", "UA", "ltr", "east-slavic"),
            ("ru", "Русский", "Russian", "RU", "ltr", "east-slavic"), ("ro", "Română", "Romanian", "RO", "ltr", "romanian"),
            ("el", "Ελληνικά", "Greek", "GR", "ltr", "one"), ("cs", "Čeština", "Czech", "CZ", "ltr", "czech"),
            ("sk", "Slovenčina", "Slovak", "SK", "ltr", "czech"), ("hu", "Magyar", "Hungarian", "HU", "ltr", "one"),
            ("sv", "Svenska", "Swedish", "SE", "ltr", "one"), ("da", "Dansk", "Danish", "DK", "ltr", "one"),
            ("nb", "Norsk bokmål", "Norwegian Bokmål", "NO", "ltr", "one"), ("fi", "Suomi", "Finnish", "FI", "ltr", "one"),
            ("lv", "Latviešu", "Latvian", "LV", "ltr", "latvian"), ("lt", "Lietuvių", "Lithuanian", "LT", "ltr", "lithuanian"),
            ("zh-Hans", "简体中文", "Chinese (Simplified)", "CN", "ltr", "none"), ("zh-Hant", "繁體中文", "Chinese (Traditional)", "TW", "ltr", "none"),
            ("ja", "日本語", "Japanese", "JP", "ltr", "none"), ("ko", "한국어", "Korean", "KR", "ltr", "none"),
            ("vi", "Tiếng Việt", "Vietnamese", "VN", "ltr", "none"), ("th", "ไทย", "Thai", "TH", "ltr", "none"),
            ("id", "Bahasa Indonesia", "Indonesian", "ID", "ltr", "none"), ("ms", "Bahasa Melayu", "Malay", "MY", "ltr", "none"),
            ("tl", "Filipino", "Filipino", "PH", "ltr", "filipino"), ("hi", "हिन्दी", "Hindi", "IN", "ltr", "one-zero"),
            ("bn", "বাংলা", "Bengali", "BD", "ltr", "one-zero"), ("ur", "اردو", "Urdu", "PK", "rtl", "one"),
            ("ar", "العربية", "Arabic", "SA", "rtl", "arabic"), ("he", "עברית", "Hebrew", "IL", "rtl", "hebrew"),
            ("fa", "فارسی", "Persian", "IR", "rtl", "one-zero"), ("tr", "Türkçe", "Turkish", "TR", "ltr", "one"),
        ]
        var coverage = true
        for l in loader {
            let d = ZagLanguageDescriptor(id: l.0, nativeName: l.1, englishName: l.2, region: l.3,
                                          direction: .init(rawValue: l.4)!, plural: ZagPluralFamily(rawValue: l.5)!, completeness: 50)
            do { try ZagLanguageCatalogue.validate(d, pluralText: l.5) } catch { coverage = false; print("  invalid: \(l.0) \(error)") }
            if !ZagLanguageFlagArtwork.regions.contains(l.3) { coverage = false; print("  no flag: \(l.0)") }
        }
        check(loader.count == 40 && coverage, "All 40 Zag Loader languages validate with compiled flags and plural families")
        check(ZagLanguageText.isSafe("می\u{200C}خواهم", language: "fa") && !ZagLanguageText.isSafe("ab\u{200C}cd", language: "de"),
              "Joiners allowed only where the orthography needs them")
        let lv = ZagPluralFamily.latvian, lt = ZagPluralFamily.lithuanian, ro = ZagPluralFamily.romanian
        check([0, 1, 11, 21].map(lv.category) == ["zero", "one", "zero", "one"] && [1, 2, 11, 10].map(lt.category) == ["one", "few", "other", "other"]
              && [1, 0, 19, 20].map(ro.category) == ["one", "few", "few", "other"], "Baltic and Romanian plural families")

        // MARK: Bundled translations untouched
        let bundledAfter = Dictionary(uniqueKeysWithValues: try bundleFiles.map { ($0.lastPathComponent, sha(try Data(contentsOf: $0))) })
        check(bundledAfter == bundledBefore && bundledBefore.count == 16, "All 16 bundled translation files byte-identical")
        check(ZagPersonalTranslations.shared.bundled("Language", language: "bg") == "Език", "Approved Bulgarian wording unchanged")
        check(ZagPersonalTranslations.shared.officialInfo(language: "bg") == nil, "Bulgarian official layer untouched")

        print(failures == 0 ? "PASS: Dynamic language acceptance suite" : "FAIL: \(failures) dynamic language checks")
        if failures > 0 { exit(1) }
    }
}
