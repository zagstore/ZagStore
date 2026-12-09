import Foundation
import CryptoKit

@main
struct DesktopHandoff {
    private static func sealPairing(requestURL: URL) throws {
        let request = try Data(contentsOf: requestURL)
        guard request.count > 0 && request.count <= 65_536,
              let object = try JSONSerialization.jsonObject(with: request) as? [String: Any],
              let encoded = object["recipient"] as? String,
              let recipient = Data(base64Encoded: encoded), recipient.count == 32 else {
            throw ZagIdentityHandoffEnvelope.Failure.invalid
        }
        var clear = Data()
        defer { clear.resetBytes(in: clear.startIndex..<clear.endIndex) }
        while clear.count <= 65_536 {
            guard let chunk = try FileHandle.standardInput.read(upToCount: 65_537 - clear.count),
                  !chunk.isEmpty else { break }
            clear.append(chunk)
        }
        guard clear.count > 0 && clear.count <= 65_536 else { throw ZagIdentityHandoffEnvelope.Failure.invalid }
        let sender = Curve25519.KeyAgreement.PrivateKey()
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipient)
        let shared = try sender.sharedSecretFromKeyAgreement(with: peer)
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self,
            salt: Data(SHA256.hash(data: request)), sharedInfo: Data("Zag Store pairing handoff v1".utf8),
            outputByteCount: 32)
        let sealed = try AES.GCM.seal(clear, using: key, authenticating: request)
        guard let combined = sealed.combined else { throw ZagIdentityHandoffEnvelope.Failure.invalid }
        let response = try JSONSerialization.data(withJSONObject: [
            "sender": sender.publicKey.rawRepresentation.base64EncodedString(),
            "box": combined.base64EncodedString()
        ], options: [.sortedKeys])
        guard response.count <= 65_536 else { throw ZagIdentityHandoffEnvelope.Failure.invalid }
        FileHandle.standardOutput.write(response)
    }

    static func main() {
        do {
            let args = CommandLine.arguments
            if args.count == 3 && args[1] == "--pairing-v1" {
                try sealPairing(requestURL: URL(fileURLWithPath: args[2]))
                return
            }
            let accountV2 = args.count == 3 && args[1] == "--account-v2"
            guard args.count == 2 || accountV2 else { throw ZagIdentityHandoffEnvelope.Failure.invalid }
            let limit = accountV2 ? 48 * 1024 : 4096
            let request = try Data(contentsOf: URL(fileURLWithPath: args[accountV2 ? 2 : 1]))
            var payload = Data()
            defer { payload.resetBytes(in: payload.startIndex..<payload.endIndex) }
            // A pipe read can be short. Read to EOF without exceeding the
            // envelope's plaintext limit (plus one byte to detect overflow).
            while payload.count <= limit {
                guard let chunk = try FileHandle.standardInput.read(upToCount: limit + 1 - payload.count),
                      !chunk.isEmpty else { break }
                payload.append(chunk)
            }
            let envelope = try ZagIdentityHandoffEnvelope.seal(payload, for: request, limit: limit)
            FileHandle.standardOutput.write(envelope)
        } catch {
            exit(1)
        }
    }
}
