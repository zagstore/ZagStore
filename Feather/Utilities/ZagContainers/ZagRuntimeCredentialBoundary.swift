import Foundation
import Security
#if canImport(LiveContainerSwiftUI)
import LiveContainerSwiftUI
#endif

/// Removes legacy LiveContainer signer values from the app group before the
/// separately provisioned guest process can be activated. They are discarded,
/// never copied into the Store's own storage: guest code can write the group.
enum ZagRuntimeCredentialBoundary {
    private static let legacyKeys = [
        "LCCertificateData",
        "LCCertificatePassword",
        "LCCertificateUpdateDate"
    ]

#if ZAG_RUNTIME_SECURITY_LAB
    private static let syntheticService = "ZagLab.synthetic.runtime-boundary"
    private static let syntheticAccount = "signing-component-probe"

    /// A disposable generic-password item used only by the scratch Build 48.
    /// It is deliberately in the Store's default access group and contains no
    /// certificate, signing key or real account data.
    static func seedSyntheticCredential() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: syntheticService,
            kSecAttrAccount as String: syntheticAccount
        ]
        SecItemDelete(query as CFDictionary)
#if canImport(LiveContainerSwiftUI)
        // Build 66: the full B3 fixture set (F1–F4 and the manifest). The
        // generic password keeps this service, with a random account.
        UserDefaults.standard.set(ZagSecurityLab.createFixtures(), forKey: "ZagLab.syntheticCredentialSeeded")
#else
        UserDefaults.standard.set(false, forKey: "ZagLab.syntheticCredentialSeeded")
#endif
    }
#endif

    @discardableResult
    @MainActor
    static func purgeLegacySharedSigningMaterial() -> Bool {
        // A normal certificate-signed Store with no runtime must never access
        // or clear a provider's unrelated shared defaults.
        guard ZagContainerHandoff.hasEmbeddedRuntime else { return true }
#if canImport(LiveContainerSwiftUI)
        // Info.plist names the requested group; on device it is team-mapped
        // (group.app.zagstore.runtime.<TEAM>). Purge the group LiveProcess uses.
        return ZagRuntimeSharedStorage.purgeSigningMaterial()
#else
        guard let group = Bundle.main.infoDictionary?["ZagRuntimeAppGroup"] as? String,
              !group.isEmpty,
              let shared = UserDefaults(suiteName: group) else { return false }

        // Guest code can write the runtime group: discard, never adopt.
        for key in legacyKeys {
            shared.removeObject(forKey: key)
        }
        _ = shared.synchronize()
        return legacyKeys.allSatisfy { shared.object(forKey: $0) == nil }
#endif
    }
}
