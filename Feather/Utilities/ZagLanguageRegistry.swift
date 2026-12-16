import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

// Dynamic over-the-air languages. Architecture: docs/DYNAMIC-LANGUAGES.md.
//
// The 16 bundled languages are compiled descriptors and are never redefined
// remotely. Additional languages are described by a signed, schema-scoped
// catalogue and become selectable once their signed translation pack has been
// verified and installed. Everything downloaded is inert data: names, codes and
// wording. Flags are compiled vector artwork chosen by region; plural rules are
// a compiled family table. No code, image or rule is ever downloaded.

// MARK: - Language tags (port of Zag Loader's DesktopLanguageTag)

enum ZagLanguageTag {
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
        guard !reserved.contains(parts.language),
              !(parts.language.count == 3 && parts.language >= "qaa" && parts.language <= "qtz") else { return nil }
        return parts
    }

    static func canonical(_ raw: String) -> String? {
        guard let parts = parse(raw) else { return nil }
        return ([parts.language, parts.script, parts.region].compactMap { $0 } + parts.variants).joined(separator: "-")
    }

    // Likely-subtag expansion detects "de-DE" versus "de" and "zh-CN" versus "zh-Hans".
    static func comparisonKey(_ id: String) -> String {
        guard var parts = parse(id) else { return id.lowercased() }
        if let alias = aliases[parts.language], let target = parse(alias) {
            parts.language = target.language
            parts.script = parts.script ?? target.script
        }
        let normalised = ([parts.language, parts.script, parts.region].compactMap { $0 } + parts.variants).joined(separator: "-")
        return Locale.Language(identifier: normalised).maximalIdentifier.lowercased()
    }

    static func script(of id: String) -> String? {
        guard let parts = parse(id) else { return nil }
        if let script = parts.script { return script }
        return Locale.Language(identifier: id).maximalIdentifier
            .split(separator: "-").dropFirst().first { $0.count == 4 }.map(String.init)
    }

    static func expectedDirection(_ id: String) -> ZagLanguageDescriptor.Direction? {
        guard let script = script(of: id) else { return nil }
        return rightToLeftScripts.contains(script) ? .rtl : .ltr
    }
}

// MARK: - Text policy (port of Zag Loader's DesktopUnicodePolicy)

// Language-aware: zero-width joiners are permitted only where orthography
// requires them, between two letters of the expected script. All other
// invisible, bidirectional-override, control and unassigned characters are
// rejected. Applied to catalogue metadata and to the wording of every
// dynamically registered language; bundled languages keep their established rules.
enum ZagLanguageText {
    static let arabicJoinerLanguages: Set<String> = ["fa", "prs", "ur", "ps", "ckb", "ug", "sd", "ks", "bal", "glk", "mzn", "lrc", "sdh"]
    static let indicJoinerLanguages: Set<String> = ["hi", "mr", "ne", "sa", "bn", "as", "pa", "gu", "or", "ta", "te", "kn", "ml", "si", "mai", "bho", "kok", "doi"]
    static let indicScripts: Set<String> = ["Deva", "Beng", "Guru", "Gujr", "Orya", "Taml", "Telu", "Knda", "Mlym", "Sinh"]
    static let arabicRanges: [ClosedRange<UInt32>] = [0x0600...0x06FF, 0x0750...0x077F, 0x0870...0x089F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF]
    static let indicRanges: [ClosedRange<UInt32>] = [0x0900...0x0DFF]
    static let allowedSpaces: Set<UInt32> = [0x20, 0xA0, 0x2009, 0x202F, 0x3000]
    // Default_Ignorable_Code_Point (Unicode DerivedCoreProperties), listed explicitly
    // so the Python publisher applies exactly the same ranges.
    static let ignorable: [ClosedRange<UInt32>] = [0x00AD...0x00AD, 0x034F...0x034F, 0x061C...0x061C, 0x115F...0x1160,
        0x17B4...0x17B5, 0x180B...0x180F, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0x3164...0x3164,
        0xFE00...0xFE0F, 0xFEFF...0xFEFF, 0xFFA0...0xFFA0, 0xFFF0...0xFFF8, 0x1BCA0...0x1BCA3, 0x1D173...0x1D17A, 0xE0000...0xE0FFF]
    static let maximumJoiners = 64
    static let maximumCombiningRun = 4

    struct Joiners: Equatable { var zwnj: Bool; var zwj: Bool; var ranges: [ClosedRange<UInt32>] }

    static func joiners(for language: String?) -> Joiners {
        guard let language, let parts = ZagLanguageTag.parse(language) else { return Joiners(zwnj: false, zwj: false, ranges: []) }
        if let script = parts.script {
            if script == "Arab" || script == "Aran" {
                return parts.language == "ar" ? Joiners(zwnj: false, zwj: false, ranges: []) : Joiners(zwnj: true, zwj: false, ranges: arabicRanges)
            }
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

    /// `lineBreaks` admits tab, line feed and carriage return, which app wording uses.
    static func isSafe(_ value: String, language: String?, maximumScalars: Int = 8192, lineBreaks: Bool = false) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard !scalars.isEmpty, scalars.count <= maximumScalars, value.utf8.count <= maximumScalars * 4,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let permitted = joiners(for: language)
        var joinerCount = 0
        var combining = 0
        for (index, scalar) in scalars.enumerated() {
            if lineBreaks, [9, 10, 13].contains(scalar.value) { combining = 0; continue }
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

    // Links and addresses are never introduced by downloaded metadata.
    static func hasTechnicalReference(_ text: String) -> Bool {
        text.range(of: #"(?i)\b[a-z][a-z0-9+.-]*://|[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z0-9-]+|\bwww\."#,
                   options: .regularExpression) != nil
    }
}

// MARK: - Plural rules

/// CLDR integer cardinal rules, compiled. A catalogue names a family; it can
/// never supply a rule. Covers all 40 Zag Loader languages; a language needing
/// a family not listed here requires an app update.
enum ZagPluralFamily: String, Codable, CaseIterable {
    case none                                // ja, ko, zh, vi, th, id, ms
    case one                                 // en, de, nl, sv, da, nb, fi, el, hu, tr, bg, ur
    case oneZero = "one-zero"                // hi, bn, fa: 0 and 1 are "one"
    case french                              // fr, pt-BR
    case romanceMillions = "romance-millions" // es, it, pt-PT, ca
    case eastSlavic = "east-slavic"          // ru, uk, be
    case polish                              // pl
    case czech                               // cs, sk
    case romanian                            // ro
    case latvian                             // lv
    case lithuanian                          // lt
    case arabic                              // ar
    case hebrew                              // he
    case filipino                            // tl
    case southSlavic = "south-slavic"        // hr, sr, bs
    case slovenian                           // sl
    case icelandic                           // is, mk

    func category(_ count: Int) -> String {
        let n = count.magnitude
        switch self {
        case .none: return "other"
        case .one: return n == 1 ? "one" : "other"
        case .oneZero: return n <= 1 ? "one" : "other"
        case .french:
            if n <= 1 { return "one" }
            return n % 1_000_000 == 0 ? "many" : "other"
        case .romanceMillions:
            if n == 1 { return "one" }
            return n != 0 && n % 1_000_000 == 0 ? "many" : "other"
        case .eastSlavic:
            if n % 10 == 1 && n % 100 != 11 { return "one" }
            if (2...4).contains(n % 10) && !(12...14).contains(n % 100) { return "few" }
            return "many"
        case .polish:
            if n == 1 { return "one" }
            if (2...4).contains(n % 10) && !(12...14).contains(n % 100) { return "few" }
            return "many"
        case .czech:
            if n == 1 { return "one" }
            if (2...4).contains(n) { return "few" }
            return "other"
        case .romanian:
            if n == 1 { return "one" }
            if n == 0 || (2...19).contains(n % 100) { return "few" }
            return "other"
        case .latvian:
            if n % 10 == 0 || (11...19).contains(n % 100) { return "zero" }
            if n % 10 == 1 && n % 100 != 11 { return "one" }
            return "other"
        case .lithuanian:
            if (11...19).contains(n % 100) { return "other" }
            if n % 10 == 1 { return "one" }
            if (2...9).contains(n % 10) { return "few" }
            return "other"
        case .arabic:
            if n == 0 { return "zero" }
            if n == 1 { return "one" }
            if n == 2 { return "two" }
            if (3...10).contains(n % 100) { return "few" }
            if (11...99).contains(n % 100) { return "many" }
            return "other"
        case .hebrew:
            if n == 1 { return "one" }
            return n == 2 ? "two" : "other"
        case .filipino:
            return [4, 6, 9].contains(n % 10) ? "other" : "one"
        case .southSlavic:
            if n % 10 == 1 && n % 100 != 11 { return "one" }
            if (2...4).contains(n % 10) && !(12...14).contains(n % 100) { return "few" }
            return "other"
        case .slovenian:
            switch n % 100 {
            case 1: return "one"
            case 2: return "two"
            case 3, 4: return "few"
            default: return "other"
            }
        case .icelandic:
            return n % 10 == 1 && n % 100 != 11 ? "one" : "other"
        }
    }
}

// MARK: - Descriptors

struct ZagLanguageDescriptor: Codable, Equatable {
    enum Direction: String, Codable { case ltr, rtl }
    struct Contributor: Codable, Equatable {
        static let roles: Set<String> = ["translator", "reviewer", "maintainer"]
        let name: String
        let role: String?
    }
    let id: String
    let nativeName: String
    let englishName: String
    /// ISO 3166-1 region whose compiled vector flag represents the language; nil shows the globe.
    let region: String?
    let direction: Direction
    let plural: ZagPluralFamily
    /// Percentage of translatable source wording supplied by the official pack; nil for bundled languages.
    let completeness: Int?
    let contributors: [Contributor]

    init(id: String, nativeName: String, englishName: String, region: String?, direction: Direction,
         plural: ZagPluralFamily, completeness: Int? = nil, contributors: [Contributor] = []) {
        self.id = id; self.nativeName = nativeName; self.englishName = englishName; self.region = region
        self.direction = direction; self.plural = plural; self.completeness = completeness; self.contributors = contributors
    }
}

// MARK: - Strict JSON (objects, arrays, strings and integers only)

enum ZagStrictJSON: Equatable {
    case object([String: ZagStrictJSON]), array([ZagStrictJSON]), string(String), integer(Int)

    var object: [String: ZagStrictJSON]? { if case .object(let v) = self { return v }; return nil }
    var array: [ZagStrictJSON]? { if case .array(let v) = self { return v }; return nil }
    var string: String? { if case .string(let v) = self { return v }; return nil }
    var integer: Int? { if case .integer(let v) = self { return v }; return nil }

    struct Invalid: Error {}

    /// Rejects duplicate keys, booleans, null, fractions, exponents, control
    /// characters in strings, excessive depth or members, and trailing content.
    static func parse(_ data: Data, maximumDepth: Int = 6, maximumMembers: Int = 20_000) throws -> ZagStrictJSON {
        var parser = Parser(bytes: Array(data), maximumDepth: maximumDepth, maximumMembers: maximumMembers)
        let value = try parser.value(depth: 0)
        parser.whitespace()
        guard parser.index == parser.bytes.count else { throw Invalid() }
        return value
    }

    private struct Parser {
        let bytes: [UInt8]
        let maximumDepth: Int
        let maximumMembers: Int
        var index = 0
        var members = 0

        mutating func whitespace() { while index < bytes.count, [9, 10, 13, 32].contains(bytes[index]) { index += 1 } }
        mutating func consume(_ byte: UInt8) -> Bool {
            whitespace()
            guard index < bytes.count, bytes[index] == byte else { return false }
            index += 1; return true
        }
        mutating func count() throws { members += 1; guard members <= maximumMembers else { throw Invalid() } }

        mutating func value(depth: Int) throws -> ZagStrictJSON {
            guard depth <= maximumDepth else { throw Invalid() }
            whitespace()
            guard index < bytes.count else { throw Invalid() }
            switch bytes[index] {
            case 123:
                index += 1
                var result: [String: ZagStrictJSON] = [:]
                if consume(125) { return .object(result) }
                repeat {
                    let key = try string()
                    guard result[key] == nil, consume(58) else { throw Invalid() }
                    try count()
                    result[key] = try value(depth: depth + 1)
                } while consume(44)
                guard consume(125) else { throw Invalid() }
                return .object(result)
            case 91:
                index += 1
                var result: [ZagStrictJSON] = []
                if consume(93) { return .array(result) }
                repeat {
                    try count()
                    result.append(try value(depth: depth + 1))
                } while consume(44)
                guard consume(93) else { throw Invalid() }
                return .array(result)
            case 34: return .string(try string())
            case 45, 48...57: return .integer(try integer())
            default: throw Invalid()
            }
        }

        mutating func string() throws -> String {
            whitespace()
            guard index < bytes.count, bytes[index] == 34 else { throw Invalid() }
            let start = index
            index += 1
            while index < bytes.count {
                let byte = bytes[index]
                guard byte >= 0x20 else { throw Invalid() }
                index += 1
                if byte == 92 { guard index < bytes.count else { throw Invalid() }; index += 1 }
                else if byte == 34 {
                    guard let text = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<index])) else { throw Invalid() }
                    return text
                }
            }
            throw Invalid()
        }

        mutating func integer() throws -> Int {
            let start = index
            if bytes[index] == 45 { index += 1 }
            guard index < bytes.count, (48...57).contains(bytes[index]) else { throw Invalid() }
            if bytes[index] == 48 { index += 1 } else { while index < bytes.count, (48...57).contains(bytes[index]) { index += 1 } }
            if index < bytes.count, [46, 69, 101].contains(bytes[index]) { throw Invalid() }
            guard let text = String(bytes: bytes[start..<index], encoding: .ascii), let value = Int(text),
                  value.magnitude <= 9_007_199_254_740_991 else { throw Invalid() }
            return value
        }
    }
}

// MARK: - Signed catalogue

struct ZagLanguageCatalogue: Equatable {
    let revision: Int
    let schema: String
    let issuedAt: Date
    let expiresAt: Date
    /// Validated, installable languages, in catalogue order.
    let languages: [ZagLanguageDescriptor]
    /// Entries this app version cannot use (bundled identifier or unknown plural family).
    let skipped: [String]
    /// SHA-256 of the signed payload bytes; equal revisions must have equal digests.
    let digest: String

    enum Failure: Error, Equatable {
        case tooLarge, malformed, untrustedKey, signature, unsupported, invalid(String),
             schemaMismatch, notYetValid, expired, rollback, equivocation
    }

    static let domain = Data("ZagStore.language-catalogue.v1\n".utf8)
    static let kind = "zagstore-language-catalogue"
    static let envelopeLimit = 393_216
    static let payloadLimit = 262_144
    static let maximumLanguages = 256
    static let maximumContributors = 32
    static let maximumLifetime: TimeInterval = 31 * 86_400
    static let clockSkew: TimeInterval = 300

    static func date(_ text: String?) -> Date? {
        guard let text, text.count == 20, text.hasSuffix("Z") else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    /// Verifies the envelope and payload. `allowExpired` is used only when
    /// reloading the stored copy, so installed languages keep their metadata offline.
    static func verify(_ data: Data, schema: String, now: Date = Date(),
                       keys: [String: Data], builtIn: [ZagLanguageDescriptor],
                       allowExpired: Bool = false) throws -> Self {
        guard data.count <= envelopeLimit else { throw Failure.tooLarge }
        // Envelope: the same flat {keyID, payload, signature} format as translation manifests.
        guard let envelope = try? ZagStrictJSON.parse(data, maximumDepth: 1).object,
              Set(envelope.keys) == ["keyID", "payload", "signature"],
              let keyID = envelope["keyID"]?.string,
              let payload = envelope["payload"]?.string.flatMap({ Data(base64Encoded: $0) }),
              let signature = envelope["signature"]?.string.flatMap({ Data(base64Encoded: $0) }),
              signature.count == 64 else { throw Failure.malformed }
        guard payload.count <= payloadLimit else { throw Failure.tooLarge }
        guard let key = keys[keyID] else { throw Failure.untrustedKey }
        #if canImport(CryptoKit)
        guard let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
              publicKey.isValidSignature(signature, for: domain + payload) else { throw Failure.signature }
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        #else
        throw Failure.signature
        #endif
        guard let root = try? ZagStrictJSON.parse(payload).object else { throw Failure.malformed }
        guard Set(root.keys) == ["schemaVersion", "kind", "schema", "revision", "issuedAt", "expiresAt", "languages"],
              root["kind"]?.string == kind else { throw Failure.malformed }
        guard root["schemaVersion"]?.integer == 1 else { throw Failure.unsupported }
        guard let revision = root["revision"]?.integer, revision > 0,
              let payloadSchema = root["schema"]?.string, payloadSchema.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              let issued = date(root["issuedAt"]?.string), let expires = date(root["expiresAt"]?.string),
              expires > issued, expires.timeIntervalSince(issued) <= maximumLifetime,
              let entries = root["languages"]?.array, entries.count <= maximumLanguages else { throw Failure.malformed }
        guard payloadSchema == schema else { throw Failure.schemaMismatch }
        guard issued <= now.addingTimeInterval(clockSkew) else { throw Failure.notYetValid }
        guard allowExpired || expires > now else { throw Failure.expired }

        var languages: [ZagLanguageDescriptor] = []
        var skipped: [String] = []
        var seen: [String] = builtIn.map(\.id)
        for item in entries {
            guard let entry = item.object else { throw Failure.malformed }
            let parsed = try parseEntry(entry)
            if builtIn.contains(where: { $0.id.lowercased() == parsed.id.lowercased() }) {
                // Bundled metadata always wins and is never redefined remotely.
                skipped.append(parsed.id); continue
            }
            let key = ZagLanguageTag.comparisonKey(parsed.id)
            if let clash = seen.first(where: { $0.lowercased() == parsed.id.lowercased() || ZagLanguageTag.comparisonKey($0) == key }) {
                // Two entries naming the same language would be ambiguous.
                if builtIn.contains(where: { $0.id == clash }) { skipped.append(parsed.id); continue }
                throw Failure.invalid("duplicate language " + parsed.id)
            }
            seen.append(parsed.id)
            guard let descriptor = parsed.descriptor else { skipped.append(parsed.id); continue }
            languages.append(descriptor)
        }
        return Self(revision: revision, schema: payloadSchema, issuedAt: issued, expiresAt: expires,
                    languages: languages, skipped: skipped, digest: digest)
    }

    private struct ParsedEntry { let id: String; let descriptor: ZagLanguageDescriptor? }

    private static func parseEntry(_ entry: [String: ZagStrictJSON]) throws -> ParsedEntry {
        let allowed: Set<String> = ["id", "nativeName", "englishName", "region", "direction", "plural", "completeness", "contributors"]
        guard Set(entry.keys).isSubset(of: allowed),
              let id = entry["id"]?.string, let native = entry["nativeName"]?.string,
              let english = entry["englishName"]?.string,
              let directionText = entry["direction"]?.string, let direction = ZagLanguageDescriptor.Direction(rawValue: directionText),
              let pluralText = entry["plural"]?.string,
              let completeness = entry["completeness"]?.integer else { throw Failure.malformed }
        var region: String?
        if let value = entry["region"] { guard let text = value.string else { throw Failure.malformed }; region = text }
        var contributors: [ZagLanguageDescriptor.Contributor] = []
        if let value = entry["contributors"] {
            guard let list = value.array, list.count <= maximumContributors else { throw Failure.invalid("contributors " + id) }
            for item in list {
                guard let object = item.object, Set(object.keys).isSubset(of: ["name", "role"]),
                      let name = object["name"]?.string else { throw Failure.invalid("contributor " + id) }
                var role: String?
                if let value = object["role"] { guard let text = value.string else { throw Failure.invalid("contributor " + id) }; role = text }
                contributors.append(.init(name: name, role: role))
            }
        }
        let family = ZagPluralFamily(rawValue: pluralText)
        let descriptor = ZagLanguageDescriptor(id: id, nativeName: native, englishName: english, region: region,
                                               direction: direction, plural: family ?? .one,
                                               completeness: completeness, contributors: contributors)
        try validate(descriptor, pluralText: pluralText)
        // A plural family this version does not know: the language waits for an app update.
        return ParsedEntry(id: id, descriptor: family == nil ? nil : descriptor)
    }

    /// Metadata rules shared with stored registrations and the Python publisher.
    static func validate(_ d: ZagLanguageDescriptor, pluralText: String? = nil) throws {
        guard let parts = ZagLanguageTag.parse(d.id), ZagLanguageTag.canonical(d.id) == d.id,
              !ZagLanguageTag.deprecated.contains(parts.language) else { throw Failure.invalid("identifier " + d.id) }
        let name = d.nativeName
        guard name.count <= 64, name == name.trimmingCharacters(in: .whitespaces),
              ZagLanguageText.isSafe(name, language: d.id, maximumScalars: 64),
              !name.contains("{"), !name.contains("%"), !ZagLanguageText.hasTechnicalReference(name) else {
            throw Failure.invalid("native name " + d.id)
        }
        guard d.englishName.range(of: #"^\p{Latin}[\p{Latin} ()'.,-]{0,63}$"#, options: .regularExpression) != nil else {
            throw Failure.invalid("English name " + d.id)
        }
        if let region = d.region {
            let reserved = region == "AA" || region == "ZZ" || region.hasPrefix("X") || ("QM"..."QZ").contains(region)
            guard region.range(of: "^[A-Z]{2}$", options: .regularExpression) != nil, !reserved,
                  parts.region == nil || parts.region == region else { throw Failure.invalid("region " + d.id) }
        }
        if let expected = ZagLanguageTag.expectedDirection(d.id), expected != d.direction { throw Failure.invalid("direction " + d.id) }
        if let pluralText {
            guard pluralText.range(of: "^[a-z][a-z-]{0,31}$", options: .regularExpression) != nil else { throw Failure.invalid("plural " + d.id) }
        }
        guard let completeness = d.completeness, (0...100).contains(completeness) else { throw Failure.invalid("completeness " + d.id) }
        guard d.contributors.count <= maximumContributors else { throw Failure.invalid("contributors " + d.id) }
        for person in d.contributors {
            guard person.name.count <= 64, person.name == person.name.trimmingCharacters(in: .whitespaces),
                  ZagLanguageText.isSafe(person.name, language: nil, maximumScalars: 64),
                  !ZagLanguageText.hasTechnicalReference(person.name),
                  person.role.map(ZagLanguageDescriptor.Contributor.roles.contains) ?? true else {
                throw Failure.invalid("contributor " + d.id)
            }
        }
    }
}

// MARK: - Registry

/// Thread-safe. Built-in descriptors are compiled; remote state is persisted under
/// Application Support/ZagStore/Translations/Languages and loaded on first use,
/// so a downloaded language and its selection survive restarts and work offline.
final class ZagLanguageRegistry: @unchecked Sendable {
    /// Replaceable for tests; the app uses the default instance.
    static var shared = ZagLanguageRegistry()

    /// The 16 bundled languages, in picker order. Names, flags and plural rules are unchanged.
    static let builtIn: [ZagLanguageDescriptor] = [
        .init(id: "en-GB", nativeName: "English (UK)", englishName: "English (United Kingdom)", region: "GB", direction: .ltr, plural: .one),
        .init(id: "en-US", nativeName: "English (US)", englishName: "English (United States)", region: "US", direction: .ltr, plural: .one),
        .init(id: "bg", nativeName: "Български", englishName: "Bulgarian", region: "BG", direction: .ltr, plural: .one),
        .init(id: "ar", nativeName: "العربية", englishName: "Arabic", region: "SA", direction: .rtl, plural: .arabic),
        .init(id: "cs", nativeName: "Čeština", englishName: "Czech", region: "CZ", direction: .ltr, plural: .czech),
        .init(id: "de", nativeName: "Deutsch", englishName: "German", region: "DE", direction: .ltr, plural: .one),
        .init(id: "es", nativeName: "Español", englishName: "Spanish", region: "ES", direction: .ltr, plural: .romanceMillions),
        .init(id: "fr", nativeName: "Français", englishName: "French", region: "FR", direction: .ltr, plural: .french),
        .init(id: "id", nativeName: "Bahasa Indonesia", englishName: "Indonesian", region: "ID", direction: .ltr, plural: .none),
        .init(id: "it", nativeName: "Italiano", englishName: "Italian", region: "IT", direction: .ltr, plural: .romanceMillions),
        .init(id: "ko", nativeName: "한국어", englishName: "Korean", region: "KR", direction: .ltr, plural: .none),
        .init(id: "pl", nativeName: "Polski", englishName: "Polish", region: "PL", direction: .ltr, plural: .polish),
        .init(id: "ru", nativeName: "Русский", englishName: "Russian", region: "RU", direction: .ltr, plural: .eastSlavic),
        .init(id: "tr", nativeName: "Türkçe", englishName: "Turkish", region: "TR", direction: .ltr, plural: .one),
        .init(id: "vi", nativeName: "Tiếng Việt", englishName: "Vietnamese", region: "VN", direction: .ltr, plural: .none),
        .init(id: "zh-Hans", nativeName: "中文（简体）", englishName: "Chinese (Simplified)", region: "CN", direction: .ltr, plural: .none),
    ]
    static let builtInIDs = Set(builtIn.map(\.id))
    static func isBuiltIn(_ id: String) -> Bool { builtInIDs.contains(id) }

    private let lock = NSLock()
    private let directory: URL?
    private let keys: [String: Data]
    private let schemaProvider: () -> String?
    private var loaded = false
    private var catalogue: ZagLanguageCatalogue?
    private var highestRevision = 0
    private var highestDigest: String?
    private var registered: [String: ZagLanguageDescriptor] = [:]

    init(directory: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZagStore/Translations/Languages", isDirectory: true),
         keys: [String: Data] = ZagUpdateTrustStore.productionKeys,
         schema: @escaping () -> String? = { ZagAppLanguage.translationSchema }) {
        self.directory = directory
        self.keys = keys
        self.schemaProvider = schema
    }

    private struct State: Codable { let revision: Int; let digest: String }
    private func url(_ name: String) -> URL? { directory?.appendingPathComponent(name) }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let url = url("state.json"), let data = try? Data(contentsOf: url),
           let state = try? JSONDecoder().decode(State.self, from: data), state.revision > 0 {
            highestRevision = state.revision; highestDigest = state.digest
        }
        if let url = url("registered.json"), let data = try? ZagPersonalTranslations.read(url),
           let list = try? JSONDecoder().decode([ZagLanguageDescriptor].self, from: data) {
            for descriptor in list where !Self.isBuiltIn(descriptor.id) && (try? ZagLanguageCatalogue.validate(descriptor)) != nil {
                registered[descriptor.id] = descriptor
            }
        }
        if let schema = schemaProvider(), let url = url("catalogue.json"), let data = try? Data(contentsOf: url),
           let stored = try? ZagLanguageCatalogue.verify(data, schema: schema, keys: keys, builtIn: Self.builtIn, allowExpired: true),
           stored.revision == highestRevision, stored.digest == highestDigest {
            catalogue = stored
        }
    }

    // MARK: Queries

    func descriptor(_ id: String, now: Date = Date()) -> ZagLanguageDescriptor? {
        if let builtIn = Self.builtIn.first(where: { $0.id == id }) { return builtIn }
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return registered[id] ?? catalogue?.languages.first { $0.id == id }
    }

    /// Bundled, installed or currently offered: translation files may be read or written for it.
    func isKnown(_ id: String) -> Bool { descriptor(id) != nil }

    func isInstalled(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return registered[id] != nil
    }

    /// Downloaded additional languages, selectable offline, ordered by English name.
    var installed: [ZagLanguageDescriptor] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return registered.values.sorted { $0.englishName.localizedStandardCompare($1.englishName) == .orderedAscending }
    }

    /// Additional languages available to download from an unexpired catalogue.
    func offered(now: Date = Date()) -> [ZagLanguageDescriptor] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        guard let catalogue, catalogue.expiresAt > now else { return [] }
        return catalogue.languages.filter { registered[$0.id] == nil }
    }

    /// Whether the current catalogue still lists an installed language.
    func isStillOffered(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return catalogue?.languages.contains { $0.id == id } ?? false
    }

    /// Installed languages and those the current catalogue offers.
    var knownIDs: Set<String> {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return Set(registered.keys).union(catalogue?.languages.map(\.id) ?? [])
    }

    var catalogueRevision: Int {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return highestRevision
    }

    // MARK: Changes

    /// Accepts a newer signed catalogue. Returns false when it is the current one.
    /// A lower revision, or the same revision with different content, is refused.
    @discardableResult
    func accept(_ data: Data, now: Date = Date()) throws -> Bool {
        guard let schema = schemaProvider() else { throw ZagLanguageCatalogue.Failure.schemaMismatch }
        let verified = try ZagLanguageCatalogue.verify(data, schema: schema, now: now, keys: keys, builtIn: Self.builtIn)
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        if verified.revision < highestRevision { throw ZagLanguageCatalogue.Failure.rollback }
        if verified.revision == highestRevision {
            guard verified.digest == highestDigest else { throw ZagLanguageCatalogue.Failure.equivocation }
            if catalogue == nil { catalogue = verified }
            return false
        }
        guard let directory, let catalogueURL = url("catalogue.json"), let stateURL = url("state.json") else {
            throw ZagLanguageCatalogue.Failure.malformed
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: catalogueURL, options: .atomic)
        try JSONEncoder().encode(State(revision: verified.revision, digest: verified.digest)).write(to: stateURL, options: .atomic)
        highestRevision = verified.revision
        highestDigest = verified.digest
        catalogue = verified
        // Installed languages take refreshed metadata (completeness, credits).
        // A language withdrawn from the catalogue stays installed and usable offline.
        var refreshed = registered
        for language in verified.languages where refreshed[language.id] != nil { refreshed[language.id] = language }
        if refreshed != registered { try persist(refreshed) }
        return true
    }

    /// Records a language whose signed pack was verified and installed.
    func markInstalled(_ id: String) throws {
        guard !Self.isBuiltIn(id) else { return }
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        guard let descriptor = catalogue?.languages.first(where: { $0.id == id }) ?? registered[id] else {
            throw ZagLanguageCatalogue.Failure.invalid("not offered " + id)
        }
        var next = registered
        next[id] = descriptor
        if next != registered { try persist(next) }
    }

    private func persist(_ next: [String: ZagLanguageDescriptor]) throws {
        guard let directory, let url = url("registered.json") else { throw ZagLanguageCatalogue.Failure.malformed }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let list = next.values.sorted { $0.id < $1.id }
        try JSONEncoder().encode(list).write(to: url, options: .atomic)
        registered = next
    }
}

// MARK: - Download pipeline

/// Platform-neutral and network-injectable: the app passes its no-redirect
/// HTTPS session; tests pass fixtures. Paths match ZagOfficialTranslations.
struct ZagLanguageFeed {
    static let endpoint = URL(string: "https://zagstore.app/translations/v1/")!
    static let catalogueLimit = ZagLanguageCatalogue.envelopeLimit
    static let manifestLimit = 65_536

    enum Failure: Error, Equatable { case unknownLanguage, integrity }

    /// Returns the body of an HTTP 200 response no larger than the limit; throws otherwise.
    typealias Fetch = (_ url: URL, _ limit: Int) async throws -> Data

    let base: URL
    let fetch: Fetch

    init(base: URL = Self.endpoint, fetch: @escaping Fetch) { self.base = base; self.fetch = fetch }

    func catalogueURL(schema: String) -> URL {
        base.appendingPathComponent(schema, isDirectory: true).appendingPathComponent("catalogue.json")
    }
    func languageURL(_ language: String, schema: String) -> URL {
        base.appendingPathComponent(schema, isDirectory: true).appendingPathComponent(language, isDirectory: true)
    }

    @discardableResult
    func refreshCatalogue(registry: ZagLanguageRegistry, schema: String, now: Date = Date()) async throws -> Bool {
        let data = try await fetch(catalogueURL(schema: schema), Self.catalogueLimit)
        return try registry.accept(data, now: now)
    }

    /// Downloads, verifies and installs the official pack for a language the
    /// registry knows, then registers it. Nothing changes unless every check passes.
    @discardableResult
    func install(_ language: String, registry: ZagLanguageRegistry, translations: ZagPersonalTranslations,
                 schema: String, keys: [String: Data] = ZagUpdateTrustStore.productionKeys,
                 now: Date = Date()) async throws -> Bool {
        guard registry.isKnown(language) else { throw Failure.unknownLanguage }
        let directory = languageURL(language, schema: schema)
        let envelope = try await fetch(directory.appendingPathComponent("manifest.json"), Self.manifestLimit)
        #if canImport(CryptoKit)
        let manifest = try ZagTranslationManifest.verify(envelope, language: language, schema: schema, now: now, keys: keys)
        if let old = translations.officialInfo(language: language), old.schema == schema {
            guard manifest.revision >= old.revision,
                  manifest.revision != old.revision || manifest.sha256 == old.digest else { throw Failure.integrity }
        }
        let pack = try await fetch(directory.appendingPathComponent(manifest.sha256 + ".json"), manifest.byteCount)
        guard pack.count == manifest.byteCount,
              SHA256.hash(data: pack).map({ String(format: "%02x", $0) }).joined() == manifest.sha256 else { throw Failure.integrity }
        let changed = try translations.installOfficial(pack, language: language, revision: manifest.revision,
                                                       schema: schema, digest: manifest.sha256, updatedAt: manifest.updatedAt)
        try registry.markInstalled(language)
        return changed
        #else
        throw Failure.integrity
        #endif
    }
}
