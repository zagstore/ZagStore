import Foundation
import CryptoKit

// Independent protocol-v1 recipient used only by the packaging test.
// The installed helper must interoperate with the receiver contract, not
// merely return the expected JSON keys. All keys/records here are synthetic.
@main
struct DesktopPairingInteropTests {
    enum Failure: Error { case invalid }
    struct Envelope: Decodable {
        let sender: Data
        let box: Data
    }

    static func require(_ value: Bool) throws {
        if !value { throw Failure.invalid }
    }

    static func decrypt(_ response: Data, request: Data,
                        recipient: Curve25519.KeyAgreement.PrivateKey) throws -> Data {
        let envelope = try JSONDecoder().decode(Envelope.self, from: response)
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: envelope.sender)
        let secret = try recipient.sharedSecretFromKeyAgreement(with: peer)
        let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self,
            salt: Data(SHA256.hash(data: request)),
            sharedInfo: Data("Zag Store pairing handoff v1".utf8), outputByteCount: 32)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.box),
                               using: key, authenticating: request)
    }

    static func run(_ helper: URL, request: URL, payload: Data) throws -> (Int32, Data) {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = helper
        process.arguments = ["--pairing-v1", request.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        // This test payload is larger than a pipe buffer; read concurrently
        // so the test cannot deadlock on full stdin or stdout pipes.
        let writer = input.fileHandleForWriting
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave(); try? writer.close() }
            try? writer.write(contentsOf: payload)
        }
        let response = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        group.wait()
        return (process.terminationStatus, response)
    }

    static func main() throws {
        try require(CommandLine.arguments.count == 2)
        let helper = URL(fileURLWithPath: CommandLine.arguments[1])
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zloader-pairing-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("request.json")
        let recipient = Curve25519.KeyAgreement.PrivateKey()
        let request = try JSONSerialization.data(withJSONObject: [
            "protocolVersion": 1, "bootstrap": UUID().uuidString,
            "transaction": UUID().uuidString, "bundle": "app.zagstore.ios.ABCDE12345",
            "udid": "00008020-0123456789ABCDEF", "transport": "lockdown",
            "accepts": ["lockdown-pair-record-v1"],
            "expires": Date().timeIntervalSince1970 + 300,
            "recipient": recipient.publicKey.rawRepresentation.base64EncodedString()
        ], options: [.sortedKeys])
        try request.write(to: url)
        // Exercise the full supported pairing-record size, not only small
        // identity handoff payloads.
        let record = Data(repeating: 0x42, count: 32_768)
        let clear = try JSONSerialization.data(withJSONObject: [
            "protocolVersion": 1, "format": "lockdown-pair-record-v1",
            "udid": "00008020-0123456789ABCDEF", "record": record.base64EncodedString()
        ], options: [.sortedKeys])
        let first = try run(helper, request: url, payload: clear)
        try require(first.0 == 0 && !first.1.isEmpty && first.1.count <= 65_536)
        let opened = try decrypt(first.1, request: request, recipient: recipient)
        try require(opened == clear)
        let second = try run(helper, request: url, payload: clear)
        try require(second.0 == 0 && second.1 != first.1)
        let openedAgain = try decrypt(second.1, request: request, recipient: recipient)
        try require(openedAgain == clear)
        // Exact original request bytes are essential, even if JSON has the
        // same semantic meaning. Also reject a different recipient.
        var changed = request
        changed.append(0x20)
        try require((try? decrypt(first.1, request: changed, recipient: recipient)) == nil)
        try require((try? decrypt(first.1, request: request,
                                  recipient: Curve25519.KeyAgreement.PrivateKey())) == nil)
        print("PASS: actual desktop pairing helper interoperates with protocol v1; max record, fresh seals and replay binding")
    }
}
