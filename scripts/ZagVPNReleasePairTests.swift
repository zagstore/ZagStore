import Foundation

@main
struct ZagVPNReleasePairTests {
    static func main() throws {
        let primary: [String: Any] = [
            "schema": 2,
            "appId": "app.zagstore.ios",
            "channel": "beta",
            "sequence": 19,
            "version": "1.1.0",
            "build": "11",
            "minimumIOSVersion": "16.4",
            "ipaURL": "https://github.com/zagorskey/zag-store-releases/releases/download/v1.1.0-beta.1/ZagStore-1.1.0-beta.1.ipa",
            "sha256": String(repeating: "a", count: 64),
            "releaseNotes": "Zag Store 1.1.0 Beta 1",
            "publishedAt": "2026-12-12T00:00:00Z",
            "expiresAt": "2026-12-18T00:00:00Z"
        ]

        func decode(_ value: [String: Any]) throws -> ZagUpdateMetadataV2.Payload {
            try JSONDecoder().decode(
                ZagUpdateMetadataV2.Payload.self,
                from: JSONSerialization.data(withJSONObject: value)
            )
        }

        let base = try decode(primary)
        var vpn = primary
        vpn["ipaURL"] = String(base.ipaURL.dropLast(4)) + "-vpn.ipa"
        vpn["sha256"] = String(repeating: "b", count: 64)

        try ZagUpdateMetadataV2.validateVPNCompanion(
            decode(vpn), primary: base
        )
        print("PASS: Matching VPN edition accepted")

        let invalid: [(String, Any)] = [
            ("schema", 3),
            ("appId", "different.app"),
            ("channel", "stable"),
            ("sequence", 18),
            ("sequence", 20),
            ("version", "1.0.1"),
            ("build", "12"),
            ("minimumIOSVersion", "17.0"),
            ("releaseNotes", "Different release"),
            ("publishedAt", "2026-12-13T00:00:00Z"),
            ("expiresAt", "2026-12-19T00:00:00Z"),
            ("ipaURL", base.ipaURL),
            ("ipaURL", "https://example.com/update-vpn.ipa"),
            ("sha256", base.sha256)
        ]

        for (field, value) in invalid {
            var modified = vpn
            modified[field] = value

            var rejected = false
            do {
                try ZagUpdateMetadataV2.validateVPNCompanion(
                    decode(modified), primary: base
                )
            } catch {
                rejected = true
            }

            precondition(rejected, "Accepted mismatched \(field)")
            print("PASS: Mismatched \(field) rejected")
        }

        print("SUCCESS: 15 VPN release-pair tests")
    }
}
