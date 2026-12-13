import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
@main struct TranslationManifestTests {
    static func main() throws {
        func check(_ condition: Bool, _ name: String) { precondition(condition, name); print("PASS: \(name)") }
        try ZagTranslationManifestJSON.validate(Data(#"{"language":"bg","revision":1}"#.utf8))
        for bad in [#"{"a":1,"a":2}"#, #"{"a":{"b":1}}"#, #"{"a":1.5}"#, #"{"a":1} junk"#, #"{"a":1,"\u0061":2}"#] {
            do { try ZagTranslationManifestJSON.validate(Data(bad.utf8)); fatalError("Accepted malformed manifest") } catch { }
        }
        print("PASS: Strict manifest JSON accepts flat metadata, rejects duplicates and malformed values")
        #if canImport(CryptoKit)
        let key = Curve25519.Signing.PrivateKey()
        let keys = ["test": key.publicKey.rawRepresentation]
        let schema = String(repeating: "a", count: 64)
        let hash = String(repeating: "b", count: 64)
        let body = Data("""
        {"schemaVersion":1,"language":"bg","schema":"\(schema)","revision":1,"sha256":"\(hash)","byteCount":12,"updatedAt":"2026-12-01T00:00:00Z","expiresAt":"2026-12-31T00:00:00Z"}
        """.utf8)
        let now = ISO8601DateFormatter().date(from: "2026-12-13T00:00:00Z")!
        func sign(_ payload: Data, domain: Data = ZagTranslationManifest.domain) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["keyID":"test", "payload":payload.base64EncodedString(), "signature":key.signature(for: domain + payload).base64EncodedString()])
        }
        let valid = try sign(body)
        let verified = try ZagTranslationManifest.verify(valid, language: "bg", schema: schema, now: now, keys: keys)
        check(verified.revision == 1, "Signed translation manifest verified")
        for invalid in [try sign(body, domain: Data("another-domain".utf8)), try sign(Data(String(decoding: body, as: UTF8.self).replacingOccurrences(of: "\"bg\"", with: "\"ko\"").utf8)), try sign(Data(String(decoding: body, as: UTF8.self).replacingOccurrences(of: "2026-12-31", with: "2026-12-02").utf8))] {
            do { _ = try ZagTranslationManifest.verify(invalid, language: "bg", schema: schema, now: now, keys: keys); fatalError("Invalid manifest accepted") } catch { }
        }
        print("PASS: Wrong domain, wrong language and expired signed metadata refused")
        #endif
    }
}
