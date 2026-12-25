import Foundation

/// Apple ID account actions. The same rules as windows/app/AccountMenu.cs:
/// labels, order and availability must stay identical on both platforms.
enum DesktopAccountAction: Equatable {
    case signIn, checkAppIDs, manageCertificates, signOut, signOutAndForget

    /// Translation-catalogue key (Localizations/*.lproj), shared with Windows.
    var title: String {
        switch self {
        case .signIn: return "Sign In"
        case .checkAppIDs: return "Check App IDs"
        case .manageCertificates: return "Manage Certificates"
        case .signOut: return "Sign Out"
        case .signOutAndForget: return "Sign Out & Forget"
        }
    }

    var destructive: Bool { self == .signOutAndForget }
}

enum DesktopAccountMenu {
    static let forgetConfirmation = "Forget this Apple ID on this computer? Its saved session and list entry are removed. Signing certificates, installed apps and other Apple IDs are not affected."

    /// Authenticated only while a saved session is known and valid. A
    /// remembered email address alone never counts as signed in.
    static func actions(authenticated: Bool) -> [DesktopAccountAction] {
        authenticated
            ? [.checkAppIDs, .manageCertificates, .signOut, .signOutAndForget]
            : [.signIn, .signOutAndForget]
    }
}

/// The kind of operation behind the main action pill. The same rules as
/// windows/app/OperationScope.cs and its cancel text in MainWindow.cs:
/// only an installation workflow offers "Cancel installation". An Apple ID
/// operation (sign-in, sign-out, Sign Out & Forget, certificates, App IDs)
/// offers the generic "Cancel" only while the engine is waiting before a
/// single repeat (post-verification continuation, developer-access retry),
/// where cancelling stops before any further request and leaves the account
/// unchanged. Local sign-out and device maintenance offer no cancel.
enum DesktopOperationScope: Equatable {
    case installation, device, account

    static func of(signOut: Bool, signIn: Bool, certificates: Bool, appIDs: Bool) -> DesktopOperationScope {
        signOut || signIn || certificates || appIDs ? .account : .installation
    }

    /// Catalogue key of the link under the pill, or nil for no link. While
    /// macOS shows its own Keychain dialog there is none for any operation: the
    /// dialog has its own Cancel, and ending the helper would leave it unanswered.
    static func cancelTitle(_ scope: DesktopOperationScope, waiting: Bool, keychainDialog: Bool = false) -> String? {
        if keychainDialog { return nil }
        switch scope {
        case .installation: return "Cancel installation"
        case .account: return waiting ? "Cancel" : nil
        case .device: return nil
        }
    }
}

/// Title of an engine prompt sheet, as on Windows (`Confirmations.Title`).
/// Each operation names its own step; installation wording appears only while
/// an installation runs, whatever word or text the engine sends.
enum DesktopConfirmation {
    static let accountPrompts: Set<String> = ["Apple ID: ", "Apple ID password: ", "Apple ID session: "]
    static let secureAccountPrompts: Set<String> = ["Apple ID session credentials: ", "Apple ID credentials: "]
    static let certificatePasswords: Set<String> = ["PKCS#12 password: ", "New PKCS#12 export password: ", "Confirm PKCS#12 export password: "]
    static let teamPrompts = ["Select your Personal Team by number, or Enter to cancel:", "Select Personal Team by number:", "Choose a Personal Team by number:"]
    /// Confirmations that belong to one step, in any operation.
    static let steps: [String: String] = [
        "KEYCHAIN": "Keychain access required",
        "ANISETTE": "Sign in with your Apple ID",
        "CREATE": "Signing Identity", "RETRY-CERTIFICATE": "Signing Identity",
        "REVOKE-CERTIFICATE": "Revoke Certificate",
        "ACCOUNT": "Signing Setup", "SETUP": "Signing Setup", "HANDOFF": "Signing Setup",
        "IMPORT-APP-IDS": "App IDs",
    ]
    static let installationWords: Set<String> = ["INSTALL", "LOCAL-BUILD", "REMOVE EXTENSIONS", "AUTO-RECOVER", "AUTO-UPGRADE",
                                                 "PROVISION", "RUNTIME-GROUP", "ADDRESSING", "MEMORY"]
    static let installationPrefixes = ["INSTALL ", "REINSTALL ", "UPDATE ", "UPGRADE ", "REPLACE ", "IMPORT-"]
    static let neutral = "Your confirmation is required"
    /// Shown for an engine protocol violation in any operation.
    static let engineFailure = "Unexpected response from the Zag Loader engine"

    static func isInstallationWord(_ word: String) -> Bool {
        installationWords.contains(word) || installationPrefixes.contains { word.hasPrefix($0) }
    }

    /// Catalogue key of the sheet title.
    static func title(message: String, secure: Bool, confirmation: String?, scope: DesktopOperationScope) -> String {
        if secure && certificatePasswords.contains(message) { return "Unlock signing identity" }
        if accountPrompts.contains(message) || (secure && secureAccountPrompts.contains(message)) { return "Sign in with your Apple ID" }
        if let confirmation {
            if let step = steps[confirmation] { return step }
            return scope == .installation && isInstallationWord(confirmation) ? "Confirm installation" : neutral
        }
        if secure { return "Secure verification" }
        if message.contains("24-character verification code") || message.hasSuffix("? Type HANDOFF: ") { return "Signing Setup" }
        if teamPrompts.contains(where: { message.hasPrefix($0) }) { return "Personal Team" }
        return neutral
    }
}
