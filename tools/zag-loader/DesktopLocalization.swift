import Foundation
import CryptoKit
import Darwin

// Localisation infrastructure shared by the application and its standalone
// regression tests. Translations are inert display data: they are never
// executed, never used as commands or identifiers, and never used directly as
// filesystem paths.

// MARK: - Errors

enum DesktopTranslationError: Error, Equatable {
    case invalidFile, unsupportedSchema, invalidIdentifier, ambiguousIdentifier, duplicateLanguage
    case invalidMetadata, invalidTranslation, incompatibleSource, tooLarge, emptyCatalogue
    case unknownLanguage, notRemovable, newerStore, storage, corrupt
    case signature, untrustedKey, replayed, downgrade, expired, incompatibleApplication
    case unsafeLocation, artifactMismatch, unavailable

    // English catalogue keys. Technical detail is not shown to the user.
    var messageKey: String {
        switch self {
        case .duplicateLanguage: return "This language is already installed."
        case .invalidIdentifier, .ambiguousIdentifier: return "The language identifier is invalid or ambiguous."
        case .incompatibleSource, .incompatibleApplication: return "This translation is not compatible with this version of Zag Loader."
        case .storage, .newerStore, .notRemovable, .unknownLanguage: return "Could not complete the translation change. Existing translations kept."
        case .unavailable: return "Translation updates are not configured."
        case .signature, .untrustedKey, .replayed, .downgrade, .expired, .unsafeLocation, .artifactMismatch:
            return "Translation update failed. Existing translations kept."
        default: return "Invalid translation file. Existing translations kept."
        }
    }
}

// MARK: - Digests and the source catalogue

enum DesktopDigest {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    // Order-independent content digest: sorted key, NUL, value, NUL.
    static func catalogue(_ entries: [String: String]) -> String {
        var data = Data()
        for key in DesktopSourceCatalog.sorted(entries.keys) {
            data.append(contentsOf: Array(key.utf8)); data.append(0)
            data.append(contentsOf: Array(entries[key]!.utf8)); data.append(0)
        }
        return "sha256:" + sha256(data)
    }
}

enum DesktopSourceCatalog {
    // Unicode scalar order, identical to Python's default string ordering.
    static func sorted<S: Sequence>(_ keys: S) -> [String] where S.Element == String {
        keys.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
    }
    // The identifier binds translations to the exact set of interface keys.
    static func identifier<S: Sequence>(_ keys: S) -> String where S.Element == String {
        var data = Data()
        for key in sorted(keys) { data.append(contentsOf: Array(key.utf8)); data.append(0x0A) }
        return "sha256:" + DesktopDigest.sha256(data)
    }
}

// MARK: - Strict JSON

// Rejects duplicate keys, fractional numbers, invalid UTF-8 and deep nesting.
// Foundation's parser silently accepts duplicate keys.
indirect enum DesktopJSON: Equatable {
    case object([String: DesktopJSON]), array([DesktopJSON]), string(String), integer(Int), bool(Bool), null

    var object: [String: DesktopJSON]? { if case .object(let value) = self { return value }; return nil }
    var array: [DesktopJSON]? { if case .array(let value) = self { return value }; return nil }
    var string: String? { if case .string(let value) = self { return value }; return nil }
    var integer: Int? { if case .integer(let value) = self { return value }; return nil }

    static func parse(_ data: Data, maximumDepth: Int = 8, maximumMembers: Int = 50_000) throws -> DesktopJSON {
        var parser = DesktopJSONParser(bytes: [UInt8](data), maximumDepth: maximumDepth, maximumMembers: maximumMembers)
        return try parser.document()
    }
}

private struct DesktopJSONParser {
    let bytes: [UInt8]
    let maximumDepth: Int
    let maximumMembers: Int
    var index = 0
    var members = 0

    init(bytes: [UInt8], maximumDepth: Int, maximumMembers: Int) {
        self.bytes = bytes; self.maximumDepth = maximumDepth; self.maximumMembers = maximumMembers
    }

    mutating func document() throws -> DesktopJSON {
        skipSpace()
        let value = try parseValue(depth: 0)
        skipSpace()
        guard index == bytes.count else { throw DesktopTranslationError.invalidFile }
        return value
    }

    mutating func skipSpace() {
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
    }

    mutating func expect(_ byte: UInt8) throws {
        guard index < bytes.count, bytes[index] == byte else { throw DesktopTranslationError.invalidFile }
        index += 1
    }

    mutating func parseValue(depth: Int) throws -> DesktopJSON {
        guard depth <= maximumDepth, index < bytes.count else { throw DesktopTranslationError.invalidFile }
        switch bytes[index] {
        case UInt8(ascii: "{"):
            index += 1
            var result: [String: DesktopJSON] = [:]
            skipSpace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "}") { index += 1; return .object(result) }
            while true {
                skipSpace()
                let key = try parseString()
                skipSpace(); try expect(UInt8(ascii: ":")); skipSpace()
                guard result[key] == nil else { throw DesktopTranslationError.invalidFile }
                members += 1
                guard members <= maximumMembers else { throw DesktopTranslationError.tooLarge }
                result[key] = try parseValue(depth: depth + 1)
                skipSpace()
                guard index < bytes.count else { throw DesktopTranslationError.invalidFile }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                try expect(UInt8(ascii: "}"))
                return .object(result)
            }
        case UInt8(ascii: "["):
            index += 1
            var result: [DesktopJSON] = []
            skipSpace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "]") { index += 1; return .array(result) }
            while true {
                skipSpace()
                members += 1
                guard members <= maximumMembers else { throw DesktopTranslationError.tooLarge }
                result.append(try parseValue(depth: depth + 1))
                skipSpace()
                guard index < bytes.count else { throw DesktopTranslationError.invalidFile }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                try expect(UInt8(ascii: "]"))
                return .array(result)
            }
        case UInt8(ascii: "\""): return .string(try parseString())
        case UInt8(ascii: "t"): try literal("true"); return .bool(true)
        case UInt8(ascii: "f"): try literal("false"); return .bool(false)
        case UInt8(ascii: "n"): try literal("null"); return .null
        default: return .integer(try parseInteger())
        }
    }

    mutating func literal(_ word: String) throws {
        for byte in word.utf8 { try expect(byte) }
    }

    mutating func parseInteger() throws -> Int {
        let start = index
        if index < bytes.count, bytes[index] == UInt8(ascii: "-") { index += 1 }
        let digits = index
        while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) { index += 1 }
        let count = index - digits
        guard count > 0, count <= 15, !(count > 1 && bytes[digits] == UInt8(ascii: "0")) else { throw DesktopTranslationError.invalidFile }
        if index < bytes.count, [UInt8(ascii: "."), UInt8(ascii: "e"), UInt8(ascii: "E")].contains(bytes[index]) {
            throw DesktopTranslationError.invalidFile
        }
        guard let text = String(bytes: bytes[start..<index], encoding: .ascii), let value = Int(text) else {
            throw DesktopTranslationError.invalidFile
        }
        return value
    }

    mutating func hex4() throws -> UInt32 {
        guard index + 4 <= bytes.count else { throw DesktopTranslationError.invalidFile }
        var value: UInt32 = 0
        for _ in 0..<4 {
            let byte = bytes[index]; index += 1
            let digit: UInt32
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = UInt32(byte - UInt8(ascii: "0"))
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = UInt32(byte - UInt8(ascii: "a") + 10)
            case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = UInt32(byte - UInt8(ascii: "A") + 10)
            default: throw DesktopTranslationError.invalidFile
            }
            value = value * 16 + digit
        }
        return value
    }

    mutating func parseString() throws -> String {
        try expect(UInt8(ascii: "\""))
        var buffer: [UInt8] = []
        while true {
            guard index < bytes.count else { throw DesktopTranslationError.invalidFile }
            let byte = bytes[index]; index += 1
            switch byte {
            case UInt8(ascii: "\""):
                guard let text = String(bytes: buffer, encoding: .utf8) else { throw DesktopTranslationError.invalidFile }
                return text
            case UInt8(ascii: "\\"):
                guard index < bytes.count else { throw DesktopTranslationError.invalidFile }
                let escape = bytes[index]; index += 1
                switch escape {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): buffer.append(escape)
                case UInt8(ascii: "b"): buffer.append(0x08)
                case UInt8(ascii: "f"): buffer.append(0x0C)
                case UInt8(ascii: "n"): buffer.append(0x0A)
                case UInt8(ascii: "r"): buffer.append(0x0D)
                case UInt8(ascii: "t"): buffer.append(0x09)
                case UInt8(ascii: "u"):
                    var scalar = try hex4()
                    if (0xD800...0xDBFF).contains(scalar) {
                        try expect(UInt8(ascii: "\\")); try expect(UInt8(ascii: "u"))
                        let low = try hex4()
                        guard (0xDC00...0xDFFF).contains(low) else { throw DesktopTranslationError.invalidFile }
                        scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                    } else if (0xDC00...0xDFFF).contains(scalar) {
                        throw DesktopTranslationError.invalidFile
                    }
                    guard let value = Unicode.Scalar(scalar) else { throw DesktopTranslationError.invalidFile }
                    buffer.append(contentsOf: Array(String(Character(value)).utf8))
                default: throw DesktopTranslationError.invalidFile
                }
            default:
                guard byte >= 0x20 else { throw DesktopTranslationError.invalidFile }
                buffer.append(byte)
            }
        }
    }
}

// MARK: - Language identifiers

enum DesktopLanguageDirection: String, Codable, Equatable { case ltr, rtl }

// "Custom modifications" are a layer on any origin, not an origin.
enum DesktopLanguageOrigin: String, Codable, Equatable { case bundled, official, community }

struct DesktopContributor: Codable, Equatable, Hashable {
    var name: String
    var role: String?
    static let roles: Set<String> = ["translator", "reviewer", "maintainer"]
}

struct DesktopLanguageMetadata: Codable, Equatable {
    var id: String
    var nativeName: String
    var englishName: String?
    var region: String?
    var direction: DesktopLanguageDirection
}

enum DesktopLanguageTag {
    struct Parts: Equatable { var language: String; var script: String?; var region: String?; var variants: [String] }

    static let maximumLength = 35
    // Special-purpose codes and the private-use range qaa–qtz are never installable.
    static let reserved: Set<String> = ["und", "mul", "mis", "zxx", "root"]
    // Deprecated codes have modern replacements; accepting both would be ambiguous.
    static let deprecated: Set<String> = ["iw", "in", "ji", "jw", "mo", "sh"]
    // Individual languages that duplicate an existing macrolanguage entry.
    static let aliases: [String: String] = ["no": "nb", "fil": "tl", "zsm": "ms", "pes": "fa", "arb": "ar",
                                            "cmn": "zh", "ekk": "et", "lvs": "lv", "swh": "sw", "tw": "ak"]
    static let rightToLeftScripts: Set<String> = ["Arab", "Aran", "Hebr", "Thaa", "Syrc", "Nkoo", "Adlm",
                                                  "Rohg", "Samr", "Mand", "Mend", "Yezi"]

    static func parse(_ raw: String) -> Parts? {
        guard !raw.isEmpty, raw.utf8.count <= maximumLength,
              raw.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }) else { return nil }
        let subtags = raw.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard let first = subtags.first, (2...3).contains(first.count), first.allSatisfy(\.isLetter) else { return nil }
        var parts = Parts(language: first.lowercased(), script: nil, region: nil, variants: [])
        var index = 1
        if index < subtags.count, subtags[index].count == 4, subtags[index].allSatisfy(\.isLetter) {
            parts.script = subtags[index].prefix(1).uppercased() + subtags[index].dropFirst().lowercased(); index += 1
        }
        if index < subtags.count {
            let tag = subtags[index]
            if tag.count == 2, tag.allSatisfy(\.isLetter) { parts.region = tag.uppercased(); index += 1 }
            else if tag.count == 3, tag.allSatisfy(\.isNumber) { parts.region = tag; index += 1 }
        }
        while index < subtags.count {
            let tag = subtags[index].lowercased()
            let valid = (5...8).contains(tag.count) || (tag.count == 4 && tag.first!.isNumber)
            guard valid, !parts.variants.contains(tag), parts.variants.count < 2 else { return nil }
            parts.variants.append(tag); index += 1
        }
        guard !reserved.contains(parts.language), !(parts.language >= "qaa" && parts.language <= "qtz" && parts.language.count == 3) else { return nil }
        return parts
    }

    static func canonical(_ raw: String) -> String? {
        guard let parts = parse(raw) else { return nil }
        return ([parts.language, parts.script, parts.region].compactMap { $0 } + parts.variants).joined(separator: "-")
    }

    // Likely-subtag expansion detects "de-DE" versus "de" and "pt" versus "pt-BR".
    static func comparisonKey(_ id: String) -> String {
        guard var parts = parse(id) else { return id.lowercased() }
        if let alias = aliases[parts.language], let target = parse(alias) {
            parts.language = target.language
            parts.script = parts.script ?? target.script
        }
        var normalised = ([parts.language, parts.script, parts.region].compactMap { $0 } + parts.variants).joined(separator: "-")
        // The bundled "en" catalogue is British English.
        if normalised == "en" { normalised = "en-GB" }
        return Locale.Language(identifier: normalised).maximalIdentifier.lowercased()
    }

    static func script(of id: String) -> String? {
        guard let parts = parse(id) else { return nil }
        if let script = parts.script { return script }
        return Locale.Language(identifier: id).script?.identifier
    }

    static func expectedDirection(_ id: String) -> DesktopLanguageDirection? {
        guard let script = script(of: id) else { return nil }
        return rightToLeftScripts.contains(script) ? .rtl : .ltr
    }

    // Validates an identifier for a newly registered language.
    static func validateNew(_ id: String, existing: [String]) throws {
        guard let parts = parse(id), canonical(id) == id else { throw DesktopTranslationError.invalidIdentifier }
        guard !deprecated.contains(parts.language) else { throw DesktopTranslationError.invalidIdentifier }
        let key = comparisonKey(id)
        for other in existing {
            if other.lowercased() == id.lowercased() { throw DesktopTranslationError.duplicateLanguage }
            if comparisonKey(other) == key { throw DesktopTranslationError.ambiguousIdentifier }
        }
    }
}

// MARK: - Unicode policy

// Language-aware: zero-width joiners are permitted only where orthography
// requires them, between two letters of the expected script. All other
// invisible, bidirectional, control and unassigned characters are rejected.
enum DesktopUnicodePolicy {
    static let arabicJoinerLanguages: Set<String> = ["fa", "prs", "ur", "ps", "ckb", "ug", "sd", "ks", "bal", "glk", "mzn", "lrc", "sdh"]
    static let indicJoinerLanguages: Set<String> = ["hi", "mr", "ne", "sa", "bn", "as", "pa", "gu", "or", "ta", "te", "kn", "ml", "si", "mai", "bho", "kok", "doi"]
    static let indicScripts: Set<String> = ["Deva", "Beng", "Guru", "Gujr", "Orya", "Taml", "Telu", "Knda", "Mlym", "Sinh"]
    static let arabicRanges: [ClosedRange<UInt32>] = [0x0600...0x06FF, 0x0750...0x077F, 0x0870...0x089F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF]
    static let indicRanges: [ClosedRange<UInt32>] = [0x0900...0x0DFF]
    static let allowedSpaces: Set<UInt32> = [0x20, 0xA0, 0x2009, 0x202F, 0x3000]
    // Default_Ignorable_Code_Point (Unicode DerivedCoreProperties), listed explicitly
    // so the Python validator applies exactly the same ranges.
    static let ignorable: [ClosedRange<UInt32>] = [0x00AD...0x00AD, 0x034F...0x034F, 0x061C...0x061C, 0x115F...0x1160,
        0x17B4...0x17B5, 0x180B...0x180F, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0x3164...0x3164,
        0xFE00...0xFE0F, 0xFEFF...0xFEFF, 0xFFA0...0xFFA0, 0xFFF0...0xFFF8, 0x1BCA0...0x1BCA3, 0x1D173...0x1D17A, 0xE0000...0xE0FFF]
    static let maximumJoiners = 64
    static let maximumCombiningRun = 4

    struct Joiners: Equatable { var zwnj: Bool; var zwj: Bool; var ranges: [ClosedRange<UInt32>] }

    static func joiners(for language: String?) -> Joiners {
        guard let language, let parts = DesktopLanguageTag.parse(language) else { return Joiners(zwnj: false, zwj: false, ranges: []) }
        if let script = parts.script {
            if script == "Arab" || script == "Aran" { return parts.language == "ar" ? Joiners(zwnj: false, zwj: false, ranges: []) : Joiners(zwnj: true, zwj: false, ranges: arabicRanges) }
            if indicScripts.contains(script) { return Joiners(zwnj: true, zwj: true, ranges: indicRanges) }
            return Joiners(zwnj: false, zwj: false, ranges: [])
        }
        if arabicJoinerLanguages.contains(parts.language) { return Joiners(zwnj: true, zwj: false, ranges: arabicRanges) }
        if indicJoinerLanguages.contains(parts.language) { return Joiners(zwnj: true, zwj: true, ranges: indicRanges) }
        return Joiners(zwnj: false, zwj: false, ranges: [])
    }

    private static func letterOrMark(_ scalar: Unicode.Scalar, in ranges: [ClosedRange<UInt32>]) -> Bool {
        guard ranges.contains(where: { $0.contains(scalar.value) }) else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    static func isSafeText(_ value: String, language: String?, maximumScalars: Int = 2048) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard !scalars.isEmpty, scalars.count <= maximumScalars, value.utf8.count <= maximumScalars * 4,
              !value.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        let permitted = joiners(for: language)
        var joinerCount = 0
        var combining = 0
        for (index, scalar) in scalars.enumerated() {
            let category = scalar.properties.generalCategory
            if scalar.value == 0x200C || scalar.value == 0x200D {
                let allowed = scalar.value == 0x200C ? permitted.zwnj : permitted.zwj
                guard allowed, index > 0, index + 1 < scalars.count,
                      letterOrMark(scalars[index - 1], in: permitted.ranges),
                      letterOrMark(scalars[index + 1], in: permitted.ranges) else { return false }
                joinerCount += 1
                guard joinerCount <= maximumJoiners else { return false }
                combining = 0
                continue
            }
            switch category {
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: return false
            case .spaceSeparator: guard allowedSpaces.contains(scalar.value) else { return false }
            default: break
            }
            guard !scalar.properties.isNoncharacterCodePoint,
                  !ignorable.contains(where: { $0.contains(scalar.value) }) else { return false }
            if category == .nonspacingMark || category == .enclosingMark {
                combining += 1
                guard combining <= maximumCombiningRun else { return false }
            } else { combining = 0 }
        }
        return true
    }

    static func placeholders(_ text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"\{[0-9]+\}"#)
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }.sorted()
    }

    // Links and addresses in a translation must already appear in the source key.
    static func technicalReferences(_ text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"(?i)\b[a-z][a-z0-9+.-]*://[^\s]+|[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+|\bwww\.[^\s]+"#)
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    static func isValidTranslation(_ value: String, key: String, language: String?) -> Bool {
        isSafeText(value, language: language) && !value.contains("%") &&
            placeholders(value) == placeholders(key) &&
            technicalReferences(value).allSatisfy { key.contains($0) }
    }
}

// MARK: - Bidirectional isolation

enum DesktopBidi {
    // LEFT-TO-RIGHT ISOLATE … POP DIRECTIONAL ISOLATE. Inserted by the
    // application around technical values only; never accepted from translators.
    static func isolate(_ value: String) -> String {
        guard !value.isEmpty else { return value }
        return "\u{2066}" + value + "\u{2069}"
    }
}

// MARK: - Selection, templates and flags

enum DesktopLanguageSelection {
    // Resolves a stored preference without rewriting it, so a temporarily
    // unreadable language does not discard the user's choice.
    static func resolve(_ preference: String?, previous: String?, isAvailable: (String) -> Bool) -> String {
        if let preference, preference != "system", isAvailable(preference) { return preference }
        if let previous, previous != "system", isAvailable(previous) { return previous }
        return "en"
    }
    static func resolve(_ preference: String?, previous: String?, available: [String]) -> String {
        resolve(preference, previous: previous, isAvailable: available.contains)
    }
}

enum DesktopTemplate {
    // Replaces {n} tokens. In right-to-left interfaces each argument is
    // isolated so identifiers, versions and codes keep their order.
    static func substitute(_ template: String, arguments: [String], isolate: Bool) -> String {
        guard !arguments.isEmpty else { return template }
        let regex = try! NSRegularExpression(pattern: #"\{([0-9]+)\}"#)
        let original = template as NSString
        let result = NSMutableString(string: template)
        for match in regex.matches(in: template, range: NSRange(location: 0, length: original.length)).reversed() {
            if let index = Int(original.substring(with: match.range(at: 1))), arguments.indices.contains(index) {
                result.replaceCharacters(in: match.range, with: isolate ? DesktopBidi.isolate(arguments[index]) : arguments[index])
            }
        }
        return result as String
    }
}

// Structured interface text from the engine (ui_protocol.UIText). Each part is
// a catalogue template with parameters, or verbatim technical text. Parts are
// used only when their English rendering reproduces the engine's message
// exactly, so a translation can never show something the message does not say.
enum DesktopTextPart: Equatable {
    indirect case template(String, [DesktopTextArgument], joiner: String)
    case verbatim(String, joiner: String)
}

enum DesktopTextArgument: Equatable {
    case value(String)
    case template(String, [String])
}

enum DesktopTextParts {
    static let maximumParts = 32

    static func parse(_ object: Any?, message: String) -> [DesktopTextPart]? {
        guard let rows = object as? [[String: Any]], !rows.isEmpty, rows.count <= maximumParts else { return nil }
        var parts: [DesktopTextPart] = []
        for row in rows {
            let joiner = row["j"] as? String ?? ""
            guard joiner.count <= 2, Set(row.keys).isSubset(of: ["t", "a", "v", "j"]) else { return nil }
            if let text = row["v"] as? String, row["t"] == nil, row["a"] == nil, text.count <= 2048 {
                parts.append(.verbatim(text, joiner: joiner))
            } else if let template = row["t"] as? String, row["v"] == nil, template.count <= 2048 {
                var arguments: [DesktopTextArgument] = []
                for item in row["a"] as? [Any] ?? [] {
                    if let value = item as? String, value.count <= 512 {
                        arguments.append(.value(value))
                    } else if let nested = item as? [String: Any], Set(nested.keys).isSubset(of: ["t", "a"]),
                              let inner = nested["t"] as? String, inner.count <= 1024,
                              let values = (nested["a"] ?? [String]()) as? [String], values.count <= 8 {
                        arguments.append(.template(inner, values))
                    } else { return nil }
                }
                guard arguments.count <= 8, (row["a"] == nil || row["a"] is [Any]) else { return nil }
                parts.append(.template(template, arguments, joiner: joiner))
            } else { return nil }
        }
        return render(parts, lookup: { $0 }, isolate: false) == message ? parts : nil
    }

    static func render(_ parts: [DesktopTextPart], lookup: (String) -> String, isolate: Bool) -> String {
        parts.map { part in
            switch part {
            case let .verbatim(text, joiner):
                return joiner + (isolate ? DesktopBidi.isolate(text) : text)
            case let .template(template, arguments, joiner):
                let values = arguments.map { argument -> String in
                    switch argument {
                    case let .value(value): return value
                    case let .template(inner, values):
                        return DesktopTemplate.substitute(lookup(inner), arguments: values, isolate: isolate)
                    }
                }
                return joiner + DesktopTemplate.substitute(lookup(template), arguments: values, isolate: isolate)
            }
        }.joined()
    }
}

/// The parts last received for each engine message (bounded).
final class DesktopStructuredText: @unchecked Sendable {
    static let shared = DesktopStructuredText()
    private let lock = NSLock()
    private var parts: [String: [DesktopTextPart]] = [:]

    func register(_ message: String, parts object: Any?) {
        guard let parsed = DesktopTextParts.parse(object, message: message) else { return }
        lock.lock(); defer { lock.unlock() }
        if parts.count >= 64 { parts.removeAll() }
        parts[message] = parsed
    }

    func parts(for message: String) -> [DesktopTextPart]? {
        lock.lock(); defer { lock.unlock() }
        return parts[message]
    }
}

enum DesktopLanguageFlags {
    // A bundled vector flag for the language itself or its declared region;
    // nil selects the native globe. Artwork is never downloaded.
    static func flagLanguage(for metadata: DesktopLanguageMetadata) -> String? {
        if DesktopBundledLanguages.metadata(metadata.id) != nil { return metadata.id }
        return DesktopBundledLanguages.flagLanguage(forRegion: metadata.region ?? DesktopLanguageTag.parse(metadata.id)?.region)
    }
}

// MARK: - Bundled language metadata

enum DesktopBundledLanguages {
    // Native names are shown in the selector; English names and regions are metadata.
    static let table: [DesktopLanguageMetadata] = [
        .init(id: "en", nativeName: "English (UK)", englishName: "English (United Kingdom)", region: "GB", direction: .ltr),
        .init(id: "en-US", nativeName: "English (US)", englishName: "English (United States)", region: "US", direction: .ltr),
        .init(id: "de", nativeName: "Deutsch", englishName: "German", region: "DE", direction: .ltr),
        .init(id: "fr", nativeName: "Français", englishName: "French", region: "FR", direction: .ltr),
        .init(id: "es", nativeName: "Español", englishName: "Spanish", region: "ES", direction: .ltr),
        .init(id: "bg", nativeName: "Български", englishName: "Bulgarian", region: "BG", direction: .ltr),
        .init(id: "it", nativeName: "Italiano", englishName: "Italian", region: "IT", direction: .ltr),
        .init(id: "pt-PT", nativeName: "Português (PT)", englishName: "Portuguese (Portugal)", region: "PT", direction: .ltr),
        .init(id: "pt-BR", nativeName: "Português (BR)", englishName: "Portuguese (Brazil)", region: "BR", direction: .ltr),
        .init(id: "nl", nativeName: "Nederlands", englishName: "Dutch", region: "NL", direction: .ltr),
        .init(id: "pl", nativeName: "Polski", englishName: "Polish", region: "PL", direction: .ltr),
        .init(id: "uk", nativeName: "Українська", englishName: "Ukrainian", region: "UA", direction: .ltr),
        .init(id: "ru", nativeName: "Русский", englishName: "Russian", region: "RU", direction: .ltr),
        .init(id: "ro", nativeName: "Română", englishName: "Romanian", region: "RO", direction: .ltr),
        .init(id: "el", nativeName: "Ελληνικά", englishName: "Greek", region: "GR", direction: .ltr),
        .init(id: "cs", nativeName: "Čeština", englishName: "Czech", region: "CZ", direction: .ltr),
        .init(id: "sk", nativeName: "Slovenčina", englishName: "Slovak", region: "SK", direction: .ltr),
        .init(id: "hu", nativeName: "Magyar", englishName: "Hungarian", region: "HU", direction: .ltr),
        .init(id: "sv", nativeName: "Svenska", englishName: "Swedish", region: "SE", direction: .ltr),
        .init(id: "da", nativeName: "Dansk", englishName: "Danish", region: "DK", direction: .ltr),
        .init(id: "nb", nativeName: "Norsk bokmål", englishName: "Norwegian Bokmål", region: "NO", direction: .ltr),
        .init(id: "fi", nativeName: "Suomi", englishName: "Finnish", region: "FI", direction: .ltr),
        .init(id: "lv", nativeName: "Latviešu", englishName: "Latvian", region: "LV", direction: .ltr),
        .init(id: "lt", nativeName: "Lietuvių", englishName: "Lithuanian", region: "LT", direction: .ltr),
        .init(id: "zh-Hans", nativeName: "简体中文", englishName: "Chinese (Simplified)", region: "CN", direction: .ltr),
        .init(id: "zh-Hant", nativeName: "繁體中文", englishName: "Chinese (Traditional)", region: "TW", direction: .ltr),
        .init(id: "ja", nativeName: "日本語", englishName: "Japanese", region: "JP", direction: .ltr),
        .init(id: "ko", nativeName: "한국어", englishName: "Korean", region: "KR", direction: .ltr),
        .init(id: "vi", nativeName: "Tiếng Việt", englishName: "Vietnamese", region: "VN", direction: .ltr),
        .init(id: "th", nativeName: "ไทย", englishName: "Thai", region: "TH", direction: .ltr),
        .init(id: "id", nativeName: "Bahasa Indonesia", englishName: "Indonesian", region: "ID", direction: .ltr),
        .init(id: "ms", nativeName: "Bahasa Melayu", englishName: "Malay", region: "MY", direction: .ltr),
        .init(id: "tl", nativeName: "Filipino", englishName: "Filipino", region: "PH", direction: .ltr),
        .init(id: "hi", nativeName: "हिन्दी", englishName: "Hindi", region: "IN", direction: .ltr),
        .init(id: "bn", nativeName: "বাংলা", englishName: "Bengali", region: "BD", direction: .ltr),
        .init(id: "ur", nativeName: "اردو", englishName: "Urdu", region: "PK", direction: .rtl),
        .init(id: "ar", nativeName: "العربية", englishName: "Arabic", region: "SA", direction: .rtl),
        .init(id: "he", nativeName: "עברית", englishName: "Hebrew", region: "IL", direction: .rtl),
        .init(id: "fa", nativeName: "فارسی", englishName: "Persian", region: "IR", direction: .rtl),
        .init(id: "tr", nativeName: "Türkçe", englishName: "Turkish", region: "TR", direction: .ltr),
    ]
    static func metadata(_ id: String) -> DesktopLanguageMetadata? { table.first { $0.id == id } }
    // Region code to the bundled language whose vector flag represents it.
    static func flagLanguage(forRegion region: String?) -> String? {
        guard let region else { return nil }
        return table.first { $0.region == region }?.id
    }
}

// MARK: - Exchange format

struct DesktopTranslationPackage: Equatable {
    enum Format: Equatable { case v2, v1, plain }
    var format: Format
    var metadata: DesktopLanguageMetadata?
    var catalogVersion: Int?
    var sourceCatalog: String?
    var contributors: [DesktopContributor]
    var translations: [String: String]
    var languageID: String? { metadata?.id }
}

enum DesktopTranslationExchange {
    static let format = "zag-loader-translation"
    static let schemaVersion = 2
    static let fileLimit = 2_097_152
    static let maximumCatalogVersion = 1_000_000_000

    static func validateContributors(_ value: DesktopJSON?, language: String?) throws -> [DesktopContributor] {
        guard let value else { return [] }
        guard let list = value.array, list.count <= 64 else { throw DesktopTranslationError.invalidMetadata }
        var result: [DesktopContributor] = []
        for item in list {
            var contributor: DesktopContributor
            if let name = item.string { contributor = DesktopContributor(name: name, role: nil) }
            else if let object = item.object, Set(object.keys).isSubset(of: ["name", "role"]), let name = object["name"]?.string {
                contributor = DesktopContributor(name: name, role: nil)
                if let role = object["role"] {
                    guard let text = role.string, DesktopContributor.roles.contains(text) else { throw DesktopTranslationError.invalidMetadata }
                    contributor.role = text
                }
            } else { throw DesktopTranslationError.invalidMetadata }
            guard DesktopUnicodePolicy.isSafeText(contributor.name, language: language, maximumScalars: 80),
                  contributor.name == contributor.name.trimmingCharacters(in: .whitespaces),
                  DesktopUnicodePolicy.technicalReferences(contributor.name).isEmpty,
                  !result.contains(where: { $0.name == contributor.name }) else { throw DesktopTranslationError.invalidMetadata }
            result.append(contributor)
        }
        return result
    }

    static func validateMetadata(_ metadata: DesktopLanguageMetadata) throws {
        guard DesktopLanguageTag.canonical(metadata.id) == metadata.id else { throw DesktopTranslationError.invalidIdentifier }
        let name = metadata.nativeName
        guard name.count <= 64, name == name.trimmingCharacters(in: .whitespaces),
              DesktopUnicodePolicy.isSafeText(name, language: metadata.id, maximumScalars: 64),
              !name.contains("{"), !name.contains("%"), DesktopUnicodePolicy.technicalReferences(name).isEmpty else {
            throw DesktopTranslationError.invalidMetadata
        }
        if let english = metadata.englishName {
            guard english.range(of: #"^\p{Latin}[\p{Latin} ()'.,-]{0,63}$"#, options: .regularExpression) != nil else { throw DesktopTranslationError.invalidMetadata }
        }
        if let region = metadata.region {
            let reserved = region == "AA" || region == "ZZ" || region.hasPrefix("X") || ("QM"..."QZ").contains(region)
            guard region.range(of: #"^[A-Z]{2}$"#, options: .regularExpression) != nil, !reserved else { throw DesktopTranslationError.invalidMetadata }
            if let tagRegion = DesktopLanguageTag.parse(metadata.id)?.region, tagRegion != region { throw DesktopTranslationError.invalidMetadata }
        }
        if let expected = DesktopLanguageTag.expectedDirection(metadata.id), expected != metadata.direction {
            throw DesktopTranslationError.invalidMetadata
        }
    }

    static func parseMetadata(_ json: DesktopJSON?) throws -> DesktopLanguageMetadata {
        guard let object = json?.object, Set(object.keys).isSubset(of: ["id", "nativeName", "englishName", "region", "direction"]),
              let id = object["id"]?.string, let name = object["nativeName"]?.string,
              let directionText = object["direction"]?.string, let direction = DesktopLanguageDirection(rawValue: directionText) else {
            throw DesktopTranslationError.invalidMetadata
        }
        guard DesktopLanguageTag.canonical(id) == id else { throw DesktopTranslationError.invalidIdentifier }
        var metadata = DesktopLanguageMetadata(id: id, nativeName: name, englishName: nil, region: nil, direction: direction)
        if let english = object["englishName"] { guard let text = english.string else { throw DesktopTranslationError.invalidMetadata }; metadata.englishName = text }
        if let region = object["region"] { guard let text = region.string else { throw DesktopTranslationError.invalidMetadata }; metadata.region = text }
        try validateMetadata(metadata)
        return metadata
    }

    static func validateTranslations(_ json: DesktopJSON?, language: String?, sourceKeys: Set<String>) throws -> [String: String] {
        guard let object = json?.object else { throw DesktopTranslationError.invalidFile }
        guard !object.isEmpty else { throw DesktopTranslationError.emptyCatalogue }
        guard object.count <= sourceKeys.count else { throw DesktopTranslationError.incompatibleSource }
        var result: [String: String] = [:]
        for (key, value) in object {
            guard sourceKeys.contains(key) else { throw DesktopTranslationError.incompatibleSource }
            guard let text = value.string, DesktopUnicodePolicy.isValidTranslation(text, key: key, language: language) else {
                throw DesktopTranslationError.invalidTranslation
            }
            result[key] = text
        }
        return result
    }

    // Accepts schema 2, migrates schema 1 and plain key/value files.
    // `fallbackLanguage` identifies the target of a plain file.
    static func parse(_ data: Data, sourceKeys: Set<String>, sourceCatalog: String, fallbackLanguage: String?) throws -> DesktopTranslationPackage {
        guard data.count <= fileLimit else { throw DesktopTranslationError.tooLarge }
        guard let object = try DesktopJSON.parse(data).object else { throw DesktopTranslationError.invalidFile }
        if let marker = object["format"] {
            guard marker.string == format else { throw DesktopTranslationError.invalidFile }
            guard object["schemaVersion"]?.integer == schemaVersion else { throw DesktopTranslationError.unsupportedSchema }
            let allowed: Set<String> = ["format", "schemaVersion", "language", "catalogVersion", "sourceCatalog", "contributors", "translations"]
            guard Set(object.keys).isSubset(of: allowed),
                  let version = object["catalogVersion"]?.integer, (1...maximumCatalogVersion).contains(version),
                  let source = object["sourceCatalog"]?.string, source.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil else {
                throw DesktopTranslationError.invalidMetadata
            }
            let metadata = try parseMetadata(object["language"])
            let contributors = try validateContributors(object["contributors"], language: metadata.id)
            let translations = try validateTranslations(object["translations"], language: metadata.id, sourceKeys: sourceKeys)
            // A catalogue for another interface revision is accepted only if every key still exists.
            if source != sourceCatalog, !Set(translations.keys).isSubset(of: sourceKeys) { throw DesktopTranslationError.incompatibleSource }
            return DesktopTranslationPackage(format: .v2, metadata: metadata, catalogVersion: version, sourceCatalog: source,
                                             contributors: contributors, translations: translations)
        }
        if let schema = object["schemaVersion"] {
            guard schema.integer == 1 else { throw DesktopTranslationError.unsupportedSchema }
            guard Set(object.keys).isSubset(of: ["schemaVersion", "catalogVersion", "language", "contributors", "translations"]),
                  object["catalogVersion"]?.integer == 1, let id = object["language"]?.string,
                  let metadata = DesktopBundledLanguages.metadata(id) else { throw DesktopTranslationError.unsupportedSchema }
            let contributors = try validateContributors(object["contributors"], language: id)
            let translations = try validateTranslations(object["translations"], language: id, sourceKeys: sourceKeys)
            return DesktopTranslationPackage(format: .v1, metadata: metadata, catalogVersion: 1, sourceCatalog: nil,
                                             contributors: contributors, translations: translations)
        }
        guard object.values.allSatisfy({ $0.string != nil }) else { throw DesktopTranslationError.invalidFile }
        let translations = try validateTranslations(.object(object), language: fallbackLanguage, sourceKeys: sourceKeys)
        return DesktopTranslationPackage(format: .plain, metadata: nil, catalogVersion: nil, sourceCatalog: nil,
                                         contributors: [], translations: translations)
    }

    private struct Export: Encodable {
        struct Language: Encodable { let id: String; let nativeName: String; let englishName: String?; let region: String?; let direction: String }
        let format = DesktopTranslationExchange.format
        let schemaVersion = DesktopTranslationExchange.schemaVersion
        let language: Language
        let catalogVersion: Int
        let sourceCatalog: String
        let contributors: [DesktopContributor]
        let translations: [String: String]
    }

    static func export(metadata: DesktopLanguageMetadata, catalogVersion: Int, sourceCatalog: String,
                       contributors: [DesktopContributor], translations: [String: String]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let language = Export.Language(id: metadata.id, nativeName: metadata.nativeName, englishName: metadata.englishName,
                                       region: metadata.region, direction: metadata.direction.rawValue)
        return try encoder.encode(Export(language: language, catalogVersion: catalogVersion, sourceCatalog: sourceCatalog,
                                         contributors: contributors, translations: translations))
    }
}

// MARK: - Three-way merge

struct DesktopTranslationConflict: Codable, Equatable {
    var previous: String?   // official wording the user originally changed
    var official: String?   // current official wording; nil means English fallback
}

struct DesktopTranslationOverride: Codable, Equatable {
    var value: String
    var base: String?       // official or bundled wording when the change was made
    var conflict: DesktopTranslationConflict?
}

struct DesktopCustomLayer: Codable, Equatable {
    var schemaVersion = 1
    var overrides: [String: DesktopTranslationOverride] = [:]
    // Overrides whose key no longer exists in the interface. Kept, not applied.
    var retired: [String: DesktopTranslationOverride] = [:]
    var conflictKeys: [String] { DesktopSourceCatalog.sorted(overrides.filter { $0.value.conflict != nil }.keys) }
    var isEmpty: Bool { overrides.isEmpty && retired.isEmpty }
}

enum DesktopTranslationMerge {
    struct Report: Equatable {
        var preserved: [String] = []    // user wording kept; official unchanged
        var conflicts: [String] = []    // both changed; user wording kept
        var redundant: [String] = []    // user wording now equals official; override dropped
        var retired: [String] = []      // key removed from the interface; override kept aside
        var revived: [String] = []      // retired override whose key returned
        var accepted: [String] = []     // official changes applied to unmodified phrases
        var added: [String] = []        // keys new in the official catalogue
    }

    // previous: the catalogue the overrides were made against (nil if unknown).
    static func merge(custom: DesktopCustomLayer, previous: [String: String]?, next: [String: String],
                      sourceKeys: Set<String>) -> (DesktopCustomLayer, Report) {
        var report = Report()
        var result = DesktopCustomLayer()
        result.retired = custom.retired
        var candidates = custom.overrides
        for key in DesktopSourceCatalog.sorted(custom.retired.keys) where sourceKeys.contains(key) && candidates[key] == nil {
            candidates[key] = custom.retired[key]
            result.retired[key] = nil
            report.revived.append(key)
        }
        for key in DesktopSourceCatalog.sorted(candidates.keys) {
            var item = candidates[key]!
            guard sourceKeys.contains(key) else { result.retired[key] = item; report.retired.append(key); continue }
            let official = next[key]
            if item.value == official { report.redundant.append(key); continue }
            if let existing = item.conflict {
                item.conflict = DesktopTranslationConflict(previous: existing.previous, official: official)
                report.conflicts.append(key)
            } else {
                let base = item.base ?? previous?[key]
                let knownBase = item.base != nil || previous != nil
                if knownBase && base == official {
                    item.base = official
                    report.preserved.append(key)
                } else {
                    item.conflict = DesktopTranslationConflict(previous: base, official: official)
                    report.conflicts.append(key)
                }
            }
            result.overrides[key] = item
        }
        if let previous {
            for key in DesktopSourceCatalog.sorted(next.keys) where result.overrides[key] == nil && candidates[key] == nil {
                if previous[key] == nil { report.added.append(key) }
                else if previous[key] != next[key] { report.accepted.append(key) }
            }
        }
        return (result, report)
    }
}

// MARK: - Signed feed

struct DesktopTranslationKeyring {
    var keys: [String: Curve25519.Signing.PublicKey]
    var revoked: Set<String>

    // Production trust anchor for the translation feed only. Independent of the Sparkle,
    // Zag Store release, website and code-signing keys. The private key is held offline
    // (see Localizations/PUBLISHING.md); development keys (zl-dev-*) must never be added.
    // zag-loader-translations-v1 fingerprints:
    //   SHA-256 of SubjectPublicKeyInfo DER: 17859c4eba1b3536b44adf86979a29216d6823a34a91b69c5ac52cebb605ec4d
    //   SHA-256 of the 32 raw bytes:        d234e516f336dd2a11d1332e73a37829dc878ff2eb940f4eaeb65ab0124fa830
    static let productionKeyID = "zag-loader-translations-v1"
    static let production = DesktopTranslationKeyring(base64: [productionKeyID: "YggNRk5tO+SGFDH/cDhfBEzSN9JA/9lL3dxlG/W+zJM="])

    init(keys: [String: Curve25519.Signing.PublicKey], revoked: Set<String>) {
        self.keys = keys; self.revoked = revoked
    }
    init(base64 entries: [String: String], revoked: Set<String> = []) {
        var keys: [String: Curve25519.Signing.PublicKey] = [:]
        for (id, value) in entries {
            if let raw = Data(base64Encoded: value), raw.count == 32, let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) { keys[id] = key }
        }
        self.init(keys: keys, revoked: revoked)
    }
    var isConfigured: Bool { keys.keys.contains { !revoked.contains($0) } }
}

struct DesktopTranslationManifest: Equatable {
    enum Kind: String, Equatable { case update, additional }
    struct Entry: Equatable {
        var metadata: DesktopLanguageMetadata
        var kind: Kind
        var catalogVersion: Int
        var sourceCatalog: String
        var path: String
        var sha256: String
        var size: Int
        var keyCount: Int
        var contributors: [DesktopContributor]
    }
    var sequence: Int
    var published: Date
    var expires: Date
    var minimumApplication: String
    var maximumApplicationExclusive: String?
    var sourceCatalogs: [String]
    var entries: [Entry]
}

struct DesktopVerifiedManifest: Equatable {
    var manifest: DesktopTranslationManifest
    var keyID: String
    var digest: String       // SHA-256 of the signed manifest bytes
}

struct DesktopVerifiedArtifact: Equatable {
    var entry: DesktopTranslationManifest.Entry
    var data: Data
    var package: DesktopTranslationPackage
}

struct DesktopVerifiedTranslationUpdate: Equatable {
    var manifest: DesktopVerifiedManifest
    var artifacts: [DesktopVerifiedArtifact]
}

enum DesktopTranslationFeed {
    static let envelopeFormat = "zag-loader-translation-feed"
    static let manifestFeed = "zag-loader-translations"
    // Domain separation prevents a signature over other data being replayed here.
    static let signatureDomain = Data("zag-loader-translation-manifest/v1\n".utf8)
    static let manifestLimit = 262_144
    static let artifactLimit = DesktopTranslationExchange.fileLimit
    static let totalLimit = 33_554_432
    static let maximumEntries = 256
    static let maximumLifetime: TimeInterval = 400 * 86_400
    static let clockSkew: TimeInterval = 86_400

    static func versionComponents(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var result: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 6, part.allSatisfy(\.isNumber), let value = Int(part) else { return nil }
            result.append(value)
        }
        while result.count < 4 { result.append(0) }
        return result
    }

    static func compareVersions(_ a: String, _ b: String) -> ComparisonResult? {
        guard let x = versionComponents(a), let y = versionComponents(b) else { return nil }
        for (left, right) in zip(x, y) where left != right { return left < right ? .orderedAscending : .orderedDescending }
        return .orderedSame
    }

    static func date(_ json: DesktopJSON?) -> Date? {
        guard let text = json?.string, text.count == 20 else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    static func verifyEnvelope(_ data: Data, keyring: DesktopTranslationKeyring) throws -> (bytes: Data, keyID: String) {
        guard keyring.isConfigured else { throw DesktopTranslationError.unavailable }
        guard data.count <= manifestLimit * 2 else { throw DesktopTranslationError.tooLarge }
        guard let object = try? DesktopJSON.parse(data, maximumDepth: 2).object,
              Set(object.keys) == ["format", "keyId", "manifest", "signature"],
              object["format"]?.string == envelopeFormat,
              let keyID = object["keyId"]?.string, keyID.range(of: #"^[a-z0-9][a-z0-9.-]{2,47}$"#, options: .regularExpression) != nil,
              let manifest = object["manifest"]?.string.flatMap({ Data(base64Encoded: $0) }),
              let signature = object["signature"]?.string.flatMap({ Data(base64Encoded: $0) }), signature.count == 64 else {
            throw DesktopTranslationError.signature
        }
        guard !keyring.revoked.contains(keyID), let key = keyring.keys[keyID] else { throw DesktopTranslationError.untrustedKey }
        guard manifest.count <= manifestLimit else { throw DesktopTranslationError.tooLarge }
        guard key.isValidSignature(signature, for: signatureDomain + manifest) else { throw DesktopTranslationError.signature }
        return (manifest, keyID)
    }

    static func validPath(_ path: String) -> Bool {
        path.range(of: #"^[a-z0-9][a-z0-9._-]{0,63}(/[a-z0-9][a-z0-9._-]{0,63}){0,3}\.json$"#, options: .regularExpression) != nil &&
            !path.contains("..")
    }

    // Parses verified bytes. Called only after signature verification.
    static func parseManifest(_ bytes: Data, sourceKeyCount: Int) throws -> DesktopTranslationManifest {
        guard let object = try DesktopJSON.parse(bytes).object,
              Set(object.keys).isSubset(of: ["feed", "schemaVersion", "sequence", "published", "expires", "application", "sourceCatalogs", "languages"]),
              object["feed"]?.string == manifestFeed else { throw DesktopTranslationError.invalidFile }
        guard object["schemaVersion"]?.integer == 2 else { throw DesktopTranslationError.unsupportedSchema }
        guard let sequence = object["sequence"]?.integer, sequence > 0,
              let published = date(object["published"]), let expires = date(object["expires"]),
              expires > published, expires.timeIntervalSince(published) <= maximumLifetime,
              let application = object["application"]?.object,
              Set(application.keys).isSubset(of: ["minimumVersion", "maximumVersionExclusive"]),
              let minimum = application["minimumVersion"]?.string, versionComponents(minimum) != nil,
              let catalogs = object["sourceCatalogs"]?.array, (1...16).contains(catalogs.count),
              let languages = object["languages"]?.array, languages.count <= maximumEntries else { throw DesktopTranslationError.invalidFile }
        var maximum: String?
        if let value = application["maximumVersionExclusive"] {
            guard let text = value.string, compareVersions(minimum, text) == .orderedAscending else { throw DesktopTranslationError.invalidFile }
            maximum = text
        }
        let sourceCatalogs = try catalogs.map { item -> String in
            guard let text = item.string, text.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil else { throw DesktopTranslationError.invalidFile }
            return text
        }
        var entries: [DesktopTranslationManifest.Entry] = []
        var total = 0
        for item in languages {
            guard let entry = item.object,
                  Set(entry.keys).isSubset(of: ["id", "kind", "nativeName", "englishName", "region", "direction", "catalogVersion",
                                                "sourceCatalog", "path", "sha256", "size", "keyCount", "contributors"]),
                  let kind = entry["kind"]?.string.flatMap(DesktopTranslationManifest.Kind.init(rawValue:)),
                  let version = entry["catalogVersion"]?.integer, (1...DesktopTranslationExchange.maximumCatalogVersion).contains(version),
                  let source = entry["sourceCatalog"]?.string, sourceCatalogs.contains(source),
                  let path = entry["path"]?.string, validPath(path),
                  let digest = entry["sha256"]?.string, digest.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil,
                  let size = entry["size"]?.integer, (1...artifactLimit).contains(size),
                  let keyCount = entry["keyCount"]?.integer, keyCount > 0 else { throw DesktopTranslationError.invalidFile }
            var fields = entry
            for name in ["kind", "catalogVersion", "sourceCatalog", "path", "sha256", "size", "keyCount", "contributors"] { fields[name] = nil }
            let metadata = try DesktopTranslationExchange.parseMetadata(.object(fields))
            let contributors = try DesktopTranslationExchange.validateContributors(entry["contributors"], language: metadata.id)
            guard !entries.contains(where: { $0.metadata.id.lowercased() == metadata.id.lowercased() || $0.path == path }) else {
                throw DesktopTranslationError.invalidFile
            }
            total += size
            guard total <= totalLimit else { throw DesktopTranslationError.tooLarge }
            entries.append(.init(metadata: metadata, kind: kind, catalogVersion: version, sourceCatalog: source, path: path,
                                 sha256: digest, size: size, keyCount: keyCount, contributors: contributors))
        }
        return DesktopTranslationManifest(sequence: sequence, published: published, expires: expires, minimumApplication: minimum,
                                          maximumApplicationExclusive: maximum, sourceCatalogs: sourceCatalogs, entries: entries)
    }

    enum Freshness: Equatable { case newer, current }

    // Replay and freeze protection. `highest` is the highest sequence ever accepted.
    static func evaluate(_ verified: DesktopVerifiedManifest, appVersion: String, now: Date,
                         highestSequence: Int, highestDigest: String?) throws -> Freshness {
        let manifest = verified.manifest
        guard manifest.published <= now.addingTimeInterval(clockSkew) else { throw DesktopTranslationError.invalidFile }
        guard manifest.expires > now else { throw DesktopTranslationError.expired }
        guard let low = compareVersions(appVersion, manifest.minimumApplication), low != .orderedAscending else {
            throw DesktopTranslationError.incompatibleApplication
        }
        if let maximum = manifest.maximumApplicationExclusive {
            guard compareVersions(appVersion, maximum) == .orderedAscending else { throw DesktopTranslationError.incompatibleApplication }
        }
        if manifest.sequence < highestSequence { throw DesktopTranslationError.replayed }
        if manifest.sequence == highestSequence {
            // The same sequence with different content is equivocation.
            guard highestDigest == verified.digest else { throw DesktopTranslationError.replayed }
            return .current
        }
        return .newer
    }

    // Artifacts live beneath the feed's own directory on the same HTTPS host.
    static func artifactURL(_ path: String, feed: URL) throws -> URL {
        guard validPath(path), feed.scheme == "https", let host = feed.host, feed.user == nil, feed.password == nil else {
            throw DesktopTranslationError.unsafeLocation
        }
        let directory = feed.deletingPathExtension().appendingPathComponent("", isDirectory: true)
        guard let url = URL(string: path, relativeTo: directory)?.absoluteURL,
              url.scheme == "https", url.host == host, url.port == feed.port, url.query == nil, url.fragment == nil,
              url.path.hasPrefix(directory.path + "/") else {
            throw DesktopTranslationError.unsafeLocation
        }
        return url
    }

    static func allowsRedirect(to url: URL?, feed: URL) -> Bool {
        guard let url, url.scheme == "https", url.host == feed.host, url.port == feed.port, url.user == nil else { return false }
        let prefix = feed.deletingLastPathComponent().path
        return url.path.hasPrefix(prefix + "/") || url.path == feed.path
    }

    static func verifyArtifact(_ data: Data, entry: DesktopTranslationManifest.Entry, sourceKeys: Set<String>,
                               sourceCatalog: String) throws -> DesktopVerifiedArtifact {
        guard data.count == entry.size else { throw DesktopTranslationError.artifactMismatch }
        guard DesktopDigest.sha256(data) == entry.sha256 else { throw DesktopTranslationError.artifactMismatch }
        let package = try DesktopTranslationExchange.parse(data, sourceKeys: sourceKeys, sourceCatalog: sourceCatalog, fallbackLanguage: nil)
        guard package.format == .v2, package.metadata == entry.metadata, package.catalogVersion == entry.catalogVersion,
              package.sourceCatalog == entry.sourceCatalog, package.sourceCatalog == sourceCatalog,
              package.translations.count == entry.keyCount else { throw DesktopTranslationError.artifactMismatch }
        // Official updates to bundled languages must be complete.
        if entry.kind == .update, Set(package.translations.keys) != sourceKeys { throw DesktopTranslationError.artifactMismatch }
        return DesktopVerifiedArtifact(entry: entry, data: data, package: package)
    }
}

// MARK: - Network client

final class DesktopTranslationFeedClient {
    typealias Fetch = (URL, Int) async throws -> Data

    let feed: URL
    let keyring: DesktopTranslationKeyring
    let appVersion: String
    let fetch: Fetch

    init(feed: URL, keyring: DesktopTranslationKeyring, appVersion: String, fetch: Fetch? = nil) {
        self.feed = feed; self.keyring = keyring; self.appVersion = appVersion
        self.fetch = fetch ?? { url, limit in try await DesktopTranslationFeedClient.download(url, limit: limit, feed: feed) }
    }

    enum Result: Equatable { case notConfigured, upToDate(Int), available(DesktopVerifiedTranslationUpdate) }

    func check(library: DesktopTranslationLibrary, now: Date = Date()) async throws -> Result {
        guard keyring.isConfigured else { return .notConfigured }
        let envelope = try await fetch(feed, DesktopTranslationFeed.manifestLimit * 2)
        let (bytes, keyID) = try DesktopTranslationFeed.verifyEnvelope(envelope, keyring: keyring)
        let manifest = try DesktopTranslationFeed.parseManifest(bytes, sourceKeyCount: library.sourceKeys.count)
        let verified = DesktopVerifiedManifest(manifest: manifest, keyID: keyID, digest: DesktopDigest.sha256(bytes))
        let state = library.feedState()
        if try DesktopTranslationFeed.evaluate(verified, appVersion: appVersion, now: now, highestSequence: state.highestSequence,
                                               highestDigest: state.manifestSHA256) == .current {
            return .upToDate(manifest.sequence)
        }
        var artifacts: [DesktopVerifiedArtifact] = []
        for entry in library.entriesNeedingDownload(manifest) {
            let url = try DesktopTranslationFeed.artifactURL(entry.path, feed: feed)
            let data = try await fetch(url, entry.size)
            artifacts.append(try DesktopTranslationFeed.verifyArtifact(data, entry: entry, sourceKeys: library.sourceKeys,
                                                                     sourceCatalog: library.sourceCatalog))
        }
        return .available(DesktopVerifiedTranslationUpdate(manifest: verified, artifacts: artifacts))
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        let feed: URL
        init(feed: URL) { self.feed = feed }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(DesktopTranslationFeed.allowsRedirect(to: request.url, feed: feed) ? request : nil)
        }
    }

    static func download(_ url: URL, limit: Int, feed: URL) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: RedirectPolicy(feed: feed), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              DesktopTranslationFeed.allowsRedirect(to: http.url, feed: feed),
              http.expectedContentLength <= Int64(limit) else { throw DesktopTranslationError.unavailable }
        var data = Data()
        data.reserveCapacity(min(limit, 262_144))
        for try await byte in bytes {
            guard data.count < limit else { throw DesktopTranslationError.tooLarge }
            data.append(byte)
        }
        return data
    }
}

// MARK: - Persistent library

// Owns all translation state on disk. Every mutation runs under an in-process
// lock and an advisory file lock, and is committed through a redo journal so an
// interrupted write leaves either the previous or the new state, never a mix.
final class DesktopTranslationLibrary {
    struct Bundled {
        var languages: [DesktopLanguageMetadata]
        var catalogVersion: Int
        var contributors: [String: [DesktopContributor]]
        var catalogue: (String) -> [String: String]?
    }

    struct Release: Codable, Equatable {
        var catalogVersion: Int
        var digest: String          // order-independent content digest
        var fileSHA256: String      // digest of the stored file
        var sourceCatalog: String?
        var sequence: Int?
        var keyID: String?
        var installed: Date
        var contributors: [DesktopContributor]
    }

    struct Provenance: Codable, Equatable {
        var schemaVersion = 1
        var id: String
        var release: Release?             // official update or imported community catalogue
        var previousRelease: Release?     // last known good
        var pinnedBundledVersion: Int?    // bundled restored until a newer official version
        var lastMerge: Date?
        var lastVerifiedOfficial: Date?
        var bundledDigest: String?
    }

    struct Record: Codable, Equatable {
        var metadata: DesktopLanguageMetadata
        var origin: DesktopLanguageOrigin
        var added: Date
    }

    struct FeedState: Codable, Equatable {
        var highestSequence = 0
        var manifestSHA256: String?
        var keyID: String?
        var published: Date?
        var lastAttempt: Date?
        var lastSuccess: Date?
    }

    struct Entry: Identifiable, Equatable {
        var id: String { metadata.id }
        var metadata: DesktopLanguageMetadata
        var origin: DesktopLanguageOrigin
    }

    struct Snapshot: Equatable {
        var metadata: DesktopLanguageMetadata
        var origin: DesktopLanguageOrigin
        var usingOfficialUpdate: Bool
        var catalogVersion: Int
        var updated: Date?
        var translated: Int
        var total: Int
        var customCount: Int
        var retiredCount: Int
        var conflicts: [String]
        var contributors: [DesktopContributor]
        var provenance: Provenance
        var officialAvailable: Bool       // a verified official catalogue exists but bundled is pinned
        var folderInvalidEntries: Int
    }

    struct ConflictItem: Identifiable, Equatable {
        var id: String { key }
        var key: String
        var mine: String
        var previous: String?
        var official: String
    }

    enum Resolution { case keepMine, useOfficial }

    enum ImportOutcome: Equatable {
        case customised(language: String, changes: Int)
        case added(DesktopLanguageMetadata)
        case updated(DesktopLanguageMetadata, conflicts: Int)
    }

    struct InstallReport: Equatable {
        var languages: [String] = []
        var added: [String] = []
        var conflicts = 0
    }

    enum Phase { case staged, journaled, applied }
    struct SimulatedCrash: Error {}

    static let storeLayout = 1
    static let backupLimit = 40

    let root: URL
    let folder: URL?
    let sourceKeys: Set<String>
    let sourceCatalog: String
    private let bundled: Bundled
    private let bundledIDs: Set<String>
    private let lock = NSRecursiveLock()
    private var registry: [Record] = []
    private var tables: [String: [String: String]] = [:]
    private var bases: [String: [String: String]] = [:]
    private var english: [String: String]
    private(set) var readOnly = false
    var faultInjection: ((Phase) throws -> Void)?
    var now: () -> Date = Date.init

    init(root: URL, folder: URL?, bundled: Bundled, sourceKeys: Set<String>, legacyDirectory: URL? = nil) {
        self.root = root
        self.folder = folder
        self.bundled = bundled
        self.bundledIDs = Set(bundled.languages.map(\.id))
        self.sourceKeys = sourceKeys
        self.sourceCatalog = DesktopSourceCatalog.identifier(sourceKeys)
        self.english = bundled.catalogue("en") ?? [:]
        do {
            try transaction { _ in
                try self.loadRegistry()
                if let legacyDirectory { try self.migrateLegacy(legacyDirectory) }
            }
        } catch DesktopTranslationError.newerStore {
            // Written by a newer Zag Loader. Use bundled catalogues and never write.
            readOnly = true
            registry = []
        } catch {
            registry = (try? readRegistry()) ?? []
        }
        cachedLanguages = nil
    }

    // MARK: Paths

    static func slot(_ id: String) -> String {
        "l-" + String(DesktopDigest.sha256(Data(id.lowercased().utf8)).prefix(24))
    }

    private enum Base: String, Codable { case store, folder }

    private func location(_ base: Base, _ path: String) throws -> URL {
        let components = path.split(separator: "/").map(String.init)
        guard (1...3).contains(components.count),
              components.allSatisfy({ $0.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$"#, options: .regularExpression) != nil && $0 != ".." }) else {
            throw DesktopTranslationError.storage
        }
        guard let directory = base == .store ? root : folder else { throw DesktopTranslationError.storage }
        return components.reduce(directory) { $0.appendingPathComponent($1) }
    }

    private func languagePath(_ id: String, _ name: String) -> String { "languages/" + Self.slot(id) + "/" + name }

    private func folderName(_ id: String) -> String? {
        DesktopLanguageTag.canonical(id) == id ? id + ".json" : nil
    }

    // MARK: Reading

    private static func isSymlink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    static func boundedRead(_ url: URL, limit: Int) throws -> Data {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw DesktopTranslationError.unavailable }
        guard (info.st_mode & S_IFMT) == S_IFREG, Int(info.st_size) <= limit else { throw DesktopTranslationError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw DesktopTranslationError.tooLarge }
        return data
    }

    private func read(_ base: Base, _ path: String, limit: Int = DesktopTranslationExchange.fileLimit) -> Data? {
        guard let url = try? location(base, path) else { return nil }
        return try? Self.boundedRead(url, limit: limit)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ path: String) -> T? {
        guard let data = read(.store, path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    private struct StoreInfo: Codable { var layout: Int; var migratedLegacy: [String] }
    private struct RegistryFile: Codable { var schemaVersion = 1; var languages: [Record] }

    private func readRegistry() throws -> [Record] {
        guard read(.store, "registry.json") != nil else { return [] }
        guard let file = decode(RegistryFile.self, "registry.json") else { throw DesktopTranslationError.corrupt }
        // Defensive: drop records that no longer validate or collide with bundled languages.
        var seen: [String] = Array(bundledIDs)
        var result: [Record] = []
        for record in file.languages {
            guard (try? DesktopTranslationExchange.validateMetadata(record.metadata)) != nil,
                  (try? DesktopLanguageTag.validateNew(record.metadata.id, existing: seen)) != nil else { continue }
            seen.append(record.metadata.id)
            result.append(record)
        }
        return result
    }

    private func loadRegistry() throws {
        if let info = decode(StoreInfo.self, "store.json"), info.layout > Self.storeLayout { throw DesktopTranslationError.newerStore }
        registry = (try? readRegistry()) ?? []
    }

    private var provenanceCache: [String: Provenance] = [:]
    private var customCache: [String: DesktopCustomLayer] = [:]

    func provenance(_ id: String) -> Provenance {
        lock.lock(); defer { lock.unlock() }
        if let cached = provenanceCache[id] { return cached }
        let value = decode(Provenance.self, languagePath(id, "state.json")) ?? Provenance(id: id)
        provenanceCache[id] = value
        return value
    }

    func customLayer(_ id: String) -> DesktopCustomLayer {
        lock.lock(); defer { lock.unlock() }
        if let cached = customCache[id] { return cached }
        let value = decode(DesktopCustomLayer.self, languagePath(id, "custom.json")) ?? DesktopCustomLayer()
        customCache[id] = value
        return value
    }

    func contributors(_ id: String) -> [DesktopContributor] {
        provenance(id).release?.contributors ?? bundled.contributors[id] ?? []
    }

    private func folderSnapshot(_ id: String) -> [String: String]? {
        decode([String: String].self, languagePath(id, "folder.json"))
    }

    func feedState() -> FeedState {
        lock.lock(); defer { lock.unlock() }
        var state = decode(FeedState.self, "feed.json") ?? FeedState()
        // A mirrored floor survives deletion of the store file.
        state.highestSequence = max(state.highestSequence, UserDefaults.standard.integer(forKey: Self.sequenceFloorKey(root)))
        return state
    }

    static func sequenceFloorKey(_ root: URL) -> String {
        "zLoader.translationFeedSequence." + String(DesktopDigest.sha256(Data(root.path.utf8)).prefix(12))
    }

    // Verified package bytes, validated against the recorded file digest.
    private func storedPackage(_ path: String, release: Release?) -> DesktopTranslationPackage? {
        guard let release, let data = read(.store, path), DesktopDigest.sha256(data) == release.fileSHA256,
              let package = try? DesktopTranslationExchange.parse(data, sourceKeys: sourceKeys, sourceCatalog: sourceCatalog, fallbackLanguage: nil),
              package.format == .v2 else { return nil }
        return package
    }

    // MARK: Language catalogue

    private var cachedLanguages: [Entry]?
    private var index: [String: Entry] = [:]

    var languages: [Entry] {
        lock.lock(); defer { lock.unlock() }
        if let cachedLanguages { return cachedLanguages }
        let result = bundled.languages.map { Entry(metadata: $0, origin: .bundled) } +
            registry.sorted { $0.metadata.nativeName.localizedStandardCompare($1.metadata.nativeName) == .orderedAscending }
                .map { Entry(metadata: $0.metadata, origin: $0.origin) }
        cachedLanguages = result
        index = Dictionary(result.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return result
    }

    // Constant-time lookups for per-render use.
    func entry(_ id: String) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        if cachedLanguages == nil { _ = languages }
        return index[id]
    }

    func contains(_ id: String) -> Bool { entry(id) != nil }

    func isBundled(_ id: String) -> Bool { bundledIDs.contains(id) }

    // The catalogue beneath personal changes and where it came from.
    private func baseLayer(_ id: String) -> (entries: [String: String], official: Bool, release: Release?) {
        let state = provenance(id)
        if bundledIDs.contains(id) {
            let bundledEntries = bundled.catalogue(id) ?? [:]
            let pinned = state.pinnedBundledVersion.map { pin in (state.release?.catalogVersion ?? 0) <= pin } ?? false
            if !pinned {
                if let package = storedPackage(languagePath(id, "official.json"), release: state.release) { return (package.translations, true, state.release) }
                if let package = storedPackage(languagePath(id, "official-previous.json"), release: state.previousRelease) { return (package.translations, true, state.previousRelease) }
            }
            return (bundledEntries, false, nil)
        }
        if let package = storedPackage(languagePath(id, "catalogue.json"), release: state.release) { return (package.translations, false, state.release) }
        if let package = storedPackage(languagePath(id, "catalogue-previous.json"), release: state.previousRelease) { return (package.translations, false, state.previousRelease) }
        return ([:], false, nil)
    }

    private func base(_ id: String) -> [String: String] {
        if let cached = bases[id] { return cached }
        let entries = baseLayer(id).entries
        bases[id] = entries
        return entries
    }

    func fallback(_ key: String) -> String { english[key] ?? key }

    // Effective table: personal change, then official/bundled/community, then English.
    func table(_ id: String) -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        if let cached = tables[id] { return cached }
        guard entry(id) != nil else { return [:] }
        let baseEntries = base(id)
        let custom = customLayer(id)
        var result: [String: String] = [:]
        result.reserveCapacity(sourceKeys.count)
        for key in sourceKeys { result[key] = custom.overrides[key]?.value ?? baseEntries[key] ?? fallback(key) }
        tables[id] = result
        return result
    }

    func value(_ key: String, language: String) -> String? { table(language)[key] }

    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        tables.removeAll(); bases.removeAll(); provenanceCache.removeAll(); customCache.removeAll(); cachedLanguages = nil
    }

    func snapshot(_ id: String) -> Snapshot? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entry(id) else { return nil }
        let layer = baseLayer(id)
        let state = provenance(id)
        let custom = customLayer(id)
        let translated = Set(layer.entries.keys).union(custom.overrides.keys).intersection(sourceKeys).count
        let pinnedOfficial = bundledIDs.contains(id) && !layer.official && state.release != nil
        var invalid = 0
        if let name = folderName(id), let data = read(.folder, name), let object = try? DesktopJSON.parse(data).object {
            invalid = object.filter { key, value in
                guard sourceKeys.contains(key) else { return false }
                guard let text = value.string else { return true }
                return !DesktopUnicodePolicy.isValidTranslation(text, key: key, language: id)
            }.count
        }
        return Snapshot(metadata: entry.metadata, origin: entry.origin, usingOfficialUpdate: layer.official,
                        catalogVersion: layer.release?.catalogVersion ?? bundled.catalogVersion,
                        updated: layer.release?.installed, translated: translated, total: sourceKeys.count,
                        customCount: custom.overrides.count, retiredCount: custom.retired.count,
                        conflicts: custom.conflictKeys,
                        contributors: layer.release?.contributors ?? bundled.contributors[id] ?? [],
                        provenance: state, officialAvailable: pinnedOfficial, folderInvalidEntries: invalid)
    }

    func conflicts(_ id: String) -> [ConflictItem] {
        lock.lock(); defer { lock.unlock() }
        let custom = customLayer(id)
        return custom.conflictKeys.compactMap { key in
            guard let item = custom.overrides[key], let conflict = item.conflict else { return nil }
            return ConflictItem(key: key, mine: item.value, previous: conflict.previous, official: conflict.official ?? fallback(key))
        }
    }

    // MARK: Transactions

    private struct Write { var base: Base; var path: String; var data: Data? }
    private struct JournalEntry: Codable { var base: Base; var target: String; var staged: String? }
    private struct Journal: Codable { var version = 1; var operations: [JournalEntry] }

    private final class Batch {
        var writes: [Write] = []
        func put(_ path: String, _ data: Data, in base: Base = .store) { writes.removeAll { $0.base == base && $0.path == path }; writes.append(Write(base: base, path: path, data: data)) }
        func remove(_ path: String, in base: Base = .store) { writes.removeAll { $0.base == base && $0.path == path }; writes.append(Write(base: base, path: path, data: nil)) }
    }

    private func prepareDirectory(_ url: URL) throws {
        if Self.isSymlink(url) { throw DesktopTranslationError.storage }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard !Self.isSymlink(url) else { throw DesktopTranslationError.storage }
    }

    private static func durableWrite(_ data: Data, to url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw DesktopTranslationError.storage }
        defer { close(descriptor) }
        let written = data.withUnsafeBytes { buffer -> Int in
            var offset = 0
            while offset < buffer.count {
                let result = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if result < 0 { if errno == EINTR { continue }; return -1 }
                offset += result
            }
            return offset
        }
        guard written == data.count, fsync(descriptor) == 0 else { throw DesktopTranslationError.storage }
    }

    private static func syncDirectory(_ url: URL) {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        if descriptor >= 0 { _ = fsync(descriptor); close(descriptor) }
    }

    private func apply(_ journal: Journal) throws {
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        for operation in journal.operations {
            let target = try location(operation.base, operation.target)
            try prepareDirectory(target.deletingLastPathComponent())
            if Self.isSymlink(target) { try? FileManager.default.removeItem(at: target) }
            if let staged = operation.staged {
                guard staged.range(of: #"^[A-F0-9-]{36}$"#, options: .regularExpression) != nil else { throw DesktopTranslationError.storage }
                let source = staging.appendingPathComponent(staged)
                // Already applied by an interrupted run if the staged file is gone.
                if FileManager.default.fileExists(atPath: source.path) {
                    guard rename(source.path, target.path) == 0 else { throw DesktopTranslationError.storage }
                }
            } else if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            Self.syncDirectory(target.deletingLastPathComponent())
        }
    }

    private func recover() throws {
        let journalURL = root.appendingPathComponent("journal.json")
        if let data = try? Self.boundedRead(journalURL, limit: 1_048_576) {
            if let journal = try? JSONDecoder().decode(Journal.self, from: data) { try apply(journal) }
            try? FileManager.default.removeItem(at: journalURL)
            Self.syncDirectory(root)
        }
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        if let leftovers = try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) {
            for item in leftovers { try? FileManager.default.removeItem(at: item) }
        }
    }

    private func commit(_ batch: Batch) throws {
        guard !batch.writes.isEmpty else { return }
        guard !readOnly else { throw DesktopTranslationError.newerStore }
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        try prepareDirectory(staging)
        var operations: [JournalEntry] = []
        let journalURL = root.appendingPathComponent("journal.json")
        do {
            for write in batch.writes {
                _ = try location(write.base, write.path)
                if let data = write.data {
                    let name = UUID().uuidString
                    try Self.durableWrite(data, to: staging.appendingPathComponent(name))
                    operations.append(JournalEntry(base: write.base, target: write.path, staged: name))
                } else {
                    operations.append(JournalEntry(base: write.base, target: write.path, staged: nil))
                }
            }
            try faultInjection?(.staged)
            let temporary = root.appendingPathComponent("journal." + UUID().uuidString)
            try Self.durableWrite(try JSONEncoder().encode(Journal(operations: operations)), to: temporary)
            guard rename(temporary.path, journalURL.path) == 0 else { throw DesktopTranslationError.storage }
            Self.syncDirectory(root)
        } catch let crash as SimulatedCrash {
            throw crash
        } catch {
            for operation in operations { if let staged = operation.staged { try? FileManager.default.removeItem(at: staging.appendingPathComponent(staged)) } }
            throw DesktopTranslationError.storage
        }
        // From here the journal guarantees completion, even after termination.
        try faultInjection?(.journaled)
        try apply(Journal(operations: operations))
        try faultInjection?(.applied)
        try? FileManager.default.removeItem(at: journalURL)
        Self.syncDirectory(root)
    }

    // A damaged state file is copied aside before it is replaced, never silently lost.
    private func preserveUnreadable(_ batch: Batch) {
        for write in batch.writes where write.base == .store && write.path.hasSuffix(".json") && !write.path.hasPrefix("backups/") {
            guard let data = read(.store, write.path), (try? JSONSerialization.jsonObject(with: data)) == nil else { continue }
            batch.put("backups/unreadable-" + UUID().uuidString.lowercased() + ".json", data)
        }
    }

    @discardableResult
    private func transaction<T>(_ body: (Batch) throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try prepareDirectory(root)
        let lockURL = root.appendingPathComponent(".lock")
        let descriptor = open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw DesktopTranslationError.storage }
        defer { flock(descriptor, LOCK_UN); close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw DesktopTranslationError.storage }
        try recover()
        registry = (try? readRegistry()) ?? registry
        tables.removeAll(); bases.removeAll(); provenanceCache.removeAll(); customCache.removeAll(); cachedLanguages = nil
        let batch = Batch()
        let result = try body(batch)
        preserveUnreadable(batch)
        if !batch.writes.isEmpty, decode(StoreInfo.self, "store.json") == nil {
            batch.put("store.json", try Self.encode(StoreInfo(layout: Self.storeLayout, migratedLegacy: [])))
        }
        do { try commit(batch) } catch {
            tables.removeAll(); bases.removeAll(); provenanceCache.removeAll(); customCache.removeAll(); cachedLanguages = nil
            registry = (try? readRegistry()) ?? registry
            throw error
        }
        registry = (try? readRegistry()) ?? registry
        tables.removeAll(); bases.removeAll(); provenanceCache.removeAll(); customCache.removeAll(); cachedLanguages = nil
        return result
    }

    // MARK: Backups

    private var backupCounter = 0

    private func backup(_ batch: Batch, id: String, reason: String) throws {
        struct Backup: Encodable {
            var id: String; var reason: String; var created: Date
            var metadata: DesktopLanguageMetadata?; var custom: DesktopCustomLayer?
            var catalogue: [String: String]?; var personalFile: [String: String]?
        }
        let custom = customLayer(id)
        var personal: [String: String]?
        if let name = folderName(id), let data = read(.folder, name), let object = try? DesktopJSON.parse(data).object {
            personal = object.compactMapValues(\.string)
        }
        let catalogue = bundledIDs.contains(id) ? nil : base(id)
        guard !custom.isEmpty || personal != nil || !(catalogue ?? [:]).isEmpty else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        backupCounter += 1
        let name = "backups/" + formatter.string(from: now()) + "-" + String(format: "%03d", backupCounter % 1000) + "-" + Self.slot(id) + "-" + reason + ".json"
        batch.put(name, try Self.encode(Backup(id: id, reason: reason, created: now(), metadata: entry(id)?.metadata,
                                                custom: custom.isEmpty ? nil : custom, catalogue: catalogue, personalFile: personal)))
        // Bounded retention: newest backups are kept.
        if let existing = try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("backups").path) {
            let sorted = existing.filter { $0.hasSuffix(".json") }.sorted()
            for old in sorted.dropLast(Self.backupLimit - 1) { batch.remove("backups/" + old) }
        }
    }

    var backupDirectory: URL { root.appendingPathComponent("backups", isDirectory: true) }

    // MARK: Personal translation folder

    private struct FolderRead { var entries: [String: String]; var invalid: Int; var unknown: Int }

    private func readFolder(_ id: String) -> FolderRead? {
        guard let name = folderName(id), let data = read(.folder, name),
              let object = try? DesktopJSON.parse(data, maximumMembers: 20_000).object else { return nil }
        var result = FolderRead(entries: [:], invalid: 0, unknown: 0)
        for (key, value) in object {
            guard sourceKeys.contains(key) else { result.unknown += 1; continue }
            guard let text = value.string, DesktopUnicodePolicy.isValidTranslation(text, key: key, language: id) else { result.invalid += 1; continue }
            result.entries[key] = text
        }
        return result
    }

    // Folds edits in the personal JSON file into the custom layer. Values equal to
    // the last projection written are unmodified; values equal to the official
    // wording remove the personal change.
    private func ingestFolder(_ id: String, custom: inout DesktopCustomLayer, batch: Batch) -> Bool {
        guard let file = readFolder(id) else { return false }
        let baseEntries = base(id)
        let snapshot = folderSnapshot(id)
        let bundledEntries = bundled.catalogue(id) ?? [:]
        let americanEnglish = bundled.catalogue("en-US") ?? [:]
        var changed = false
        for key in DesktopSourceCatalog.sorted(file.entries.keys) {
            let value = file.entries[key]!
            let official = baseEntries[key] ?? fallback(key)
            if let snapshot {
                if snapshot[key] == value { continue }
            } else if value == bundledEntries[key] || value == key || value == english[key] || value == americanEnglish[key] {
                // Legacy file without a snapshot: untouched defaults are not personal wording.
                if value == official, custom.overrides.removeValue(forKey: key) != nil { changed = true }
                continue
            }
            if value == official {
                if custom.overrides.removeValue(forKey: key) != nil { changed = true }
                continue
            }
            if custom.overrides[key]?.value == value { continue }
            custom.overrides[key] = DesktopTranslationOverride(value: value, base: baseEntries[key], conflict: nil)
            changed = true
        }
        if let data = try? Self.encode(file.entries), snapshot != file.entries {
            batch.put(languagePath(id, "folder.json"), data)
        }
        return changed
    }

    // Rewrites the personal file only when it holds nothing that would be lost.
    private func project(_ id: String, custom: DesktopCustomLayer, base baseEntries: [String: String], batch: Batch, create: Bool) throws {
        guard let name = folderName(id), folder != nil else { return }
        let existing = readFolder(id)
        if existing == nil, read(.folder, name) != nil { return }   // unreadable: preserve as is
        if existing == nil, !create { return }
        if let existing, existing.invalid > 0 || existing.unknown > 0 { return }
        var projection: [String: String] = [:]
        for key in sourceKeys { projection[key] = custom.overrides[key]?.value ?? baseEntries[key] ?? fallback(key) }
        if existing?.entries == projection, folderSnapshot(id) == projection { return }
        let data = try Self.encode(projection)
        batch.put(name, data, in: .folder)
        batch.put(languagePath(id, "folder.json"), data)
    }

    // Copies editable files for every language that lacks one.
    func prepareFolder() throws {
        try transaction { batch in
            for language in languages {
                // Existing files may hold unsaved edits and are never touched here.
                guard let name = folderName(language.id), let file = try? location(.folder, name) else { continue }
                var info = stat()
                if lstat(file.path, &info) == 0 { continue }
                let custom = customLayer(language.id)
                try project(language.id, custom: custom, base: base(language.id), batch: batch, create: true)
            }
        }
    }

    // Size and modification time are a cache hint only, never a version identifier.
    private var folderStamps: [String: [Int]] = [:]

    private func folderStamp(_ id: String) -> [Int]? {
        guard let name = folderName(id), let url = try? location(.folder, name) else { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return [Int(info.st_size), Int(info.st_mtimespec.tv_sec), Int(info.st_mtimespec.tv_nsec), Int(info.st_ino)]
    }

    // Reload: ingest edits from personal files that changed since they were last read.
    @discardableResult
    func reloadFolder(force: Bool = false) throws -> Int {
        guard !readOnly, folder != nil else { return 0 }
        lock.lock(); defer { lock.unlock() }
        let pending = languages.map(\.id).filter { force || folderStamp($0) != folderStamps[$0] }
        guard !pending.isEmpty else { return 0 }
        do {
            return try transaction { batch -> Int in
                var changes = 0
                for id in pending {
                    folderStamps[id] = folderStamp(id)
                    guard let language = entry(id) else { continue }
                    var custom = customLayer(language.id)
                    if ingestFolder(language.id, custom: &custom, batch: batch) {
                        changes += 1
                        batch.put(languagePath(language.id, "custom.json"), try Self.encode(custom))
                    }
                }
                return changes
            }
        } catch {
            for id in pending { folderStamps[id] = nil }
            throw error
        }
    }

    // MARK: Legacy migration

    private func migrateLegacy(_ directory: URL) throws {
        // Earlier development builds stored imported translations as custom-<code>.json.
        // They are copied once; the originals stay in place for older versions.
        var info = decode(StoreInfo.self, "store.json") ?? StoreInfo(layout: Self.storeLayout, migratedLegacy: [])
        guard !Self.isSymlink(directory) else { return }
        let batch = Batch()
        var migrated: [String] = []
        for language in bundled.languages where !info.migratedLegacy.contains(language.id) {
            let url = directory.appendingPathComponent("custom-" + language.id + ".json")
            guard let data = try? Self.boundedRead(url, limit: DesktopTranslationExchange.fileLimit),
                  let package = try? DesktopTranslationExchange.parse(data, sourceKeys: sourceKeys, sourceCatalog: sourceCatalog, fallbackLanguage: language.id),
                  package.languageID == nil || package.languageID == language.id else { continue }
            var custom = customLayer(language.id)
            let baseEntries = base(language.id)
            for (key, value) in package.translations where value != baseEntries[key] && custom.overrides[key] == nil {
                custom.overrides[key] = DesktopTranslationOverride(value: value, base: baseEntries[key], conflict: nil)
            }
            batch.put(languagePath(language.id, "custom.json"), try Self.encode(custom))
            migrated.append(language.id)
        }
        guard !migrated.isEmpty else { return }
        info.migratedLegacy += migrated
        batch.put("store.json", try Self.encode(info))
        try commit(batch)
    }

    // MARK: Import and export

    func importPackage(_ data: Data, selectedLanguage: String) throws -> ImportOutcome {
        let package = try DesktopTranslationExchange.parse(data, sourceKeys: sourceKeys, sourceCatalog: sourceCatalog,
                                                          fallbackLanguage: selectedLanguage)
        return try transaction { batch -> ImportOutcome in
            let id = package.languageID ?? selectedLanguage
            if let existing = entry(id) {
                if existing.origin == .community, package.format == .v2, let metadata = package.metadata, let version = package.catalogVersion {
                    return try replaceCommunity(existing, metadata: metadata, version: version, package: package, batch: batch)
                }
                var custom = customLayer(id)
                _ = ingestFolder(id, custom: &custom, batch: batch)
                try backup(batch, id: id, reason: "import")
                let baseEntries = base(id)
                var changes = 0
                for key in DesktopSourceCatalog.sorted(package.translations.keys) {
                    let value = package.translations[key]!
                    if value == (baseEntries[key] ?? fallback(key)) {
                        if custom.overrides.removeValue(forKey: key) != nil { changes += 1 }
                    } else if custom.overrides[key]?.value != value {
                        custom.overrides[key] = DesktopTranslationOverride(value: value, base: baseEntries[key], conflict: nil)
                        changes += 1
                    }
                }
                batch.put(languagePath(id, "custom.json"), try Self.encode(custom))
                try project(id, custom: custom, base: baseEntries, batch: batch, create: false)
                return .customised(language: id, changes: changes)
            }
            // Only a complete schema 2 package can introduce a language.
            guard package.format == .v2, let metadata = package.metadata, let version = package.catalogVersion else {
                throw DesktopTranslationError.unknownLanguage
            }
            try DesktopLanguageTag.validateNew(metadata.id, existing: languages.map(\.id))
            let folded = metadata.nativeName.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            guard !languages.contains(where: { $0.metadata.nativeName.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) == folded }) else {
                throw DesktopTranslationError.ambiguousIdentifier
            }
            let stored = try DesktopTranslationExchange.export(metadata: metadata, catalogVersion: version, sourceCatalog: package.sourceCatalog ?? sourceCatalog,
                                                              contributors: package.contributors, translations: package.translations)
            var state = Provenance(id: metadata.id)
            state.release = Release(catalogVersion: version, digest: DesktopDigest.catalogue(package.translations), fileSHA256: DesktopDigest.sha256(stored),
                                    sourceCatalog: package.sourceCatalog, sequence: nil, keyID: nil, installed: now(), contributors: package.contributors)
            batch.put(languagePath(metadata.id, "catalogue.json"), stored)
            batch.put(languagePath(metadata.id, "state.json"), try Self.encode(state))
            var records = registry
            records.append(Record(metadata: metadata, origin: .community, added: now()))
            batch.put("registry.json", try Self.encode(RegistryFile(languages: records)))
            return .added(metadata)
        }
    }

    private func replaceCommunity(_ existing: Entry, metadata: DesktopLanguageMetadata, version: Int,
                                  package: DesktopTranslationPackage, batch: Batch) throws -> ImportOutcome {
        var state = provenance(existing.id)
        if let current = state.release, version < current.catalogVersion { throw DesktopTranslationError.downgrade }
        guard metadata.direction == existing.metadata.direction else { throw DesktopTranslationError.invalidMetadata }
        var custom = customLayer(existing.id)
        _ = ingestFolder(existing.id, custom: &custom, batch: batch)
        try backup(batch, id: existing.id, reason: "replace")
        let previous = base(existing.id)
        let (merged, report) = DesktopTranslationMerge.merge(custom: custom, previous: previous, next: package.translations, sourceKeys: sourceKeys)
        let stored = try DesktopTranslationExchange.export(metadata: metadata, catalogVersion: version, sourceCatalog: package.sourceCatalog ?? sourceCatalog,
                                                          contributors: package.contributors, translations: package.translations)
        if let data = read(.store, languagePath(existing.id, "catalogue.json")) { batch.put(languagePath(existing.id, "catalogue-previous.json"), data) }
        state.previousRelease = state.release
        state.release = Release(catalogVersion: version, digest: DesktopDigest.catalogue(package.translations), fileSHA256: DesktopDigest.sha256(stored),
                                sourceCatalog: package.sourceCatalog, sequence: nil, keyID: nil, installed: now(), contributors: package.contributors)
        state.lastMerge = now()
        batch.put(languagePath(existing.id, "catalogue.json"), stored)
        batch.put(languagePath(existing.id, "state.json"), try Self.encode(state))
        batch.put(languagePath(existing.id, "custom.json"), try Self.encode(merged))
        var records = registry
        if let index = records.firstIndex(where: { $0.metadata.id == existing.id }) { records[index].metadata = metadata }
        batch.put("registry.json", try Self.encode(RegistryFile(languages: records)))
        try project(existing.id, custom: merged, base: package.translations, batch: batch, create: false)
        return .updated(metadata, conflicts: report.conflicts.count)
    }

    func exportPackage(_ id: String) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entry(id) else { throw DesktopTranslationError.unknownLanguage }
        let layer = baseLayer(id)
        let custom = customLayer(id)
        var translations: [String: String] = [:]
        for key in sourceKeys {
            // Community catalogues export only what is translated, not English fallbacks.
            if let value = custom.overrides[key]?.value ?? layer.entries[key] { translations[key] = value }
            else if entry.origin == .bundled { translations[key] = fallback(key) }
        }
        guard !translations.isEmpty else { throw DesktopTranslationError.emptyCatalogue }
        return try DesktopTranslationExchange.export(metadata: entry.metadata, catalogVersion: layer.release?.catalogVersion ?? bundled.catalogVersion,
                                                    sourceCatalog: sourceCatalog,
                                                    contributors: layer.release?.contributors ?? bundled.contributors[id] ?? [],
                                                    translations: translations)
    }

    // MARK: Restore, removal and conflicts

    func removeCustom(_ id: String) throws {
        try transaction { batch in
            guard entry(id) != nil else { throw DesktopTranslationError.unknownLanguage }
            var custom = customLayer(id)
            _ = ingestFolder(id, custom: &custom, batch: batch)
            try backup(batch, id: id, reason: "remove-custom")
            batch.remove(languagePath(id, "custom.json"))
            try project(id, custom: DesktopCustomLayer(), base: base(id), batch: batch, create: false)
        }
    }

    func restoreLatestOfficial(_ id: String) throws {
        try transaction { batch in
            guard bundledIDs.contains(id) || entry(id)?.origin == .official else { throw DesktopTranslationError.notRemovable }
            var state = provenance(id)
            guard state.release != nil else { throw DesktopTranslationError.unavailable }
            var custom = customLayer(id)
            _ = ingestFolder(id, custom: &custom, batch: batch)
            try backup(batch, id: id, reason: "restore-official")
            state.pinnedBundledVersion = nil
            batch.put(languagePath(id, "state.json"), try Self.encode(state))
            batch.remove(languagePath(id, "custom.json"))
            bases[id] = nil
            let saved = state
            let official = storedPackage(languagePath(id, "official.json"), release: saved.release)?.translations ?? base(id)
            try project(id, custom: DesktopCustomLayer(), base: official, batch: batch, create: false)
        }
    }

    func restoreBundled(_ id: String) throws {
        try transaction { batch in
            guard bundledIDs.contains(id) else { throw DesktopTranslationError.notRemovable }
            var state = provenance(id)
            var custom = customLayer(id)
            _ = ingestFolder(id, custom: &custom, batch: batch)
            try backup(batch, id: id, reason: "restore-bundled")
            if let release = state.release { state.pinnedBundledVersion = release.catalogVersion }
            batch.put(languagePath(id, "state.json"), try Self.encode(state))
            batch.remove(languagePath(id, "custom.json"))
            try project(id, custom: DesktopCustomLayer(), base: bundled.catalogue(id) ?? [:], batch: batch, create: false)
        }
    }

    func removeLanguage(_ id: String) throws {
        try transaction { batch in
            guard let entry = entry(id), entry.origin == .community else { throw DesktopTranslationError.notRemovable }
            try backup(batch, id: id, reason: "remove-language")
            for name in ["catalogue.json", "catalogue-previous.json", "custom.json", "state.json", "folder.json"] {
                batch.remove(languagePath(id, name))
            }
            batch.put("registry.json", try Self.encode(RegistryFile(languages: registry.filter { $0.metadata.id != id })))
        }
    }

    func resolve(_ id: String, keys: [String], resolution: Resolution) throws {
        try transaction { batch in
            var custom = customLayer(id)
            _ = ingestFolder(id, custom: &custom, batch: batch)
            for key in keys {
                guard var item = custom.overrides[key] else { continue }
                switch resolution {
                case .useOfficial: custom.overrides[key] = nil
                case .keepMine:
                    if let conflict = item.conflict { item.base = conflict.official; item.conflict = nil }
                    custom.overrides[key] = item
                }
            }
            try backup(batch, id: id, reason: "resolve")
            batch.put(languagePath(id, "custom.json"), try Self.encode(custom))
            try project(id, custom: custom, base: base(id), batch: batch, create: false)
        }
    }

    func restorePhrase(_ id: String, key: String) throws {
        try resolve(id, keys: [key], resolution: .useOfficial)
    }

    // MARK: Official updates

    // Entries this installation does not already hold at the same version.
    func entriesNeedingDownload(_ manifest: DesktopTranslationManifest) -> [DesktopTranslationManifest.Entry] {
        lock.lock(); defer { lock.unlock() }
        return manifest.entries.filter { entry in
            guard entry.sourceCatalog == sourceCatalog, entry.keyCount <= sourceKeys.count else { return false }
            let id = entry.metadata.id
            switch entry.kind {
            case .update: guard bundledIDs.contains(id) else { return false }
            case .additional:
                // A same-named community language may be superseded; any other collision is skipped.
                let others = languages.filter { $0.id.lowercased() != id.lowercased() }.map(\.id)
                guard !bundledIDs.contains(id), (try? DesktopLanguageTag.validateNew(id, existing: others)) != nil else { return false }
            }
            guard let release = provenance(id).release, self.entry(id)?.origin != .community else {
                // The bundled catalogue is already this official version; only newer versions apply.
                return entry.kind == .additional || entry.catalogVersion > bundled.catalogVersion
            }
            return entry.catalogVersion > release.catalogVersion ||
                (entry.catalogVersion == release.catalogVersion && entry.sha256 != release.fileSHA256)
        }
    }

    func recordFeedAttempt(success: Bool) {
        lock.lock(); defer { lock.unlock() }
        _ = try? transaction { batch in
            var state = decode(FeedState.self, "feed.json") ?? FeedState()
            state.lastAttempt = now()
            if success { state.lastSuccess = now() }
            batch.put("feed.json", try Self.encode(state))
        }
    }

    func install(_ update: DesktopVerifiedTranslationUpdate) throws -> InstallReport {
        try transaction { batch -> InstallReport in
            var feed = decode(FeedState.self, "feed.json") ?? FeedState()
            let floor = max(feed.highestSequence, UserDefaults.standard.integer(forKey: Self.sequenceFloorKey(root)))
            let manifest = update.manifest
            // Re-checked under the lock: a concurrent or duplicate installation is rejected.
            if manifest.manifest.sequence < floor { throw DesktopTranslationError.replayed }
            if manifest.manifest.sequence == floor {
                guard feed.manifestSHA256 == manifest.digest else { throw DesktopTranslationError.replayed }
                return InstallReport()
            }
            var report = InstallReport()
            var records = registry
            for artifact in update.artifacts {
                let entry = artifact.entry
                let id = entry.metadata.id
                guard entry.sourceCatalog == sourceCatalog else { throw DesktopTranslationError.incompatibleSource }
                var state = provenance(id)
                let existing = self.entry(id)
                if let release = state.release, existing?.origin != .community {
                    if entry.catalogVersion < release.catalogVersion { throw DesktopTranslationError.downgrade }
                    if entry.catalogVersion == release.catalogVersion {
                        guard entry.sha256 != release.fileSHA256 else { continue }
                        throw DesktopTranslationError.downgrade
                    }
                }
                switch entry.kind {
                case .update:
                    guard bundledIDs.contains(id) else { throw DesktopTranslationError.artifactMismatch }
                    if state.release == nil, entry.catalogVersion <= bundled.catalogVersion { continue }
                case .additional:
                    guard !bundledIDs.contains(id) else { throw DesktopTranslationError.artifactMismatch }
                    if existing == nil {
                        try DesktopLanguageTag.validateNew(id, existing: languages.map(\.id))
                    } else if existing?.origin == .community {
                        // The official catalogue supersedes a community one; the community work is backed up.
                        try backup(batch, id: id, reason: "superseded")
                        state.previousRelease = nil
                    }
                }
                var custom = customLayer(id)
                _ = ingestFolder(id, custom: &custom, batch: batch)
                let previous = base(id)
                let (merged, mergeReport) = DesktopTranslationMerge.merge(custom: custom, previous: previous,
                                                                          next: artifact.package.translations, sourceKeys: sourceKeys)
                if merged != custom { try backup(batch, id: id, reason: "merge") }
                let file = entry.kind == .update ? "official.json" : "catalogue.json"
                let previousFile = entry.kind == .update ? "official-previous.json" : "catalogue-previous.json"
                if existing?.origin != .community, state.release != nil, let data = read(.store, languagePath(id, file)) {
                    batch.put(languagePath(id, previousFile), data)
                    state.previousRelease = state.release
                }
                batch.put(languagePath(id, file), artifact.data)
                state.release = Release(catalogVersion: entry.catalogVersion, digest: DesktopDigest.catalogue(artifact.package.translations),
                                        fileSHA256: entry.sha256, sourceCatalog: entry.sourceCatalog, sequence: manifest.manifest.sequence,
                                        keyID: manifest.keyID, installed: now(), contributors: entry.contributors)
                if let pin = state.pinnedBundledVersion, entry.catalogVersion > pin { state.pinnedBundledVersion = nil }
                state.lastMerge = now()
                state.lastVerifiedOfficial = now()
                batch.put(languagePath(id, "state.json"), try Self.encode(state))
                if merged.isEmpty { batch.remove(languagePath(id, "custom.json")) }
                else { batch.put(languagePath(id, "custom.json"), try Self.encode(merged)) }
                if entry.kind == .additional {
                    records.removeAll { $0.metadata.id == id }
                    records.append(Record(metadata: entry.metadata, origin: .official, added: now()))
                    if existing == nil { report.added.append(id) }
                }
                if state.pinnedBundledVersion == nil {
                    try project(id, custom: merged, base: artifact.package.translations, batch: batch, create: false)
                }
                report.languages.append(id)
                report.conflicts += mergeReport.conflicts.count
            }
            if records != registry { batch.put("registry.json", try Self.encode(RegistryFile(languages: records))) }
            feed.highestSequence = manifest.manifest.sequence
            feed.manifestSHA256 = manifest.digest
            feed.keyID = manifest.keyID
            feed.published = manifest.manifest.published
            feed.lastSuccess = now()
            feed.lastAttempt = now()
            batch.put("feed.json", try Self.encode(feed))
            return report
        }
    }

    // Called after a successful commit so the floor never exceeds stored state.
    func mirrorSequenceFloor() {
        let state = feedState()
        let key = Self.sequenceFloorKey(root)
        if state.highestSequence > UserDefaults.standard.integer(forKey: key) { UserDefaults.standard.set(state.highestSequence, forKey: key) }
    }
}
