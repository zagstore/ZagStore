import Foundation
import Security

// The only cross-process arguments are a path to a synthetic file, a PID
// and fixed-size status values. No key, credential or signing RPC crosses XPC.
@objc(ZagLabBoundary) protocol LabBoundary {
    func check(_ path: String, reply: @escaping (Int32, Bool, Bool, Bool) -> Void)
}

enum Fixture {
    static let parent = "app.zagstore.runnerlab.FTB8PRW638"
    static let group = "FTB8PRW638." + parent
    static let file = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("lab-control")
    static let password: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ZagLab.synthetic", kSecAttrAccount as String: "parent"]
    static let tag = Data("ZagLab.synthetic.parent".utf8)
    static let key: [String: Any] = [kSecClass as String: kSecClassKey,
        kSecAttrKeyClass as String: kSecAttrKeyClassPrivate, kSecAttrApplicationTag as String: tag]

    static func status(_ query: [String: Any]) -> OSStatus {
        SecItemCopyMatching(query as CFDictionary, nil)
    }

    #if LAB_PARENT
    static func prepare() throws -> Bool {
        guard Bundle.main.bundleIdentifier == parent else { return false }
        let bytes = Data(UUID().uuidString.utf8)
        try bytes.write(to: file, options: .atomic)
        var entry = password
        entry[kSecValueData as String] = bytes
        let added = SecItemAdd(entry as CFDictionary, nil)
        guard added == errSecSuccess || added == errSecDuplicateItem else { return false }
        if status(key) == errSecItemNotFound {
            let attributes: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeySizeInBits as String: 256,
                kSecPrivateKeyAttrs as String: [kSecAttrIsPermanent as String: true,
                    kSecAttrApplicationTag as String: tag] as [String: Any]]
            guard SecKeyCreateRandomKey(attributes as CFDictionary, nil) != nil else { return false }
        }
        var request = key
        request[kSecReturnRef as String] = true
        var ref: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &ref) == errSecSuccess, let ref,
              SecKeyCreateSignature(ref as! SecKey, .ecdsaSignatureMessageX962SHA256, bytes as CFData, nil) != nil
        else { return false }
        return status(password) == errSecSuccess && (try? Data(contentsOf: file)) == bytes
    }
    #else
    static func denied(_ query: [String: Any]) -> Bool {
        var targeted = query
        targeted[kSecAttrAccessGroup as String] = group
        return status(query) == errSecItemNotFound &&
            [errSecMissingEntitlement, errSecItemNotFound].contains(status(targeted))
    }
    #endif
}
