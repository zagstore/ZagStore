import Foundation

@main struct ZagUpdateProfileRecoveryTests {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let leaf = Data([1, 2, 3])
        let target = "example.app"
        let original: [String: Any] = ["application-identifier": "PREFIX.other.app", "com.apple.developer.team-identifier": "TEAM"]
        let valid: [String: Any] = ["application-identifier": "PREFIX.example.*", "com.apple.developer.team-identifier": "TEAM"]
        func check(_ name: String, _ value: Bool) { precondition(value, name); print("PASS: " + name) }
        func candidate(_ profile: [String: Any] = valid, team: String = "TEAM", signer: Data = leaf,
                       certs: [Data]? = nil, devices: [String] = ["device"], all: Bool = false,
                       expiry: Date? = nil) -> Bool {
            ZagUpdateProfileRecoveryPolicy.canReplace(target: target, originalProfile: original, originalTeam: "TEAM",
                originalLeaf: leaf, candidateProfile: profile, candidateTeam: team, candidateLeaf: signer,
                candidateCertificates: certs ?? [signer], candidateDevices: devices, allDevices: all, device: "DEVICE",
                expires: expiry ?? now.addingTimeInterval(10), now: now)
        }
        check("Recorded incompatible main profile refused", !ZagUpdateProfileRecoveryPolicy.authorises(target, profile: original, team: "TEAM"))
        check("Same signing certificate, prefix, team and valid wildcard accepted", candidate())
        check("Exact main app identifier accepted", candidate(["application-identifier": "PREFIX.example.app"]))
        check("Other signing certificate refused", !candidate(signer: Data([9])))
        check("Certificate absent from profile refused", !candidate(certs: [Data([9])]))
        check("Different team refused", !candidate(team: "OTHER"))
        check("Different prefix refused", !candidate(["application-identifier": "OTHER.example.*"]))
        check("Missing device refused", !candidate(devices: []))
        check("All-devices profile accepted", candidate(devices: [], all: true))
        check("Expired profile refused", !candidate(expiry: now))
        check("Wrong bundle ID refused", !candidate(original))
        check("Wrong team entitlement refused", !candidate(["application-identifier": "PREFIX.example.*", "com.apple.developer.team-identifier": "OTHER"]))
        check("Explicit main profile still cannot authorise extension", !ZagUpdateProfileRecoveryPolicy.authorises("example.app.extension", profile: ["application-identifier": "PREFIX.example.app"], team: "TEAM"))
        do { _ = try ZagCertificateEntitlementPolicy.resolve(requested: [:], profile: [:], team: "TEAM", bundleIdentifier: target); fatalError("Missing profile ID accepted") }
        catch ZagCertificateEntitlementPolicy.Failure.missingApplicationIdentifier { print("PASS: Missing profile ID diagnosed") }
        do { _ = try ZagCertificateEntitlementPolicy.resolve(requested: [:], profile: original, team: "TEAM", bundleIdentifier: target); fatalError("Wrong bundle accepted") }
        catch ZagCertificateEntitlementPolicy.Failure.incompatibleProfile { print("PASS: Bundle mismatch diagnosed") }
    }
}
