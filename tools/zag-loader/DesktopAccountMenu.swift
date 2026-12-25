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
