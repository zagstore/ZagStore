import Foundation
import Security
import Zsign

func stop(_ message: String, _ status: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(status)
}

let args = CommandLine.arguments
// Read only the exact, user-authorized certificate's matching identity.
// Never enumerate or export unrelated private keys, or modify the system Keychain.
if args.count == 2 && args[1] == "recover-key" {
    let expected = FileHandle.standardInput.readData(ofLength: 32769)
    guard !expected.isEmpty, expected.count <= 32768,
          SecCertificateCreateWithData(nil, expected as CFData) != nil else {
        stop("Invalid recovery certificate")
    }
    let query: [String: Any] = [
        kSecClass as String: kSecClassIdentity,
        kSecReturnRef as String: true,
        kSecMatchLimit as String: kSecMatchLimitAll
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { exit(3) }
    guard status == errSecSuccess, let identities = result as? [SecIdentity] else {
        stop("Could not query local signing identities")
    }
    for identity in identities {
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess,
              let certificate, SecCertificateCopyData(certificate) as Data == expected else { continue }
        var privateKey: SecKey?
        guard SecIdentityCopyPrivateKey(identity, &privateKey) == errSecSuccess, let privateKey,
              let attributes = SecKeyCopyAttributes(privateKey) as? [String: Any],
              attributes[kSecAttrKeyType as String] as? String == (kSecAttrKeyTypeRSA as String) else { continue }
        // Security.framework may ask the user for permission. Non-exportable
        // identities are not supported by the current RSA signing/handoff engine.
        guard let bytes = SecKeyCopyExternalRepresentation(privateKey, nil) as Data?,
              !bytes.isEmpty, bytes.count <= 32768 else { continue }
        FileHandle.standardOutput.write(bytes)
        exit(0)
    }
    exit(3)
}

guard args.count >= 3 else { stop("Missing desktop signer arguments") }

if ["read", "write", "read-session", "write-session", "delete-session"].contains(args[1]) {
    guard args.count == 3, args[2].range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
        stop("Invalid Keychain item scope")
    }
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: args[1].hasSuffix("-session") ? "app.zagstore.desktop-installer.session.v1" : "app.zagstore.desktop-installer.v1",
        kSecAttrAccount as String: args[2],
        kSecAttrSynchronizable as String: false,
    ]
    if args[1] == "delete-session" {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { stop("Keychain session deletion failed") }
    } else if args[1] == "read" || args[1] == "read-session" {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { exit(3) }
        guard status == errSecSuccess, let data = item as? Data else { stop("Keychain read failed") }
        FileHandle.standardOutput.write(data)
    } else {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let changes = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            let attributes = query.merging(changes) { current, _ in current }
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { stop("Keychain write failed") }
    }
    exit(0)
}

guard args[1] == "sign", args.count == 6 else { stop("Invalid desktop signing arguments") }
do {
    let certificate = try Data(contentsOf: URL(fileURLWithPath: args[4]))
    let manifest = try Data(contentsOf: URL(fileURLWithPath: args[5]))
    let components = try PropertyListDecoder().decode([String: [String: Data]].self, from: manifest)
    var key = FileHandle.standardInput.readDataToEndOfFile()
    defer { key.resetBytes(in: key.startIndex..<key.endIndex) }
    var error: NSString?
    guard ZagSignComponents(args[2], certificate, key, "", nil,
                            components, args[3], [], &error) else {
        stop("Strict Zsign signing failed")
    }
} catch {
    stop("Desktop signer could not read its inputs")
}
