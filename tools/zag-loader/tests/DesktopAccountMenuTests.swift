import Foundation

@main
enum DesktopAccountMenuTests {
    static func main() {
        precondition(DesktopAccountMenu.actions(authenticated: true).map(\.title)
            == ["Check App IDs", "Manage Certificates", "Sign Out", "Sign Out & Forget"])
        precondition(DesktopAccountMenu.actions(authenticated: false).map(\.title) == ["Sign In", "Sign Out & Forget"])
        precondition(!DesktopAccountMenu.actions(authenticated: true).contains(.signIn))
        precondition(!DesktopAccountMenu.actions(authenticated: false).contains(.checkAppIDs))
        precondition(!DesktopAccountMenu.actions(authenticated: false).contains(.manageCertificates))
        precondition(DesktopAccountMenu.actions(authenticated: true).filter(\.destructive) == [.signOutAndForget])
        // The link under the main pill names the running operation (OperationScope.cs).
        typealias Scope = DesktopOperationScope
        let account: [(String, Scope)] = [
            ("sign in", .of(signOut: false, signIn: true, certificates: false, appIDs: false)),
            ("sign out / sign out & forget", .of(signOut: true, signIn: false, certificates: false, appIDs: false)),
            ("certificates", .of(signOut: false, signIn: false, certificates: true, appIDs: false)),
            ("app IDs", .of(signOut: false, signIn: false, certificates: false, appIDs: true)),
        ]
        for (name, scope) in account {
            precondition(scope == .account, name)
            precondition(Scope.cancelTitle(scope, waiting: false) == nil, name + ": no cancel link outside a wait")
            precondition(Scope.cancelTitle(scope, waiting: true) == "Cancel", name + ": generic Cancel during a wait")
        }
        let install = Scope.of(signOut: false, signIn: false, certificates: false, appIDs: false)
        precondition(install == .installation)
        for waiting in [false, true] {
            precondition(Scope.cancelTitle(.installation, waiting: waiting) == "Cancel installation")
            precondition(Scope.cancelTitle(.device, waiting: waiting) == nil)
        }
        // "Cancel installation" appears only for an installation workflow.
        for scope in [Scope.account, .device] {
            for waiting in [false, true] { precondition(Scope.cancelTitle(scope, waiting: waiting) != "Cancel installation") }
        }
        // No link at all while macOS shows its Keychain dialog (it has its own Cancel).
        for scope in [Scope.installation, .account, .device] {
            for waiting in [false, true] { precondition(Scope.cancelTitle(scope, waiting: waiting, keychainDialog: true) == nil) }
        }
        print("PASS: account menu matches Windows")
        print("PASS: cancel labels match the running operation (Windows OperationScope)")

        // Confirmation titles (Windows Confirmations.Title): each operation names its
        // own step, and installation wording appears only while an installation runs.
        typealias C = DesktopConfirmation
        let scopes = [Scope.installation, .account, .device]
        func title(_ word: String?, _ scope: Scope, message: String = "Confirm?", secure: Bool = false) -> String {
            C.title(message: message, secure: secure, confirmation: word, scope: scope)
        }
        // The reported defect: the Keychain explanation during sign-in.
        precondition(title("KEYCHAIN", .account) == "Keychain access required")
        let steps: [(String, String)] = [("KEYCHAIN", "Keychain access required"), ("ANISETTE", "Sign in with your Apple ID"),
            ("CREATE", "Signing Identity"), ("RETRY-CERTIFICATE", "Signing Identity"), ("REVOKE-CERTIFICATE", "Revoke Certificate"),
            ("ACCOUNT", "Signing Setup"), ("SETUP", "Signing Setup"), ("HANDOFF", "Signing Setup"), ("IMPORT-APP-IDS", "App IDs")]
        for (word, expected) in steps { for scope in scopes { precondition(title(word, scope) == expected, word) } }
        // Every installation confirmation the engines send (zag_loader.py, desktop.py, tvos_gui.py).
        let installation = ["INSTALL", "UPGRADE app.zagstore.store", "REPLACE app.zagstore.store", "IMPORT-PROVISION", "IMPORT-REUSE",
            "IMPORT-INSTALL", "IMPORT-UPDATE", "IMPORT-REINSTALL", "LOCAL-BUILD", "REMOVE EXTENSIONS", "AUTO-RECOVER", "AUTO-UPGRADE",
            "PROVISION", "RUNTIME-GROUP", "ADDRESSING", "MEMORY", "INSTALL tv.app ON 0123456789abcdef",
            "REINSTALL tv.app ON 0123456789abcdef", "UPDATE tv.app ON 0123456789abcdef"]
        for word in installation {
            precondition(title(word, .installation) == "Confirm installation", word)
            precondition(title(word, .account) == C.neutral && title(word, .device) == C.neutral, word)
        }
        // Unknown words never borrow an installation title.
        for scope in scopes { precondition(title("SOMETHING-NEW", scope) == C.neutral) }
        // Prompts without a confirmation word.
        for scope in scopes {
            precondition(title(nil, scope, message: "Apple ID: ") == "Sign in with your Apple ID")
            precondition(title(nil, scope, message: "Apple ID password: ", secure: true) == "Sign in with your Apple ID")
            precondition(title(nil, scope, message: "Apple ID session credentials: ", secure: true) == "Sign in with your Apple ID")
            precondition(title(nil, scope, message: "PKCS#12 password: ", secure: true) == "Unlock signing identity")
            precondition(title(nil, scope, message: "Apple verification code: ", secure: true) == "Secure verification")
            precondition(title(nil, scope, message: "Prepare the transfer in Zag Store and enter its 24-character verification code: ") == "Signing Setup")
            precondition(title(nil, scope, message: "Transfer the existing signing key privately to app? Type HANDOFF: ") == "Signing Setup")
            precondition(title(nil, scope, message: "Select your Personal Team by number, or Enter to cancel:\n1. Team") == "Personal Team")
            precondition(title(nil, scope, message: "Anything else") == C.neutral)
        }
        // Exhaustive invariant: no installation title outside an installation.
        for word in installation + steps.map(\.0) + ["SOMETHING-NEW"] {
            for scope in [Scope.account, .device] { precondition(title(word, scope) != "Confirm installation", word) }
        }
        precondition(C.engineFailure == "Unexpected response from the Zag Loader engine")
        print("PASS: confirmation titles match the running operation (Windows Confirmations)")
    }
}
