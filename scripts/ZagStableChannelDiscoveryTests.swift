import Foundation
import CryptoKit

// Compiled with the production ZagUpdateMetadataV2.swift and
// ZagPostUpdateMessage.swift of a source tree (the current one, or the
// published Beta 8/9 source) by test-zag-stable-channel-migration.sh.
// A disposable key stands in for the production key; nothing is fetched.

@main
enum ZagStableChannelDiscoveryTests {
    static var failures = 0

    static func check(_ condition: Bool, _ label: String) {
        print("\(condition ? "PASS" : "FAIL")  \(label)")
        if !condition { failures += 1 }
    }

    static func envelope(_ payload: [String: Any], key: Curve25519.Signing.PrivateKey) throws -> Data {
        let raw = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        let signature = try key.signature(for: Data("ZAG-STORE-UPDATE-V2\n".utf8) + raw)
        let object: [String: Any] = ["schema": 2, "keyId": "zag-test-disposable",
                                     "payload": raw.base64EncodedString(), "signature": signature.base64EncodedString()]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func payload(channel: String, version: String, build: String, url: String, sequence: Int) -> [String: Any] {
        ["schema": 2, "appId": "app.zagstore.ios", "channel": channel, "sequence": sequence,
         "version": version, "build": build, "minimumIOSVersion": "16.4", "ipaURL": url,
         "sha256": String(repeating: "b", count: 64), "releaseNotes": "## Zag Store 1.0.1\n",
         "publishedAt": "2026-12-10T10:00:00Z", "expiresAt": "2026-12-16T10:00:00Z"]
    }

    static func main() {
        let key = Curve25519.Signing.PrivateKey()
        let trusted = ["zag-test-disposable": key.publicKey.rawRepresentation]
        let now = ISO8601DateFormatter().date(from: "2026-12-11T00:00:00Z")!
        let stableAsset = "https://github.com/zagorskey/zag-store-releases/releases/download/v1.0.1/ZagStore-1.0.1.ipa"

        func accepts(_ p: [String: Any], channel: String) -> ZagUpdateMetadataV2.Payload? {
            guard let data = try? envelope(p, key: key),
                  let bytes = try? ZagUpdateMetadataV2.verifiedPayload(data, trustedKeys: trusted) else { return nil }
            return try? ZagUpdateMetadataV2.validatePayload(bytes, channel: channel, now: now)
        }

        let viaBeta = accepts(payload(channel: "beta", version: "1.0.1", build: "10", url: stableAsset, sequence: 18), channel: "beta")
        check(viaBeta?.version == "1.0.1" && viaBeta?.build == "10", "signed beta manifest naming the stable 1.0.1 (10) asset is valid")
        check(accepts(payload(channel: "stable", version: "1.0.1", build: "10", url: stableAsset, sequence: 1), channel: "stable") != nil,
              "signed stable manifest for 1.0.1 (10) is valid")
        check(accepts(payload(channel: "stable", version: "1.0.1", build: "10", url: stableAsset, sequence: 1), channel: "beta") == nil,
              "a stable-channel payload is never accepted from the beta endpoint")
        var tampered = payload(channel: "beta", version: "1.0.1", build: "10", url: stableAsset, sequence: 18)
        if let data = try? envelope(tampered, key: Curve25519.Signing.PrivateKey()) {
            check((try? ZagUpdateMetadataV2.verifiedPayload(data, trustedKeys: trusted)) == nil, "a manifest signed by another key is rejected")
        }
        tampered["ipaURL"] = "https://example.com/ZagStore-1.0.1.ipa"
        check(accepts(tampered, channel: "beta") == nil, "an asset outside the release repository is rejected")

        for (version, build) in [("1.0.0", "5"), ("1.0.0", "8"), ("1.0.0", "90010")] {
            check(ZagPostUpdateMessage.isReleaseAdvance(version: "1.0.1", build: "10", fromVersion: version, fromBuild: build),
                  "installed \(version) (\(build)) advances to 1.0.1 (10)")
        }
        print(failures == 0 ? "All stable channel discovery tests passed" : "\(failures) stable channel test(s) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
