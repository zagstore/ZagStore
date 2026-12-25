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
    }
}
