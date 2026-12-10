import Foundation

enum ZagDeviceWording { static let noun = "iPad" }

@main struct InitialActivationTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let device = ZagPairedDeviceIdentity(name: "Test", model: "iPad", udid: "00008020-0000000000000000")!
        let other = ZagPairedDeviceIdentity(name: "Test", model: "iPad", udid: "00008020-0000000000000001")!
        let candidate = root.appendingPathComponent("candidate.plist")
        let raw = try PropertyListSerialization.data(fromPropertyList: [
            "identifier": UUID().uuidString, "public_key": Data(repeating: 1, count: 32),
            "private_key": Data(repeating: 2, count: 32), "alt_irk": Data(repeating: 3, count: 16)
        ], format: .binary, options: 0)
        try raw.write(to: candidate)
        func storage(_ name: String) throws -> ZagSavedPairing {
            let dir = root.appendingPathComponent(name)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return ZagSavedPairing(credentials: dir.appendingPathComponent("rppairing.plist"), metadata: dir.appendingPathComponent("device.plist"))
        }
        func expectRejected(_ action: () throws -> Void) {
            do { try action(); fatalError("Expected refusal") } catch {}
        }
        let initial = try storage("initial")
        try initial.installVerifiedInitial(from: candidate, device: device)
        precondition(initial.restore(cleanupPending: false) == device)
        let saved = try Data(contentsOf: initial.credentials)
        expectRejected { try initial.installVerifiedInitial(from: candidate, device: other) }
        let retained = try Data(contentsOf: initial.credentials)
        precondition(saved == retained && initial.restore(cleanupPending: false) == device)
        print("PASS: initial activation and no-overwrite")
        let interrupted = try storage("interrupted")
        let metadataOnly = ZagSavedPairing(credentials: candidate, metadata: interrupted.metadata)
        try metadataOnly.save(device)
        precondition(!interrupted.hasCredentials)
        expectRejected { try interrupted.installVerifiedInitial(from: candidate, device: other) }
        precondition(!interrupted.hasCredentials)
        try interrupted.installVerifiedInitial(from: candidate, device: device)
        precondition(interrupted.restore(cleanupPending: false) == device)
        print("PASS: interrupted initial activation resumes only for matching identity")
        let invalid = try storage("invalid")
        let bad = root.appendingPathComponent("bad.plist")
        try Data("invalid".utf8).write(to: bad)
        expectRejected { try invalid.installVerifiedInitial(from: bad, device: device) }
        precondition(!invalid.hasCredentials && !fm.fileExists(atPath: invalid.metadata.path))
        print("PASS: invalid candidate is not published")
    }
}
