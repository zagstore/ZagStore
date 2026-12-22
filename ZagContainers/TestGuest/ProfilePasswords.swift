// Guest Probe only. Every profile uses the same two lookup keys. The marker is
// the active profile UUID, so a shared item is observable without overwriting it.
import Foundation
import Security

enum ProfilePasswords {
    static func check() -> [String: String] {
        guard let id = UUID(uuidString: URL(fileURLWithPath: NSHomeDirectory()).lastPathComponent) else {
            return ["profile": "Missing profile UUID"]
        }
        let marker = Data(id.uuidString.utf8)
        func test(_ kind: CFString, _ field: CFString) -> String {
            let query: [String: Any] = [
                kSecClass as String: kind,
                field as String: "profile-check.guestprobe.zag.invalid",
                kSecAttrAccount as String: "zag-guest-probe-1.2"
            ]
            func read() -> (OSStatus, Data?) {
                var match = query
                match[kSecReturnData as String] = true
                var result: CFTypeRef?
                let status = SecItemCopyMatching(match as CFDictionary, &result)
                return (status, result as? Data)
            }
            let (status, value) = read()
            if status == errSecSuccess {
                return value == marker ? "Matched" : "Collision"
            }
            guard status == errSecItemNotFound else { return "Read error \(status)" }
            var add = query
            add[kSecValueData as String] = marker
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let written = SecItemAdd(add as CFDictionary, nil)
            guard written == errSecSuccess else { return "Add error \(written)" }
            let (verify, stored) = read()
            guard verify == errSecSuccess else { return "Readback error \(verify)" }
            return stored == marker ? "Created" : "Collision"
        }
        return ["generic": test(kSecClassGenericPassword, kSecAttrService),
                "internet": test(kSecClassInternetPassword, kSecAttrServer)]
    }
}
