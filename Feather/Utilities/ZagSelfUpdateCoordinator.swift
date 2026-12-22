import Foundation
import UIKit
import Combine
import CryptoKit
import CoreData
import IDeviceSwift
import Network

// MARK: - Self-update structural profile continuity
// Read only fields relevant to self-replacement, not certificate presentation
// metadata (e.g. DER-Encoded-Profile, AppIDName, TimeToLive). As before,
// this preflight is structural, not a substitute for CMS/iOS installation trust.
struct ZagSelfUpdateProfileContinuity {
    let team: String
    let expiration: Date
    let grants: [String: Any]

    enum Failure: LocalizedError {
        case unreadable(String), team, expired, appID, groups, mode
        var errorDescription: String? {
            switch self {
            case .unreadable(let role): return "Cannot read the \(role) provisioning profile's required identity fields."
            case .team: return ZagAppLanguage.localized("The signed executable and provisioning teams do not match the installed team.")
            case .expired: return ZagAppLanguage.localized("The update provisioning profile has expired.")
            case .appID: return "The provisioning profile does not authorize the existing signed application identifier."
            case .groups: return ZagAppLanguage.localized("The provisioning profiles do not authorize the signed keychain groups, or the update would lose existing keychain access.")
            case .mode: return ZagAppLanguage.localized("The update would change the signing development/distribution mode.")
            }
        }
    }

    init(plist: [String: Any], role: String) throws {
        guard let teams = plist["TeamIdentifier"] as? [String], teams.count == 1,
              let team = teams.first, !team.isEmpty,
              let expiration = plist["ExpirationDate"] as? Date,
              let grants = plist["Entitlements"] as? [String: Any],
              let appID = grants["application-identifier"] as? String, !appID.isEmpty else {
            throw Failure.unreadable(role)
        }
        self.team = team; self.expiration = expiration; self.grants = grants
    }

    static func allows(_ pattern: String, _ claim: String) -> Bool {
        if pattern == claim { return true }
        guard pattern.hasSuffix(".*"), pattern.filter({ $0 == "*" }).count == 1,
              !claim.contains("*") else { return false }
        let prefix = String(pattern.dropLast())
        return claim.hasPrefix(prefix) && claim.count > prefix.count
    }

    static func validate(installed: Self, replacement: Self,
                         original: [String: Any], candidate: [String: Any],
                         bundleID: String, now: Date = Date()) throws {
        let teamKey = "com.apple.developer.team-identifier"
        let appKey = "application-identifier"
        guard installed.team == replacement.team,
              original[teamKey] as? String == installed.team,
              candidate[teamKey] as? String == installed.team,
              installed.grants[teamKey] as? String == installed.team,
              replacement.grants[teamKey] as? String == installed.team else { throw Failure.team }
        guard replacement.expiration > now else { throw Failure.expired }
        guard let id = original[appKey] as? String,
              !id.contains("*"), id.hasSuffix("." + bundleID),
              id.count > bundleID.count + 1,
              candidate[appKey] as? String == id,
              let oldPattern = installed.grants[appKey] as? String,
              let newPattern = replacement.grants[appKey] as? String,
              allows(oldPattern, id), allows(newPattern, id) else { throw Failure.appID }
        guard let oldGroups = original["keychain-access-groups"] as? [String],
              let newGroups = candidate["keychain-access-groups"] as? [String],
              let oldGrant = installed.grants["keychain-access-groups"] as? [String],
              let newGrant = replacement.grants["keychain-access-groups"] as? [String],
              oldGroups.allSatisfy({ g in oldGrant.contains { allows($0, g) } }),
              newGroups.allSatisfy({ g in newGrant.contains { allows($0, g) } }),
              oldGroups.allSatisfy({ g in newGroups.contains(g) ||
                  (g == installed.team + ".*" && newGroups.contains(installed.team + "." + bundleID)) })
        else { throw Failure.groups }
        // Preserve the existing signed mode and require both profiles to grant it.
        guard let debug = original["get-task-allow"] as? Bool,
              candidate["get-task-allow"] as? Bool == debug,
              (installed.grants["get-task-allow"] as? Bool ?? false) == debug,
              (replacement.grants["get-task-allow"] as? Bool ?? false) == debug else { throw Failure.mode }
    }
}

/// Self-update preparation and launch reconciliation.
/// Installation is intentionally not invoked until in-place RPPairing replacement
/// has been validated on a test device.
@MainActor
final class ZagSelfUpdateCoordinator: ObservableObject {
    static let shared = ZagSelfUpdateCoordinator()

    struct Release: Decodable {
        let version: String
        let build: String
        let bundleIdentifier: String
        let ipaURL: URL
        let sha256: String
        let minimumIOSVersion: String?
        let releaseNotes: String?
        // Set by validated discovery, never decoded from an unsigned extra field.
        var authenticatedChannel: UpdateChannel? = nil
        private enum CodingKeys: String, CodingKey {
            case version, build, bundleIdentifier, ipaURL, sha256, minimumIOSVersion, releaseNotes
        }
    }

    // Stable is the default (defaultPreference, stored as "off"); Beta and
    // Nightly are opt-in. See ZagUpdateChannelPreference for the one-time
    // move of existing Beta installations to Stable.
    enum UpdateChannel: String, CaseIterable {
        case stable, beta, nightly

        static let preferenceKey = ZagUpdateChannelPreference.key
        /// The channel until the person picks one ("off" is Stable). An
        /// explicit choice is stored and always kept.
        static let defaultPreference = ZagUpdateChannelPreference.defaultValue

        static var selected: Self {
            Self(rawValue: ZagUpdateChannelPreference.stored()) ?? .stable
        }

        var manifestURL: URL {
            URL(string: "https://raw.githubusercontent.com/zagorskey/zag-store-releases/main/releases/\(rawValue).json")!
        }

        /// Authenticated v2 channel metadata. Every channel is discovered only
        /// through signed metadata; the unsigned v1 `manifestURL` is not used by
        /// channel checks. A channel without a published manifest reports
        /// "No release published".
        var authenticatedV2ManifestURL: URL? {
            URL(string: "https://raw.githubusercontent.com/zagorskey/zag-store-releases/main/releases/v2/\(rawValue).json")
        }
    }

    // Unchanged service: the beta replay history of existing installations
    // must carry over. Each channel keeps its own highest accepted sequence.
    private let betaV2RollbackStore = ZagUpdateRollbackStore(
        service: "app.zagstore.ios.update-metadata-v2.production-beta"
    )
    private let stableV2RollbackStore = ZagUpdateRollbackStore(
        service: "app.zagstore.ios.update-metadata-v2.production-stable"
    )
    private let nightlyV2RollbackStore = ZagUpdateRollbackStore(
        service: "app.zagstore.ios.update-metadata-v2.production-nightly"
    )

    // Separate rollback history: two different signed artifacts
    // must never share the same channel's payload-digest record.
    private let vpnV2RollbackStore = ZagUpdateRollbackStore(
        service: "app.zagstore.ios.update-metadata-v2.production-vpn"
    )
    private let containersV2RollbackStore = ZagUpdateRollbackStore(
        service: "app.zagstore.ios.update-metadata-v2.production-containers"
    )
    private let containersVPNV2RollbackStore = ZagUpdateRollbackStore(
        service: "app.zagstore.ios.update-metadata-v2.production-containers-vpn"
    )

    /// This installation's configuration suffix ("", "-vpn", "-containers",
    /// "-containers-vpn"): an update keeps the same configuration.
    private var installedEditionSuffix: String {
        ZagInstalledEdition.suffix(containers: ZagInstalledEdition.includesContainers,
                                   vpn: ZagVPNController.isAvailable)
    }

    private func companionRollbackStore(for suffix: String) -> ZagUpdateRollbackStore {
        switch suffix {
        case "-containers": return containersV2RollbackStore
        case "-containers-vpn": return containersVPNV2RollbackStore
        default: return vpnV2RollbackStore
        }
    }

    private func rollbackStore(for channel: UpdateChannel) -> ZagUpdateRollbackStore {
        switch channel {
        case .stable: return stableV2RollbackStore
        case .beta: return betaV2RollbackStore
        case .nightly: return nightlyV2RollbackStore
        }
    }

    /// Signed discovery for the selected channel; a missing manifest is
    /// "not published", never a fallback to unsigned metadata.
    private func checkSignedChannel(_ channel: UpdateChannel) async throws -> Release? {
        guard let endpoint = channel.authenticatedV2ManifestURL else { throw UpdateError.channelNotPublished }
        do {
            return try await checkAuthenticatedV2Channel(
                endpoint: endpoint, channel: channel, rollbackStore: rollbackStore(for: channel)
            )
        } catch ZagUpdateV2Discovery.DiscoveryError.httpStatus(404) {
            throw UpdateError.channelNotPublished
        }
    }

    func checkForSelectedChannel() async throws -> Release? {
        let channel = UpdateChannel.selected
        do {
            return try await checkSignedChannel(channel)
        } catch {
            // A failed check confirms nothing.
            if channel == UpdateChannel.selected { upToDateChannel = nil }
            throw error
        }
    }

    /// Authenticated discovery for a future v2 channel cutover. This method
    /// does not alter the current v1 discovery path or authorize installation.
    func checkAuthenticatedV2Channel(
        endpoint: URL,
        channel: UpdateChannel,
        rollbackStore: ZagUpdateRollbackStore
    ) async throws -> Release? {
        let generation = checkGeneration
        let payload = try await ZagUpdateV2Discovery.fetchVerified(
            from: endpoint,
            channel: channel.rawValue,
            trustedKeys: ZagUpdateTrustStore.productionKeys,
            store: rollbackStore
        )
        guard let ipaURL = URL(string: payload.ipaURL) else {
            throw UpdateError.invalidRelease
        }
        var release = Release(
            version: payload.version,
            build: payload.build,
            bundleIdentifier: canonicalReleaseBundleID,
            ipaURL: ipaURL,
            sha256: payload.sha256,
            minimumIOSVersion: payload.minimumIOSVersion,
            releaseNotes: payload.releaseNotes,
            authenticatedChannel: channel
        )
        let versionOrder = currentVersion.compare(release.version, options: .numeric)
        let buildOrder = currentBuild.compare(release.build, options: .numeric)
        let newer = versionOrder == .orderedAscending ||
            (versionOrder == .orderedSame && buildOrder == .orderedAscending)
        let editionSuffix = installedEditionSuffix
        if newer && !editionSuffix.isEmpty {
            guard generation == checkGeneration,
                  channel == UpdateChannel.selected else {
                throw CancellationError()
            }

            let companion: ZagUpdateMetadataV2.Payload
            do {
                companion = try await ZagUpdateV2Discovery
                    .fetchVerifiedCompanion(
                        primary: payload,
                        suffix: editionSuffix,
                        store: companionRollbackStore(for: editionSuffix)
                    )
            } catch ZagUpdateV2Discovery.DiscoveryError.httpStatus(404) {
                throw editionSuffix == "-vpn" ? UpdateError.vpnEditionNotPublished : UpdateError.containersEditionNotPublished
            }

            guard let vpnURL = URL(string: companion.ipaURL) else {
                throw UpdateError.invalidRelease
            }

            release = Release(
                version: companion.version,
                build: companion.build,
                bundleIdentifier: canonicalReleaseBundleID,
                ipaURL: vpnURL,
                sha256: companion.sha256,
                minimumIOSVersion: companion.minimumIOSVersion,
                releaseNotes: companion.releaseNotes,
                authenticatedChannel: channel
            )
        }

        let result: Release? = newer ? release : nil
        guard generation == checkGeneration, channel == UpdateChannel.selected else {
            throw CancellationError()
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let expires = formatter.date(from: payload.expiresAt),
              Date() < expires else {
            throw ZagUpdateMetadataV2.ValidationError.expired
        }
        verifiedExpiry[channel] = expires

        availableRelease = result
        upToDateChannel = result == nil ? channel : nil
        return result
    }

    struct PendingInstallation: Codable {
        let version: String
        let build: String
        let bundleIdentifier: String
        let startedAt: Date
        // Optional to preserve decoding of pending records created by older builds.
        let originatingBuild: String?
        // Hash of the signed candidate executable, not merely its version label.
        let expectedExecutableSHA256: String?
        // A candidate identical to the original executable cannot prove replacement.
        let originatingExecutableSHA256: String?
        // Optional for backward compatibility; unknown legacy channels do not
        // produce a post-update channel announcement.
        var releaseChannel: String? = nil
        var originatingVersion: String? = nil
        /// The release's own What's New from its signed notes, kept for More
        /// Details after the update. Shown only once the record is verified.
        var whatsNew: String? = nil
        /// Set only when next-launch verification finalises the record; see
        /// `ZagInstalledRelease.installationDate`.
        var installedAt: Date? = nil
        /// The native Apple ID inventory entry that holds this update's signed
        /// profiles, confirmed once the new executable is verified running.
        var nativeEntryUUID: String? = nil
    }

    enum UpdateError: LocalizedError {
        case invalidRelease
        case incompatibleBundleIdentifier
        /// The update has no Zag VPN extension, but this installation runs Zag VPN.
        case wouldRemoveZagVPN
        case vpnEditionNotPublished
        case vpnSigningCapabilityMissing
        /// The update has no Containers runtime, but this installation includes Containers.
        case wouldRemoveContainers
        case containersEditionNotPublished
        case containersSigningCapabilityMissing
        case insecureDownload
        case checksumMismatch
        case noUpdateAvailable
        case signedIdentityMismatch
        case pairingUnavailable
        case installationAlreadyRunning
        case downloadAlreadyRunning
        case unsupportedIOSVersion
        case incompatibleSigningTeam
        case channelNotPublished
        case keychainContinuityMismatch
        case previousAttemptUnverified
        case incompatibleDeviceFamily

        var errorDescription: String? {
            switch self {
            case .incompatibleDeviceFamily: return ZagAppLanguage.localized("This update is built for a different device type (iPhone or iPad) and would not run natively on this device.")
            case .previousAttemptUnverified: return ZagAppLanguage.localized("A previous update attempt has not been confirmed yet. Reopen Zag Store to verify it, or clear it in Zag Store Update and try again.")
            case .keychainContinuityMismatch: return ZagAppLanguage.localized("The signed update would lose access to Zag Store's saved keychain data. Sign it with a certificate from the same team as the installed app.")
            case .invalidRelease: return ZagAppLanguage.localized("The release metadata is incomplete or invalid.")
            case .channelNotPublished: return ZagAppLanguage.localized("No release manifest has been published for this channel yet.")
            case .incompatibleBundleIdentifier: return ZagAppLanguage.localized("The update does not match this Zag Store installation.")
            case .vpnEditionNotPublished:
                return ZagAppLanguage.localized("The Zag VPN edition of this update isn't available yet. Your current installation will be preserved.")
            case .vpnSigningCapabilityMissing:
                return ZagAppLanguage.localized("The selected signing identity cannot preserve Zag VPN. Choose a compatible certificate.")
            case .wouldRemoveZagVPN: return ZagAppLanguage.localized("This update doesn't include Zag VPN, which this installation uses. Install the Zag VPN edition of this release instead.")
            case .containersEditionNotPublished:
                return ZagAppLanguage.localized("The Containers edition of this update isn't available yet. Your current installation will be preserved.")
            case .containersSigningCapabilityMissing:
                return ZagAppLanguage.localized("The selected signing identity cannot preserve Containers. Choose a development certificate whose profile includes the Containers App Group.")
            case .wouldRemoveContainers: return ZagAppLanguage.localized("This update doesn't include Containers, which this installation uses. Install the Containers edition of this release instead.")
            case .insecureDownload: return ZagAppLanguage.localized("Zag Store updates require HTTPS downloads.")
            case .checksumMismatch: return ZagAppLanguage.localized("The downloaded IPA failed its SHA-256 verification.")
            case .noUpdateAvailable: return ZagAppLanguage.localized("This Zag Store version is already up to date.")
            case .signedIdentityMismatch: return ZagAppLanguage.localized("The signed update does not match the current Zag Store identity and version.")
            case .pairingUnavailable: return ZagAppLanguage.localized("RPPairing must be configured before installing this update.")
            case .downloadAlreadyRunning: return ZagAppLanguage.localized("An update download is already running. Wait for it to finish, then try again.")
            case .installationAlreadyRunning: return "Another RPPairing installation is already running."
            case .unsupportedIOSVersion: return ZagAppLanguage.localized("This release requires a newer version of iOS.")
            case .incompatibleSigningTeam: return ZagAppLanguage.localized("The update is signed by a different team. In-place replacement may not preserve app data.")
            }
        }
    }

    // Discovery only: never download, sign, or install without user action.
    @Published private(set) var automaticCheckStatus = "Waiting for update check"
    static let automaticChecksKey = "ZagStore.updatePreferences.automaticChecks.v1"
    static let automaticWiFiDownloadKey = "ZagStore.updatePreferences.wifiDownload.v1"
    @Published private(set) var automaticDownloadStatus = "Not downloaded"
    private var wifiMonitor: NWPathMonitor?
    private var wifiAvailable = false
    @Published private(set) var handoffState: ZagUpdateHandoffState = .none
    @Published private(set) var preparationState: ZagUpdatePreparationState = .idle
    @Published private(set) var userUpdateInProgress = false
    private var userUpdateGeneration: Int?
    private var handoffInProgress = false

    func beginUserUpdateOperation() -> Bool {
        guard !userUpdateInProgress, !downloadInProgress, pendingInstallation == nil else { return false }
        userUpdateInProgress = true
        userUpdateGeneration = checkGeneration
        preparationState = .idle
        return true
    }

    func finishUserUpdateOperation() {
        userUpdateInProgress = false
        userUpdateGeneration = nil
        preparationState = .idle
    }
    private var activeDownloadToken: UUID?
    private var downloadInProgress = false
    private var downloadedReleaseIdentity: String?

    private func releaseIdentity(_ release: Release) -> String {
        [release.version, release.build, release.sha256.lowercased()].joined(separator: "|")
    }

    private func downloadOnWiFiIfEnabled(_ release: Release) async {
        guard UserDefaults.standard.bool(forKey: Self.automaticWiFiDownloadKey),
              wifiAvailable, !downloadInProgress, !userUpdateInProgress, pendingInstallation == nil else { return }
        let identity = releaseIdentity(release)
        guard downloadedReleaseIdentity != identity else { return }
        let generation = checkGeneration
        downloadInProgress = true
        automaticDownloadStatus = "Downloading on Wi-Fi…"
        defer { downloadInProgress = false }
        do {
            let configuration = URLSessionConfiguration.default
            configuration.allowsCellularAccess = false
            configuration.waitsForConnectivity = false
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            let staged = try await downloadVerifiedIPA(release, session: session)
            guard wifiAvailable else {
                try? FileManager.default.removeItem(at: staged)
                throw UpdateError.invalidRelease
            }
            preparedIPA = staged
            downloadedReleaseIdentity = identity
            automaticDownloadStatus = "Downloaded and SHA-256 verified - ready to sign"
            preparationState = .idle
        } catch {
            guard generation == checkGeneration else { return }
            automaticDownloadStatus = "Wi-Fi download failed: " + error.localizedDescription
            preparationState = .idle
        }
    }
    private enum DiscoveryOutcome {
        case verified(Release?, expires: Date)
        case unpublished
        case failed(String)
    }

    private struct CachedDiscovery {
        let outcome: DiscoveryOutcome
        let checkedAt: Date

        func isFresh(interval: TimeInterval, now: Date = Date()) -> Bool {
            let age = now.timeIntervalSince(checkedAt)
            guard age >= 0 else { return false }
            switch outcome {
            case .verified(_, let expires):
                return now < expires && age < interval
            case .unpublished:
                return age < 60
            case .failed:
                return age < 30
            }
        }
    }

    private var discoveryCache: [UpdateChannel: CachedDiscovery] = [:]
    private var verifiedExpiry: [UpdateChannel: Date] = [:]

    enum DiscoveryPresentation {
        case checking
        case unpublished
        case failed(String)
        case completed
    }

    @Published private(set) var discoveryPresentation:
        DiscoveryPresentation = .checking

    private let foregroundCheckInterval: TimeInterval = 300
    private var foregroundCheckRequested = false

    // In-memory only: every cold launch starts a new session.
    private var explicitlyCheckedChannels: Set<UpdateChannel> = []

    private var checkGeneration = 0
    private var automaticCheckInProgress = false
    private var foregroundObserver: NSObjectProtocol?
    private let automaticCheckInterval: TimeInterval = 60 * 60 * 6

    private func applyDiscovery(
        _ outcome: DiscoveryOutcome, channel: UpdateChannel
    ) {
        guard channel == UpdateChannel.selected else { return }

        switch outcome {
        case .verified(let release, _):
            availableRelease = release
            upToDateChannel = release == nil ? channel : nil
            discoveryPresentation = .completed
            if let release {
                automaticCheckStatus = "Update available: \\(release.version) (Build \\(release.build)) - \\(channel.rawValue.capitalized)"
            } else {
                automaticCheckStatus = "Up to date - \\(channel.rawValue.capitalized)"
            }
        case .unpublished:
            availableRelease = nil
            upToDateChannel = nil
            discoveryPresentation = .unpublished
            automaticCheckStatus = "No release published - \\(channel.rawValue.capitalized)"
        case .failed(let message):
            availableRelease = nil
            upToDateChannel = nil
            discoveryPresentation = .failed(message)
            automaticCheckStatus = "Update check failed: " + message
        }
    }

    func checkWhenOpeningUpdatePage() async {
        foregroundCheckRequested = true

        let channel = UpdateChannel.selected
        let firstVisit = !explicitlyCheckedChannels.contains(channel)

        await performDiscovery(
            foreground: true,
            force: firstVisit
        )

        guard channel == UpdateChannel.selected,
              let cached = discoveryCache[channel],
              cached.isFresh(interval: foregroundCheckInterval) else {
            return
        }

        explicitlyCheckedChannels.insert(channel)
    }

    func checkAutomatically(force: Bool = false) async {
        guard UserDefaults.standard.object(
            forKey: Self.automaticChecksKey
        ) as? Bool ?? true else { return }

        await performDiscovery(foreground: false, force: force)
    }

    private func performDiscovery(
        foreground: Bool, force: Bool = false
    ) async {
        guard !userUpdateInProgress,
              !downloadInProgress,
              pendingInstallation == nil else { return }

        let channel = UpdateChannel.selected
        let generation = checkGeneration
        let interval = foreground
            ? foregroundCheckInterval : automaticCheckInterval

        if automaticCheckInProgress {
            // Join the existing request rather than starting another.
            while automaticCheckInProgress {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }

            guard !Task.isCancelled,
                  generation == checkGeneration,
                  channel == UpdateChannel.selected else { return }

            await performDiscovery(foreground: foreground)
            return
        }

        if !force, let cached = discoveryCache[channel],
           cached.isFresh(interval: interval) {
            applyDiscovery(cached.outcome, channel: channel)
            return
        }

        automaticCheckInProgress = true
        discoveryPresentation = .checking
        automaticCheckStatus = "Checking for updates…"
        availableRelease = nil
        upToDateChannel = nil

        // An old prepared artifact must not be reused after fresh discovery.
        activeDownloadToken = nil
        discardPreparedIPA()
        downloadedReleaseIdentity = nil
        automaticDownloadStatus = "Not downloaded"

        defer { automaticCheckInProgress = false }

        let outcome: DiscoveryOutcome

        do {
            let release = try await checkSignedChannel(channel)

            guard generation == checkGeneration,
                  channel == UpdateChannel.selected,
                  let expires = verifiedExpiry[channel],
                  Date() < expires else { return }

            outcome = .verified(release, expires: expires)
        } catch {
            guard generation == checkGeneration,
                  channel == UpdateChannel.selected else { return }

            if error is CancellationError { return }

            if case UpdateError.channelNotPublished = error {
                outcome = .unpublished
            } else {
                outcome = .failed(error.localizedDescription)
            }
        }

        discoveryCache[channel] = CachedDiscovery(
            outcome: outcome, checkedAt: Date()
        )
        applyDiscovery(outcome, channel: channel)

        if case .verified(let release?, _) = outcome,
           UserDefaults.standard.object(
               forKey: Self.automaticChecksKey
           ) as? Bool ?? true {
            await downloadOnWiFiIfEnabled(release)
        }
    }

    func preferencesChanged() {
        checkGeneration += 1
        activeDownloadToken = nil
        preparationState = .idle
        availableRelease = nil
        upToDateChannel = nil
        discardPreparedIPA()
        downloadedReleaseIdentity = nil
        automaticDownloadStatus = "Not downloaded"

        let channel = UpdateChannel.selected

        if let cached = discoveryCache[channel],
           cached.isFresh(interval: foregroundCheckInterval) {
            applyDiscovery(cached.outcome, channel: channel)
        } else {
            discoveryPresentation = .checking
            automaticCheckStatus = "Waiting for update check"
        }

        Task { @MainActor in
            if foregroundCheckRequested {
                await performDiscovery(foreground: true)
            } else {
                await checkAutomatically()
            }
        }
    }

    @Published private(set) var preparedIPA: URL?
    @Published private(set) var availableRelease: Release? {
        didSet { if availableRelease != nil { upToDateChannel = nil } }
    }
    /// The channel whose latest completed check found nothing newer. Cleared
    /// by a newer release, a failed check or a channel change.
    @Published private(set) var upToDateChannel: UpdateChannel?
    @Published private(set) var lastVerifiedInstallation: PendingInstallation?
    @Published private(set) var pendingInstallation: PendingInstallation?
    // Process-local consent to close after the specific, persisted handoff.
    // Never reconstructed from an old pending record on cold launch.
    @Published private var vpnRestartHandoff: Date?
    @Published private var vpnShutdownHandoff: Date?
    var vpnShutdownPending: Bool {
        guard let stamp = vpnShutdownHandoff else { return false }
        return pendingInstallation?.startedAt == stamp
    }
    var vpnRestartReady: Bool {
        guard let stamp = vpnRestartHandoff else { return false }
        return pendingInstallation?.startedAt == stamp
    }

    func restartAfterVPNHandoff() {
        guard vpnRestartReady, ZagVPNController.shared.selfUpdateTunnelIsStopped,
              UserDefaults.standard.synchronize() else { return }
        ZagUpdateCompletion.terminateProcess()
    }
    @Published private(set) var installedIdentityVerified = false
    @Published private(set) var postUpdateMessage: ZagPostUpdateMessage?
    private let postUpdateMessageStore = ZagPostUpdateMessageStore()
    private var launchReconciliationStarted = false

    private let pendingKey = "zagStore.selfUpdate.pending"
    private let completedKey = "zagStore.selfUpdate.completed"

    private init() {
        pendingInstallation = Self.read(PendingInstallation.self, key: pendingKey)
        if pendingInstallation != nil { handoffState = .uncertain }
        lastVerifiedInstallation = Self.read(PendingInstallation.self, key: completedKey)
        Task { @MainActor [weak self] in await self?.reconcileOnLaunch() }
        Self.removeAbandonedPartialDownloads()
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        wifiMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let wasAvailable = self.wifiAvailable
                self.wifiAvailable = path.status == .satisfied
                if self.wifiAvailable && !wasAvailable, let release = self.availableRelease {
                    await self.downloadOnWiFiIfEnabled(release)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "app.zagstore.selfupdate.wifi"))
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.checkAutomatically() }
        }
        Task { @MainActor in await checkAutomatically() }
    }

    private static func read<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private var currentBundleID: String {
        Bundle.main.bundleIdentifier ?? ""
    }

    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var currentBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    nonisolated private static func executableSHA256(at url: URL) throws -> String {
        try ZagPackageIntegrity.sha256(of: url)
    }

    func reconcileOnLaunch() async {
        guard !launchReconciliationStarted else { return }
        launchReconciliationStarted = true
        let pending = pendingInstallation
        guard !currentBundleID.isEmpty, !currentVersion.isEmpty, !currentBuild.isEmpty,
              let candidate = pending ?? lastVerifiedInstallation,
              ZagPostUpdateMessage.isReleaseAdvance(version: candidate.version, build: candidate.build,
                                                   fromVersion: candidate.originatingVersion, fromBuild: candidate.originatingBuild),
              candidate.bundleIdentifier == currentBundleID,
              candidate.version == currentVersion,
              candidate.build == currentBuild,
              let expectedHash = candidate.expectedExecutableSHA256,
              let originalHash = candidate.originatingExecutableSHA256,
              ZagPostUpdateMessage.isDigest(originalHash),
              let executable = Bundle.main.executableURL,
              let actualHash = try? await ZagPackageIntegrity.sha256InBackground(of: executable),
              actualHash.caseInsensitiveCompare(expectedHash) == .orderedSame,
              actualHash.caseInsensitiveCompare(originalHash) != .orderedSame else { return }
        let running = ZagPostUpdateMessage.RunningIdentity(bundleIdentifier: currentBundleID,
                                                          version: currentVersion, build: currentBuild,
                                                          executableSHA256: actualHash)
        if var pending {
            // The first verified launch of the new executable: the installation
            // happened no later than now.
            let verifiedAt = Date()
            pending.installedAt = ZagInstalledRelease.installationDate(
                startedAt: pending.startedAt, bundleCreated: Self.bundleCreationDate, latest: verifiedAt
            ) ?? verifiedAt
            // Revalidate the record after suspended I/O; clearing/replacing an
            // attempt while its executable is hashed must not resurrect it.
            guard pendingInstallation?.startedAt == pending.startedAt,
                  pendingInstallation?.expectedExecutableSHA256 == pending.expectedExecutableSHA256,
                  let data = try? JSONEncoder().encode(pending) else { return }
            UserDefaults.standard.set(data, forKey: completedKey)
            // App Activity: the update is recorded only now, from the same
            // executable proof as the post-update message. One event per
            // verified executable, however often Zag Store launches.
            ZagAppOperationRecorder.record(ZagAppOperationEvent(
                id: "store-update-" + actualHash.lowercased(), occurredAt: pending.installedAt ?? verifiedAt,
                kind: .storeUpdated, keys: ["self-update:" + actualHash.lowercased()],
                name: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Zag Store",
                bundleIdentifier: currentBundleID, version: currentVersion, build: currentBuild,
                previousVersion: pending.originatingVersion))
            // The verified executable's own channel names the release: a stable
            // release can arrive through the beta channel's manifest.
            let releaseChannel = ZagInstalledRelease.bundleChannel(info: Bundle.main.infoDictionary ?? [:])
                ?? pending.releaseChannel
            postUpdateMessageStore.record(.init(bundleIdentifier: pending.bundleIdentifier,
                                                version: pending.version, build: pending.build,
                                                channel: releaseChannel,
                                                expectedExecutableSHA256: pending.expectedExecutableSHA256,
                                                originatingExecutableSHA256: pending.originatingExecutableSHA256,
                                                originatingVersion: pending.originatingVersion,
                                                originatingBuild: pending.originatingBuild),
                                          running: running)
            UserDefaults.standard.removeObject(forKey: pendingKey)
            pendingInstallation = nil
            lastVerifiedInstallation = pending
        }
        installedIdentityVerified = true
        postUpdateMessage = postUpdateMessageStore.pending(running: running)
        #if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
        if let nativeEntryUUID = candidate.nativeEntryUUID {
            await confirmAppleIDSelfUpdate(entryUUID: nativeEntryUUID)
        }
        #endif
    }

    private static var bundleCreationDate: Date? {
        try? Bundle.main.bundleURL.resourceValues(forKeys: [.creationDateKey]).creationDate
    }

    /// The running release for Software Update's More Details. The verified
    /// record supplies the date and What's New only when it describes this
    /// very executable; otherwise the running identity and selected channel
    /// alone, with no date or notes. Records from before these fields existed
    /// get the bundle date only inside their own installation window.
    var installedRelease: ZagInstalledRelease {
        let record = installedIdentityVerified ? lastVerifiedInstallation : nil
        let verified = record.flatMap {
            $0.bundleIdentifier == currentBundleID && $0.version == currentVersion && $0.build == currentBuild ? $0 : nil
        }
        return ZagInstalledRelease(
            version: currentVersion,
            build: currentBuild,
            // The build's own channel first; the selected update channel only
            // for a build that does not record one.
            channel: ZagInstalledRelease.bundleChannel(info: Bundle.main.infoDictionary ?? [:])
                ?? verified?.releaseChannel ?? UpdateChannel.selected.rawValue,
            installedAt: verified.flatMap {
                $0.installedAt ?? ZagInstalledRelease.installationDate(
                    startedAt: $0.startedAt, bundleCreated: Self.bundleCreationDate, latest: Date())
            },
            whatsNew: verified?.whatsNew,
            prereleaseNumber: ZagInstalledRelease.prereleaseNumber(info: Bundle.main.infoDictionary ?? [:])
        )
    }

    func acknowledgePostUpdateMessageDisplayed(_ message: ZagPostUpdateMessage) {
        guard postUpdateMessage == message else { return }
        postUpdateMessageStore.acknowledgeDisplayed(message)
        postUpdateMessage = nil
    }

    func checkForUpdate(manifestURL: URL) async throws -> Release? {
        let generation = checkGeneration
        let release = try await fetchUpdate(manifestURL: manifestURL)
        guard generation == checkGeneration,
              manifestURL == UpdateChannel.selected.manifestURL else { return nil }
        availableRelease = release
        upToDateChannel = release == nil ? UpdateChannel.selected : nil
        return release
    }

    private let canonicalReleaseBundleID = "app.zagstore.ios"

    // Legacy channel manifests remain valid until their canonical replacements ship.
    private func isSupportedReleaseIdentity(_ id: String) -> Bool {
        id == canonicalReleaseBundleID || id == currentBundleID
    }

    private func fetchUpdate(manifestURL: URL) async throws -> Release? {
        guard manifestURL.scheme?.lowercased() == "https" else {
            throw UpdateError.insecureDownload
        }
        let (data, response) = try await URLSession.shared.data(from: manifestURL)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.invalidRelease
        }
        if http.statusCode == 404 { throw UpdateError.channelNotPublished }
        guard http.statusCode == 200 else { throw UpdateError.invalidRelease }
        var release = try JSONDecoder().decode(Release.self, from: data)
        release.authenticatedChannel = UpdateChannel.allCases.first { $0.manifestURL == manifestURL }
        guard !release.version.isEmpty, !release.build.isEmpty,
              isSupportedReleaseIdentity(release.bundleIdentifier) else {
            throw UpdateError.incompatibleBundleIdentifier
        }
        guard release.ipaURL.scheme?.lowercased() == "https",
              release.sha256.count == 64,
              release.sha256.unicodeScalars.allSatisfy({ "0123456789abcdefABCDEF".unicodeScalars.contains($0) }) else {
            throw UpdateError.invalidRelease
        }
        try validateMinimumIOSVersion(for: release)
        let installed = currentVersion.compare(release.version, options: .numeric)
        let buildComparison = currentBuild.compare(release.build, options: .numeric)
        let newer = installed == .orderedAscending ||
            (installed == .orderedSame && buildComparison == .orderedAscending)
        return newer ? release : nil
    }

    private func validateMinimumIOSVersion(for release: Release) throws {
        guard let minimum = release.minimumIOSVersion else { return }
        let parts = minimum.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isNumber }) }),
              let major = Int(parts[0]) else {
            throw UpdateError.invalidRelease
        }
        let minor = parts.count > 1 ? Int(parts[1]) : 0
        let patch = parts.count > 2 ? Int(parts[2]) : 0
        guard let minor, let patch else { throw UpdateError.invalidRelease }
        let required = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(required) else {
            throw UpdateError.unsupportedIOSVersion
        }
    }

    func prepare(_ release: Release) async throws -> URL {
        guard !downloadInProgress else { throw UpdateError.downloadAlreadyRunning }
        guard isSupportedReleaseIdentity(release.bundleIdentifier) else {
            throw UpdateError.incompatibleBundleIdentifier
        }
        try validateMinimumIOSVersion(for: release)
        guard release.ipaURL.scheme?.lowercased() == "https" else {
            throw UpdateError.insecureDownload
        }
        // Reserve the operation before awaiting cached verification as well as
        // network work, so a second caller cannot race reuse of the same file.
        downloadInProgress = true
        defer { downloadInProgress = false }
        let generation = checkGeneration
        if downloadedReleaseIdentity == releaseIdentity(release),
           let cached = preparedIPA, FileManager.default.fileExists(atPath: cached.path) {
            preparationState = .verifying
            do {
                try await ZagPackageIntegrity.verifyInBackground(cached, expectedSHA256: release.sha256)
                guard generation == checkGeneration else { throw CancellationError() }
                return cached
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Preserve the existing recovery strategy: invalid cached bytes
                // are discarded and downloaded/verified again.
            }
        }
        guard generation == checkGeneration else { throw CancellationError() }
        discardPreparedIPA()
        let destination = try await downloadVerifiedIPA(release, session: .shared)
        preparedIPA = destination
        downloadedReleaseIdentity = releaseIdentity(release)
        return destination
    }

    private static var selfUpdateFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ZagStore/SelfUpdate", isDirectory: true)
    }

    /// Streams the IPA into a partial file this coordinator owns and moves it
    /// to verified-release.ipa only when it matches the signed SHA-256. A
    /// rejected, interrupted or cancelled download removes its partial file.
    private func downloadVerifiedIPA(_ release: Release, session: URLSession) async throws -> URL {
        let generation = checkGeneration
        let token = UUID()
        activeDownloadToken = token
        preparationState = .downloading(.init(received: 0, expected: nil))
        defer { if activeDownloadToken == token { activeDownloadToken = nil } }
        let folder = Self.selfUpdateFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = folder.appendingPathComponent("incoming-\(UUID().uuidString).partial")
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
            throw UpdateError.invalidRelease
        }
        // After a successful move there is nothing left here to remove.
        defer { try? FileManager.default.removeItem(at: partial) }
        do {
            try await ZagPackageIntegrity.download(
                release.ipaURL, expectedSHA256: release.sha256, session: session, to: partial,
                progress: { [weak self] bytes in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeDownloadToken == token,
                              self.checkGeneration == generation else { return }
                        self.preparationState = .downloading(bytes)
                    }
                }
            )
        } catch ZagPackageIntegrity.Failure.checksumMismatch {
            throw UpdateError.checksumMismatch
        } catch ZagPackageIntegrity.Failure.unexpectedResponse {
            throw UpdateError.invalidRelease
        }
        try Task.checkCancellation()
        // A channel/preference change invalidates this attempt even if its
        // network request completed successfully while the actor was suspended.
        guard generation == checkGeneration else { throw CancellationError() }
        preparationState = .verifying
        let destination = folder.appendingPathComponent("verified-release.ipa")
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: partial, to: destination)
        return destination
    }

    /// Partial files can only outlive their download if the app was killed
    /// mid-download. None is in use at launch, so all of them are removed.
    private static func removeAbandonedPartialDownloads() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: selfUpdateFolder.path)) ?? []
        for name in names where name.hasSuffix(".partial") {
            try? FileManager.default.removeItem(at: selfUpdateFolder.appendingPathComponent(name))
        }
    }

    /// Call immediately before handing a signed, identity-validated IPA to
    /// the device installer. A callback from the old process is not required.
    func recordInstallationHandoff(for release: Release, signed: Signed) async throws {
        guard let appURL = Storage.shared.getAppDirectory(for: signed) else {
            throw UpdateError.signedIdentityMismatch
        }
        try await recordInstallationHandoff(for: release, appURL: appURL)
    }

    private func recordInstallationHandoff(for release: Release, appURL: URL, nativeEntryUUID: String? = nil) async throws {
        let generation = checkGeneration
        guard ZagPostUpdateMessage.isReleaseAdvance(version: release.version, build: release.build,
                                                   fromVersion: currentVersion, fromBuild: currentBuild) else {
            throw UpdateError.noUpdateAvailable
        }
        guard isSupportedReleaseIdentity(release.bundleIdentifier),
              let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Info.plist")),
              let executableName = info["CFBundleExecutable"] as? String else {
            throw UpdateError.signedIdentityMismatch
        }
        let candidateExecutable = appURL.appendingPathComponent(executableName)
        let candidateHash = try await ZagPackageIntegrity.sha256InBackground(of: candidateExecutable)
        guard let currentExecutable = Bundle.main.executableURL else {
            throw UpdateError.signedIdentityMismatch
        }
        let originalHash = try await ZagPackageIntegrity.sha256InBackground(of: currentExecutable)
        guard generation == checkGeneration else { throw CancellationError() }
        guard candidateHash.caseInsensitiveCompare(originalHash) != .orderedSame else {
            throw UpdateError.noUpdateAvailable
        }
        let pending = PendingInstallation(
            version: release.version,
            build: release.build,
            bundleIdentifier: currentBundleID,
            startedAt: Date(),
            originatingBuild: currentBuild,
            expectedExecutableSHA256: candidateHash,
            originatingExecutableSHA256: originalHash,
            releaseChannel: release.authenticatedChannel?.rawValue,
            originatingVersion: currentVersion,
            whatsNew: ZagUpdateReleaseNotes.whatsNew(from: release.releaseNotes),
            nativeEntryUUID: nativeEntryUUID
        )
        let data = try JSONEncoder().encode(pending)
        UserDefaults.standard.set(data, forKey: pendingKey)
        pendingInstallation = pending
    }

    /// Forget and delete the staged IPA. Pending-installation and recovery
    /// records are separate and deliberately untouched.
    private func discardPreparedIPA() {
        if let staged = preparedIPA {
            try? FileManager.default.removeItem(at: staged)
        }
        if downloadedReleaseIdentity != nil {
            automaticDownloadStatus = "Not downloaded"
        }
        preparedIPA = nil
        downloadedReleaseIdentity = nil
    }

    /// Import a checksum-verified IPA through the same handler used by
    /// repository downloads. Never download the IPA again after verification.
    /// The handler re-verifies the signed SHA-256 on its own working copy, the
    /// file it extracts, so a file changed after `prepare` is never imported.
    func importPreparedRelease(_ release: Release) async throws -> Imported {
        guard isSupportedReleaseIdentity(release.bundleIdentifier),
              let ipa = preparedIPA,
              FileManager.default.fileExists(atPath: ipa.path) else {
            throw UpdateError.invalidRelease
        }
        let uuid: String = try await withCheckedThrowingContinuation { continuation in
            var importedUUID: String?
            FR.handlePackageFile(
                ipa,
                expectedSHA256: release.sha256,
                importedUUID: { importedUUID = $0 },
                completion: { error in
                    if case ZagPackageIntegrity.Failure.checksumMismatch? = error {
                        continuation.resume(throwing: UpdateError.checksumMismatch)
                    } else if let error {
                        continuation.resume(throwing: error)
                    } else if let uuid = importedUUID {
                        continuation.resume(returning: uuid)
                    } else {
                        continuation.resume(throwing: UpdateError.invalidRelease)
                    }
                }
            )
        }
        let request = NSFetchRequest<Imported>(entityName: "Imported")
        request.fetchLimit = 1
        request.predicate = NSPredicate(format: "uuid == %@", uuid)
        guard let imported = try Storage.shared.context.fetch(request).first,
              let appURL = Storage.shared.getAppDirectory(for: imported),
              let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Info.plist")),
              let actualIdentifier = info["CFBundleIdentifier"] as? String,
              let actualVersion = info["CFBundleShortVersionString"] as? String,
              let actualBuild = info["CFBundleVersion"] as? String,
              actualIdentifier == release.bundleIdentifier,
              actualVersion == release.version,
              actualBuild == release.build,
              imported.identifier == actualIdentifier,
              imported.version == actualVersion else {
            throw UpdateError.incompatibleBundleIdentifier
        }
        return imported
    }

    /// Prepare a release for a separate, explicitly confirmed installation.
    /// This method does not install or replace the running app.
    func prepareSignedUpdate(
        _ release: Release,
        certificate: CertificatePair
    ) async throws -> Signed {
        let generation = userUpdateInProgress ? userUpdateGeneration ?? checkGeneration : checkGeneration
        guard generation == checkGeneration else { throw CancellationError() }
        do {
            _ = try await prepare(release)
            guard generation == checkGeneration else { throw CancellationError() }
            preparationState = .importing
            let imported = try await importPreparedRelease(release)
            guard generation == checkGeneration else { throw CancellationError() }
            preparationState = .signing
            let signed = try await signImportedRelease(imported, release: release, certificate: certificate)
            guard generation == checkGeneration else { throw CancellationError() }
            preparationState = .readyForHandoff
            return signed
        } catch {
            preparationState = .idle
            throw error
        }
    }

    /// Explicit, test-only authenticated v2 preparation. The caller supplies a
    /// separate test endpoint and an isolated rollback store. This does not
    /// modify channel preferences, availableRelease, or invoke installation.
    /// Do not call from automatic update checks or the live v1 updater.
    func prepareAuthenticatedV2TestCandidate(
        endpoint: URL,
        channel: String,
        rollbackStore: ZagUpdateRollbackStore,
        certificate: CertificatePair
    ) async throws -> (release: Release, signed: Signed) {
        let payload = try await ZagUpdateV2Discovery.fetchVerified(
            from: endpoint,
            channel: channel,
            trustedKeys: ZagUpdateTrustStore.productionKeys,
            store: rollbackStore
        )
        guard let ipaURL = URL(string: payload.ipaURL) else {
            throw UpdateError.invalidRelease
        }
        let release = Release(
            version: payload.version,
            build: payload.build,
            bundleIdentifier: canonicalReleaseBundleID,
            ipaURL: ipaURL,
            sha256: payload.sha256,
            minimumIOSVersion: payload.minimumIOSVersion,
            releaseNotes: payload.releaseNotes,
            authenticatedChannel: UpdateChannel(rawValue: channel)
        )
        // A signed manifest is not authorization to downgrade or reinstall.
        let versionOrder = currentVersion.compare(release.version, options: .numeric)
        let buildOrder = currentBuild.compare(release.build, options: .numeric)
        guard versionOrder == .orderedAscending ||
              (versionOrder == .orderedSame && buildOrder == .orderedAscending) else {
            throw UpdateError.noUpdateAvailable
        }
        let signed = try await prepareSignedUpdate(release, certificate: certificate)
        return (release, signed)
    }

    /// Signs an already imported release without changing Zag Store's bundle ID.
    /// This prepares a candidate only; it never installs it automatically.
    func signImportedRelease(
        _ imported: Imported,
        release: Release,
        certificate: CertificatePair
    ) async throws -> Signed {
        try validateMinimumIOSVersion(for: release)
        guard isSupportedReleaseIdentity(release.bundleIdentifier),
              imported.identifier == release.bundleIdentifier,
              imported.version == release.version else {
            throw UpdateError.incompatibleBundleIdentifier
        }

        var options = OptionsManager.shared.options
        // Do not apply the normal repository app's PPQ suffix or identifier map.
        options.ppqProtection = false
        options.appIdentifier = currentBundleID
        // Self-updates must not inherit a custom entitlement override.
        // Zsign will derive entitlements from the selected provisioning profile.
        // The resulting executable must then pass explicit identity checks;
        // profile compatibility alone is not installation authorization.
        options.appEntitlementsFile = nil

        // A certificate whose profile lacks Packet Tunnel can't run Zag VPN:
        // its extension is removed from the imported staging copy first.
        // One that grants it never updates to a copy without Zag VPN.
        let grantsTunnel = ZagTunnelExtensionCompatibility.grantsPacketTunnel(
            Storage.shared.getProvisionFileDecoded(for: certificate)?.Entitlements?.mapValues(\.value))
        guard let staged = Storage.shared.getAppDirectory(for: imported) else {
            throw UpdateError.invalidRelease
        }
        if ZagVPNController.isAvailable {
            guard grantsTunnel else {
                throw UpdateError.vpnSigningCapabilityMissing
            }
            guard ZagTunnelExtensionCompatibility.zagTunnel(in: staged) != nil else {
                throw UpdateError.wouldRemoveZagVPN
            }
        } else if !grantsTunnel {
            try ZagTunnelExtensionCompatibility.removeUnsupported(from: staged)
        }
        // Containers is kept, never dropped: the update must carry the
        // runtime, and while Containers operates here the profile must keep
        // development signing and the exact runtime App Group it uses.
        if ZagInstalledEdition.includesContainers {
            guard ZagInstalledEdition.liveProcess(in: staged) != nil else {
                throw UpdateError.wouldRemoveContainers
            }
            if let group = ZagInstalledEdition.operatingRuntimeGroup,
               !ZagInstalledEdition.grantsContainers(
                Storage.shared.getProvisionFileDecoded(for: certificate)?.Entitlements?.mapValues(\.value),
                runtimeGroup: group) {
                throw UpdateError.containersSigningCapabilityMissing
            }
        }

        let signedUUID: String = try await withCheckedThrowingContinuation { continuation in
            var resultingUUID: String?
            FR.signPackageFile(
                imported,
                using: options,
                icon: nil,
                certificate: certificate,
                signedUUID: { resultingUUID = $0 },
                preserveProfileKeychainGroups: true
            ) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let uuid = resultingUUID {
                    continuation.resume(returning: uuid)
                } else {
                    continuation.resume(throwing: UpdateError.signedIdentityMismatch)
                }
            }
        }

        let request = NSFetchRequest<Signed>(entityName: "Signed")
        request.fetchLimit = 1
        request.predicate = NSPredicate(format: "uuid == %@", signedUUID)
        guard let signed = try Storage.shared.context.fetch(request).first,
              signed.identifier == currentBundleID,
              signed.version == release.version else {
            throw UpdateError.signedIdentityMismatch
        }
        try validateSignedApp(signed, release: release)
        return signed
    }

    /// Check the signed app on disk, not just its Core Data metadata.
    /// Reject a different application identifier or build before handoff.
    func validateSignedApp(_ signed: Signed, release: Release) throws {
        guard let appURL = Storage.shared.getAppDirectory(for: signed) else {
            throw UpdateError.signedIdentityMismatch
        }
        try validateSignedBundle(at: appURL, release: release)
    }

    /// The same checks for a signed bundle at any location, such as an
    /// Apple ID signed update retained by the native inventory.
    func validateSignedBundle(at appURL: URL, release: Release) throws {
        guard isSupportedReleaseIdentity(release.bundleIdentifier),
              let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Info.plist")),
              let identifier = info["CFBundleIdentifier"] as? String,
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String,
              identifier == currentBundleID,
              version == release.version,
              build == release.build else {
            throw UpdateError.signedIdentityMismatch
        }
        if ZagVPNController.isAvailable {
            guard ZagTunnelExtensionCompatibility.zagTunnel(in: appURL) != nil else {
                throw UpdateError.wouldRemoveZagVPN
            }
        }
        if ZagInstalledEdition.includesContainers {
            guard ZagInstalledEdition.liveProcess(in: appURL) != nil else {
                throw UpdateError.wouldRemoveContainers
            }
        }
        // An iPhone-only build would run in compatibility mode on an iPad, and
        // an iPad-only build cannot install on an iPhone.
        guard ZagDeviceFamilyPolicy.allowsReplacement(
            candidate: ZagDeviceFamilyPolicy.families(fromInfoPlistValue: info["UIDeviceFamily"]),
            installed: ZagDeviceFamilyPolicy.families(fromInfoPlistValue: Bundle.main.object(forInfoDictionaryKey: "UIDeviceFamily")),
            device: ZagDeviceFamilyPolicy.currentDevice()
        ) else {
            throw UpdateError.incompatibleDeviceFamily
        }
        try validateProvisioningTeam(at: appURL)
        try validateExecutableIdentity(at: appURL)
    }

    /// Fail closed if the replacement profile cannot authorize the same
    /// application identity and keychain access as the running installation.
    private func readContinuityProfile(_ url: URL, role: String) throws -> ZagSelfUpdateProfileContinuity {
        guard let data = try? Data(contentsOf: url),
              let plist = ZagMobileProvision.extractUnverifiedPlist(from: data) else {
            throw ZagSelfUpdateProfileContinuity.Failure.unreadable(role)
        }
        return try ZagSelfUpdateProfileContinuity(plist: plist, role: role)
    }

    private func validateProvisioningTeam(at appURL: URL) throws {
        let installed = try readContinuityProfile(Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision"), role: "installed")
        let replacement = try readContinuityProfile(appURL.appendingPathComponent("embedded.mobileprovision"), role: "replacement")
        guard let currentExecutable = Bundle.main.executableURL,
              let candidateExecutable = Bundle(url: appURL)?.executableURL else {
            throw UpdateError.signedIdentityMismatch
        }
        let original = try ZagMachOSignatureInspector.entitlements(at: currentExecutable)
        let candidate = try ZagMachOSignatureInspector.entitlements(at: candidateExecutable)
        try ZagSelfUpdateProfileContinuity.validate(installed: installed, replacement: replacement,
            original: original, candidate: candidate, bundleID: currentBundleID)
        if ZagVPNController.isAvailable {
            guard ZagTunnelExtensionCompatibility.grantsPacketTunnel(replacement.grants) else {
                throw UpdateError.vpnSigningCapabilityMissing
            }
        }
        if let group = ZagInstalledEdition.operatingRuntimeGroup {
            guard ZagInstalledEdition.grantsContainers(replacement.grants, runtimeGroup: group) else {
                throw UpdateError.containersSigningCapabilityMissing
            }
        }
    }

    /// Require the signed executable to claim the same explicit identity as
    /// the running app. This is a structural preflight, not CMS trust proof.
    private func validateExecutableIdentity(at appURL: URL) throws {
        guard let currentExecutable = Bundle.main.executableURL,
              let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Info.plist")),
              let executableName = info["CFBundleExecutable"] as? String else {
            throw UpdateError.signedIdentityMismatch
        }
        let installed = try ZagMachOSignatureInspector.entitlements(at: currentExecutable)
        let candidate = try ZagMachOSignatureInspector.entitlements(
            at: appURL.appendingPathComponent(executableName)
        )
        for key in ["application-identifier", "com.apple.developer.team-identifier", "get-task-allow"] {
            guard let original = installed[key], let replacement = candidate[key],
                  String(describing: original) == String(describing: replacement) else {
                throw UpdateError.incompatibleSigningTeam
            }
        }
        guard let originalGroups = installed["keychain-access-groups"] as? [String],
              let replacementGroups = candidate["keychain-access-groups"] as? [String],
              let team = installed["com.apple.developer.team-identifier"] as? String,
              !team.isEmpty else {
            throw UpdateError.incompatibleSigningTeam
        }
        let candidateSet = Set(replacementGroups)
        let originalWildcard = team + ".*"
        let explicitAppGroup = team + "." + currentBundleID
        // The signer intentionally specializes the team's provisioning wildcard
        // to this app's concrete keychain group. Permit only that one structural
        // transition; every other previously signed group must remain present.
        // This does NOT establish access to pre-existing keychain items.
        let structurallyCompatible = originalGroups.allSatisfy { group in
            candidateSet.contains(group) ||
            (group == originalWildcard && candidateSet.contains(explicitAppGroup))
        }
        guard structurallyCompatible else {
            throw UpdateError.incompatibleSigningTeam
        }
    }

    /// Diagnostic only: inspect the installed and candidate executable's
    /// embedded XML entitlements. Does not authorize installation.
    func inspectExecutableEntitlements(_ signed: Signed) throws -> [String: String] {
        guard let candidateURL = Storage.shared.getAppDirectory(for: signed),
              let currentExecutable = Bundle.main.executableURL,
              let candidateExecutableName = Bundle(url: candidateURL)?.object(
                forInfoDictionaryKey: "CFBundleExecutable"
              ) as? String else {
            throw UpdateError.signedIdentityMismatch
        }
        let candidateExecutable = candidateURL.appendingPathComponent(candidateExecutableName)
        let installed = try ZagMachOSignatureInspector.entitlements(at: currentExecutable)
        let replacement = try ZagMachOSignatureInspector.entitlements(at: candidateExecutable)
        let keys = [
            "application-identifier",
            "com.apple.developer.team-identifier",
            "keychain-access-groups",
            "get-task-allow"
        ]
        var report: [String: String] = [:]
        for key in keys {
            guard let current = installed[key], let next = replacement[key] else {
                report[key] = "Missing in one or both signatures"
                continue
            }
            if let currentGroups = current as? [String],
               let nextGroups = next as? [String] {
                let missing = Set(currentGroups).subtracting(Set(nextGroups))
                if missing.isEmpty {
                    report[key] = "Exact compatible"
                } else if missing.allSatisfy({ group in
                    group.hasSuffix(".*") &&
                    nextGroups.contains(where: { candidate in
                        candidate.hasPrefix(String(group.dropLast())) &&
                        candidate.count > group.count - 1
                    })
                }) {
                    // This is a structural comparison only; it does not prove
                    // that existing keychain items remain accessible.
                    report[key] = "Wildcard-compatible (unverified)"
                } else {
                    report[key] = "Mismatch"
                }
            } else {
                report[key] = String(describing: current) == String(describing: next)
                    ? "Match" : "Mismatch"
            }
        }
        return report
    }

    /// Detailed read-only keychain diagnostics for the currently installed
    /// executable and a signed candidate. Never used to authorize installation.
    func inspectKeychainAccessGroups(_ signed: Signed) throws -> (installed: [String], candidate: [String]) {
        guard let appURL = Storage.shared.getAppDirectory(for: signed) else {
            throw UpdateError.signedIdentityMismatch
        }
        return try keychainAccessGroups(at: appURL)
    }

    private func keychainAccessGroups(at appURL: URL) throws -> (installed: [String], candidate: [String]) {
        guard let currentExecutable = Bundle.main.executableURL,
              let executableName = Bundle(url: appURL)?.object(
                forInfoDictionaryKey: "CFBundleExecutable"
              ) as? String else {
            throw UpdateError.signedIdentityMismatch
        }
        let installed = try ZagMachOSignatureInspector.entitlements(at: currentExecutable)
        let replacement = try ZagMachOSignatureInspector.entitlements(
            at: appURL.appendingPathComponent(executableName)
        )
        return (
            installed["keychain-access-groups"] as? [String] ?? [],
            replacement["keychain-access-groups"] as? [String] ?? []
        )
    }

    /// Compare embedded provisioning profiles with executable entitlements.
    /// Diagnostic only: profile authorization and actual keychain continuity
    /// require additional validation before self-replacement.
    func inspectKeychainProvisioning(_ signed: Signed) throws -> [String: String] {
        guard let appURL = Storage.shared.getAppDirectory(for: signed) else {
            throw UpdateError.signedIdentityMismatch
        }
        let installedURL = Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")
        let candidateURL = appURL.appendingPathComponent("embedded.mobileprovision")
        let installed = try readContinuityProfile(installedURL, role: "installed")
        let candidate = try readContinuityProfile(candidateURL, role: "replacement")
        let actual = try inspectKeychainAccessGroups(signed)
        let currentProfile = installed.grants["keychain-access-groups"] as? [String] ?? []
        let nextProfile = candidate.grants["keychain-access-groups"] as? [String] ?? []
        func allows(_ profile: [String], group: String) -> Bool {
            profile.contains { permitted in
                permitted == group ||
                (permitted.hasSuffix(".*") &&
                 group.hasPrefix(String(permitted.dropLast())) &&
                 group.count > permitted.count - 1)
            }
        }
        let currentAuthorized = actual.installed.allSatisfy { allows(currentProfile, group: $0) }
        let nextAuthorized = actual.candidate.allSatisfy { allows(nextProfile, group: $0) }
        return [
            "Installed executable groups": actual.installed.sorted().joined(separator: "\n"),
            "Candidate executable groups": actual.candidate.sorted().joined(separator: "\n"),
            "Executable groups identical": Set(actual.installed) == Set(actual.candidate) ? "YES" : "NO",
            "Installed profile groups": currentProfile.joined(separator: "\n"),
            "Candidate profile groups": nextProfile.joined(separator: "\n"),
            "Installed entitlement/profile": currentAuthorized ? "Structurally compatible" : "Unverified or mismatch",
            "Candidate entitlement/profile": nextAuthorized ? "Structurally compatible" : "Unverified or mismatch",
            "Candidate profile expires": candidate.expiration.formatted(date: .abbreviated, time: .omitted),
            "Same provisioning team": installed.team == candidate.team ? "Yes" : "No"
        ]
    }

    /// Conservative, read-only self-update preflight. A passing structural
    /// check is not an installation authorization or signature verification.
    func inspectSelfUpdatePreflight(_ signed: Signed) -> [String: String] {
        var result: [String: String] = [:]
        let bundleID = currentBundleID
        guard let appURL = Storage.shared.getAppDirectory(for: signed),
              let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Info.plist")) else {
            return ["Candidate bundle": "FAIL: missing signed app or Info.plist"]
        }
        let identifier = info["CFBundleIdentifier"] as? String
        let version = info["CFBundleShortVersionString"] as? String
        let build = info["CFBundleVersion"] as? String
        result["Bundle identifier"] = identifier == bundleID && signed.identifier == bundleID ? "PASS" : "FAIL"
        result["Candidate version/build"] = (version?.isEmpty == false && build?.isEmpty == false) ? "\(version ?? "") (\(build ?? ""))" : "FAIL"
        let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let currentBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        result["Installed version/build"] = "\(currentVersion) (\(currentBuild))"
        // An identical version/build cannot demonstrate that a self-update
        // replaced the installed application.
        if let version, let build, !version.isEmpty, !build.isEmpty {
            let candidateVersion = version.split(separator: ".").compactMap { Int($0) }
            let installedVersion = currentVersion.split(separator: ".").compactMap { Int($0) }
            let validVersions = candidateVersion.count == version.split(separator: ".").count &&
                installedVersion.count == currentVersion.split(separator: ".").count
            if validVersions {
                if candidateVersion.lexicographicallyPrecedes(installedVersion) {
                    result["Newer candidate"] = "NO — older version"
                } else if installedVersion.lexicographicallyPrecedes(candidateVersion) {
                    result["Newer candidate"] = "YES — newer version"
                } else if let candidateBuild = Int(build), let installedBuild = Int(currentBuild) {
                    result["Newer candidate"] = candidateBuild > installedBuild
                        ? "YES — newer build" : "NO — same or older build"
                } else {
                    result["Newer candidate"] = "UNVERIFIED — nonnumeric build"
                }
            } else {
                result["Newer candidate"] = "UNVERIFIED — nonnumeric version"
            }
        } else {
            result["Newer candidate"] = "NO — missing version or build"
        }
        result["RPPairing configured"] = ZagRPPairingCore.shared.pairingFileExists ? "YES" : "NO"
        result["Installer idle"] = !ZagRPPairingCore.shared.isGate4Running ? "YES" : "NO"
        do {
            let entitlements = try inspectExecutableEntitlements(signed)
            for key in ["application-identifier", "com.apple.developer.team-identifier", "get-task-allow"] {
                result["Executable: " + key] = entitlements[key] ?? "MISSING"
            }
            result["Executable: keychain-access-groups"] = entitlements["keychain-access-groups"] ?? "MISSING"
            let profiles = try inspectKeychainProvisioning(signed)
            result["Provisioning team"] = profiles["Same provisioning team"] ?? "UNKNOWN"
            result["Installed entitlement/profile"] = profiles["Installed entitlement/profile"] ?? "UNKNOWN"
            result["Candidate entitlement/profile"] = profiles["Candidate entitlement/profile"] ?? "UNKNOWN"
        } catch {
            result["Signing inspection"] = "FAIL: " + error.localizedDescription
        }
        do {
            let marker = try ZagSelfUpdateKeychainProbe.read()
            result["Keychain marker"] = marker == nil ? "NOT CREATED" : "READABLE"
            if marker != nil {
                let group = try ZagSelfUpdateKeychainProbe.markerAccessGroup()
                result["Marker access group"] = group ?? "UNAVAILABLE"
                let signedGroups = try inspectKeychainAccessGroups(signed).candidate
                result["Marker group in candidate executable"] = group.map {
                    signedGroups.contains($0) ? "YES" : "NO"
                } ?? "UNVERIFIED"
            }
        } catch {
            result["Keychain marker"] = "FAIL: " + error.localizedDescription
        }
        do {
            guard let executableName = info["CFBundleExecutable"] as? String else {
                throw UpdateError.signedIdentityMismatch
            }
            result["Code page SHA-256 integrity"] = try ZagMachOSignatureInspector.inspectCodePageHashes(
                at: appURL.appendingPathComponent(executableName)
            )
        } catch {
            result["Code page SHA-256 integrity"] = "UNVERIFIED — " + error.localizedDescription
        }
        // A valid-looking embedded provisioning profile and matching hashes do
        // not establish that iOS trusts the CMS code signature. Report each
        // separate check explicitly so diagnostics cannot be mistaken for an
        // installation authorization decision.
        do {
            try validateProvisioningTeam(at: appURL)
            result["Provisioning identity compatibility"] = "PASS — structural comparison only"
        } catch {
            result["Provisioning identity compatibility"] = "FAIL — " + error.localizedDescription
        }
        result["Cryptographic signature verification"] = "NOT IMPLEMENTED — CMS trust and signed resource sealing not verified"
        result["Installation authorization"] = "BLOCKED — diagnostic only; no self-replacement permitted"
        return result
    }

    /// Controlled test entry point. The caller must explicitly confirm the
    /// self-replacement experiment and supply a signed IPA already imported
    /// into Zag Store. This does not silently update the running application.
    ///
    /// The archive is prepared before recording the handoff so an archive
    /// failure never leaves a false pending installation.
    /// Assemble and verify the exact IPA intended for Gate4. This is safe to
    /// call while installation authorization is locked: no installer is invoked.
    func stageSignedSelfUpdate(_ signed: Signed, release: Release) async throws -> URL {
        try validateMinimumIOSVersion(for: release)
        guard isSupportedReleaseIdentity(release.bundleIdentifier),
              signed.identifier == currentBundleID,
              signed.version == release.version else {
            throw UpdateError.signedIdentityMismatch
        }
        guard let appURL = Storage.shared.getAppDirectory(for: signed) else {
            throw UpdateError.signedIdentityMismatch
        }
        try requireHandoffPrerequisites(at: appURL, release: release)

        let status = InstallerStatusViewModel(isIdevice: false)
        let archive = ArchiveHandler(app: signed, viewModel: status)
        try await archive.move()
        let packageURL = try await archive.archive()
        guard FileManager.default.fileExists(atPath: packageURL.path),
              (try packageURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
            throw UpdateError.invalidRelease
        }
        return packageURL
    }

    /// Identity, keychain continuity and installer availability for any
    /// signed candidate, whichever signing method produced it.
    private func requireHandoffPrerequisites(at appURL: URL, release: Release) throws {
        try validateSignedBundle(at: appURL, release: release)
        // The marker lets iOS report the keychain access group this running
        // app actually writes to. Provision it here so ordinary users are not
        // blocked; the candidate must still be entitled to that exact group.
        let marker = try ZagSelfUpdateKeychainProbe.createIfMissing()
        guard !marker.isEmpty,
              let markerGroup = try ZagSelfUpdateKeychainProbe.markerAccessGroup(),
              try keychainAccessGroups(at: appURL).candidate.contains(markerGroup) else {
            throw UpdateError.keychainContinuityMismatch
        }
        let core = ZagRPPairingCore.shared
        guard core.pairingFileExists else { throw UpdateError.pairingUnavailable }
        guard !core.isGate4Running else { throw UpdateError.installationAlreadyRunning }
    }

    /// Installer callbacks are not proof of replacement. A later launch
    /// must verify the expected executable before reporting success.
    private func submitStagedUpdateToGate4(
        _ packageURL: URL,
        onStarted: () -> Void,
        onStaged: @escaping () -> Void,
        onFinished: @escaping ([ZagGate4Event]) -> Void
    ) async throws {
        // Normally keep the transport through completion. Only a stalled,
        // unacknowledged self-replacement may request an intentional stop.
        // A disconnected tunnel is never evidence of successful installation.
        try await ZagVPNController.shared.withDeviceAccess("Zag Store update") {
        let core = ZagRPPairingCore.shared
        let watchdog = Task { @MainActor in
            // The continuation starts the worker synchronously before this
            // main-actor task runs. A terminal callback cancels the watchdog.
            while !Task.isCancelled && core.isGate4Running {
                if core.gate4SelfUpdateCommandSent {
                    do { try await Task.sleep(nanoseconds: 3_000_000_000) }
                    catch { return }
                    guard !Task.isCancelled, self.pendingInstallation != nil,
                          UserDefaults.standard.synchronize() else { return }
                    // Controller rechecks the exact stage, lease and acknowledgement.
                    if ZagVPNController.shared.stopForUnacknowledgedSelfUpdate(),
                       let stamp = self.pendingInstallation?.startedAt {
                        // Independent of the installer continuation: closing the
                        // tunnel can end its socket before the provider stops.
                        self.vpnShutdownHandoff = stamp
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            defer {
                                if self.vpnShutdownHandoff == stamp { self.vpnShutdownHandoff = nil }
                            }
                            guard await ZagVPNController.shared.confirmSelfUpdateTunnelStopped(),
                                  self.pendingInstallation?.startedAt == stamp,
                                  UserDefaults.standard.synchronize() else { return }
                            self.vpnRestartHandoff = stamp
                            ZagRPPairingCore.shared.recordSelfUpdateRestartReady()
                        }
                    }
                    return
                }
                do { try await Task.sleep(nanoseconds: 100_000_000) }
                catch { return }
            }
        }
        defer { watchdog.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            do {
                try ZagRPPairingCore.shared.installGate4IPA(
                    at: packageURL,
                    deviceIP: ZagDeviceLink.peerAddress,
                    staged: onStaged,
                    completion: { result in
                        // Snapshot this attempt's callbacks at the moment it
                        // ended, before any later attempt can reset them.
                        onFinished(ZagRPPairingCore.shared.gate4AttemptEvents)
                        continuation.resume(with: result)
                    }
                )
                onStarted()
            } catch {
                continuation.resume(throwing: error)
            }
        }
        }
    }

    /// Record a pending handoff only after staging and identity checks pass.
    /// This helper does not contact the installation service.
    private func persistStagedHandoff(for release: Release, signed: Signed) async throws {
        try validateSignedApp(signed, release: release)
        try await recordInstallationHandoff(for: release, signed: signed)
    }

    /// Stages an IPA and records the expected executable before installation.
    /// Reserved for a future authorized installation path; never called by UI.
    private func prepareInstallationHandoff(
        _ signed: Signed,
        release: Release
    ) async throws -> URL {
        let generation = checkGeneration
        let packageURL = try await stageSignedSelfUpdate(signed, release: release)
        guard generation == checkGeneration else { throw CancellationError() }
        try await persistStagedHandoff(for: release, signed: signed)
        return packageURL
    }

    /// Pending state is intentionally retained after an ambiguous installer
    /// callback. The next launch can then verify whether replacement occurred.
    private func performPreparedHandoff(
        _ signed: Signed,
        release: Release
    ) async throws {
        try await performHandoff { try await self.prepareInstallationHandoff(signed, release: release) }
    }

    /// `stage` returns the verified package only after recording the pending
    /// installation; nothing is sent to the installer before that.
    private func performHandoff(stage: () async throws -> URL) async throws {
        let generation = checkGeneration
        let packageURL = try await stage()
        guard generation == checkGeneration else {
            // No installer call has occurred; this exclusively owned staged
            // attempt is safe to release using the existing recovery policy.
            if ZagSelfUpdateRetryPolicy.mayReleasePendingRecord(after: .notStarted) { clearFailedHandoff() }
            throw CancellationError()
        }
        handoffState = .waiting
        var installerStarted = false
        var finishedEvents: [ZagGate4Event]?
        do {
            try await submitStagedUpdateToGate4(
                packageURL,
                onStarted: { installerStarted = true },
                onStaged: { [weak self] in
                    guard let self, self.handoffState == .waiting else { return }
                    self.handoffState = .stagedOnDevice
                },
                onFinished: { finishedEvents = $0 }
            )
            // Only the native terminal success callback resumes this call.
            // It is a handoff report, not installed-executable proof.
            handoffState = .reportedComplete
        } catch {
            // Release the record only if the callbacks prove the Upgrade
            // request was never sent, so the user can retry. Anything else
            // keeps it for launch verification. The rollback store is not
            // involved either way.
            let progress: ZagSelfUpdateRetryPolicy.InstallerProgress = installerStarted
                ? ZagSelfUpdateRetryPolicy.progress(afterEvents: finishedEvents)
                : .notStarted
            if ZagSelfUpdateRetryPolicy.mayReleasePendingRecord(after: progress) {
                clearFailedHandoff()
                ZagLogger.shared.warning("SelfUpdate", "Installer failed before the Upgrade request; pending record released for retry")
            } else {
                ZagLogger.shared.warning("SelfUpdate", "Installer result is ambiguous; pending record kept for launch verification")
            }
            handoffState = pendingInstallation == nil ? .none : .uncertain
            throw error
        }
    }

    /// Explicitly confirmed upgrade-only handoff. Never called during preparation.
    /// The original process may terminate before Gate4 returns a callback.
    func installVerifiedSignedUpdate(
        _ signed: Signed,
        release: Release,
        userConfirmedSelfReplacement: Bool
    ) async throws {
        guard userConfirmedSelfReplacement else { throw UpdateError.invalidRelease }
        guard !handoffInProgress else { throw UpdateError.installationAlreadyRunning }
        guard !userUpdateInProgress || userUpdateGeneration == checkGeneration else { throw CancellationError() }
        handoffInProgress = true
        defer { handoffInProgress = false }
        guard pendingInstallation == nil else { throw UpdateError.previousAttemptUnverified }
        guard signed.identifier == currentBundleID else { throw UpdateError.incompatibleBundleIdentifier }
        try await performPreparedHandoff(signed, release: release)
    }

    /// Read-only assessment of the prepared candidate and Gate4 prerequisites.
    /// This deliberately does not authorize or invoke self-installation.
    func inspectInstallationHandoffReadiness() -> [String] {
        var findings: [String] = []
        let request = NSFetchRequest<Signed>(entityName: "Signed")
        request.predicate = NSPredicate(format: "identifier == %@", currentBundleID)
        do {
            let candidates = try Storage.shared.context.fetch(request)
            findings.append("Signed candidates: " + String(candidates.count))
            if candidates.count == 1, let candidate = candidates.first,
               let appURL = Storage.shared.getAppDirectory(for: candidate),
               let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Info.plist")),
               let executableName = info["CFBundleExecutable"] as? String,
               let currentExecutable = Bundle.main.executableURL {
                let nextExecutable = appURL.appendingPathComponent(executableName)
                let nextHash = try Self.executableSHA256(at: nextExecutable)
                let currentHash = try Self.executableSHA256(at: currentExecutable)
                findings.append("Candidate executable differs: " + (nextHash == currentHash ? "NO" : "YES"))
                findings.append("Candidate version: " + (info["CFBundleShortVersionString"] as? String ?? "?") + " (" + (info["CFBundleVersion"] as? String ?? "?") + ")")
            } else {
                findings.append("Candidate selection or executable: NOT READY")
            }
        } catch {
            findings.append("Candidate inspection: " + error.localizedDescription)
        }
        let core = ZagRPPairingCore.shared
        findings.append("Pairing file: " + (core.pairingFileExists ? "AVAILABLE" : "MISSING"))
        findings.append("Gate4 busy: " + (core.isGate4Running ? "YES" : "NO"))
        findings.append("Installation authorization: BLOCKED — not verified")
        return findings
    }

    func clearFailedHandoff() {
        UserDefaults.standard.removeObject(forKey: pendingKey)
        pendingInstallation = nil
        handoffState = .none
    }
}

/// Whether a Zag Store update is available, for the app's chrome: tab bars,
/// Library and the account popup. Observing the whole coordinator re-evaluated
/// the entire tab hierarchy for every download and signing progress
/// publication, on the main thread the progress animation runs on.
@MainActor
final class ZagSelfUpdateAvailability: ObservableObject {
    static let shared = ZagSelfUpdateAvailability()

    @Published private(set) var availableRelease: ZagSelfUpdateCoordinator.Release?
    private var subscription: AnyCancellable?

    private init(coordinator: ZagSelfUpdateCoordinator = .shared) {
        availableRelease = coordinator.availableRelease
        subscription = coordinator.$availableRelease
            .removeDuplicates { $0?.version == $1?.version && $0?.build == $1?.build && ($0 == nil) == ($1 == nil) }
            .sink { [weak self] in self?.availableRelease = $0 }
    }
}

#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
// MARK: - Free Apple ID self-update

extension ZagSelfUpdateCoordinator {
    /// Sign the verified release with the Apple ID and Personal Team that
    /// signed the running app. The native pipeline maps the release to the
    /// installed bundle identifier and reuses its App IDs; it fails rather than
    /// produce any other identity. Nothing is installed here.
    func prepareAppleIDSignedUpdate(_ release: Release, scope: ZagSigningScope) async throws -> ZagNativeAppInventory.Entry {
        let generation = userUpdateInProgress ? userUpdateGeneration ?? checkGeneration : checkGeneration
        guard generation == checkGeneration else { throw CancellationError() }
        do {
            try validateMinimumIOSVersion(for: release)
            _ = try await prepare(release)
            guard generation == checkGeneration else { throw CancellationError() }
            preparationState = .importing
            let imported = try await importPreparedRelease(release)
            guard generation == checkGeneration else { throw CancellationError() }
            guard let source = Storage.shared.getAppDirectory(for: imported) else { throw UpdateError.invalidRelease }
            preparationState = .signingWithAppleID(ZagNativeSigningProgress.preparing.rawValue)
            let result = try await ZagNativeAccountInstall.install(
                source: source, name: "Zag Store", accountID: scope.accountID, expectedScope: scope,
                requiredInstalledIdentifier: currentBundleID, installAfterSigning: false,
                checkpoint: { [weak self] in
                    guard let self, generation == self.checkGeneration else { throw CancellationError() }
                },
                progress: { [weak self] stage in
                    await MainActor.run {
                        guard let self, generation == self.checkGeneration, stage < .installing else { return }
                        self.preparationState = .signingWithAppleID(stage.rawValue)
                    }
                })
            guard generation == checkGeneration else { throw CancellationError() }
            guard result == .signedOnly,
                  let entry = ZagNativeAppInventory.pendingEntry(bundleIdentifier: currentBundleID),
                  entry.installation.record.owner?.scope == scope,
                  let expectation = entry.pendingInstall,
                  expectation.bundleIdentifier == currentBundleID,
                  expectation.version == release.version, expectation.build == release.build,
                  let appURL = ZagNativeAppInventory.signedApp(entry) else {
                throw UpdateError.signedIdentityMismatch
            }
            try validateSignedBundle(at: appURL, release: release)
            preparationState = .readyForHandoff
            return entry
        } catch {
            preparationState = .idle
            throw error
        }
    }

    /// The Apple ID counterpart of `installVerifiedSignedUpdate`: the same
    /// upgrade-only installer, pending record and next-launch verification.
    func installAppleIDSignedUpdate(
        _ entry: ZagNativeAppInventory.Entry,
        release: Release,
        userConfirmedSelfReplacement: Bool
    ) async throws {
        guard userConfirmedSelfReplacement else { throw UpdateError.invalidRelease }
        guard !handoffInProgress else { throw UpdateError.installationAlreadyRunning }
        guard !userUpdateInProgress || userUpdateGeneration == checkGeneration else { throw CancellationError() }
        handoffInProgress = true
        defer { handoffInProgress = false }
        guard pendingInstallation == nil else { throw UpdateError.previousAttemptUnverified }
        guard entry.installation.record.bundleIdentifier == currentBundleID,
              let appURL = ZagNativeAppInventory.signedApp(entry) else {
            throw UpdateError.incompatibleBundleIdentifier
        }
        var package: URL?
        defer { if let package { try? FileManager.default.removeItem(at: package.deletingLastPathComponent()) } }
        try await performHandoff {
            let generation = self.checkGeneration
            try self.requireHandoffPrerequisites(at: appURL, release: release)
            // The archive whose digest the native inventory recorded when it
            // verified the signed bundle.
            let staged = try await ZagNativeAppInventory.prepareIPAExport(ZagRunningApp(uuid: entry.uuid))
            package = staged
            guard generation == self.checkGeneration else { throw CancellationError() }
            try self.validateSignedBundle(at: appURL, release: release)
            try await self.recordInstallationHandoff(for: release, appURL: appURL, nativeEntryUUID: entry.uuid)
            return staged
        }
    }

    /// After the verified relaunch, record the Personal Team profiles the new
    /// executable carries so renewal keeps using the same Apple ID.
    func confirmAppleIDSelfUpdate(entryUUID: String) async {
        guard let entry = ZagNativeAppInventory.pendingEntry(bundleIdentifier: currentBundleID),
              entry.uuid == entryUUID, let expectation = entry.pendingInstall,
              expectation.bundleIdentifier == currentBundleID,
              expectation.version == currentVersion, expectation.build == currentBuild,
              let running = CertificateReader(Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")).decoded,
              running.UUID.caseInsensitiveCompare(expectation.profileUUID) == .orderedSame else { return }
        let expiry = ([expectation.profileExpiresAt] + Array(expectation.extensionProfileExpirations.values)).min()
            ?? expectation.profileExpiresAt
        do {
            try ZagNativeAppInventory.confirm(entry, expiry: expiry, certificateExpiry: expectation.certificateExpiresAt)
            await ZagRunningInstallation.shared.inspect(retry: true)
        } catch {
            ZagLogger.shared.warning("SelfUpdate", "Apple ID update installed; profile record not confirmed: \(error.localizedDescription)")
        }
    }
}
#endif
