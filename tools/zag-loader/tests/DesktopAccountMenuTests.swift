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
        print("PASS: account menu matches Windows")
    }
}
