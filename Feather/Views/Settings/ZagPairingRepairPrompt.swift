import SwiftUI

/// Shown in the main interface when a live check rejects the saved pairing
/// (unreadable record, or the iPhone no longer accepts it). Never shown for an
/// unreachable device, and never removes credentials: Repair opens the
/// existing pairing setup.
private struct ZagPairingRepairPrompt: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @ObservedObject private var pairing = ZagRPPairingLaunchService.shared
    @State private var showsWarning = false
    @State private var showsRepair = false

    func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        content
            .onReceive(pairing.$currentVerification.removeDuplicates()) { verification in
                if verification == .invalid { showsWarning = true }
            }
            .alert(ZagAppLanguage.localized("Pairing Needs Repair"), isPresented: $showsWarning) {
                Button(ZagAppLanguage.localized("Repair Pairing")) { showsRepair = true }
                Button(ZagAppLanguage.localized("Not Now"), role: .cancel) {}
            } message: {
                Text(verbatim: ZagAppLanguage.template("This {0} did not accept Zag Store's saved pairing. You can keep browsing; pair again to install apps directly. Nothing has been removed.", arguments: [String(describing: ZagDeviceWording.noun)]))
            }
            .sheet(isPresented: $showsRepair) {
                NavigationStack {
                    InstallationView()
                        .zagSetupToolbar(.close { showsRepair = false })
                }
                .zagSuppressesProfileBadge()
            }
    }
}

extension View {
    func zagPairingRepairPrompt() -> some View {
        modifier(ZagPairingRepairPrompt())
    }
}
