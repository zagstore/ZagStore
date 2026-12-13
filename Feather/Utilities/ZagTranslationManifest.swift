import Foundation
#if canImport(CryptoKit)
import CryptoKit

/// Translation-only metadata. A domain-separated Ed25519 signature authenticates
/// exact payload bytes, not a re-encoded JSON object. No update/install actions.
struct ZagTranslationManifest: Decodable {
    let schemaVersion: Int
    let language: String
    let schema: String
    let revision: Int
    let sha256: String
    let byteCount: Int
    let updatedAt: Date
    let expiresAt: Date

    private struct Envelope: Decodable {
        let keyID: String
        let payload: Data
        let signature: Data
    }
    static let domain = Data("ZagStore.translation-manifest.v1\n".utf8)
    static func verify(_ data: Data, language: String, schema: String, now: Date = Date(),
                       keys: [String: Data] = ZagUpdateTrustStore.productionKeys) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Both documents must have unique keys. Unlike the pack schema, this
        // format contains integer fields; use a strict dedicated parser below.
        try ZagTranslationManifestJSON.validate(data)
        let envelope = try decoder.decode(Envelope.self, from: data)
        guard let key = keys[envelope.keyID], envelope.signature.count == 64,
              envelope.payload.count <= 16384,
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
              publicKey.isValidSignature(envelope.signature, for: domain + envelope.payload) else {
            throw URLError(.cannotDecodeContentData)
        }
        try ZagTranslationManifestJSON.validate(envelope.payload)
        let value = try decoder.decode(Self.self, from: envelope.payload)
        guard value.schemaVersion == 1, value.language == language, value.schema == schema,
              value.revision > 0, value.byteCount > 0, value.byteCount <= ZagPersonalTranslations.maxBytes,
              value.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              value.updatedAt <= now.addingTimeInterval(300), value.expiresAt > now,
              value.expiresAt > value.updatedAt, value.expiresAt.timeIntervalSince(value.updatedAt) <= 31 * 86400 else {
            throw URLError(.cannotDecodeContentData)
        }
        return value
    }
}

#endif

// Manifest/envelope are intentionally flat objects with string or integer
// values. Reject duplicates, nested objects, floats, and trailing content.
enum ZagTranslationManifestJSON {
    static func validate(_ data: Data) throws {
        guard data.count <= 65536, let text = String(data: data, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
        let token = try NSRegularExpression(pattern: #"\s*("(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"|-?(?:0|[1-9][0-9]*)|[{}:,])"#)
        let ns = text as NSString
        var offset = 0
        func next() throws -> String {
            guard let match = token.firstMatch(in: text, options: [.anchored], range: NSRange(location: offset, length: ns.length - offset)) else { throw URLError(.cannotDecodeContentData) }
            offset = NSMaxRange(match.range)
            return ns.substring(with: match.range(at: 1))
        }
        guard try next() == "{" else { throw URLError(.cannotDecodeContentData) }
        var keys = Set<String>()
        while true {
            let raw = try next()
            guard raw.hasPrefix("\""), let key = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)),
                  keys.insert(key).inserted, try next() == ":" else { throw URLError(.cannotDecodeContentData) }
            let value = try next()
            guard value.hasPrefix("\"") || Int(value) != nil else { throw URLError(.cannotDecodeContentData) }
            let end = try next()
            if end == "}" { break }
            guard end == "," else { throw URLError(.cannotDecodeContentData) }
        }
        guard ns.substring(from: offset).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw URLError(.cannotDecodeContentData) }
    }
}

