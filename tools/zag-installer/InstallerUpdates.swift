import Foundation
import SwiftUI
import Sparkle

// BEGIN DESKTOP UPDATE STATUS MODEL
enum DesktopUpdateStatus: Equatable {
    case unavailable, unchecked, checking, current, available, noCompatibleUpdate, failed

    var title: String {
        switch self {
        case .unavailable: return "Update checks coming soon."
        case .unchecked: return "Check for zLoader updates."
        case .checking: return "Checking for updates…"
        case .current: return "zLoader is up-to-date."
        case .available: return "Update available."
        case .noCompatibleUpdate: return "No compatible update found."
        case .failed: return "Unable to check for updates."
        }
    }

    var symbol: String {
        switch self {
        case .unavailable, .unchecked: return "arrow.triangle.2.circlepath"
        case .checking: return "arrow.triangle.2.circlepath"
        case .current: return "checkmark.circle.fill"
        case .available: return "arrow.down.circle.fill"
        case .noCompatibleUpdate: return "info.circle"
        case .failed: return "exclamationmark.circle.fill"
        }
    }

    static func noUpdate(reason: Int?) -> Self {
        // Sparkle SPUNoUpdateFoundReason: latest (1), newer than feed (2).
        // An incompatible or unknown update is not proof of being current.
        reason == 1 || reason == 2 ? .current : .noCompatibleUpdate
    }
}
// END DESKTOP UPDATE STATUS MODEL

/// The desktop appcast and trust key are independent of Zag Store for iOS.
/// Development candidates never contact an update feed or install updates.
@MainActor
final class InstallerUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var status: DesktopUpdateStatus = .unavailable
    @Published private(set) var availableVersion: String?
    @Published var showingUnavailable = false
    let configured: Bool
    private var controller: SPUStandardUpdaterController?
    private var launchedCheck = false
    private var installerBusy = false

    override init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let enabled = info["ZagUpdatesReady"] as? Bool == true
        let publicKey = info["SUPublicEDKey"] as? String ?? ""
        let feed = URL(string: info["SUFeedURL"] as? String ?? "")
        let validKey = Data(base64Encoded: publicKey)?.count == 32
        let validFeed = feed?.scheme == "https" && feed?.host != nil
            && feed?.user == nil && feed?.password == nil
        configured = enabled && validKey && validFeed
        super.init()
        if configured {
            status = .unchecked
            let updater = SPUStandardUpdaterController(
                startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
            )
            controller = updater
            updater.updater.publisher(for: \.canCheckForUpdates)
                .assign(to: &$canCheckForUpdates)
            updater.startUpdater()
        }
    }

    var updater: SPUUpdater? { controller?.updater }

    func canRequestCheck(installerBusy: Bool) -> Bool {
        !installerBusy && (!configured || canCheckForUpdates)
    }

    func checkNow(installerBusy: Bool) {
        guard canRequestCheck(installerBusy: installerBusy) else { return }
        guard configured else {
            showingUnavailable = true
            return
        }
        status = .checking
        availableVersion = nil
        controller?.checkForUpdates(nil)
    }

    func setInstallerBusy(_ busy: Bool) {
        installerBusy = busy
    }

    func checkOnLaunchIfAllowed(installerBusy: Bool) {
        self.installerBusy = installerBusy
        guard !launchedCheck else { return }
        launchedCheck = true
        guard !installerBusy, let updater = controller?.updater,
              updater.automaticallyChecksForUpdates, updater.canCheckForUpdates else { return }
        status = .checking
        updater.checkForUpdatesInBackground()
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if installerBusy {
            throw NSError(domain: "app.zagstore.desktop-installer-ui.updates", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Finish the active installer operation before checking for updates."])
        }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        availableVersion = item.displayVersionString
        status = .available
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        let reason = ((error as NSError).userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.intValue
        availableVersion = nil
        status = .noUpdate(reason: reason)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        if let failure = error as NSError? {
            // No-update and user-cancelled installation are normal outcomes.
            if failure.domain == SUSparkleErrorDomain && failure.code == 1001 {
                if status == .checking || status == .unchecked {
                    status = .noUpdate(reason: (failure.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.intValue)
                }
            } else if failure.domain == SUSparkleErrorDomain && failure.code == 4007 {
                if status == .checking { status = .unchecked }
            } else {
                availableVersion = nil
                status = .failed
            }
        } else if status == .checking {
            // A completed cycle without an explicit result is not "up-to-date".
            status = .unchecked
        }
    }
}

struct InstallerUpdateSettingsView: View {
    @ObservedObject var updates: InstallerUpdates
    @ObservedObject var installer: InstallerController
    @State private var automaticChecks: Bool
    @State private var automaticDownloads: Bool

    init(updates: InstallerUpdates, installer: InstallerController) {
        self.updates = updates
        self.installer = installer
        _automaticChecks = State(initialValue: updates.updater?.automaticallyChecksForUpdates ?? true)
        _automaticDownloads = State(initialValue: updates.updater?.automaticallyDownloadsUpdates ?? false)
    }

    var body: some View {
        Form {
            Section("zLoader Updates") {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Development")
                LabeledContent("Channel", value: "Beta")
                Toggle("Automatically check for updates", isOn: $automaticChecks)
                    .disabled(!updates.configured)
                    .onChange(of: automaticChecks) { _, value in
                        updates.updater?.automaticallyChecksForUpdates = value
                    }
                Toggle("Automatically download updates", isOn: $automaticDownloads)
                    .disabled(!updates.configured || !automaticChecks)
                    .onChange(of: automaticDownloads) { _, value in
                        updates.updater?.automaticallyDownloadsUpdates = value
                    }
                LabeledContent("Status", value: updates.status.title)
                Button("Check for Updates Now") {
                    updates.checkNow(installerBusy: installer.busy)
                }
                .disabled(!updates.canRequestCheck(installerBusy: installer.busy))
            }
            if !updates.configured {
                Section {
                    Label("Signed desktop updates are being prepared. Update checks are unavailable in this development build.", systemImage: "lock.shield")
                        .foregroundStyle(.secondary)
                }
            }
            Text("Desktop updates are independent of Zag Store for iOS. Update installation is not enabled during development.")
                .foregroundStyle(.secondary)
                .font(.footnote)
        }
        .formStyle(.grouped)
        .frame(width: 510, height: 350)
    }
}
