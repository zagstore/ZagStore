import Foundation

/// JSON wording overrides are data only. Never modify the signed application.
final class ZagPersonalTranslations: @unchecked Sendable {
    static let revisionKey = "ZagStore.translationRevision"
    /// Replaceable for tests; the app uses the default instance.
    static var shared = ZagPersonalTranslations()
    /// Bundled languages plus every language the registry knows (installed or offered).
    static var supported: Set<String> { ZagLanguageRegistry.builtInIDs.union(ZagLanguageRegistry.shared.knownIDs) }
    static let maxBytes = 4 * 1024 * 1024
    private let lock = NSLock()
    private let directory: URL?
    private let defaultsURL: (String) -> URL?
    private let isKnown: (String) -> Bool
    private var cache: [String: [String: String]] = [:]
    private var baselines: [String: [String: Any]] = [:]
    private var officialCache: [String: Official] = [:]
    private var officialLoaded = Set<String>()

    struct Official: Codable {
        let revision: Int
        let schema: String
        let digest: String
        let updatedAt: Date
        let wording: [String: String]
    }


    enum Failure: LocalizedError {
        case unavailable, invalidJSON, invalidKey(String), unsupportedEdit(String)
        var errorDescription: String? {
            switch self {
            case .unavailable: return ZagAppLanguage.localized("Translation resources are unavailable.")
            case .invalidJSON: return ZagAppLanguage.localized("Invalid or oversized translation JSON file.")
            case .invalidKey(let key): return "Unknown translation key: \(key)"
            case .unsupportedEdit(let key): return "This translation cannot be changed at runtime: \(key)"
            }
        }
    }

    init(directory: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("ZagStore/Translations", isDirectory: true), defaultsURL: @escaping (String) -> URL? = { lang in
        Bundle.main.url(forResource: "ZagTranslationDefaults-\(lang)", withExtension: "json") ?? Bundle.main.url(forResource: "ZagTranslationDefaults-\(lang)", withExtension: "json", subdirectory: "TranslationDefaults")
    }, isKnown: @escaping (String) -> Bool = { ZagLanguageRegistry.shared.isKnown($0) }) {
        self.directory = directory
        self.defaultsURL = defaultsURL
        self.isKnown = isKnown
    }
    private func supports(_ language: String) -> Bool {
        ZagLanguageRegistry.isBuiltIn(language) || isKnown(language)
    }

    // Accept the exact developer export schema: objects, strings and null.
    // Foundation's JSON parser alone does not reject duplicate object keys.
    private struct Scanner {
        let bytes: [UInt8]
        var i = 0
        mutating func ws() { while i < bytes.count && [9, 10, 13, 32].contains(bytes[i]) { i += 1 } }
        mutating func eat(_ c: UInt8) -> Bool { ws(); guard i < bytes.count, bytes[i] == c else { return false }; i += 1; return true }
        mutating func string() throws -> String {
            ws(); let start = i
            guard eat(34) else { throw Failure.invalidJSON }
            while i < bytes.count {
                let c = bytes[i]; i += 1
                if c == 92 { guard i < bytes.count else { throw Failure.invalidJSON }; i += 1 }
                else if c == 34 {
                    guard let value = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<i])) else { throw Failure.invalidJSON }
                    return value
                }
            }
            throw Failure.invalidJSON
        }
        mutating func value(_ depth: Int) throws {
            guard depth <= 24 else { throw Failure.invalidJSON }
            ws(); guard i < bytes.count else { throw Failure.invalidJSON }
            if bytes[i] == 34 { _ = try string(); return }
            if eat(123) {
                var keys = Set<String>()
                if eat(125) { return }
                repeat {
                    let key = try string()
                    guard keys.insert(key).inserted, eat(58) else { throw Failure.invalidJSON }
                    try value(depth + 1)
                    if eat(125) { return }
                } while eat(44)
                throw Failure.invalidJSON
            }
            if bytes[i...].starts(with: [110, 117, 108, 108]) { i += 4; return }
            throw Failure.invalidJSON
        }
    }
    static func decode(_ data: Data) throws -> [String: Any] {
        guard !data.isEmpty, data.count <= maxBytes else { throw Failure.invalidJSON }
        var scanner = Scanner(bytes: Array(data))
        try scanner.value(0); scanner.ws()
        guard scanner.i == data.count,
              let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.invalidJSON }
        return result
    }
    static func read(_ url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw Failure.invalidJSON }
        return data
    }
    private static func encode(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
    private func baseline(_ language: String) throws -> [String: Any] {
        guard supports(language) else { throw Failure.unavailable }
        if let value = baselines[language] { return value }
        let value: [String: Any]
        if ZagLanguageRegistry.isBuiltIn(language) {
            guard let url = defaultsURL(language) else { throw Failure.unavailable }
            value = try Self.decode(Self.read(url))
        } else {
            // A downloaded language has no bundled file: the UK English key set
            // with every value missing, so all wording comes from its signed pack
            // or personal corrections and anything absent falls back to UK English.
            // Bundled files are never consulted or created for it.
            value = try baseline("en-GB").mapValues { _ in NSNull() }
        }
        baselines[language] = value
        return value
    }
    private func path(_ language: String) throws -> URL {
        guard supports(language), ZagLanguageTag.canonical(language) == language, let directory else { throw Failure.unavailable }
        return directory.appendingPathComponent(language + ".json")
    }
    /// Only unformatted, existing plain wording may be edited in this phase.
    /// Native stringsdict/substitution entries are preserved exactly.
    private static func allowed(_ key: String, _ reference: String, _ value: String, language: String) -> Bool {
        // Downloaded languages also meet the catalogue's Unicode policy (no invisible
        // or bidirectional-override characters, bounded combining marks).
        if !ZagLanguageRegistry.isBuiltIn(language),
           !ZagLanguageText.isSafe(value, language: language, maximumScalars: 16_384, lineBreaks: true) { return false }
        guard ZagTranslationTemplate.compatible(key, value),
              !key.contains("%"), !reference.contains("%"), !value.contains("%"),
              !key.contains("\\"), !reference.contains("http://"), !reference.contains("https://"),
              !key.contains("http://"), !key.contains("https://"),
              !value.contains("http://"), !value.contains("https://"),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf8.count <= 32768,
              !value.unicodeScalars.contains(where: { $0.value < 32 && ![9,10,13].contains($0.value) }),
              reference.hasPrefix(" ") == value.hasPrefix(" "), reference.hasSuffix(" ") == value.hasSuffix(" ") else { return false }
        return true
    }
    // A missing translation can be supplied by the user, provided the
    // English source is an ordinary string, not a plural/substitution.
    private func plainReference(_ key: String, in base: [String: Any]) -> String? {
        if let value = base[key] as? String { return value }
        guard base[key] is NSNull else { return nil }
        return (try? baseline("en-GB"))?[key] as? String
    }

    private func load(_ language: String) throws -> [String: String] {
        if let value = cache[language] { return value }
        let base = try baseline(language), url = try path(language)
        var result: [String: String] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            let saved = try Self.decode(Self.read(url))
            // App updates may remove keys or change their structure. Keep the
            // file untouched but ignore incompatible entries for display.
            for (key, item) in saved {
                if let reference = plainReference(key, in: base), let value = item as? String,
                   Self.allowed(key, reference, value, language: language) { result[key] = value }
            }
        }
        cache[language] = result
        return result
    }
    // The official layer is separate from personal overrides. Its caller verifies
    // the signed manifest and exact download digest before installation.
    // Never use a downloaded catalogue as a schema or validation authority.
    private func officialPath(_ language: String) throws -> URL {
        try path(language).deletingLastPathComponent()
            .appendingPathComponent("Official", isDirectory: true)
            .appendingPathComponent(language + ".json")
    }
    func schemaData() throws -> Data {
        guard let url = defaultsURL("en-GB") else { throw Failure.unavailable }
        return try Self.read(url)
    }
    private func officialValid(_ entry: Official, language: String) throws -> Bool {
        guard entry.revision > 0, entry.schema.count == 64, entry.digest.count == 64 else { return false }
        let base = try baseline(language)
        return entry.wording.allSatisfy { key, value in
            guard let reference = plainReference(key, in: base) else { return false }
            return Self.allowed(key, reference, value, language: language)
        }
    }
    private func official(_ language: String) -> Official? {
        if officialLoaded.contains(language) { return officialCache[language] }
        officialLoaded.insert(language)
        guard let url = try? officialPath(language),
              let data = try? Self.read(url),
              let entry = try? JSONDecoder().decode(Official.self, from: data),
              (try? officialValid(entry, language: language)) == true else { return nil }
        officialCache[language] = entry
        return entry
    }
    func officialInfo(language: String) -> Official? {
        lock.lock(); defer { lock.unlock() }
        return official(language)
    }
    @discardableResult
    func installOfficial(_ data: Data, language: String, revision: Int,
                         schema: String, digest: String, updatedAt: Date) throws -> Bool {
        let decoded = try Self.decode(data)
        guard let wording = decoded as? [String: String] else { throw Failure.invalidJSON }
        lock.lock(); defer { lock.unlock() }
        let entry = Official(revision: revision, schema: schema, digest: digest,
                             updatedAt: updatedAt, wording: wording)
        guard try officialValid(entry, language: language) else { throw Failure.invalidJSON }
        if let old = official(language) {
            guard revision >= old.revision else { throw Failure.invalidJSON }
            if revision == old.revision {
                guard old.digest == digest && old.schema == schema else { throw Failure.invalidJSON }
                return false
            }
        }
        let url = try officialPath(language)
        let encoded = try JSONEncoder().encode(entry)
        guard encoded.count <= Self.maxBytes else { throw Failure.invalidJSON }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded.write(to: url, options: .atomic)
        officialCache[language] = entry
        officialLoaded.insert(language)
        return true
    }
    /// Official updates and bundled JSON are consulted before compiled strings.
    /// Schema is computed once by the app from the bundled English resource.
    func resolved(_ key: String, language: String, schema: String?) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let personal = (try? load(language))?[key] { return personal }
        if let schema, let entry = official(language), entry.schema == schema,
           let value = entry.wording[key] { return value }
        return (try? baseline(language))?[key] as? String
    }

    func bundled(_ key: String, language: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return (try? baseline(language))?[key] as? String
    }

    func override(_ key: String, language: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return (try? load(language))?[key]
    }
    func export(language: String, schema: String? = nil) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        var base = try baseline(language)
        if let schema, let entry = official(language), entry.schema == schema {
            for (key, value) in entry.wording { base[key] = value }
        }
        for (key, value) in try load(language) { base[key] = value }
        return try Self.encode(base)
    }
    @discardableResult
    func install(_ data: Data, language: String, schema: String? = nil) throws -> Int {
        let input = try Self.decode(data)
        lock.lock(); defer { lock.unlock() }
        let base = try baseline(language), url = try path(language)
        var next = try load(language)
        for (key, item) in input {
            guard let reference = base[key] else { throw Failure.invalidKey(key) }
            if item is NSNull { continue }
            if let value = item as? String, let original = plainReference(key, in: base) {
                let officialValue = official(language).flatMap { $0.schema == schema ? $0.wording[key] : nil }
                if value == (officialValue ?? original) { next.removeValue(forKey: key); continue }
                guard Self.allowed(key, original, value, language: language) else { throw Failure.unsupportedEdit(key) }
                next[key] = value
            } else if let a = reference as? NSObject, let b = item as? NSObject, a.isEqual(b) {
                continue
            } else { throw Failure.unsupportedEdit(key) }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Preserve previously saved keys that a newer app no longer understands.
        var persisted: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            persisted = try Self.decode(Self.read(url))
        }
        for key in base.keys { persisted.removeValue(forKey: key) }
        for (key, value) in next { persisted[key] = value }
        try Self.encode(persisted).write(to: url, options: .atomic)
        cache[language] = next
        return next.count
    }
    func reload(language: String) throws {
        lock.lock(); defer { lock.unlock() }
        cache.removeValue(forKey: language)
        _ = try load(language)
    }
    func restore(language: String) throws {
        lock.lock(); defer { lock.unlock() }
        let url = try path(language)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        cache.removeValue(forKey: language)
    }
}

// Numbered, data-only placeholders. Unlike printf, replacement values are
// never interpreted as a format string or scanned again.
enum ZagTranslationTemplate {
    private static let pattern = try! NSRegularExpression(pattern: #"\{([0-9]+)\}"#)

    static func markers(_ value: String) -> [String] {
        let ns = value as NSString
        return pattern.matches(in: value, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 1)) }.sorted()
    }

    static func compatible(_ key: String, _ value: String) -> Bool {
        markers(key) == markers(value)
    }

    static func render(_ key: String, translation: String, arguments: [String]) -> String {
        let expected = arguments.indices.map(String.init).sorted()
        guard markers(key) == expected else { return key }
        let chosen = compatible(key, translation) ? translation : key
        let ns = chosen as NSString
        var output = ""
        var cursor = 0
        for match in pattern.matches(in: chosen, range: NSRange(location: 0, length: ns.length)) {
            guard let index = Int(ns.substring(with: match.range(at: 1))),
                  arguments.indices.contains(index) else { return key }
            output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            output += arguments[index]
            cursor = NSMaxRange(match.range)
        }
        output += ns.substring(from: cursor)
        return output
    }
}

/// Cardinal plural categories for integer counts. Bundled languages keep their
/// established rules; downloaded languages use their compiled family. Native
/// typed localisation remains the fallback for other numeric types.
enum ZagTranslationPlural {
    static func category(_ count: Int, language: String) -> String {
        (ZagLanguageRegistry.shared.descriptor(language)?.plural ?? .one).category(count)
    }
}
