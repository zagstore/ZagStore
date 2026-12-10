import Foundation
import SwiftUI
import Sparkle

// BEGIN DESKTOP UPDATE STATUS MODEL
enum DesktopUpdateStatus: Equatable {
    case unavailable, unchecked, checking, current, available, noCompatibleUpdate, failed

    var title: String {
        switch self {
        case .unavailable: return "Update checks coming soon."
        case .unchecked: return "Check for Zag Loader updates."
        case .checking: return "Checking for updates…"
        case .current: return "Up-to-date."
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
enum DesktopUpdatePreview: String {
    case current, available, failed, incompatible

    static func from(arguments: [String], configured: Bool) -> Self? {
        guard !configured else { return nil }
        let prefix = "--zloader-update-preview="
        let options = arguments.filter { $0.hasPrefix(prefix) }
        guard options.count == 1, let option = options.first else { return nil }
        return Self(rawValue: String(option.dropFirst(prefix.count)))
    }

    var result: DesktopUpdateStatus {
        switch self {
        case .current: return .current
        case .available: return .available
        case .failed: return .failed
        case .incompatible: return .noCompatibleUpdate
        }
    }
}
enum DesktopUpdatePolicy {
    // Public downloads are architecture-specific. Never consult the private
    // rehearsal feed or the other architecture's public feed in this mode.
    static var publicStableFeedURL: String {
        #if arch(arm64)
        return "https://zagloader.zagstore.app/updates/stable/arm64/appcast.xml"
        #elseif arch(x86_64)
        return "https://zagloader.zagstore.app/updates/stable/x86_64/appcast.xml"
        #else
        #error("Unsupported Zag Loader architecture")
        #endif
    }

    static func permitsPublicStable(enabled: Bool, validKey: Bool, signedFeed: Bool,
                                    verifyBeforeExtraction: Bool, feed: URL?) -> Bool {
        enabled && validKey && signedFeed && verifyBeforeExtraction &&
            feed?.absoluteString == publicStableFeedURL
    }

    static func releaseChannel(feed: URL?) -> String? {
        guard let feed, feed.scheme == "https",
              feed.host == "zloader.zagstore.app", feed.port == nil,
              feed.user == nil, feed.password == nil,
              feed.query == nil, feed.fragment == nil else { return nil }
        switch feed.path {
        case "/updates/beta/appcast.xml": return "Beta"
        case "/updates/stable/appcast.xml": return "Stable"
        default: return nil
        }
    }

    static func permitsPrivate(enabled: Bool, validKey: Bool, signedFeed: Bool,
                               verifyBeforeExtraction: Bool, feed: URL?) -> Bool {
        guard enabled, validKey, signedFeed, verifyBeforeExtraction, let feed else { return false }
        return feed.absoluteString == "https://zloader.zagstore.app/updates/private-test/installer-appcast.xml"
    }

    static func permitsLaunchPreview(enabled: Bool, validKey: Bool, signedFeed: Bool,
                                     verifyBeforeExtraction: Bool, feed: URL?) -> Bool {
        enabled && validKey && signedFeed && verifyBeforeExtraction &&
        feed?.absoluteString == "https://zloader.zagstore.app/updates/private-test/launch-appcast.xml"
    }

    static func permitsRelease(enabled: Bool, validKey: Bool, signedFeed: Bool,
                               verifyBeforeExtraction: Bool, feed: URL?) -> Bool {
        enabled && validKey && signedFeed && verifyBeforeExtraction && releaseChannel(feed: feed) != nil
    }
}
// END DESKTOP UPDATE STATUS MODEL

/// The desktop appcast and trust key are independent of Zag Store for iOS.
/// Only explicitly configured signed private or release builds contact an update feed.
@MainActor
final class InstallerUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var updateSessionActive = false
    @Published private(set) var automaticChecks = false
    @Published private(set) var automaticDownloads = false
    @Published private(set) var status: DesktopUpdateStatus = .unavailable
    @Published private(set) var availableVersion: String?
    @Published var showingUnavailable = false
    @Published var showingPreviewUpdate = false
    @Published private(set) var lastCheckedAt: Date?
    let configured: Bool
    let channelTitle: String
    let preview: DesktopUpdatePreview?
    private var previewTask: Task<Void, Never>?
    private var controller: SPUStandardUpdaterController?
    private var launchedCheck = false
    private var installerBusy = false
    private var launchCheckRequested = false
    // The old development candidate explicitly disabled automatic checks under
    // this same bundle ID. Don't inherit that stale Sparkle preference.
    private static let automaticChecksPreference = "zLoader.automaticUpdateChecks.v1"

    override init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let enabled = info["ZagUpdatesReady"] as? Bool == true
        let publicKey = info["SUPublicEDKey"] as? String ?? ""
        let feed = URL(string: info["SUFeedURL"] as? String ?? "")
        let validKey = Data(base64Encoded: publicKey)?.count == 32
        let signedFeed = info["SURequireSignedFeed"] as? Bool == true
        let verifyBeforeExtraction = info["SUVerifyUpdateBeforeExtraction"] as? Bool == true
        #if ZLOADER_UPDATE_HARNESS
        // Only the separately compiled, credential-free test application may
        // use a signed feed over loopback. Production keeps HTTPS mandatory.
        let isolatedLoopback = ["app.zagstore.zloader.update-harness", "app.zagstore.zloader.recovery-harness"].contains(Bundle.main.bundleIdentifier ?? "")
            && signedFeed && verifyBeforeExtraction
            && feed?.scheme == "http" && feed?.host == "127.0.0.1"
            && feed?.port != nil && feed?.path == "/appcast.xml"
            && feed?.user == nil && feed?.password == nil
        let ready = enabled && validKey && isolatedLoopback
        #elseif ZLOADER_FULL_UPDATE_TEST
        let isolatedLoopback = Bundle.main.bundleIdentifier == "app.zagstore.zloader.full-update-test"
            && feed?.scheme == "http" && feed?.host == "127.0.0.1"
            && feed?.port != nil && feed?.path == "/appcast.xml"
            && feed?.user == nil && feed?.password == nil
            && info["SURequireSignedFeed"] as? Bool == true
            && info["SUVerifyUpdateBeforeExtraction"] as? Bool == true
        // The full test binary also accepts exactly one dedicated HTTPS test feed.
        // Its separate bundle identity and disabled device/Apple ID workflows remain mandatory.
        let isolatedHTTPS = Bundle.main.bundleIdentifier == "app.zagstore.zloader.full-update-test"
            && feed?.scheme == "https" && feed?.host == "zloader.zagstore.app"
            && feed?.port == nil && feed?.path == "/updates/private-test/appcast.xml"
            && feed?.user == nil && feed?.password == nil
            && feed?.query == nil && feed?.fragment == nil
            && signedFeed && verifyBeforeExtraction
        let ready = enabled && validKey && (isolatedLoopback || isolatedHTTPS)
        #elseif ZLOADER_LAUNCH_CANDIDATE
        let publicStable = info["ZagPublicUpdates"] as? Bool == true
        let permitted = publicStable
            ? DesktopUpdatePolicy.permitsPublicStable(enabled: enabled, validKey: validKey,
                signedFeed: signedFeed, verifyBeforeExtraction: verifyBeforeExtraction, feed: feed)
            : DesktopUpdatePolicy.permitsLaunchPreview(enabled: enabled, validKey: validKey,
                signedFeed: signedFeed, verifyBeforeExtraction: verifyBeforeExtraction, feed: feed)
        let ready = permitted
            && Bundle.main.bundleIdentifier == "app.zagstore.installer"
            && info["ZagLaunchPreview"] as? Bool == true
            && info["ZagNativeInstallDevelopment"] as? Bool == true
        #elseif ZLOADER_PRIVATE_UPDATES
        let ready = DesktopUpdatePolicy.permitsPrivate(enabled: enabled, validKey: validKey,
            signedFeed: signedFeed, verifyBeforeExtraction: verifyBeforeExtraction, feed: feed)
            && Bundle.main.bundleIdentifier == "app.zagstore.installer"
            && info["ZagPrivateDesktopUpdates"] as? Bool == true
            && info["ZagNativeInstallDevelopment"] as? Bool == true
        #else
        let ready = DesktopUpdatePolicy.permitsRelease(enabled: enabled, validKey: validKey,
            signedFeed: signedFeed, verifyBeforeExtraction: verifyBeforeExtraction, feed: feed)
            && Bundle.main.bundleIdentifier == "app.zagstore.installer"
        #endif
        configured = ready
        #if ZLOADER_LAUNCH_CANDIDATE
        channelTitle = ready ? (publicStable ? "Stable" : "Launch Preview") : "Development"
        #elseif ZLOADER_PRIVATE_UPDATES
        channelTitle = ready ? "Private Beta" : "Development"
        #else
        channelTitle = ready ? (DesktopUpdatePolicy.releaseChannel(feed: feed)
            ?? (feed?.scheme == "https" ? "Private HTTPS test" : "Local test")) : "Development"
        #endif
        preview = DesktopUpdatePreview.from(arguments: ProcessInfo.processInfo.arguments, configured: ready)
        super.init()
        if preview != nil { status = .unchecked }
        if configured {
            status = .unchecked
            let updater = SPUStandardUpdaterController(
                startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
            )
            controller = updater
            updater.updater.publisher(for: \.canCheckForUpdates)
                .assign(to: &$canCheckForUpdates)
            updater.updater.publisher(for: \.sessionInProgress)
                .removeDuplicates()
                .assign(to: &$updateSessionActive)
            updater.updater.publisher(for: \.automaticallyChecksForUpdates)
                .assign(to: &$automaticChecks)
            updater.updater.publisher(for: \.automaticallyDownloadsUpdates)
                .assign(to: &$automaticDownloads)
            // Use an app-owned preference so a development build's old
            // Sparkle defaults cannot silently disable the new launch channel.
            // A choice made in the current Settings UI remains authoritative.
            #if ZLOADER_UPDATE_HARNESS || ZLOADER_FULL_UPDATE_TEST
            updater.startUpdater()
            #else
            let preference = UserDefaults.standard.object(forKey: Self.automaticChecksPreference) as? Bool ?? true
            updater.updater.automaticallyChecksForUpdates = preference
            updater.startUpdater()
            if preference {
                checkOnLaunchIfAllowed(installerBusy: false)
            }
            #endif
        }
    }

    var updater: SPUUpdater? { controller?.updater }

    // Read the live Sparkle property at the operation boundary, not a stale view flag.
    var blocksInstallerOperation: Bool { updater?.sessionInProgress == true }

    func setAutomaticChecks(_ enabled: Bool) {
        guard let updater else { return }
        UserDefaults.standard.set(enabled, forKey: Self.automaticChecksPreference)
        updater.automaticallyChecksForUpdates = enabled
        if enabled { checkOnLaunchIfAllowed(installerBusy: installerBusy) }
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        updater?.automaticallyDownloadsUpdates = enabled
    }

    func canRequestCheck(installerBusy: Bool) -> Bool {
        !installerBusy && status != .checking && (!configured || canCheckForUpdates)
    }

    func checkNow(installerBusy: Bool) {
        guard canRequestCheck(installerBusy: installerBusy) else { return }
        if let preview {
            if status == .available {
                showingPreviewUpdate = true
                return
            }
            status = .checking
            availableVersion = nil
            previewTask?.cancel()
            previewTask = Task { [weak self] in
                do {
                    try await Task.sleep(nanoseconds: 700_000_000)
                    guard let self, !Task.isCancelled else { return }
                    self.status = preview.result
                    self.lastCheckedAt = Date()
                    self.availableVersion = preview == .available ? "0.2.1 (9) · Preview" : nil
                } catch {}
            }
            return
        }
        guard configured else {
            showingUnavailable = true
            return
        }
        // Sparkle also allows bringing an existing update dialog to the front.
        // Do not erase a known result or leave a false checking state in that case.
        if updater?.sessionInProgress != true {
            status = .checking
            availableVersion = nil
        }
        controller?.checkForUpdates(nil)
    }

    func setInstallerBusy(_ busy: Bool) {
        installerBusy = busy
        if busy && preview != nil && status == .checking {
            previewTask?.cancel()
            status = .unchecked
        }
    }

    var statusDetail: String {
        if let availableVersion { return DesktopLanguage.copy("Version {0} is available.", arguments: [String(describing: availableVersion)]) }
        if let lastCheckedAt {
            return DesktopLanguage.copy("Last checked {0}", arguments: [String(describing: lastCheckedAt.formatted(date: .abbreviated, time: .shortened))])
        }
        return status.title
    }

    func resetPreview() {
        guard preview != nil else { return }
        previewTask?.cancel()
        lastCheckedAt = nil
        availableVersion = nil
        status = .unchecked
    }

    func checkOnLaunchIfAllowed(installerBusy: Bool) {
        self.installerBusy = installerBusy
        guard !launchedCheck, !installerBusy, let updater = controller?.updater,
              updater.automaticallyChecksForUpdates else { return }
        // An active Sparkle session alone does not prove a feed check occurred.
        // Its delegate will mark the launch check when the real check begins.
        guard !launchCheckRequested, !updater.sessionInProgress else { return }
        launchCheckRequested = true
        status = .checking
        // Native standard driver presents an available update; no "up to date"
        // modal on an automatic check. Install & Relaunch stays in Sparkle.
        updater.checkForUpdatesInBackground()
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        #if ZLOADER_LAUNCH_CANDIDATE
        if configured && Bundle.main.infoDictionary?["ZagPublicUpdates"] as? Bool == true {
            // Ignore stale Sparkle UserDefaults from private development builds.
            return DesktopUpdatePolicy.publicStableFeedURL
        }
        #endif
        return nil
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if installerBusy {
            throw NSError(domain: "app.zagstore.desktop-installer-ui.updates", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Finish the active installer operation before checking for updates."])
        }
        launchedCheck = true
        launchCheckRequested = false
        status = .checking
        availableVersion = nil
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        lastCheckedAt = Date()
        availableVersion = item.displayVersionString
        status = .available
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        let reason = ((error as NSError).userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.intValue
        lastCheckedAt = Date()
        availableVersion = nil
        status = .noUpdate(reason: reason)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        launchCheckRequested = false
        if let failure = error as NSError? {
            // No-update and user-cancelled installation are normal outcomes.
            if failure.domain == "app.zagstore.desktop-installer-ui.updates" && failure.code == 1 {
                // An intentionally deferred check is not a network or signature failure.
                if status == .checking { status = .unchecked }
            } else if failure.domain == SUSparkleErrorDomain && failure.code == 1001 {
                if status == .checking || status == .unchecked {
                    lastCheckedAt = Date()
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

    @AppStorage(DesktopLanguage.preferenceKey) private var translationLanguagePreference = DesktopLanguage.en.rawValue
    @AppStorage(DesktopLanguage.revisionKey) private var translationRevision = 0
    var body: some View {
        let _ = translationLanguagePreference
        let _ = translationRevision
        Form {
            Section(DesktopLanguage.copy("Zag Loader Updates")) {
                LabeledContent(DesktopLanguage.copy("Version"), value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? DesktopLanguage.copy("Development"))
                LabeledContent(DesktopLanguage.copy("Channel"), value: DesktopLanguage.copy(updates.channelTitle))
                Toggle(DesktopLanguage.copy("Automatically check for updates"), isOn: Binding(
                    get: { updates.automaticChecks }, set: { updates.setAutomaticChecks($0) }))
                    .disabled(!updates.configured || installer.busy || updates.updateSessionActive)
                Toggle(DesktopLanguage.copy("Automatically download updates"), isOn: Binding(
                    get: { updates.automaticDownloads }, set: { updates.setAutomaticDownloads($0) }))
                    .disabled(!updates.configured || !updates.automaticChecks || installer.busy || updates.updateSessionActive)
                LabeledContent(DesktopLanguage.copy("Status"), value: DesktopLanguage.copy(updates.status.title))
                if let lastCheckedAt = updates.lastCheckedAt {
                    LabeledContent(updates.preview == nil ? DesktopLanguage.copy("Last checked") : DesktopLanguage.copy("Last preview check"),
                                   value: lastCheckedAt.formatted(date: .abbreviated, time: .shortened))
                }
                if updates.preview != nil {
                    Button(DesktopLanguage.copy("Reset update preview")) { updates.resetPreview() }
                        .disabled(installer.busy)
                }
                Button(DesktopLanguage.copy("Check for Updates Now")) {
                    updates.checkNow(installerBusy: installer.busy)
                }
                .disabled(!updates.canRequestCheck(installerBusy: installer.busy))
            }
            if !updates.configured {
                Section {
                    Label(updates.preview != nil
                          ? DesktopLanguage.copy("Offline update preview. All results are simulated; no server is contacted.")
                          : DesktopLanguage.copy("Signed desktop updates are being prepared. Update checks are unavailable in this development build."), systemImage: "lock.shield")
                        .foregroundStyle(.secondary)
                }
            }
            Text(updates.configured
                 ? DesktopLanguage.copy("Desktop updates are independent of Zag Store for iOS. Installer operations are paused during active update sessions.")
                 : DesktopLanguage.copy("Desktop updates are independent of Zag Store for iOS. Update installation is not enabled during development."))
                .foregroundStyle(.secondary)
                .font(.footnote)
        }
        .formStyle(.grouped)
        .frame(width: 510, height: 350)
    }
}
