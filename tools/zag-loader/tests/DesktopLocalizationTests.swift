import Foundation
import CryptoKit

// Standalone regression tests for DesktopLocalization.swift.
// Usage: DesktopLocalizationTests <Localizations directory>

@main
enum DesktopLocalizationTests {
    static var passed = 0
    static var failures: [String] = []

    static func check(_ condition: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
        if condition() { passed += 1 } else { failures.append("line \(line): \(name)") }
    }

    static func expectError(_ expected: DesktopTranslationError? = nil, _ name: String, line: Int = #line, _ body: () throws -> Void) {
        do { try body(); failures.append("line \(line): \(name) (no error)") }
        catch let error as DesktopTranslationError {
            if let expected, expected != error { failures.append("line \(line): \(name) (got \(error))") } else { passed += 1 }
        } catch { if expected == nil { passed += 1 } else { failures.append("line \(line): \(name) (got \(error))") } }
    }

    static func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zag-l10n-tests-" + UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Fixtures

    static let keys: Set<String> = ["Install", "Remove", "Version {0} ({1})", "Updates", "Language", "Cancel"]
    static var catalogues: [String: [String: String]] = [
        "en": ["Install": "Install", "Remove": "Remove", "Version {0} ({1})": "Version {0} ({1})", "Updates": "Updates", "Language": "Language", "Cancel": "Cancel"],
        "en-US": ["Install": "Install", "Remove": "Remove", "Version {0} ({1})": "Version {0} ({1})", "Updates": "Updates", "Language": "Language", "Cancel": "Cancel"],
        "de": ["Install": "Installieren", "Remove": "Entfernen", "Version {0} ({1})": "Version {0} ({1})", "Updates": "Aktualisierungen", "Language": "Sprache", "Cancel": "Abbrechen"],
        "fa": ["Install": "نصب", "Remove": "حذف", "Version {0} ({1})": "نسخه {0} ({1})", "Updates": "به\u{200C}روزرسانی\u{200C}ها", "Language": "زبان", "Cancel": "لغو"],
        "ar": ["Install": "تثبيت", "Remove": "إزالة", "Version {0} ({1})": "الإصدار {0} ({1})", "Updates": "التحديثات", "Language": "اللغة", "Cancel": "إلغاء"],
    ]

    static func bundled() -> DesktopTranslationLibrary.Bundled {
        DesktopTranslationLibrary.Bundled(languages: ["en", "en-US", "de", "fa", "ar"].compactMap(DesktopBundledLanguages.metadata),
                                          catalogVersion: 1, contributors: ["de": [DesktopContributor(name: "Bundled Author", role: nil)]],
                                          catalogue: { catalogues[$0] })
    }

    static func library(_ root: URL, folder: URL? = nil, legacy: URL? = nil) -> DesktopTranslationLibrary {
        DesktopTranslationLibrary(root: root.appendingPathComponent("Store"), folder: folder, bundled: bundled(), sourceKeys: keys, legacyDirectory: legacy)
    }

    static var source: String { DesktopSourceCatalog.identifier(keys) }

    static func package(_ metadata: DesktopLanguageMetadata, version: Int, _ translations: [String: String],
                        sourceCatalog: String? = nil) -> Data {
        try! DesktopTranslationExchange.export(metadata: metadata, catalogVersion: version, sourceCatalog: sourceCatalog ?? source,
                                               contributors: [DesktopContributor(name: "Community Translator", role: "translator")],
                                               translations: translations)
    }

    static let catalan = DesktopLanguageMetadata(id: "ca", nativeName: "Català", englishName: "Catalan", region: "ES", direction: .ltr)
    static let esperanto = DesktopLanguageMetadata(id: "eo", nativeName: "Esperanto", englishName: "Esperanto", region: nil, direction: .ltr)
    static let pashto = DesktopLanguageMetadata(id: "ps", nativeName: "پښتو", englishName: "Pashto", region: "AF", direction: .rtl)

    struct Feed {
        let key = Curve25519.Signing.PrivateKey()
        let keyID = "zl-test-2026-a"
        let url = URL(string: "https://zagstore.app/translations/loader/v1.json")!
        var files: [String: Data] = [:]
        var keyring: DesktopTranslationKeyring { DesktopTranslationKeyring(keys: [keyID: key.publicKey], revoked: []) }

        struct Item { var metadata: DesktopLanguageMetadata; var kind: String; var version: Int; var data: Data; var keyCount: Int; var path: String }

        mutating func publish(sequence: Int, items: [Item], published: String = "2026-12-01T00:00:00Z",
                              expires: String = "2027-03-01T00:00:00Z", minimum: String = "1.2.0",
                              sourceCatalogs: [String]? = nil, signer: Curve25519.Signing.PrivateKey? = nil,
                              schema: Int = 2, tamper: Bool = false) {
            var languages: [[String: Any]] = []
            for item in items {
                var entry: [String: Any] = ["id": item.metadata.id, "kind": item.kind, "nativeName": item.metadata.nativeName,
                                            "direction": item.metadata.direction.rawValue, "catalogVersion": item.version,
                                            "sourceCatalog": source, "path": item.path, "sha256": DesktopDigest.sha256(item.data),
                                            "size": item.data.count, "keyCount": item.keyCount,
                                            "contributors": [["name": "Community Translator", "role": "translator"]]]
                if let english = item.metadata.englishName { entry["englishName"] = english }
                if let region = item.metadata.region { entry["region"] = region }
                languages.append(entry)
                files["https://zagstore.app/translations/loader/v1/" + item.path] = item.data
            }
            let manifest: [String: Any] = ["feed": "zag-loader-translations", "schemaVersion": schema, "sequence": sequence,
                                           "published": published, "expires": expires,
                                           "application": ["minimumVersion": minimum, "maximumVersionExclusive": "1.3.0"],
                                           "sourceCatalogs": sourceCatalogs ?? [source], "languages": languages]
            let bytes = try! JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
            var signature = try! (signer ?? key).signature(for: DesktopTranslationFeed.signatureDomain + bytes)
            if tamper { signature[0] ^= 0xFF }
            let envelope: [String: Any] = ["format": "zag-loader-translation-feed", "keyId": keyID,
                                           "manifest": bytes.base64EncodedString(), "signature": signature.base64EncodedString()]
            files[url.absoluteString] = try! JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
        }

        func client(appVersion: String = "1.2.0", keyring: DesktopTranslationKeyring? = nil) -> DesktopTranslationFeedClient {
            let files = self.files
            return DesktopTranslationFeedClient(feed: url, keyring: keyring ?? self.keyring, appVersion: appVersion) { url, limit in
                guard let data = files[url.absoluteString] else { throw URLError(.notConnectedToInternet) }
                guard data.count <= limit else { throw DesktopTranslationError.tooLarge }
                return data
            }
        }
    }

    static func wait<T>(_ body: @escaping () async throws -> T) -> Result<T, Error> {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<T, Error>!
        Task.detached { do { result = .success(try await body()) } catch { result = .failure(error) }; semaphore.signal() }
        semaphore.wait()
        return result
    }

    static let now = ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z")!

    static func checkFeed(_ feed: Feed, _ library: DesktopTranslationLibrary, appVersion: String = "1.2.0") throws -> DesktopTranslationFeedClient.Result {
        let client = feed.client(appVersion: appVersion)
        return try wait { try await client.check(library: library, now: now) }.get()
    }

    static func deUpdate(version: Int, _ changes: [String: String]) -> Feed.Item {
        var catalogue = catalogues["de"]!
        for (key, value) in changes { catalogue[key] = value }
        let data = package(DesktopBundledLanguages.metadata("de")!, version: version, catalogue)
        return Feed.Item(metadata: DesktopBundledLanguages.metadata("de")!, kind: "update", version: version, data: data, keyCount: keys.count, path: "catalogs/de-\(version).json")
    }

    // MARK: Tests

    static func main() {
        let localizations = CommandLine.arguments.count > 1 ? URL(fileURLWithPath: CommandLine.arguments[1]) : nil
        testIdentifiers()
        testUnicodePolicy()
        testStrictJSON()
        testExchange()
        testMerge()
        testDynamicLanguages()
        testSelectionAndFlags()
        testRestoreAndConflicts()
        testFolder()
        testPersistenceSafety()
        testConcurrency()
        testSignedUpdates()
        testProductionTrust()
        testBaselineFeed()
        testBidi()
        if let localizations { testBundledCatalogues(localizations) }
        if failures.isEmpty {
            print("PASS: \(passed) localisation checks")
        } else {
            for failure in failures { print("FAIL: " + failure) }
            print("\(failures.count) failed, \(passed) passed")
            exit(1)
        }
    }

    static func testIdentifiers() {
        let bundledIDs = DesktopBundledLanguages.table.map(\.id)
        check(DesktopLanguageTag.canonical("ca") == "ca", "simple tag")
        check(DesktopLanguageTag.canonical("ca-ES-valencia") == "ca-ES-valencia", "variant tag")
        check(DesktopLanguageTag.canonical("sr-Latn") == "sr-Latn", "script tag")
        check(DesktopLanguageTag.canonical("es-419") == "es-419", "numeric region")
        for invalid in ["", "c", "ca_ES", "x-klingon", "und", "qaa", "en-a-bbb", "zh-yue", "../etc", "ca/ES", "ca-", "-ca", "ca--ES",
                        "toolonglanguage", "ca-ES-valencia-valencia", "ca\u{0}", "ça", "en-GB-x-private", String(repeating: "a", count: 40)] {
            expectError(nil, "invalid identifier \(invalid.debugDescription)") { try DesktopLanguageTag.validateNew(invalid, existing: bundledIDs) }
        }
        expectError(.invalidIdentifier, "non-canonical case") { try DesktopLanguageTag.validateNew("CA", existing: bundledIDs) }
        expectError(.invalidIdentifier, "deprecated iw") { try DesktopLanguageTag.validateNew("iw", existing: bundledIDs) }
        expectError(.duplicateLanguage, "bundled duplicate") { try DesktopLanguageTag.validateNew("de", existing: bundledIDs) }
        for ambiguous in ["de-DE", "en-GB", "pt", "zh", "zh-TW", "no", "fil", "nb-NO", "he-IL"] {
            expectError(.ambiguousIdentifier, "ambiguous \(ambiguous)") { try DesktopLanguageTag.validateNew(ambiguous, existing: bundledIDs) }
        }
        for distinct in ["ca", "de-CH", "eo", "ps", "gsw", "es-419", "sr-Latn", "ckb"] {
            check((try? DesktopLanguageTag.validateNew(distinct, existing: bundledIDs)) != nil, "distinct \(distinct)")
        }
        check(DesktopLanguageTag.expectedDirection("ps") == .rtl, "Pashto direction")
        check(DesktopLanguageTag.expectedDirection("az-Arab") == .rtl, "explicit Arabic script direction")
        check(DesktopLanguageTag.expectedDirection("ca") == .ltr, "Catalan direction")
        check(DesktopLanguageTag.expectedDirection("xx") == nil, "unknown direction")
        check(DesktopLanguageTag.comparisonKey("en") == DesktopLanguageTag.comparisonKey("en-GB"), "English UK equivalence")
        check(DesktopLanguageTag.comparisonKey("en") != DesktopLanguageTag.comparisonKey("en-US"), "English US distinct")
    }

    static func testUnicodePolicy() {
        let zwnj = "\u{200C}", zwj = "\u{200D}"
        check(DesktopUnicodePolicy.isSafeText("به" + zwnj + "روزرسانی", language: "fa"), "Persian ZWNJ between letters")
        check(DesktopUnicodePolicy.isSafeText("می" + zwnj + "دهد", language: "fa"), "Persian verb prefix")
        check(DesktopUnicodePolicy.isSafeText("می" + zwnj + "دهد", language: "ckb"), "Sorani ZWNJ")
        check(!DesktopUnicodePolicy.isSafeText(zwnj + "به", language: "fa"), "ZWNJ at start")
        check(!DesktopUnicodePolicy.isSafeText("به" + zwnj, language: "fa"), "ZWNJ at end")
        check(!DesktopUnicodePolicy.isSafeText("به" + zwnj + " روز", language: "fa"), "ZWNJ before space")
        check(!DesktopUnicodePolicy.isSafeText("App" + zwnj + "ID", language: "fa"), "ZWNJ inside Latin identifier")
        check(!DesktopUnicodePolicy.isSafeText("به" + zwnj + zwnj + "روز", language: "fa"), "double ZWNJ")
        check(!DesktopUnicodePolicy.isSafeText("به" + zwnj + "روز", language: "de"), "ZWNJ in German")
        check(!DesktopUnicodePolicy.isSafeText("به" + zwnj + "روز", language: "ar"), "ZWNJ in Arabic")
        check(!DesktopUnicodePolicy.isSafeText("به" + zwnj + "روز", language: nil), "ZWNJ without language")
        check(!DesktopUnicodePolicy.isSafeText("به" + zwj + "روز", language: "fa"), "ZWJ in Persian")
        check(DesktopUnicodePolicy.isSafeText("क्" + zwj + "ष", language: "hi"), "ZWJ in Hindi conjunct")
        check(DesktopUnicodePolicy.isSafeText("क्" + zwnj + "ष", language: "hi"), "ZWNJ in Hindi")
        check(!DesktopUnicodePolicy.isSafeText("क्" + zwj + "ष", language: "fa"), "Hindi joiner under Persian policy")
        check(DesktopUnicodePolicy.isSafeText("نصب" + zwnj + "شده", language: "ur"), "Urdu ZWNJ")
        for scalar in [0x202E, 0x202D, 0x202A, 0x2066, 0x2067, 0x2068, 0x2069, 0x200E, 0x200F, 0x061C, 0x200B, 0xFEFF, 0x2060,
                       0x00AD, 0x034F, 0xFE0F, 0xE0041, 0x3164, 0x115F, 0x0000, 0x0007, 0x001B, 0x007F, 0x0085, 0x2028, 0x2029, 0xE000, 0xFDD0, 0x1680] {
            let text = "Safe" + String(Character(Unicode.Scalar(scalar)!)) + "Text"
            for language in ["fa", "ar", "he", "ur", "de", "hi"] {
                check(!DesktopUnicodePolicy.isSafeText(text, language: language), String(format: "reject U+%04X in %@", scalar, language))
            }
        }
        check(!DesktopUnicodePolicy.isSafeText("a\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}", language: "de"), "combining mark flood")
        check(DesktopUnicodePolicy.isSafeText("e\u{0301}", language: "fr"), "normal combining mark")
        check(DesktopUnicodePolicy.isSafeText("Prix\u{202F}:", language: "fr"), "narrow no-break space")
        check(!DesktopUnicodePolicy.isSafeText("   ", language: "de"), "whitespace only")
        check(!DesktopUnicodePolicy.isSafeText("", language: "de"), "empty")
        check(!DesktopUnicodePolicy.isSafeText(String(repeating: "x", count: 2049), language: "de"), "too long")
        check(DesktopUnicodePolicy.isValidTranslation("Version {1} ({0})", key: "Version {0} ({1})", language: "de"), "reordered placeholders")
        check(!DesktopUnicodePolicy.isValidTranslation("Version {0}", key: "Version {0} ({1})", language: "de"), "missing placeholder")
        check(!DesktopUnicodePolicy.isValidTranslation("Version {0} {0} ({1})", key: "Version {0} ({1})", language: "de"), "duplicated placeholder")
        check(!DesktopUnicodePolicy.isValidTranslation("100%", key: "Install", language: "de"), "format specifier")
        check(!DesktopUnicodePolicy.isValidTranslation("Installieren https://evil.example", key: "Install", language: "de"), "injected link")
        check(!DesktopUnicodePolicy.isValidTranslation("Schreiben Sie an help@evil.example", key: "Install", language: "de"), "injected address")
        check(DesktopUnicodePolicy.isValidTranslation("Besuchen Sie https://zagstore.app", key: "Visit https://zagstore.app", language: "de"), "preserved link")
    }

    static func testStrictJSON() {
        expectError(.invalidFile, "duplicate key") { _ = try DesktopJSON.parse(Data(#"{"a":"1","a":"2"}"#.utf8)) }
        expectError(.invalidFile, "nested duplicate key") { _ = try DesktopJSON.parse(Data(#"{"x":{"a":1,"a":2}}"#.utf8)) }
        expectError(.invalidFile, "fraction") { _ = try DesktopJSON.parse(Data(#"{"a":1.5}"#.utf8)) }
        expectError(.invalidFile, "exponent") { _ = try DesktopJSON.parse(Data(#"{"a":1e3}"#.utf8)) }
        expectError(.invalidFile, "trailing data") { _ = try DesktopJSON.parse(Data(#"{} {}"#.utf8)) }
        expectError(.invalidFile, "lone surrogate") { _ = try DesktopJSON.parse(Data(#"{"a":"\ud800"}"#.utf8)) }
        expectError(.invalidFile, "raw control") { _ = try DesktopJSON.parse(Data("{\"a\":\"\u{1}\"}".utf8)) }
        expectError(.invalidFile, "invalid UTF-8") { _ = try DesktopJSON.parse(Data([0x7B, 0x22, 0x61, 0x22, 0x3A, 0x22, 0xFF, 0x22, 0x7D])) }
        expectError(.invalidFile, "excessive depth") { _ = try DesktopJSON.parse(Data((String(repeating: "[", count: 20) + String(repeating: "]", count: 20)).utf8)) }
        check((try? DesktopJSON.parse(Data(#"{"a":"é😀","b":[1,-2,true,null]}"#.utf8))) ==
              .object(["a": .string("é😀"), "b": .array([.integer(1), .integer(-2), .bool(true), .null])]), "valid JSON")
    }

    static func testExchange() {
        // Schema 2 round trip.
        let data = package(catalan, version: 3, ["Install": "Instal·la", "Remove": "Elimina"])
        let parsed = try? DesktopTranslationExchange.parse(data, sourceKeys: keys, sourceCatalog: source, fallbackLanguage: nil)
        check(parsed?.format == .v2 && parsed?.metadata == catalan && parsed?.catalogVersion == 3, "schema 2 parse")
        check(parsed?.contributors == [DesktopContributor(name: "Community Translator", role: "translator")], "contributors parsed")
        // Schema 1 migration.
        let v1 = try! JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "catalogVersion": 1, "language": "de",
                                                               "contributors": ["Alice"], "translations": ["Install": "Einrichten"]])
        let migrated = try? DesktopTranslationExchange.parse(v1, sourceKeys: keys, sourceCatalog: source, fallbackLanguage: "fa")
        check(migrated?.format == .v1 && migrated?.languageID == "de" && migrated?.contributors.first?.name == "Alice", "schema 1 migration")
        // Plain legacy file.
        let plain = try! JSONSerialization.data(withJSONObject: ["Install": "Einrichten"])
        check((try? DesktopTranslationExchange.parse(plain, sourceKeys: keys, sourceCatalog: source, fallbackLanguage: "de"))?.format == .plain, "plain file")
        expectError(.unsupportedSchema, "schema 3") {
            var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]; object["schemaVersion"] = 3
            _ = try DesktopTranslationExchange.parse(JSONSerialization.data(withJSONObject: object), sourceKeys: keys, sourceCatalog: source, fallbackLanguage: nil)
        }
        expectError(.incompatibleSource, "unknown key") {
            _ = try DesktopTranslationExchange.parse(package(catalan, version: 1, ["Not a key": "x"]), sourceKeys: keys, sourceCatalog: source, fallbackLanguage: nil)
        }
        expectError(.incompatibleSource, "catalogue from a newer interface") {
            _ = try DesktopTranslationExchange.parse(package(catalan, version: 1, ["Install": "x", "New key": "y"], sourceCatalog: "sha256:" + String(repeating: "0", count: 64)),
                                                     sourceKeys: keys, sourceCatalog: source, fallbackLanguage: nil)
        }
        check((try? DesktopTranslationExchange.parse(package(catalan, version: 1, ["Install": "Instal·la"], sourceCatalog: "sha256:" + String(repeating: "0", count: 64)),
                                                     sourceKeys: keys, sourceCatalog: source, fallbackLanguage: nil)) != nil, "older compatible catalogue")
        expectError(.invalidTranslation, "unsafe value") {
            _ = try DesktopTranslationExchange.parse(package(catalan, version: 1, ["Install": "Instal\u{202E}la"]), sourceKeys: keys, sourceCatalog: source, fallbackLanguage: nil)
        }
        expectError(.tooLarge, "oversized file") {
            _ = try DesktopTranslationExchange.parse(Data(count: DesktopTranslationExchange.fileLimit + 1), sourceKeys: keys, sourceCatalog: source, fallbackLanguage: nil)
        }
        expectError(.emptyCatalogue, "empty catalogue") { _ = try DesktopTranslationExchange.parse(Data("{}".utf8), sourceKeys: keys, sourceCatalog: source, fallbackLanguage: "de") }
        for bad in [DesktopLanguageMetadata(id: "ca", nativeName: "", englishName: nil, region: nil, direction: .ltr),
                    DesktopLanguageMetadata(id: "ca", nativeName: "Català\n", englishName: nil, region: nil, direction: .ltr),
                    DesktopLanguageMetadata(id: "ca", nativeName: "Català", englishName: "Cat<script>", region: nil, direction: .ltr),
                    DesktopLanguageMetadata(id: "ca", nativeName: "Català", englishName: nil, region: "es", direction: .ltr),
                    DesktopLanguageMetadata(id: "ca", nativeName: "Català", englishName: nil, region: "ZZ", direction: .ltr),
                    DesktopLanguageMetadata(id: "ca-AD", nativeName: "Català", englishName: nil, region: "ES", direction: .ltr),
                    DesktopLanguageMetadata(id: "ps", nativeName: "پښتو", englishName: nil, region: nil, direction: .ltr),
                    DesktopLanguageMetadata(id: "ca", nativeName: "Català", englishName: nil, region: nil, direction: .rtl),
                    DesktopLanguageMetadata(id: "ca", nativeName: String(repeating: "a", count: 65), englishName: nil, region: nil, direction: .ltr),
                    DesktopLanguageMetadata(id: "ca", nativeName: "Català https://x.example", englishName: nil, region: nil, direction: .ltr)] {
            expectError(nil, "invalid metadata \(bad)") { try DesktopTranslationExchange.validateMetadata(bad) }
        }
        check((try? DesktopTranslationExchange.validateMetadata(pashto)) != nil, "RTL metadata")
        expectError(.invalidMetadata, "duplicate contributors") {
            _ = try DesktopTranslationExchange.validateContributors(.array([.string("A"), .string("A")]), language: "ca")
        }
        expectError(.invalidMetadata, "contributor role") {
            _ = try DesktopTranslationExchange.validateContributors(.array([.object(["name": .string("A"), "role": .string("admin")])]), language: "ca")
        }
    }

    static func testMerge() {
        let previous = ["Install": "A", "Remove": "B", "Updates": "C", "Cancel": "D", "Language": "E"]
        let next = ["Install": "A2", "Remove": "B", "Updates": "C2", "Cancel": "D2", "Version {0} ({1})": "V {0} ({1})", "Language": "E"]
        var custom = DesktopCustomLayer()
        custom.overrides["Remove"] = .init(value: "Mine-B", base: "B", conflict: nil)        // official unchanged
        custom.overrides["Updates"] = .init(value: "Mine-C", base: "C", conflict: nil)       // both changed
        custom.overrides["Cancel"] = .init(value: "D2", base: "D", conflict: nil)            // now redundant
        custom.overrides["Retired key"] = .init(value: "Keep me", base: "Old", conflict: nil) // removed key
        let (merged, report) = DesktopTranslationMerge.merge(custom: custom, previous: previous, next: next, sourceKeys: keys)
        check(merged.overrides["Remove"]?.value == "Mine-B" && merged.overrides["Remove"]?.conflict == nil, "user modification survives unchanged official")
        check(merged.overrides["Updates"]?.value == "Mine-C" && merged.overrides["Updates"]?.conflict == DesktopTranslationConflict(previous: "C", official: "C2"), "conflict recorded")
        check(merged.overrides["Cancel"] == nil && report.redundant == ["Cancel"], "redundant override removed")
        check(merged.retired["Retired key"]?.value == "Keep me" && report.retired == ["Retired key"], "removed key retained")
        check(merged.overrides["Install"] == nil && report.accepted == ["Install"], "unmodified phrase receives official correction")
        check(report.added == ["Version {0} ({1})"], "new key incorporated")
        check(report.preserved == ["Remove"] && report.conflicts == ["Updates"], "report lists")
        // Deterministic and idempotent.
        let (again, againReport) = DesktopTranslationMerge.merge(custom: custom, previous: previous, next: next, sourceKeys: keys)
        check(again == merged && againReport == report, "merge deterministic")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        check((try? encoder.encode(again)) == (try? encoder.encode(merged)), "merge output bytes deterministic")
        let (second, secondReport) = DesktopTranslationMerge.merge(custom: merged, previous: next, next: next, sourceKeys: keys)
        check(second == merged && secondReport.conflicts == ["Updates"], "second merge stable; conflict remains until resolved")
        // A later update refreshes the official side of an unresolved conflict.
        var later = next; later["Updates"] = "C3"
        let (third, _) = DesktopTranslationMerge.merge(custom: merged, previous: next, next: later, sourceKeys: keys)
        check(third.overrides["Updates"]?.conflict == DesktopTranslationConflict(previous: "C", official: "C3"), "conflict refreshed")
        // Missing snapshot: unknown base is conservative.
        var unknown = DesktopCustomLayer()
        unknown.overrides["Install"] = .init(value: "Mine", base: nil, conflict: nil)
        let (conservative, _) = DesktopTranslationMerge.merge(custom: unknown, previous: nil, next: next, sourceKeys: keys)
        check(conservative.overrides["Install"]?.conflict != nil, "unknown base produces reviewable conflict")
        let (inferred, _) = DesktopTranslationMerge.merge(custom: unknown, previous: ["Install": "A2"], next: next, sourceKeys: keys)
        check(inferred.overrides["Install"]?.conflict == nil, "previous catalogue supplies base")
        // Retired override returns when its key does.
        let (revived, revivedReport) = DesktopTranslationMerge.merge(custom: merged, previous: next, next: next, sourceKeys: keys.union(["Retired key"]))
        check(revived.overrides["Retired key"] != nil && revivedReport.revived == ["Retired key"], "retired override revived")
    }

    static func testDynamicLanguages() {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = library(root)
        check(library.languages.map(\.id) == ["en", "en-US", "de", "fa", "ar"], "bundled order")
        let outcome = try? library.importPackage(package(catalan, version: 1, ["Install": "Instal·la", "Remove": "Elimina"]), selectedLanguage: "de")
        check(outcome == .added(catalan), "community language imported")
        check(library.entry("ca")?.origin == .community, "community origin")
        check(library.value("Install", language: "ca") == "Instal·la", "community value")
        check(library.value("Cancel", language: "ca") == "Cancel", "English fallback for untranslated phrase")
        let snapshot = library.snapshot("ca")
        check(snapshot?.translated == 2 && snapshot?.total == keys.count && snapshot?.catalogVersion == 1, "completeness reported")
        // Persisted across launches.
        let reopened = DesktopTranslationLibrary(root: root.appendingPathComponent("Store"), folder: nil, bundled: bundled(), sourceKeys: keys)
        check(reopened.entry("ca") != nil && reopened.value("Remove", language: "ca") == "Elimina", "language persists across launches")
        // Duplicates and ambiguity.
        expectError(.ambiguousIdentifier, "duplicate native name") {
            _ = try library.importPackage(package(DesktopLanguageMetadata(id: "ca-AD", nativeName: "Català", englishName: nil, region: "AD", direction: .ltr),
                                                  version: 1, ["Install": "x"]), selectedLanguage: "de")
        }
        expectError(.ambiguousIdentifier, "bundled alias") {
            _ = try library.importPackage(package(DesktopLanguageMetadata(id: "de-DE", nativeName: "Deutsch (DE)", englishName: nil, region: "DE", direction: .ltr),
                                                  version: 1, ["Install": "x"]), selectedLanguage: "de")
        }
        expectError(.unknownLanguage, "plain file cannot create a language") {
            _ = try library.importPackage(try JSONSerialization.data(withJSONObject: ["Install": "x"]), selectedLanguage: "xx")
        }
        // Updating a community catalogue merges with personal changes.
        _ = try? library.importPackage(try! JSONSerialization.data(withJSONObject: ["Remove": "Treu"]), selectedLanguage: "ca")
        check(library.value("Remove", language: "ca") == "Treu", "personal change on community language")
        check(library.snapshot("ca")?.customCount == 1 && library.customLayer("ca").overrides.count == 1, "cached layers refreshed after write")
        check(library.contributors("de").first?.name == "Bundled Author" && library.contributors("ca").isEmpty == (library.provenance("ca").release?.contributors.isEmpty ?? true), "contributors lookup")
        let replaced = try? library.importPackage(package(catalan, version: 2, ["Install": "Instal·lar", "Remove": "Suprimeix", "Cancel": "Cancel·la"]), selectedLanguage: "de")
        check(replaced == .updated(catalan, conflicts: 1), "community update reports conflict")
        check(library.value("Remove", language: "ca") == "Treu" && library.value("Cancel", language: "ca") == "Cancel·la", "community update merged")
        expectError(.downgrade, "community downgrade") { _ = try library.importPackage(package(catalan, version: 1, ["Install": "x"]), selectedLanguage: "de") }
        // RTL community language.
        check((try? library.importPackage(package(pashto, version: 1, ["Install": "نصب" + "\u{200C}" + "کول"]), selectedLanguage: "de")) == .added(pashto), "RTL community language")
        // Removal.
        expectError(.notRemovable, "bundled cannot be removed") { try library.removeLanguage("de") }
        check((try? library.removeLanguage("ca")) != nil && library.entry("ca") == nil, "community language removed")
        check(library.value("Install", language: "ca") == nil, "removed language not served")
        let backups = (try? FileManager.default.contentsOfDirectory(atPath: library.backupDirectory.path)) ?? []
        check(backups.contains { $0.contains("remove-language") }, "removed language backed up")
        // Export of community language excludes English fallbacks.
        let exported = try? library.exportPackage("ps")
        let reparsed = exported.flatMap { try? DesktopTranslationExchange.parse($0, sourceKeys: keys, sourceCatalog: source, fallbackLanguage: nil) }
        check(reparsed?.translations.count == 1 && reparsed?.metadata == pashto, "community export")
        let german = (try? library.exportPackage("de")).flatMap { try? DesktopTranslationExchange.parse($0, sourceKeys: keys, sourceCatalog: source, fallbackLanguage: nil) }
        check(german?.translations.count == keys.count && german?.contributors.first?.name == "Bundled Author", "bundled export complete with attribution")
    }

    static func testSelectionAndFlags() {
        let available = ["en", "en-US", "de", "ca"]
        check(DesktopLanguageSelection.resolve("ca", previous: "de", available: available) == "ca", "select new language")
        check(DesktopLanguageSelection.resolve("de", previous: nil, available: available) == "de", "bundled selection preserved")
        check(DesktopLanguageSelection.resolve("system", previous: nil, available: available) == "en", "system preference")
        check(DesktopLanguageSelection.resolve("ca", previous: "de", available: ["en", "de"]) == "de", "removed selection falls back to previous")
        check(DesktopLanguageSelection.resolve("ca", previous: "eo", available: ["en", "de"]) == "en", "removed selection falls back to English")
        check(DesktopLanguageSelection.resolve(nil, previous: nil, available: available) == "en", "no preference")
        check(DesktopLanguageFlags.flagLanguage(for: DesktopBundledLanguages.metadata("de")!) == "de", "bundled flag")
        check(DesktopLanguageFlags.flagLanguage(for: catalan) == "es", "region flag reused")
        check(DesktopLanguageFlags.flagLanguage(for: esperanto) == nil, "globe fallback")
        check(DesktopLanguageFlags.flagLanguage(for: DesktopLanguageMetadata(id: "es-MX", nativeName: "Español (MX)", englishName: nil, region: nil, direction: .ltr)) == nil, "unknown region uses globe")
        check(DesktopLanguageFlags.flagLanguage(for: DesktopLanguageMetadata(id: "gsw", nativeName: "Schwiizertüütsch", englishName: nil, region: "CH", direction: .ltr)) == nil, "no flag artwork for region")
    }

    static func installOfficial(_ library: DesktopTranslationLibrary, _ feed: inout Feed, sequence: Int, items: [Feed.Item]) -> DesktopTranslationLibrary.InstallReport? {
        feed.publish(sequence: sequence, items: items)
        guard case .available(let update)? = try? checkFeed(feed, library) else { return nil }
        return try? library.install(update)
    }

    static func testRestoreAndConflicts() {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = library(root)
        var feed = Feed()
        _ = try? library.importPackage(try! JSONSerialization.data(withJSONObject: ["Updates": "Meine Updates", "Remove": "Löschen"]), selectedLanguage: "de")
        check(library.snapshot("de")?.customCount == 2, "custom wording imported")
        let report = installOfficial(library, &feed, sequence: 1, items: [deUpdate(version: 2, ["Updates": "Neuigkeiten", "Install": "Installation"])])
        check(report?.conflicts == 1, "update conflict counted")
        check(library.value("Install", language: "de") == "Installation", "official correction applied")
        check(library.value("Updates", language: "de") == "Meine Updates", "user wording kept in conflict")
        check(library.value("Remove", language: "de") == "Löschen", "user wording kept without conflict")
        let conflicts = library.conflicts("de")
        check(conflicts == [.init(key: "Updates", mine: "Meine Updates", previous: "Aktualisierungen", official: "Neuigkeiten")], "conflict detail")
        check(library.snapshot("de")?.usingOfficialUpdate == true && library.snapshot("de")?.catalogVersion == 2, "official provenance")
        check(library.snapshot("de")?.provenance.release?.sequence == 1, "sequence recorded")
        // Resolve.
        try? library.resolve("de", keys: ["Updates"], resolution: .keepMine)
        check(library.conflicts("de").isEmpty && library.value("Updates", language: "de") == "Meine Updates", "keep mine")
        try? library.restorePhrase("de", key: "Updates")
        check(library.value("Updates", language: "de") == "Neuigkeiten", "restore individual phrase")
        // Restore bundled versus latest official.
        try? library.restoreBundled("de")
        check(library.value("Install", language: "de") == "Installieren" && library.value("Remove", language: "de") == "Entfernen", "restore bundled")
        check(library.snapshot("de")?.officialAvailable == true, "official still available after bundled restore")
        try? library.restoreLatestOfficial("de")
        check(library.value("Install", language: "de") == "Installation", "restore latest official")
        _ = try? library.importPackage(try! JSONSerialization.data(withJSONObject: ["Cancel": "Stopp"]), selectedLanguage: "de")
        try? library.removeCustom("de")
        check(library.value("Cancel", language: "de") == "Abbrechen" && library.snapshot("de")?.customCount == 0, "remove personal changes")
        let backups = (try? FileManager.default.contentsOfDirectory(atPath: library.backupDirectory.path)) ?? []
        check(backups.contains { $0.contains("remove-custom") } && backups.contains { $0.contains("restore-bundled") }, "restore actions back up personal wording")
        // A newer official version un-pins a bundled restore.
        try? library.restoreBundled("de")
        _ = installOfficial(library, &feed, sequence: 2, items: [deUpdate(version: 3, ["Install": "Einrichten"])])
        check(library.value("Install", language: "de") == "Einrichten", "newer official update applies after bundled restore")
        // Bulk resolution.
        _ = try? library.importPackage(try! JSONSerialization.data(withJSONObject: ["Install": "Mein Install", "Cancel": "Mein Cancel"]), selectedLanguage: "de")
        _ = installOfficial(library, &feed, sequence: 3, items: [deUpdate(version: 4, ["Install": "Setup", "Cancel": "Abbruch"])])
        check(library.conflicts("de").count == 2, "multiple conflicts")
        try? library.resolve("de", keys: library.conflicts("de").map(\.key), resolution: .useOfficial)
        check(library.conflicts("de").isEmpty && library.value("Cancel", language: "de") == "Abbruch", "bulk accept official")
    }

    static func testFolder() {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Translations", isDirectory: true)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Legacy file from an earlier build: untouched defaults are not personal wording.
        let legacy = ["Install": "Installieren", "Remove": "Weg damit", "Cancel": "Cancel"]
        try! JSONSerialization.data(withJSONObject: legacy).write(to: folder.appendingPathComponent("de.json"))
        let library = library(root, folder: folder)
        _ = try? library.reloadFolder()
        check(library.value("Remove", language: "de") == "Weg damit" && library.snapshot("de")?.customCount == 1, "legacy personal edit ingested")
        check(library.value("Cancel", language: "de") == "Abbrechen", "legacy English default ignored")
        try? library.prepareFolder()
        check(FileManager.default.fileExists(atPath: folder.appendingPathComponent("fa.json").path), "folder prepared")
        // Preparing again never replaces a file that may hold unsaved edits.
        let pending = Data(#"{"Install":"unsaved"}"#.utf8)
        try! pending.write(to: folder.appendingPathComponent("en-US.json"))
        try? library.prepareFolder()
        check((try? Data(contentsOf: folder.appendingPathComponent("en-US.json"))) == pending, "prepare never overwrites existing files")
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("en-US.json"))
        try? library.prepareFolder()
        // Edit a prepared file, then revert it.
        var data = try! JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("fa.json"))) as! [String: String]
        data["Cancel"] = "انصراف"
        try! JSONSerialization.data(withJSONObject: data).write(to: folder.appendingPathComponent("fa.json"))
        _ = try? library.reloadFolder()
        check(library.value("Cancel", language: "fa") == "انصراف", "folder edit applied on reload")
        data["Cancel"] = "لغو"
        try! JSONSerialization.data(withJSONObject: data).write(to: folder.appendingPathComponent("fa.json"))
        _ = try? library.reloadFolder()
        check(library.snapshot("fa")?.customCount == 0, "reverting to official removes personal change")
        // Invalid entries are ignored individually and the file is preserved.
        data["Install"] = "bad\u{202E}value"
        let raw = try! JSONSerialization.data(withJSONObject: data)
        try! raw.write(to: folder.appendingPathComponent("fa.json"))
        _ = try? library.reloadFolder()
        check(library.value("Install", language: "fa") == "نصب", "invalid folder value ignored")
        check(library.snapshot("fa")?.folderInvalidEntries == 1, "invalid folder value reported")
        try? library.removeCustom("fa")
        check((try? Data(contentsOf: folder.appendingPathComponent("fa.json"))) == raw, "file with invalid entries never rewritten")
        // Corrupt file keeps previous personal wording.
        try! Data("{not json".utf8).write(to: folder.appendingPathComponent("de.json"))
        _ = try? library.reloadFolder()
        check(library.value("Remove", language: "de") == "Weg damit", "corrupt personal file keeps last valid wording")
    }

    static func testPersistenceSafety() {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("Store")
        var library = library(root)
        _ = try? library.importPackage(try! JSONSerialization.data(withJSONObject: ["Install": "Erste"]), selectedLanguage: "de")
        // Disk failure while staging: nothing changes.
        library.faultInjection = { phase in if phase == .staged { throw CocoaError(.fileWriteOutOfSpace) } }
        expectError(.storage, "disk full") { _ = try library.importPackage(try JSONSerialization.data(withJSONObject: ["Install": "Zweite"]), selectedLanguage: "de") }
        check(library.value("Install", language: "de") == "Erste", "disk failure preserves catalogue")
        check(((try? FileManager.default.contentsOfDirectory(atPath: store.appendingPathComponent("staging").path)) ?? []).isEmpty, "staging cleaned after failure")
        // Termination before the journal: previous state after recovery.
        library.faultInjection = { phase in if phase == .staged { throw DesktopTranslationLibrary.SimulatedCrash() } }
        _ = try? library.importPackage(try! JSONSerialization.data(withJSONObject: ["Install": "Dritte"]), selectedLanguage: "de")
        library = self.library(root)
        check(library.value("Install", language: "de") == "Erste", "interrupted before commit keeps previous catalogue")
        // Termination after the journal: completed on next launch.
        library.faultInjection = { phase in if phase == .journaled { throw DesktopTranslationLibrary.SimulatedCrash() } }
        _ = try? library.importPackage(try! JSONSerialization.data(withJSONObject: ["Install": "Vierte"]), selectedLanguage: "de")
        check(FileManager.default.fileExists(atPath: store.appendingPathComponent("journal.json").path), "journal left by termination")
        library = self.library(root)
        check(library.value("Install", language: "de") == "Vierte", "journal completes interrupted transaction")
        check(!FileManager.default.fileExists(atPath: store.appendingPathComponent("journal.json").path), "journal removed after recovery")
        // Corrupt state file: official wording remains usable and the file is preserved.
        let custom = store.appendingPathComponent("languages/" + DesktopTranslationLibrary.slot("de") + "/custom.json")
        try! Data("{corrupt".utf8).write(to: custom)
        library.invalidate()
        check(library.value("Install", language: "de") == "Installieren", "corrupt custom layer falls back to official")
        _ = try? library.importPackage(try! JSONSerialization.data(withJSONObject: ["Cancel": "Stopp"]), selectedLanguage: "de")
        let backups = (try? FileManager.default.contentsOfDirectory(atPath: library.backupDirectory.path)) ?? []
        check(backups.contains { $0.hasPrefix("unreadable-") }, "corrupt file preserved before replacement")
        // Store written by a newer version: read-only, bundled catalogues still served.
        try! Data(#"{"layout":99,"migratedLegacy":[]}"#.utf8).write(to: store.appendingPathComponent("store.json"))
        let future = self.library(root)
        check(future.readOnly && future.value("Install", language: "de") == "Installieren", "newer store layout is read-only")
        expectError(.newerStore, "no writes to newer store") { _ = try future.importPackage(try JSONSerialization.data(withJSONObject: ["Install": "x"]), selectedLanguage: "de") }
        // Symlinked store is refused.
        let linkRoot = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: linkRoot) }
        try! FileManager.default.createSymbolicLink(at: linkRoot.appendingPathComponent("Store"), withDestinationURL: root)
        let linked = self.library(linkRoot)
        expectError(.storage, "symlinked store refused") { _ = try linked.importPackage(try JSONSerialization.data(withJSONObject: ["Install": "x"]), selectedLanguage: "de") }
        // Legacy custom pack migration.
        let legacyRoot = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: legacyRoot) }
        let packs = legacyRoot.appendingPathComponent("TranslationPacks")
        try! FileManager.default.createDirectory(at: packs, withIntermediateDirectories: true)
        try! JSONSerialization.data(withJSONObject: ["Install": "Alt"]).write(to: packs.appendingPathComponent("custom-de.json"))
        let migrated = self.library(legacyRoot, legacy: packs)
        check(migrated.value("Install", language: "de") == "Alt", "legacy custom pack migrated")
        check(FileManager.default.fileExists(atPath: packs.appendingPathComponent("custom-de.json").path), "legacy file kept for downgrade")
    }

    static func testConcurrency() {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = library(root)
        let second = library(root)   // a second instance models another process
        var feed = Feed()
        feed.publish(sequence: 1, items: [deUpdate(version: 2, ["Install": "Installation"])])
        guard case .available(let update)? = try? checkFeed(feed, first) else { failures.append("concurrency fixture"); return }
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            for index in 0..<10 { _ = try? first.importPackage(try! JSONSerialization.data(withJSONObject: ["Cancel": "Stopp \(index)"]), selectedLanguage: "de") }
        }
        DispatchQueue.global().async(group: group) { _ = try? second.install(update) }
        DispatchQueue.global().async(group: group) { _ = try? second.install(update) }   // duplicate update
        group.wait()
        first.invalidate()
        check(first.value("Install", language: "de") == "Installation", "concurrent update installed")
        check(first.value("Cancel", language: "de") == "Stopp 9", "concurrent import preserved")
        check(first.feedState().highestSequence == 1, "duplicate update applied once")
    }

    static func envelope(_ manifest: Data, keyID: String, signer: Curve25519.Signing.PrivateKey, domain: Bool = true) -> Data {
        let signature = try! signer.signature(for: (domain ? DesktopTranslationFeed.signatureDomain : Data()) + manifest)
        return try! JSONSerialization.data(withJSONObject: ["format": "zag-loader-translation-feed", "keyId": keyID,
                                                            "manifest": manifest.base64EncodedString(), "signature": signature.base64EncodedString()])
    }

    // The first production feed republishes the bundled catalogues at the bundled version.
    static func testBaselineFeed() {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = library(root)
        _ = try? library.importPackage(try! JSONSerialization.data(withJSONObject: ["Remove": "Weg damit"]), selectedLanguage: "de")
        var feed = Feed()
        var fetched: [String] = []
        feed.publish(sequence: 1, items: [deUpdate(version: 1, [:])])
        let files = feed.files
        let client = DesktopTranslationFeedClient(feed: feed.url, keyring: feed.keyring, appVersion: "1.2.0") { url, _ in
            fetched.append(url.lastPathComponent)
            guard let data = files[url.absoluteString] else { throw URLError(.notConnectedToInternet) }
            return data
        }
        guard case .available(let update)? = try? wait({ try await client.check(library: library, now: now) }).get() else {
            return check(false, "baseline feed verified")
        }
        check(update.artifacts.isEmpty && fetched == ["v1.json"], "baseline at bundled version downloads nothing")
        check((try? library.install(update))?.languages.isEmpty == true, "baseline installs no language")
        check(library.feedState().highestSequence == 1, "baseline records the sequence")
        check(library.snapshot("de")?.usingOfficialUpdate == false && library.value("Remove", language: "de") == "Weg damit", "bundled wording and personal change kept")
        check((try? wait({ try await client.check(library: library, now: now) }).get()) == .upToDate(1), "baseline then up to date")
        // A later correction must carry a newer catalogue version.
        feed.publish(sequence: 2, items: [deUpdate(version: 2, ["Install": "Installation"])])
        if case .available(let next)? = try? checkFeed(feed, library) {
            check(next.artifacts.count == 1 && (try? library.install(next))?.languages == ["de"], "v2 correction applies")
            check(library.value("Install", language: "de") == "Installation" && library.value("Remove", language: "de") == "Weg damit", "correction merged with personal change")
        } else { check(false, "v2 correction available") }
    }

    static func testProductionTrust() {
        let production = DesktopTranslationKeyring.production
        let id = DesktopTranslationKeyring.productionKeyID
        check(id == "zag-loader-translations-v1" && production.isConfigured && Set(production.keys.keys) == [id], "exactly one production key")
        check(production.revoked.isEmpty && !production.keys.keys.contains { $0.hasPrefix("zl-") }, "no development or test keys trusted")
        let raw = production.keys[id]?.rawRepresentation ?? Data()
        check(raw.count == 32 && DesktopDigest.sha256(raw) == "d234e516f336dd2a11d1332e73a37829dc878ff2eb940f4eaeb65ab0124fa830", "production key fingerprint")
        let spki = Data([0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00]) + raw
        check(DesktopDigest.sha256(spki) == "17859c4eba1b3536b44adf86979a29216d6823a34a91b69c5ac52cebb605ec4d", "production SPKI fingerprint")
        let manifest = Data(#"{"feed":"zag-loader-translations","schemaVersion":2}"#.utf8)
        let impostor = Curve25519.Signing.PrivateKey()
        expectError(.signature, "other key using the production key id") {
            _ = try DesktopTranslationFeed.verifyEnvelope(envelope(manifest, keyID: id, signer: impostor), keyring: production)
        }
        expectError(.untrustedKey, "development key id rejected by production keyring") {
            _ = try DesktopTranslationFeed.verifyEnvelope(envelope(manifest, keyID: "zl-dev-rehearsal", signer: impostor), keyring: production)
        }
        expectError(.untrustedKey, "unknown key id rejected") {
            _ = try DesktopTranslationFeed.verifyEnvelope(envelope(manifest, keyID: "zag-loader-translations-v2", signer: impostor), keyring: production)
        }
        // Rotation: two trusted keys during a transition; a revoked key stays rejected.
        let current = Curve25519.Signing.PrivateKey(), next = Curve25519.Signing.PrivateKey()
        let rotating = DesktopTranslationKeyring(keys: ["k-current": current.publicKey, "k-next": next.publicKey], revoked: [])
        check((try? DesktopTranslationFeed.verifyEnvelope(envelope(manifest, keyID: "k-next", signer: next), keyring: rotating))?.keyID == "k-next", "rotation accepts new key")
        let revoked = DesktopTranslationKeyring(keys: ["k-current": current.publicKey, "k-next": next.publicKey], revoked: ["k-current"])
        expectError(.untrustedKey, "revoked key rejected") {
            _ = try DesktopTranslationFeed.verifyEnvelope(envelope(manifest, keyID: "k-current", signer: current), keyring: revoked)
        }
        check(!DesktopTranslationKeyring(keys: ["k": current.publicKey], revoked: ["k"]).isConfigured, "fully revoked keyring is not configured")
        // Domain separation: a signature over the bare bytes (as other protocols sign) is not accepted.
        let single = DesktopTranslationKeyring(keys: ["k-current": current.publicKey], revoked: [])
        expectError(.signature, "signature without translation domain rejected") {
            _ = try DesktopTranslationFeed.verifyEnvelope(envelope(manifest, keyID: "k-current", signer: current, domain: false), keyring: single)
        }
    }

    static func testSignedUpdates() {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = library(root)
        var feed = Feed()
        // Not configured: an empty keyring never fetches and reports not configured.
        let empty = DesktopTranslationKeyring(keys: [:], revoked: [])
        check(!empty.isConfigured, "empty keyring is not configured")
        let unconfigured = DesktopTranslationFeedClient(feed: feed.url, keyring: empty, appVersion: "1.2.0") { _, _ in
            throw DesktopTranslationError.storage   // never reached: fetching would surface as an error, not .notConfigured
        }
        check((try? wait { try await unconfigured.check(library: library, now: now) }.get()) == .notConfigured, "unconfigured feed")
        // Offline: no change, bundled catalogues still work.
        expectError(nil, "offline feed") { _ = try checkFeed(feed, library) }
        check(library.value("Install", language: "de") == "Installieren", "offline operation")
        // Valid manifest with an update and an additional language.
        let catalanData = package(catalan, version: 1, ["Install": "Instal·la"])
        feed.publish(sequence: 5, items: [deUpdate(version: 2, ["Install": "Installation"]),
                                          .init(metadata: catalan, kind: "additional", version: 1, data: catalanData, keyCount: 1, path: "catalogs/ca-1.json")])
        guard case .available(let update)? = try? checkFeed(feed, library) else { failures.append("valid manifest accepted"); return }
        check(update.artifacts.count == 2 && update.manifest.keyID == feed.keyID, "valid manifest accepted")
        check((try? library.install(update))?.added == ["ca"], "official new language registered")
        library.mirrorSequenceFloor()
        check(library.entry("ca")?.origin == .official && library.value("Install", language: "ca") == "Instal·la", "official language served")
        check(library.value("Install", language: "de") == "Installation", "official update installed")
        check((try? checkFeed(feed, library)) == .upToDate(5), "same manifest is up to date")
        // Duplicate installation of the same verified update is a no-op.
        check((try? library.install(update)) == DesktopTranslationLibrary.InstallReport(), "duplicate update ignored")
        // Replay of an older manifest.
        var replay = feed
        replay.publish(sequence: 4, items: [deUpdate(version: 2, ["Install": "Replay"])])
        expectError(.replayed, "replayed manifest") { _ = try checkFeed(replay, library) }
        // Equivocation: same sequence, different content.
        var fork = feed
        fork.publish(sequence: 5, items: [deUpdate(version: 2, ["Install": "Fork"])])
        expectError(.replayed, "equivocating manifest") { _ = try checkFeed(fork, library) }
        // Downgrade of a catalogue version under a newer sequence.
        var downgrade = feed
        downgrade.publish(sequence: 6, items: [deUpdate(version: 1, ["Install": "Old"])])
        if case .available(let older)? = try? checkFeed(downgrade, library) {
            check(older.artifacts.isEmpty, "older catalogue not downloaded")
        }
        var forced = feed
        forced.publish(sequence: 7, items: [deUpdate(version: 1, ["Install": "Old"])])
        let forcedArtifact = try? DesktopTranslationFeed.verifyArtifact(deUpdate(version: 1, ["Install": "Old"]).data, entry: .init(
            metadata: DesktopBundledLanguages.metadata("de")!, kind: .update, catalogVersion: 1, sourceCatalog: source, path: "catalogs/de-1.json",
            sha256: DesktopDigest.sha256(deUpdate(version: 1, ["Install": "Old"]).data), size: deUpdate(version: 1, ["Install": "Old"]).data.count,
            keyCount: keys.count, contributors: []), sourceKeys: keys, sourceCatalog: source)
        if let forcedArtifact, case .available(var crafted)? = try? checkFeed(forced, library) {
            crafted.artifacts = [forcedArtifact]
            expectError(.downgrade, "downgrade rejected at install") { _ = try library.install(crafted) }
        } else { failures.append("downgrade fixture") }
        check(library.value("Install", language: "de") == "Installation", "last valid translation survives failed update")
        // Invalid signature, wrong key, revoked key.
        var tampered = feed
        tampered.publish(sequence: 9, items: [], tamper: true)
        expectError(.signature, "invalid signature") { _ = try checkFeed(tampered, library) }
        var foreign = feed
        foreign.publish(sequence: 9, items: [], signer: Curve25519.Signing.PrivateKey())
        expectError(.signature, "other key") { _ = try checkFeed(foreign, library) }
        var revokedFeed = feed
        revokedFeed.publish(sequence: 9, items: [])
        let revokedClient = revokedFeed.client(keyring: DesktopTranslationKeyring(keys: [feed.keyID: feed.key.publicKey], revoked: [feed.keyID]))
        check((try? wait { try await revokedClient.check(library: library, now: now) }.get()) == .notConfigured, "revoked key not trusted")
        let rotated = DesktopTranslationKeyring(keys: [feed.keyID: feed.key.publicKey, "zl-test-2027-a": Curve25519.Signing.PrivateKey().publicKey], revoked: [])
        check((try? wait { try await revokedFeed.client(keyring: rotated).check(library: library, now: now) }.get()) != nil, "rotation keeps both keys trusted")
        // Modified artifact.
        var modified = feed
        modified.publish(sequence: 10, items: [deUpdate(version: 5, ["Install": "Neu"])])
        modified.files["https://zagstore.app/translations/loader/v1/catalogs/de-5.json"]![10] ^= 0x01
        expectError(.artifactMismatch, "modified artifact") { _ = try checkFeed(modified, library) }
        var substituted = feed
        substituted.publish(sequence: 10, items: [deUpdate(version: 5, ["Install": "Neu"])])
        substituted.files["https://zagstore.app/translations/loader/v1/catalogs/de-5.json"] = deUpdate(version: 5, ["Install": "Neo"]).data
        expectError(.artifactMismatch, "substituted artifact") { _ = try checkFeed(substituted, library) }
        // Unsupported schema and expiry.
        var schema = feed
        schema.publish(sequence: 11, items: [], schema: 3)
        expectError(.unsupportedSchema, "unsupported manifest schema") { _ = try checkFeed(schema, library) }
        var expired = feed
        expired.publish(sequence: 11, items: [], published: "2026-01-01T00:00:00Z", expires: "2026-02-01T00:00:00Z")
        expectError(.expired, "expired manifest") { _ = try checkFeed(expired, library) }
        var future = feed
        future.publish(sequence: 11, items: [], published: "2027-01-01T00:00:00Z", expires: "2027-02-01T00:00:00Z")
        expectError(.invalidFile, "manifest from the future") { _ = try checkFeed(future, library) }
        // Application and catalogue compatibility.
        var application = feed
        application.publish(sequence: 11, items: [], minimum: "1.2.1")
        expectError(.incompatibleApplication, "application too old") { _ = try checkFeed(application, library) }
        expectError(.incompatibleApplication, "application too new") { _ = try checkFeed(feed, library, appVersion: "1.3.0") }
        var incompatible = feed
        let foreignSource = "sha256:" + String(repeating: "a", count: 64)
        incompatible.publish(sequence: 12, items: [], sourceCatalogs: [foreignSource])
        if case .available(let none)? = try? checkFeed(incompatible, library) { check(none.artifacts.isEmpty, "incompatible catalogue ignored") }
        else { failures.append("incompatible catalogue fixture") }
        let mismatched = package(DesktopBundledLanguages.metadata("de")!, version: 6, catalogues["de"]!, sourceCatalog: foreignSource)
        expectError(.artifactMismatch, "artifact for another catalogue") {
            _ = try DesktopTranslationFeed.verifyArtifact(mismatched, entry: .init(metadata: DesktopBundledLanguages.metadata("de")!, kind: .update, catalogVersion: 6,
                sourceCatalog: source, path: "catalogs/de-6.json", sha256: DesktopDigest.sha256(mismatched), size: mismatched.count, keyCount: keys.count, contributors: []),
                sourceKeys: keys, sourceCatalog: source)
        }
        let partial = package(DesktopBundledLanguages.metadata("de")!, version: 6, ["Install": "Teil"])
        expectError(.artifactMismatch, "incomplete official update") {
            _ = try DesktopTranslationFeed.verifyArtifact(partial, entry: .init(metadata: DesktopBundledLanguages.metadata("de")!, kind: .update, catalogVersion: 6,
                sourceCatalog: source, path: "catalogs/de-6.json", sha256: DesktopDigest.sha256(partial), size: partial.count, keyCount: 1, contributors: []),
                sourceKeys: keys, sourceCatalog: source)
        }
        // Unsafe destinations and redirects.
        for path in ["../official.json", "/etc/passwd.json", "https://evil.example/x.json", "catalogs/../../x.json", "catalogs/x.JSON", "x.json?y", "%2e%2e/x.json", "catalogs//x.json"] {
            expectError(.unsafeLocation, "unsafe path \(path)") { _ = try DesktopTranslationFeed.artifactURL(path, feed: feed.url) }
        }
        check((try? DesktopTranslationFeed.artifactURL("catalogs/de-2.json", feed: feed.url))?.absoluteString == "https://zagstore.app/translations/loader/v1/catalogs/de-2.json", "artifact URL")
        expectError(.unsafeLocation, "insecure feed") { _ = try DesktopTranslationFeed.artifactURL("x.json", feed: URL(string: "http://zagstore.app/translations/loader/v1.json")!) }
        check(!DesktopTranslationFeed.allowsRedirect(to: URL(string: "https://evil.example/translations/loader/v1.json"), feed: feed.url), "cross-host redirect rejected")
        check(!DesktopTranslationFeed.allowsRedirect(to: URL(string: "http://zagstore.app/translations/loader/v1.json"), feed: feed.url), "downgraded redirect rejected")
        check(!DesktopTranslationFeed.allowsRedirect(to: URL(string: "https://zagstore.app/other/v1.json"), feed: feed.url), "redirect outside feed rejected")
        check(DesktopTranslationFeed.allowsRedirect(to: URL(string: "https://zagstore.app/translations/loader/v1/catalogs/de-2.json"), feed: feed.url), "same-feed redirect allowed")
        // Oversized artifacts.
        var oversized = feed
        oversized.publish(sequence: 13, items: [deUpdate(version: 7, [:])])
        oversized.files["https://zagstore.app/translations/loader/v1/catalogs/de-7.json"] = Data(count: DesktopTranslationFeed.artifactLimit + 1)
        expectError(nil, "oversized artifact") { _ = try checkFeed(oversized, library) }
        let bigManifest = Data(count: DesktopTranslationFeed.manifestLimit * 2 + 1)
        expectError(.tooLarge, "oversized manifest") { _ = try DesktopTranslationFeed.verifyEnvelope(bigManifest, keyring: feed.keyring) }
        // Failed installation leaves the last valid catalogue.
        var good = feed
        good.publish(sequence: 14, items: [deUpdate(version: 8, ["Install": "Acht"])])
        if case .available(let next)? = try? checkFeed(good, library) {
            library.faultInjection = { phase in if phase == .staged { throw CocoaError(.fileWriteOutOfSpace) } }
            expectError(.storage, "install failure") { _ = try library.install(next) }
            library.faultInjection = nil
            check(library.value("Install", language: "de") == "Installation" && library.feedState().highestSequence == 5, "failed install keeps previous state")
            check((try? library.install(next)) != nil && library.value("Install", language: "de") == "Acht", "retry succeeds")
        } else { failures.append("install failure fixture") }
        // Last-known-good: a damaged current file falls back to the previous official catalogue.
        let official = root.appendingPathComponent("Store/languages/" + DesktopTranslationLibrary.slot("de") + "/official.json")
        try! Data("damaged".utf8).write(to: official)
        library.invalidate()
        check(library.value("Install", language: "de") == "Installation", "last known good official catalogue")
        // Replay floor survives deletion of the feed state file.
        try? FileManager.default.removeItem(at: root.appendingPathComponent("Store/feed.json"))
        library.mirrorSequenceFloor()
        check(library.feedState().highestSequence >= 5, "sequence floor mirrored")
        UserDefaults.standard.removeObject(forKey: DesktopTranslationLibrary.sequenceFloorKey(root.appendingPathComponent("Store")))
    }

    static func testBidi() {
        check(DesktopBidi.isolate("user@example.com") == "\u{2066}user@example.com\u{2069}", "isolate")
        check(DesktopBidi.isolate("") == "", "empty isolate")
        let template = "الإصدار {0} ({1})"
        check(DesktopTemplate.substitute(template, arguments: ["1.2.0", "5"], isolate: true) == "الإصدار \u{2066}1.2.0\u{2069} (\u{2066}5\u{2069})", "RTL arguments isolated")
        check(DesktopTemplate.substitute("Version {0} ({1})", arguments: ["1.2.0", "5"], isolate: false) == "Version 1.2.0 (5)", "LTR arguments unchanged")
        check(DesktopTemplate.substitute("{1} {0} {2}", arguments: ["a", "b"], isolate: false) == "b a {2}", "missing argument left visible")
        // Isolates are inserted by the application, never accepted from a translation.
        check(!DesktopUnicodePolicy.isSafeText(DesktopBidi.isolate("x"), language: "ar"), "isolates rejected in translations")
    }

    static func testBundledCatalogues(_ directory: URL) {
        // The feed tooling's copy of the bundled metadata must match the application table.
        let metadataFile = directory.deletingLastPathComponent().appendingPathComponent("docs/bundled-language-metadata.json")
        let published = (try? Data(contentsOf: metadataFile)).flatMap { try? JSONDecoder().decode([String: DesktopLanguageMetadata].self, from: $0) }
        check(published == Dictionary(uniqueKeysWithValues: DesktopBundledLanguages.table.map { ($0.id, $0) }), "tooling metadata matches bundled table")
        guard let manifestData = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
              let languages = manifest["languages"] as? [[String: Any]] else { failures.append("bundled manifest"); return }
        let ids = languages.compactMap { $0["id"] as? String }
        check(ids.count == 40 && ids == DesktopBundledLanguages.table.map(\.id), "40 bundled languages in metadata order")
        var english: [String: String] = [:]
        var all: [String: [String: String]] = [:]
        for id in ids {
            let url = directory.appendingPathComponent(id + ".lproj/Localizable.strings")
            guard let data = try? Data(contentsOf: url),
                  let entries = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String] else { failures.append("load \(id)"); continue }
            all[id] = entries
            if id == "en" { english = entries }
        }
        let sourceKeys = Set(english.keys)
        check(sourceKeys.count >= 1134, "source catalogue size")
        var invalid: [String] = []
        for (id, entries) in all {
            check(Set(entries.keys) == sourceKeys, "\(id) key set")
            for (key, value) in entries where !DesktopUnicodePolicy.isValidTranslation(value, key: key, language: id) { invalid.append(id + ": " + key) }
        }
        check(invalid.isEmpty, "all bundled translations satisfy the Unicode policy: \(invalid.prefix(5))")
        for id in ["ar", "he", "fa", "ur"] {
            check(DesktopBundledLanguages.metadata(id)?.direction == .rtl && DesktopLanguageTag.expectedDirection(id) == .rtl, "\(id) is right-to-left")
            check(all[id]?.count == sourceKeys.count, "\(id) loads")
        }
        check(DesktopBundledLanguages.table.filter { $0.direction == .rtl }.map(\.id).sorted() == ["ar", "fa", "he", "ur"], "exactly four RTL bundled languages")
        let persian = all["fa"] ?? [:]
        check(persian.values.filter { $0.contains("\u{200C}") }.count >= 10, "Persian non-joiners restored")
        check(persian["Updates"] == "به\u{200C}روزرسانی\u{200C}ها", "Persian Updates typography")
        // Bundled metadata agrees with tag validation.
        for metadata in DesktopBundledLanguages.table {
            check((try? DesktopTranslationExchange.validateMetadata(metadata)) != nil, "bundled metadata \(metadata.id)")
            check(DesktopLanguageTag.expectedDirection(metadata.id) == metadata.direction, "bundled direction \(metadata.id)")
        }
        // A real-size library loads quickly.
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let real = DesktopTranslationLibrary(root: root, folder: nil, bundled: .init(languages: DesktopBundledLanguages.table, catalogVersion: 1, contributors: [:],
                                                                                    catalogue: { all[$0] }), sourceKeys: sourceKeys)
        let start = Date()
        for id in ids { _ = real.table(id) }
        let elapsed = Date().timeIntervalSince(start)
        check(elapsed < 2.0, "40 effective tables built in \(elapsed)s")
        check(real.value("Language", language: "fa") == all["fa"]?["Language"], "real catalogue lookup")
    }
}
