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
