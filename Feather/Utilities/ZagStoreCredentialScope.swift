import Foundation
import Security
#if canImport(LiveContainerSwiftUI)
import LiveContainerSwiftUI
#endif

// Module-local Security entry points deliberately shadow imported Security
// functions for the Store target only. LiveProcess and external apps keep
// using the original OS calls. This makes every existing Store call site
// (including read, update, delete and native key creation) use the same scope.
private enum ZagStoreCredentialScope {
    static func group() -> String? {
#if canImport(LiveContainerSwiftUI)
        ZagRuntimeSharedStorage.storeCredentialScope()
#else
        Bundle.main.infoDictionary?["ZagMainProfileReuse"] as? Bool == true ? "" : nil
#endif
    }

    static func query(_ input: CFDictionary, group: String) -> CFDictionary? {
        guard !group.isEmpty, var q = input as? [String: Any] else { return nil }
        let key = kSecAttrAccessGroup as String
        if let existing = q[key], (existing as? String) != group { return nil }
        q[key] = group
        return q as CFDictionary
    }
}

func SecItemCopyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    guard let group = ZagStoreCredentialScope.group() else { return Security.SecItemCopyMatching(query, result) }
    guard let scoped = ZagStoreCredentialScope.query(query, group: group) else { return errSecMissingEntitlement }
    return Security.SecItemCopyMatching(scoped, result)
}
func SecItemAdd(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    guard let group = ZagStoreCredentialScope.group() else { return Security.SecItemAdd(attributes, result) }
    guard let scoped = ZagStoreCredentialScope.query(attributes, group: group) else { return errSecMissingEntitlement }
    return Security.SecItemAdd(scoped, result)
}
func SecItemUpdate(_ query: CFDictionary, _ changes: CFDictionary) -> OSStatus {
    guard let group = ZagStoreCredentialScope.group() else { return Security.SecItemUpdate(query, changes) }
    guard let scoped = ZagStoreCredentialScope.query(query, group: group),
          let values = changes as? [String: Any], values[kSecAttrAccessGroup as String] == nil else { return errSecMissingEntitlement }
    return Security.SecItemUpdate(scoped, changes)
}
func SecItemDelete(_ query: CFDictionary) -> OSStatus {
    guard let group = ZagStoreCredentialScope.group() else { return Security.SecItemDelete(query) }
    guard let scoped = ZagStoreCredentialScope.query(query, group: group) else { return errSecMissingEntitlement }
    return Security.SecItemDelete(scoped)
}
func SecKeyCreateRandomKey(_ parameters: CFDictionary, _ error: UnsafeMutablePointer<Unmanaged<CFError>?>?) -> SecKey? {
    guard let group = ZagStoreCredentialScope.group() else { return Security.SecKeyCreateRandomKey(parameters, error) }
    guard !group.isEmpty, var p = parameters as? [String: Any] else { return nil }
    let access = kSecAttrAccessGroup as String
    // Keychain-backed private/public components must be scoped individually.
    if let existing = p[access], (existing as? String) != group { return nil }
    for key in [kSecPrivateKeyAttrs as String, kSecPublicKeyAttrs as String] {
        if var attrs = p[key] as? [String: Any] {
            if let existing = attrs[access], (existing as? String) != group { return nil }
            if attrs[kSecAttrIsPermanent as String] as? Bool == true || p[kSecAttrIsPermanent as String] as? Bool == true {
                attrs[access] = group
                p[key] = attrs
            }
        }
    }
    if p[kSecAttrIsPermanent as String] as? Bool == true { p[access] = group }
    return Security.SecKeyCreateRandomKey(p as CFDictionary, error)
}
