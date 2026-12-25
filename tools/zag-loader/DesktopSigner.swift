import Foundation
import Security
import Zsign

func stop(_ message: String, _ status: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(status)
}

let args = CommandLine.arguments
// Keychain item outcomes, shared with desktop.py (KEYCHAIN_*). Every Keychain
// call is non-interactive unless "--interactive" is given: desktop.py first
// tries quietly and only after explaining the macOS dialog repeats the call
// interactively. A locked keychain is detected before any item is touched,
// because macOS shows its unlock dialog even to a non-interactive process.
enum KeychainExit: Int32 {
    case done = 0, failed = 1, missing = 3, permission = 4, locked = 5, denied = 6, cancelled = 7
}

func defaultKeychainLocked() -> Bool {
    var keychain: SecKeychain?
    var state = SecKeychainStatus()
    guard SecKeychainCopyDefault(&keychain) == errSecSuccess, let keychain,
          SecKeychainGetStatus(keychain, &state) == errSecSuccess else { return false }
    return state & SecKeychainStatus(kSecUnlockStateStatus) == 0
}

/// The exit code for a Keychain status. Item data is never part of it.
func keychainExit(_ status: OSStatus, interactive: Bool) -> KeychainExit {
    switch status {
    case errSecSuccess: return .done
    case errSecItemNotFound: return .missing
    case errSecUserCanceled: return .cancelled
    case errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed,
         errSecInvalidOwnerEdit, errSecNoAccessForItem:
        if defaultKeychainLocked() { return .locked }
        return interactive ? .denied : .permission
    default: return .failed
    }
}

func finish(_ status: OSStatus, interactive: Bool, _ message: String) -> Never {
    let outcome = keychainExit(status, interactive: interactive)
    if outcome == .done { exit(0) }
    if outcome == .failed { FileHandle.standardError.write(Data((message + "\n").utf8)) }
    exit(outcome.rawValue)
}

/// Quiet by default; "--interactive" only after desktop.py explained the dialog.
func prepareKeychain(interactive: Bool) {
    if interactive {
        // Never outlive the engine: if it ends (cancelled or quit), stop
        // instead of waiting unseen for a dialog answer.
        let parent = getppid()
        Thread.detachNewThread {
            while true { sleep(1); if getppid() != parent { exit(KeychainExit.cancelled.rawValue) } }
        }
    } else {
        if defaultKeychainLocked() { exit(KeychainExit.locked.rawValue) }
        SecKeychainSetUserInteractionAllowed(false)
    }
}

// Read only the exact, user-authorized certificate's matching identity.
// Never enumerate or export unrelated private keys, or modify the system Keychain.
if (args.count == 2 || (args.count == 3 && args[2] == "--interactive")) && args[1] == "recover-key" {
    let interactive = args.count == 3
    let expected = FileHandle.standardInput.readData(ofLength: 32769)
    guard !expected.isEmpty, expected.count <= 32768,
          SecCertificateCreateWithData(nil, expected as CFData) != nil else {
        stop("Invalid recovery certificate")
    }
    prepareKeychain(interactive: interactive)
    let query: [String: Any] = [
        kSecClass as String: kSecClassIdentity,
        kSecReturnRef as String: true,
        kSecMatchLimit as String: kSecMatchLimitAll
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { exit(3) }
    guard status == errSecSuccess, let identities = result as? [SecIdentity] else {
        finish(status == errSecSuccess ? errSecDecode : status, interactive: interactive, "Could not query local signing identities")
    }
    var blocked: OSStatus?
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
        var failure: Unmanaged<CFError>?
        guard let bytes = SecKeyCopyExternalRepresentation(privateKey, &failure) as Data?,
              !bytes.isEmpty, bytes.count <= 32768 else {
            // macOS asked for permission (or the keychain is locked): report it.
            if let error = failure?.takeRetainedValue() {
                let code = OSStatus(truncatingIfNeeded: CFErrorGetCode(error))
                if keychainExit(code, interactive: interactive) != .failed { blocked = code }
            }
            continue
        }
        FileHandle.standardOutput.write(bytes)
        exit(0)
    }
    if let blocked { finish(blocked, interactive: interactive, "Could not export the local signing key") }
    exit(KeychainExit.missing.rawValue)
}

guard args.count >= 3 else { stop("Missing desktop signer arguments") }

if ["read", "write", "read-session", "write-session", "delete-session", "exists-session"].contains(args[1]) {
    guard args.count == 3 || (args.count == 4 && args[3] == "--interactive"),
          args[2].range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
        stop("Invalid Keychain item scope")
    }
    let interactive = args.count == 4
    prepareKeychain(interactive: interactive)
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: args[1].hasSuffix("-session") ? "app.zagstore.desktop-installer.session.v1" : "app.zagstore.desktop-installer.v1",
        kSecAttrAccount as String: args[2],
        kSecAttrSynchronizable as String: false,
    ]
    if args[1] == "delete-session" {
        let status = SecItemDelete(query as CFDictionary)
        // Already absent counts as removed; desktop.py verifies with exists-session.
        finish(status == errSecItemNotFound ? errSecSuccess : status, interactive: interactive, "Keychain session deletion failed")
    } else if args[1] == "exists-session" {
        // Attributes only: the item's secret is never requested or decrypted.
        var request = query
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        finish(SecItemCopyMatching(request as CFDictionary, &item), interactive: interactive, "Keychain session check failed")
    } else if args[1] == "read" || args[1] == "read-session" {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data {
            FileHandle.standardOutput.write(data)
            exit(0)
        }
        finish(status == errSecSuccess ? errSecDecode : status, interactive: interactive, "Keychain read failed")
    } else {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let changes = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            let attributes = query.merging(changes) { current, _ in current }
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        finish(status, interactive: interactive, "Keychain write failed")
    }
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
