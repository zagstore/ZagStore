#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/Tests.swift" <<'SWIFT'
import Foundation

@main
struct Tests {
    static func main() throws {

        let team = "ABCDE12345"
        let bundle = "com.example.app"
        let tunnel = "com.apple.developer.networking.networkextension"
        let groups = "com.apple.security.application-groups"
        let keychain = "keychain-access-groups"

        let profile: [String: Any] = [
            "application-identifier": team + ".*",
            "com.apple.developer.team-identifier": team,
            "get-task-allow": false,
            keychain: [team + ".*"],
            groups: ["group.com.example.shared"],
            tunnel: ["packet-tunnel-provider"],
            "aps-environment": "production",
            "com.apple.developer.healthkit": true
        ]

        let requested: [String: Any] = [
            "application-identifier": "OLDTEAM123.com.old.app",
            keychain: [
                "OLDTEAM123.com.old.app",
                "OLDTEAM123.shared",
                "FOREIGN123.private"
            ],
            groups: [
                "group.com.example.shared",
                "group.com.example.denied",
                "group.com.example.shared"
            ],
            tunnel: ["packet-tunnel-provider"],
            "aps-environment": "development",
            "unsupported-capability": true
        ]

        let result = try ZagCertificateEntitlementPolicy.resolve(
            requested: requested,
            profile: profile,
            team: team,
            bundleIdentifier: bundle
        )

        precondition(
            result.entitlements["application-identifier"] as? String
                == team + "." + bundle
        )
        print("PASS: Exact application identifier")

        precondition(result.entitlements[keychain] as? [String] == [
            team + "." + bundle,
            team + ".shared"
        ])
        print("PASS: Keychain retargeting and foreign group rejection")

        precondition(
            result.entitlements[groups] as? [String]
                == ["group.com.example.shared"]
        )
        print("PASS: Partial App Group authorisation and deduplication")

        precondition(
            result.entitlements[tunnel] as? [String]
                == ["packet-tunnel-provider"]
        )
        print("PASS: Authorised Packet Tunnel capability retained")

        precondition(
            result.entitlements["aps-environment"] as? String
                == "production"
        )
        print("PASS: Push environment follows provisioning profile")

        precondition(
            result.entitlements["com.apple.developer.healthkit"] == nil
        )
        print("PASS: Unrequested capability is not granted")

        precondition(
            result.rejected.contains("unsupported-capability")
        )
        print("PASS: Unsupported capabilities reported")

        let extensionResult = try ZagCertificateEntitlementPolicy.resolve(
            requested: [:],
            profile: profile,
            team: team,
            bundleIdentifier: bundle + ".Tunnel"
        )

        precondition(
            extensionResult.entitlements["application-identifier"]
                as? String == team + "." + bundle + ".Tunnel"
        )
        precondition(extensionResult.entitlements[tunnel] == nil)
        print("PASS: Independent extension entitlement resolution")

        var exact = profile
        exact["application-identifier"] = team + "." + bundle

        do {
            _ = try ZagCertificateEntitlementPolicy.resolve(
                requested: [:],
                profile: exact,
                team: team,
                bundleIdentifier: bundle + ".Tunnel"
            )
            fatalError("Incorrect component profile accepted")
        } catch ZagCertificateEntitlementPolicy.Failure.incompatibleProfile {
            print("PASS: Mismatched extension profile rejected")
        }

        var legacy = profile
        legacy["application-identifier"] = "LEGACY1234.*"
        legacy[keychain] = ["LEGACY1234.*"]

        let legacyResult = try ZagCertificateEntitlementPolicy.resolve(
            requested: [:],
            profile: legacy,
            team: team,
            bundleIdentifier: bundle
        )

        precondition(
            legacyResult.entitlements["application-identifier"]
                as? String == "LEGACY1234." + bundle
        )
        precondition(
            legacyResult.entitlements["com.apple.developer.team-identifier"]
                as? String == team
        )
        print("PASS: Legacy App ID prefix remains distinct from team")

        print("SUCCESS: Certificate entitlement policy tests passed")
    }
}
SWIFT

xcrun swiftc -parse-as-library \
    "$ROOT/Feather/Utilities/ZagEntitlementCompatibility.swift" \
    "$ROOT/scripts/ZagLocalizationStub.swift" \
    "$WORK/Tests.swift" \
    -o "$WORK/tests"

"$WORK/tests"
