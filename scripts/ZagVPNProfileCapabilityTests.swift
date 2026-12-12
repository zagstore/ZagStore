import Foundation

@main
struct ZagVPNProfileCapabilityTests {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)

        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )

        defer {
            try? FileManager.default.removeItem(at: folder)
        }

        let profile = folder
            .appendingPathComponent("embedded.mobileprovision")

        typealias Compatibility = ZagTunnelExtensionCompatibility

        precondition(
            Compatibility.profileCapability(at: profile) == .absent
        )

        print("PASS: Intentionally profile-free installation")

        try Data("Malformed profile".utf8).write(to: profile)

        precondition(
            Compatibility.profileCapability(at: profile) == .unreadable
        )

        print("PASS: Malformed profile fails closed")

        func writeProfile(_ entitlements: [String: Any]) throws {
            let plist = try PropertyListSerialization.data(
                fromPropertyList: ["Entitlements": entitlements],
                format: .xml,
                options: 0
            )

            // Simulate the XML plist inside a CMS envelope.
            var envelope = Data([0x30, 0x82, 0x00])
            envelope.append(plist)
            envelope.append(contentsOf: [0x00, 0xff])

            try envelope.write(to: profile)
        }

        try writeProfile([:])

        precondition(
            Compatibility.profileCapability(at: profile) == .denied
        )

        print("PASS: Missing Packet Tunnel entitlement rejected")

        try writeProfile([
            Compatibility.entitlementKey: ["app-proxy-provider"]
        ])

        precondition(
            Compatibility.profileCapability(at: profile) == .denied
        )

        print("PASS: Unrelated network entitlement rejected")

        try writeProfile([
            Compatibility.entitlementKey: "packet-tunnel-provider"
        ])

        precondition(
            Compatibility.profileCapability(at: profile) == .denied
        )

        print("PASS: Incorrect entitlement type rejected")

        try writeProfile([
            Compatibility.entitlementKey: ["packet-tunnel-provider"]
        ])

        precondition(
            Compatibility.profileCapability(at: profile) == .granted
        )

        print("PASS: Compatible Packet Tunnel profile accepted")

        print("SUCCESS: All six profile capability tests passed")
    }
}
