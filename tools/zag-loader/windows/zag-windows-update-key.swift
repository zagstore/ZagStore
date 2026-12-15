// Ed25519 signing for Windows Zag Loader update feeds (signature domain
// ZAG-LOADER-WINDOWS-UPDATE-V1). Separate from Sparkle and from Zag Store's
// iOS release keys.
//
//   swift zag-windows-update-key.swift generate --keychain ACCOUNT
//   swift zag-windows-update-key.swift public   --keychain ACCOUNT
//   swift zag-windows-update-key.swift sign     --keychain ACCOUNT PAYLOAD_FILE
//   swift zag-windows-update-key.swift verify   --public HEX PAYLOAD_FILE SIGNATURE_BASE64
//   (--key-file PATH instead of --keychain ACCOUNT: rehearsal test keys only)
//
// The production private key lives only in the login Keychain as a
// non-synchronised generic password and is never printed or written to disk.
// Output is the public key, its key ID, or a base64 signature.
import CryptoKit
import Foundation
import Security

let service = "app.zagstore.loader.windows-update-signing"
let domain = Data("ZAG-LOADER-WINDOWS-UPDATE-V1\n".utf8)

extension Data {
    init?(hexString: String) {
        guard hexString.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "verify" {
    // Public-key check only; no Keychain access.
    guard arguments.count == 5, arguments[1] == "--public",
          let raw = Data(hexString: arguments[2]), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
          let payload = FileManager.default.contents(atPath: arguments[3]),
          let signature = Data(base64Encoded: arguments[4]) else { fail("Usage: verify --public HEX PAYLOAD_FILE SIGNATURE") }
    guard key.isValidSignature(signature, for: domain + payload) else { fail("Signature is invalid") }
    print("valid")
    exit(0)
}
guard let command = arguments.first, ["generate", "public", "sign"].contains(command) else {
    fail("Usage: generate|public|sign (--keychain ACCOUNT | --key-file PATH) [PAYLOAD_FILE]")
}
arguments.removeFirst()
guard arguments.count >= 2, ["--keychain", "--key-file"].contains(arguments[0]) else { fail("Choose --keychain or --key-file") }
let keychain = arguments[0] == "--keychain"
let location = arguments[1]
let rest = Array(arguments.dropFirst(2))
if keychain {
    guard location.range(of: #"^zag-loader-windows-[a-z0-9-]{1,40}$"#, options: .regularExpression) != nil else {
        fail("Keychain accounts are named zag-loader-windows-…")
    }
    guard !location.contains("test"), !location.contains("rehearsal") else {
        fail("Test keys use --key-file, never the Keychain")
    }
} else {
    guard location.hasPrefix("/"), location.contains("rehearsal") else { fail("Test key files must be absolute rehearsal paths") }
}

func query() -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
     kSecAttrAccount as String: location, kSecAttrSynchronizable as String: false]
}

func load() -> Curve25519.Signing.PrivateKey {
    let raw: Data
    if keychain {
        var item: CFTypeRef?
        var search = query()
        search[kSecReturnData as String] = true
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { fail("No Windows update key in the Keychain for \(location)") }
        raw = data
    } else {
        guard let data = FileManager.default.contents(atPath: location) else { fail("Cannot read the test key") }
        raw = data
    }
    guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("Stored key is not Ed25519") }
    return key
}

func describe(_ key: Curve25519.Signing.PrivateKey) {
    let publicKey = key.publicKey.rawRepresentation
    let digest = SHA256.hash(data: publicKey).map { String(format: "%02x", $0) }.joined()
    let output: [String: String] = [
        "keyId": (keychain ? "zlw-" : "zlw-rehearsal-") + String(digest.prefix(12)),
        "publicKeyHex": publicKey.map { String(format: "%02x", $0) }.joined(),
        "publicKeySHA256": digest,
    ]
    let data = try! JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

switch command {
case "generate":
    let key = Curve25519.Signing.PrivateKey()
    if keychain {
        var item = query()
        item[kSecValueData as String] = key.rawRepresentation
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrLabel as String] = "Zag Loader Windows update signing (\(location))"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            fail(status == errSecDuplicateItem ? "A key already exists for \(location). Nothing was changed." : "Keychain error \(status)")
        }
    } else {
        guard !FileManager.default.fileExists(atPath: location),
              FileManager.default.createFile(atPath: location, contents: key.rawRepresentation,
                                             attributes: [.posixPermissions: 0o600]) else { fail("Test key file exists or cannot be created") }
    }
    describe(key)
case "public":
    describe(load())
case "sign":
    guard rest.count == 1, let payload = FileManager.default.contents(atPath: rest[0]) else { fail("Choose a payload file") }
    let key = load()
    let signature = try! key.signature(for: domain + payload)
    guard key.publicKey.isValidSignature(signature, for: domain + payload) else { fail("Signature self-check failed") }
    print(signature.base64EncodedString())
default:
    fail("Unknown command")
}
