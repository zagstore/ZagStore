import SwiftUI
import UIKit
import CoreData
import CryptoKit
import AltSourceKit
import UniformTypeIdentifiers

/// Dedicated upgrade-only self-update screen. Preparation and handoff retain
/// certificate, signed-identity and recovery checks. Never route through Library.
struct ZagSelfUpdateStatusView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
    @ObservedObject private var coordinator = ZagSelfUpdateCoordinator.shared
    private let gate4 = ZagRPPairingCore.shared
    @StateObject private var installerPresentation = ZagUpdateInstallerPresentation()
    @StateObject private var frameSampler = ZagUpdateStageFrameSampler()

    // Automatic discovery is independent from installation.
    @AppStorage("ZagStore.updatePreferences.automaticChecks.v1")
    private var zagAutoCheckEnabled = true
    @AppStorage(ZagSelfUpdateCoordinator.UpdateChannel.preferenceKey)
    private var zagBetaChannel = ZagSelfUpdateCoordinator.UpdateChannel.defaultPreference

    @State private var showsInstalledDetails = false
    @State private var upToDateLayout = ZagUpToDateLayout()



    @State private var v2TestBusy = false
    @State private var v2TestStatus = "Not prepared"
    @State private var v2TestCandidate: String?
    @State private var v2TestRelease: ZagSelfUpdateCoordinator.Release?

    private func prepareAuthenticatedBetaTest() {
        guard !v2TestBusy else { return }
        v2TestBusy = true
        v2TestCandidate = nil
        v2TestRelease = nil
        v2TestStatus = "Selecting signing certificate…"
        Task { @MainActor in
            defer { v2TestBusy = false }
            guard let certificate = await ZagCertificateSelection.chooseForSigning() else {
                v2TestStatus = "Cancelled - no signing certificate selected"
                return
            }
            v2TestStatus = "Authenticating Beta metadata and preparing signed candidate…"
            do {
                let endpoint = URL(string: "https://raw.githubusercontent.com/zagorskey/zag-store-releases/main/releases/v2-test/beta-1.0.0-3.json")!
                // Separate from production rollback history; intentionally retained
                // between test attempts to exercise sequence continuity.
                let testStore = ZagUpdateRollbackStore(
                    service: "app.zagstore.ios.update-metadata-v2.test-beta-only"
                )
                let result = try await coordinator.prepareAuthenticatedV2TestCandidate(
                    endpoint: endpoint, channel: "beta",
                    rollbackStore: testStore, certificate: certificate
                )
                try coordinator.validateSignedApp(result.signed, release: result.release)
                v2TestCandidate = result.signed.uuid
                v2TestRelease = result.release
                v2TestStatus = "PASS — authenticated and signed \(result.release.version) (Build \(result.release.build)). No installation performed."
            } catch {
                v2TestStatus = "FAIL — " + error.localizedDescription
            }
        }
    }

    @State private var report: [(key: String, value: String)] = []
    @State private var checkStatus = "Not checked"
    @State private var releaseCheckStatus = "Not checked"
    @State private var releaseDownloadSize = ZagUpdateDownloadSize.checking
    @State private var releaseDownloadBusy = false
    @State private var markerStatus = "Not checked"

    private static var installedAppIcon: UIImage? {
        guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let names = primary["CFBundleIconFiles"] as? [String],
              let name = names.last else { return nil }
        return UIImage(named: name)
    }

    private func createMarker() {
        do {
            let existing = try ZagSelfUpdateKeychainProbe.read()
            let marker = try ZagSelfUpdateKeychainProbe.createIfMissing()
            markerStatus = (existing == nil ? "Created" : "Existing marker retained") + " (ending " + String(marker.suffix(8)) + ")"
        } catch {
            markerStatus = "FAIL — " + error.localizedDescription
        }
    }

    private func verifyMarker() {
        do {
            if let marker = try ZagSelfUpdateKeychainProbe.read() {
                markerStatus = "READABLE (ending " + String(marker.suffix(8)) + ")"
            } else {
                markerStatus = "NOT CREATED"
            }
        } catch {
            markerStatus = "FAIL — " + error.localizedDescription
        }
    }

    @State private var readinessStatus = "Not checked"
    @State private var readinessDetails: [(key: String, value: String)] = []

    private func checkRecoveryReadiness() {
        var items: [(key: String, value: String)] = []
        let identifier = Bundle.main.bundleIdentifier ?? ""
        let request: NSFetchRequest<Signed> = Signed.fetchRequest()
        request.predicate = NSPredicate(format: "identifier == %@", identifier)
        do {
            let candidates = try Storage.shared.context.fetch(request)
            items.append((key: "Signed candidates", value: String(candidates.count)))
            if candidates.count == 1, let signed = candidates.first {
                if let url = Storage.shared.getAppDirectory(for: signed),
                   let info = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist")),
                   let name = info["CFBundleExecutable"] as? String,
                   let current = Bundle.main.executableURL {
                    let replacement = url.appendingPathComponent(name)
                    let candidateData = try Data(contentsOf: replacement, options: .mappedIfSafe)
                    let currentData = try Data(contentsOf: current, options: .mappedIfSafe)
                    let candidateHash = SHA256.hash(data: candidateData)
                    let currentHash = SHA256.hash(data: currentData)
                    let different = candidateHash != currentHash
                    items.append((key: "Different executable", value: different ? "YES" : "NO — same binary"))
                    items.append((key: "Candidate version", value: (info["CFBundleShortVersionString"] as? String ?? "?") + " (" + (info["CFBundleVersion"] as? String ?? "?") + ")"))
                } else {
                    items.append((key: "Candidate executable", value: "UNVERIFIED — not accessible"))
                }
            } else {
                items.append((key: "Candidate selection", value: "UNVERIFIED — exactly one required"))
            }
        } catch {
            items.append((key: "Candidate inspection", value: "UNVERIFIED — " + error.localizedDescription))
        }
        do {
            items.append((key: "Keychain marker", value: try ZagSelfUpdateKeychainProbe.read() == nil ? "MISSING" : "READABLE"))
        } catch {
            items.append((key: "Keychain marker", value: "UNVERIFIED — " + error.localizedDescription))
        }
        items.append((key: "Recovery IPA", value: "NOT VERIFIED — requires independent safe reinstall path"))
        items.append((key: "App data recovery", value: "NOT VERIFIED — no validated restore procedure"))
        readinessDetails = items
        readinessStatus = "Recovery not ready — diagnostic only"
    }
    @State private var exportURL: URL?
    @State private var exportStatus = "Not exported"

    private func prepareRepositoryExport() {
        exportURL = nil
        do {
            let request: NSFetchRequest<AltSource> = AltSource.fetchRequest()
            let sources = try Storage.shared.context.fetch(request)
            let repositories: [[String: String]] = sources.compactMap { source in
                guard let url = source.sourceURL,
                      var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                      ["https", "http"].contains(parts.scheme?.lowercased() ?? "") else { return nil }
                // Avoid exporting URL-embedded passwords, access tokens, or fragments.
                parts.user = nil
                parts.password = nil
                parts.query = nil
                parts.fragment = nil
                guard let safeURL = parts.url else { return nil }
                return ["name": source.name ?? "Unnamed Repository", "url": safeURL.absoluteString]
            }
            let payload: [String: Any] = [
                "format": "zag-store-repository-export-v1",
                "createdAt": ISO8601DateFormatter().string(from: Date()),
                "bundleIdentifier": Bundle.main.bundleIdentifier ?? "",
                "repositories": repositories
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            let directory = FileManager.default.temporaryDirectory
            let file = directory.appendingPathComponent("ZagStore-Repositories.json")
            try data.write(to: file, options: .atomic)
            exportURL = file
            exportStatus = "Prepared " + String(repositories.count) + " repository URLs. Save outside Zag Store using Share."
        } catch {
            exportStatus = "FAIL — " + error.localizedDescription
        }
    }
    @State private var showImportPicker = false
    @State private var importStatus = "No recovery file selected"
    @State private var importPreview: [(name: String, url: String)] = []
    @State private var settingsExportURL: URL?
    @State private var settingsStatus = "Not exported"

    @State private var showSettingsPicker = false
    @State private var settingsImportStatus = "No settings file selected"
    @State private var pendingThemeColor: String?
    @State private var confirmSettingsRestore = false
    @State private var confirmRepositoryRestore = false
    @State private var repositoryRestoreBusy = false

    private func restoreValidatedRepositories() {
        guard !repositoryRestoreBusy, !importPreview.isEmpty else { return }
        let urls = importPreview.map(\.url)
        let request: NSFetchRequest<AltSource> = AltSource.fetchRequest()
        let existing = (try? Storage.shared.context.fetch(request)) ?? []
        let existingURLs = Set(existing.compactMap { $0.sourceURL?.absoluteString })
        let missing = urls.filter { !existingURLs.contains($0) }
        guard !missing.isEmpty else {
            importStatus = "ALREADY RESTORED — all " + String(urls.count) + " repository URLs are present."
            return
        }
        repositoryRestoreBusy = true
        importStatus = "RESTORING — " + String(missing.count) + " missing URLs; " + String(urls.count - missing.count) + " already present."
        RepositoryTransferManager.shared.importRepositories(from: missing.joined(separator: "\n")) { _ in
            DispatchQueue.main.async {
                repositoryRestoreBusy = false
                let check: NSFetchRequest<AltSource> = AltSource.fetchRequest()
                let now = (try? Storage.shared.context.fetch(check)) ?? []
                let currentURLs = Set(now.compactMap { $0.sourceURL?.absoluteString })
                let present = urls.filter { currentURLs.contains($0) }.count
                importStatus = "VERIFIED IN DATABASE — " + String(present) + "/" + String(urls.count) + " repository URLs present. Review Sources for download status."
                if present == urls.count { importPreview = [] }
            }
        }
    }
    private func inspectSettingsFile(_ result: Result<URL, Error>) {
        pendingThemeColor = nil
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            guard data.count <= 100_000,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["format"] as? String == "zag-store-settings-export-v1",
                  let settings = json["settings"] as? [String: String],
                  settings.keys.allSatisfy({ $0 == "Feather.userTintColor" }) else {
                settingsImportStatus = "INVALID — unsupported settings export"
                return
            }
            guard let color = settings["Feather.userTintColor"] else {
                settingsImportStatus = "VALID — no supported settings to restore"
                return
            }
            let hex = color.hasPrefix("#") ? String(color.dropFirst()) : color
            guard hex.count == 6, hex.unicodeScalars.allSatisfy({
                CharacterSet(charactersIn: "0123456789ABCDEFabcdef").contains($0)
            }) else {
                settingsImportStatus = "INVALID — theme colour must be six hexadecimal digits"
                return
            }
            pendingThemeColor = "#" + hex.uppercased()
            settingsImportStatus = "VALIDATED — theme colour " + color + ". No changes applied."
        } catch {
            settingsImportStatus = "UNVERIFIED — " + error.localizedDescription
        }
    }
    private func exportSettings() {
        settingsExportURL = nil
        let keys = ["Feather.userTintColor"]
        var settings: [String: String] = [:]
        for key in keys {
            if let value = UserDefaults.standard.string(forKey: key) { settings[key] = value }
        }
        let payload: [String: Any] = [
            "format": "zag-store-settings-export-v1",
            "createdAt": ISO8601DateFormatter().string(from: Date()),
            "settings": settings
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ZagStore-Settings.json")
            try data.write(to: url, options: .atomic)
            settingsExportURL = url
            settingsStatus = "Prepared " + String(settings.count) + " allowlisted settings. Save externally."
        } catch {
            settingsStatus = "FAIL — " + error.localizedDescription
        }
    }

    private func inspectRecoveryFile(_ result: Result<URL, Error>) {
        importPreview = []
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            guard data.count <= 2_000_000,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["format"] as? String == "zag-store-repository-export-v1",
                  let records = json["repositories"] as? [[String: String]],
                  records.count <= 1000 else {
                importStatus = "INVALID — unsupported or oversized repository export"
                return
            }
            var seen = Set<String>()
            var validated: [(name: String, url: String)] = []
            for record in records {
                guard let raw = record["url"], let url = URL(string: raw),
                      let scheme = url.scheme?.lowercased(),
                      scheme == "https" || scheme == "http",
                      url.host != nil, url.user == nil, url.password == nil,
                      url.query == nil, url.fragment == nil else {
                    importStatus = "INVALID — repository URL failed validation"
                    return
                }
                if seen.insert(raw).inserted {
                    validated.append((name: String((record["name"] ?? "Unnamed").prefix(120)), url: raw))
                }
            }
            importPreview = validated
            importStatus = "VALIDATED — " + String(validated.count) + " unique repositories. Preview only; no changes applied."
        } catch {
            importStatus = "UNVERIFIED — " + error.localizedDescription
        }
    }
    private func compareIdentity() {
        report = []
        let request: NSFetchRequest<Signed> = Signed.fetchRequest()
        request.predicate = NSPredicate(format: "identifier == %@", Bundle.main.bundleIdentifier ?? "")
        do {
            let candidates = try Storage.shared.context.fetch(request)
            let signed: Signed
            if let uuid = v2TestCandidate ?? preparedCandidateUUID {
                guard let match = candidates.first(where: { $0.uuid == uuid }) else {
                    checkStatus = "UNVERIFIED — prepared candidate no longer exists"
                    return
                }
                signed = match
            } else {
                guard candidates.count == 1, let only = candidates.first else {
                    checkStatus = candidates.isEmpty ? "UNVERIFIED — no signed candidate" : "UNVERIFIED — multiple candidates; prepare a local IPA to select one"
                    return
                }
                signed = only
            }
            let executable = try coordinator.inspectExecutableEntitlements(signed)
            let provisioning = try coordinator.inspectKeychainProvisioning(signed)
            report = executable.map { (key: "Executable: " + $0.key, value: $0.value) }
                + provisioning.map { (key: "Provisioning: " + $0.key, value: $0.value) }
            // Report the disposable marker's actual group alongside the signed
            // candidate's groups. This is read-only and never inspects credentials.
            do {
                if try ZagSelfUpdateKeychainProbe.read() != nil {
                    let markerGroup = try ZagSelfUpdateKeychainProbe.markerAccessGroup()
                    let candidateGroups = try coordinator.inspectKeychainAccessGroups(signed).candidate
                    report.append((key: "Keychain: Marker access group",
                                   value: markerGroup ?? "UNAVAILABLE"))
                    report.append((key: "Keychain: Marker group in candidate executable",
                                   value: markerGroup.map { candidateGroups.contains($0) ? "YES" : "NO" } ?? "UNVERIFIED"))
                } else {
                    report.append((key: "Keychain: Marker access group", value: "NOT CREATED"))
                    report.append((key: "Keychain: Marker group in candidate executable", value: "UNVERIFIED"))
                }
            } catch {
                report.append((key: "Keychain: Marker group inspection", value: "UNVERIFIED — " + error.localizedDescription))
            }
            report.sort { $0.key < $1.key }
            checkStatus = "Diagnostic comparison complete — not installation authorization"
        } catch {
            checkStatus = "UNVERIFIED — " + error.localizedDescription
        }
    }

    private var installedVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
    }

    private var installedBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unknown"
    }

    /// Native up-to-date state: only after a completed check of the selected
    /// channel found nothing newer, with no update in progress or unresolved.
    private var showsUpToDate: Bool {
        coordinator.availableRelease == nil
            && coordinator.upToDateChannel == ZagSelfUpdateCoordinator.UpdateChannel.selected
            && coordinator.pendingInstallation == nil
            && !releaseDownloadBusy && !installBusy && !coordinator.userUpdateInProgress && !gate4.isGate4Running
    }

    /// The stage Performance Diagnostics attributes frame gaps to; nil when idle.
    private var frameSamplingStage: String? {
        switch installerPresentation.stage {
        case .idle, .complete, .failed: break
        case .transfer: return "transfer"
        case .installing, .staged, .submitted: return "installation"
        default: return "installer setup"
        }
        switch coordinator.preparationState {
        case .idle: return nil
        case .downloading: return "download"
        case .verifying: return "verification"
        case .importing: return "import"
        case .signing, .signingWithAppleID: return "signing"
        case .readyForHandoff: return "handoff preparation"
        }
    }

    private var gate4ProgressTitle: String {
        switch gate4.gate4State {
        case .idle: return ZagAppLanguage.localized("Waiting to start")
        case .starting: return ZagAppLanguage.localized("Preparing installation...")
        case .pairVerified: return ZagAppLanguage.localized("Device pairing verified")
        case .tunnel: return ZagAppLanguage.localized("Connecting to device...")
        case .rsd: return ZagAppLanguage.localized("Connecting to installation service...")
        case .installing: return "Transferring signed IPA..."
        case .uploading: return "Transferring signed IPA..."
        case .staged: return "IPA verified - waiting for iOS handoff"
        case .upgradeSubmitted: return ZagAppLanguage.localized("Update handed off to iOS. Reopen Zag Store after installation.")
        case .progress: return ZagAppLanguage.localized("Installing update...")
        case .complete: return ZagAppLanguage.localized("Installer reported completion — verify after relaunch")
        case .failed(let reason): return "Installation error: \(reason)"
        }
    }

    // Only callbacks 208 and 206 contain a real percentage.  In other
    // phases the UI is continuously animated but does not invent a number.
    private var gate4MeasuredPercentage: Int? {
        switch gate4.gate4State {
        case .uploading(let value), .progress(let value):
            return min(max(value, 0), 100)
        default:
            return nil
        }
    }

    private var gate4PhaseLabel: String {
        switch gate4.gate4State {
        case .uploading: return ZagAppLanguage.localized("Uploading update")
        case .staged, .upgradeSubmitted, .progress, .complete:
            return ZagAppLanguage.localized("Finishing installation")
        case .failed: return ZagAppLanguage.localized("Installation interrupted")
        default: return ZagAppLanguage.localized("Preparing update")
        }
    }

    private var gate4StageDescription: String {
        switch gate4.gate4State {
        case .uploading:
            return "Transferring the signed update to your \(ZagDeviceWording.noun)"
        case .staged, .upgradeSubmitted:
            return ZagAppLanguage.localized("Update transferred. iOS is preparing to replace Zag Store.")
        case .progress:
            return "iOS is installing the update"
        case .complete:
            return ZagAppLanguage.localized("Installation reported complete. Reopen Zag Store to verify it.")
        default:
            return ZagAppLanguage.localized("Establishing a secure connection")
        }
    }

    private var gate4ShouldShowProgress: Bool {
        if gate4.isGate4Running { return true }
        if case .complete = gate4.gate4State { return true }
        return false
    }

    private var zagDeveloperDiagnostics: some View {
        ZagUpdateLiveInstallerDetails {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent(ZagAppLanguage.localized("Native installer event"), value: gate4.gate4LastEvent)
                LabeledContent(ZagAppLanguage.localized("Previous event"), value: gate4.gate4PreviousEvent)
                LabeledContent(ZagAppLanguage.localized("Signed candidate"), value: candidateSummary)
                LabeledContent(ZagAppLanguage.localized("Installation status"), value: installStatus)
                Text(verbatim: ZagAppLanguage.localized("Native installer events are diagnostic information, not proof of successful replacement."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(ZagAppLanguage.localized("Check Installation Prerequisites")) {
                    handoffReadiness = coordinator.inspectInstallationHandoffReadiness()
                }
                ForEach(handoffReadiness, id: \.self) { finding in
                    Text(finding)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if coordinator.pendingInstallation != nil {
                    Text(updateActionState.guidance)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let pending = coordinator.pendingInstallation {
                    LabeledContent(ZagAppLanguage.localized("Pending version"), value: pending.version)
                    LabeledContent(ZagAppLanguage.localized("Pending build"), value: pending.build)
                }
                if let completed = coordinator.lastVerifiedInstallation {
                    LabeledContent(ZagAppLanguage.localized("Verified build"), value: completed.build)
                }
            }
        }
    }

    @ViewBuilder
    private var gate4ProgressDisplay: some View {
        ZagUpdateLiveInstallerDetails {
            if gate4ShouldShowProgress && !coordinator.vpnRestartReady {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.cyan)
                            .accessibilityHidden(true)
                        Text(gate4PhaseLabel)
                            .font(.headline)
                        Spacer(minLength: 8)
                        if let measured = gate4MeasuredPercentage {
                            Text("\(measured)%")
                                .font(.system(.headline, design: .rounded, weight: .semibold))
                                .monospacedDigit()
                        } else {
                            Text(verbatim: ZagAppLanguage.localized("In progress"))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }

                    ZagSelfUpdateRainbowProgress(
                        progress: Double(gate4MeasuredPercentage ?? 0) / 100,
                        isIndeterminate: gate4MeasuredPercentage == nil
                    )
                    .frame(height: 16)
                    .accessibilityLabel(gate4MeasuredPercentage == nil
                        ? ZagAppLanguage.localized("Update is in progress")
                        : ZagAppLanguage.localized("Installation stage progress"))

                    Text(gate4StageDescription)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if coordinator.pendingInstallation != nil {
                        switch gate4.gate4State {
                        case .staged, .upgradeSubmitted, .complete:
                            VStack(alignment: .leading, spacing: 8) {
                                Label(ZagAppLanguage.localized("Finish on Home Screen"), systemImage: "house.fill")
                                    .font(.subheadline.weight(.semibold))
                                Text(verbatim: ZagAppLanguage.localized("After a few seconds, swipe up to the Home Screen normally. Wait for Zag Store to finish updating, then reopen it."))
                                    .font(.footnote)
                                Text(verbatim: ZagAppLanguage.localized("Do not force-quit Zag Store or start the installation again."))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                        default:
                            EmptyView()
                        }
                    }
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @AppStorage("ZagStore.advancedSettingsUnlocked")
    private var zagAdvancedSettingsUnlocked = false

    // No role authority exists yet. Fail closed: advanced unlock is not an admin role.
    // Replace with the authenticated Zag Account admin role when roles ship.
    private var isAdmin: Bool { false }

    @State private var showAdvancedTools = false
    @State private var showClearPendingConfirmation = false
    @State private var handoffReadiness: [String] = []

    @State private var preparedCandidateUUID: String?
    @State private var preparedOfficialRelease: ZagSelfUpdateCoordinator.Release?
    @State private var showInstallConfirmation = false
    @State private var installBusy = false
    @State private var selectingUpdateCertificate = false
    @State private var installStatus = "No installation attempted"

    private static let preparationFailurePrefix = "Update could not be prepared: "

    /// Failures shown to every user, not only in diagnostics.
    private var userVisibleUpdateIssue: String? {
        guard !releaseDownloadBusy, !installBusy,
              !coordinator.vpnShutdownPending, !coordinator.vpnRestartReady else { return nil }
        if installStatus.hasPrefix("FAILED") || installStatus.hasPrefix("UNVERIFIED") {
            return installStatus
        }
        if releaseCheckStatus.hasPrefix(Self.preparationFailurePrefix) ||
            releaseCheckStatus.hasPrefix("Update cancelled") {
            return releaseCheckStatus
        }
        return nil
    }

    /// The visible failure above, for the card's secondary line.
    private var updateCardFailure: ZagUpdateCardStatus.Failure? {
        guard let issue = userVisibleUpdateIssue else { return nil }
        return issue.hasPrefix("Update cancelled") ? .cancelled : .failed
    }

    private var candidateSummary: String {
        let request: NSFetchRequest<Signed> = Signed.fetchRequest()
        request.predicate = NSPredicate(format: "identifier == %@", Bundle.main.bundleIdentifier ?? "")
        guard let matches = try? Storage.shared.context.fetch(request) else {
            return ZagAppLanguage.localized("Unable to inspect signed updates")
        }
        if let uuid = preparedCandidateUUID {
            guard let selected = matches.first(where: { $0.uuid == uuid }) else {
                return ZagAppLanguage.localized("Prepared candidate no longer exists")
            }
            return "Signed candidate: " + (selected.version ?? "Unknown version")
        }
        switch matches.count {
        case 0: return ZagAppLanguage.localized("No signed Zag Store update prepared")
        case 1:
            let candidate = matches[0]
            return "Signed candidate: " + (candidate.version ?? "Unknown version")
        default: return ZagAppLanguage.localized("Multiple signed candidates — selection required")
        }
    }

    private var updateActionState: ZagSelfUpdateActionState {
        let _ = installerPresentation.stage
        // Only a pending self-update may interpret the shared installer's events.
        if coordinator.pendingInstallation != nil {
            if coordinator.vpnRestartReady { return .vpnRestartReady }
            if coordinator.vpnShutdownPending {
                return .progress(message: "Disconnecting Zag VPN…", fraction: nil)
            }
            if gate4.isGate4Running && ZagVPNController.shared.shouldDeferSelfUpdateRestart {
                return .progress(message: gate4ProgressTitle, fraction: gate4MeasuredPercentage.map { Double($0) / 100 })
            }
            return .pendingAttempt(handoff: coordinator.handoffState,
                                   installerRunning: gate4.isGate4Running,
                                   installerTitle: gate4ProgressTitle,
                                   installerFraction: gate4MeasuredPercentage.map { Double($0) / 100 },
                                   preparingMessage: coordinator.preparationState.message)
        }
        if selectingUpdateCertificate { return .progress(message: "Checking signing identity...", fraction: nil) }
        if releaseDownloadBusy || installBusy || coordinator.userUpdateInProgress {
            return .progress(message: coordinator.preparationState.message,
                             fraction: coordinator.preparationState.fraction)
        }
        switch coordinator.preparationState {
        case .downloading, .verifying:
            return .progress(message: coordinator.preparationState.message, fraction: coordinator.preparationState.fraction)
        default: return .idle
        }
    }

    /// `Restart to Complete...`: ends the process only after a successful handoff.
    private func completeUpdate() {
        if coordinator.vpnRestartReady {
            coordinator.restartAfterVPNHandoff()
            return
        }
        guard !coordinator.vpnShutdownPending,
              !gate4.isGate4Running || !ZagVPNController.shared.shouldDeferSelfUpdateRestart else { return }
        ZagUpdateCompletion.complete(actionState: updateActionState,
                                     handoff: coordinator.handoffState,
                                     pendingRecorded: coordinator.pendingInstallation != nil)
    }

    private func beginUpdate(_ release: ZagSelfUpdateCoordinator.Release) {
        guard !releaseDownloadBusy, !installBusy, !gate4.isGate4Running,
              coordinator.pendingInstallation == nil else { return }
        guard coordinator.beginUserUpdateOperation() else { return }
        releaseDownloadBusy = true
        selectingUpdateCertificate = true
        let channel = ZagSelfUpdateCoordinator.UpdateChannel.selected
        Task { @MainActor in
            defer {
                releaseDownloadBusy = false
                installBusy = false
                selectingUpdateCertificate = false
                coordinator.finishUserUpdateOperation()
            }
            releaseCheckStatus = "Downloading and verifying update…"
            do {
                let certificate: CertificatePair
                switch await ZagSelfUpdateSigningIdentity.resolve() {
                case .unavailable(let reason):
                    releaseCheckStatus = "Update cancelled - " + reason
                    return
                #if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
                case .appleID(let scope):
                    selectingUpdateCertificate = false
                    guard channel == ZagSelfUpdateCoordinator.UpdateChannel.selected else { throw CancellationError() }
                    let entry = try await coordinator.prepareAppleIDSignedUpdate(release, scope: scope)
                    guard channel == ZagSelfUpdateCoordinator.UpdateChannel.selected else { throw CancellationError() }
                    preparedOfficialRelease = release
                    installBusy = true
                    releaseCheckStatus = "IPA verified - waiting for iOS handoff"
                    try await coordinator.installAppleIDSignedUpdate(entry, release: release,
                                                                    userConfirmedSelfReplacement: true)
                    installStatus = "Installation handoff completed; reopen Zag Store to verify the installed version."
                    return
                #endif
                case .certificate(let pair):
                    certificate = pair
                }
                selectingUpdateCertificate = false
                guard channel == ZagSelfUpdateCoordinator.UpdateChannel.selected else { throw CancellationError() }
                let signed = try await coordinator.prepareSignedUpdate(release, certificate: certificate)
                guard channel == ZagSelfUpdateCoordinator.UpdateChannel.selected else { throw CancellationError() }
                preparedCandidateUUID = signed.uuid
                preparedOfficialRelease = release
                installBusy = true
                releaseCheckStatus = "IPA verified - waiting for iOS handoff"
                // Update Now is the explicit user authorization. The existing
                // upgrade-only installer retains all certificate/identity checks.
                try await coordinator.installVerifiedSignedUpdate(signed, release: release,
                                                                 userConfirmedSelfReplacement: true)
                installStatus = "Installation handoff completed; reopen Zag Store to verify the installed version."
            } catch {
                releaseCheckStatus = Self.preparationFailurePrefix + error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private var discoveryStatusContent: some View {
        switch coordinator.discoveryPresentation {
        case .checking, .completed:
            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.large)
                Text(verbatim: ZagAppLanguage.localized("Checking for updates…"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)

        case .unpublished:
            VStack(spacing: 12) {
                Image(systemName: "clock")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                Text(verbatim: ZagAppLanguage.localized("No release published"))
                    .font(.title3.weight(.semibold))
                Text(ZagUpdateChannelPresentation.title(for: zagBetaChannel))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)

        case .failed(let message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                Text(verbatim: ZagAppLanguage.localized("Unable to Check for Update"))
                    .font(.title3.weight(.semibold))
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
        }
    }

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = installerPresentation.stage
        Form {
            Section {
                NavigationLink(value: ZagSelfUpdateDestination.automaticUpdates) {
                    HStack {
                        Text(verbatim: ZagAppLanguage.localized("Automatic Updates"))
                        Spacer()
                        Text(verbatim: zagAutoCheckEnabled ? ZagAppLanguage.localized("On") : ZagAppLanguage.localized("Off"))
                            .foregroundStyle(.secondary)
                    }
                }
                NavigationLink(value: ZagSelfUpdateDestination.releaseChannel) {
                    HStack {
                        Text(verbatim: ZagAppLanguage.localized("Release Channel"))
                        Spacer()
                        Text(ZagUpdateChannelPresentation.title(for: zagBetaChannel))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            if coordinator.pendingInstallation != nil && !coordinator.vpnRestartReady && !coordinator.vpnShutdownPending && !coordinator.handoffState.isSuccessfulHandoff && !gate4.isGate4Running && !installBusy {
                Section {
                    Label(ZagAppLanguage.localized("Previous update not confirmed"), systemImage: "exclamationmark.triangle")
                        .font(.headline)
                    Text(verbatim: ZagAppLanguage.localized("Zag Store could not confirm that the last update was installed. If iOS is still finishing it, wait and reopen Zag Store. Otherwise clear it and try again."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if coordinator.availableRelease == nil {
                        ZagSelfUpdateActionControl(state: updateActionState) {}
                    }
                    Button(ZagAppLanguage.localized("Clear and Try Again"), role: .destructive) {
                        showClearPendingConfirmation = true
                    }
                }
            }

            // Keep a recovery control even if release metadata is no longer
            // visible. Normally the existing release card owns the same pill.
            if (coordinator.availableRelease == nil || showsUpToDate) &&
                (coordinator.vpnShutdownPending || coordinator.vpnRestartReady) {
                Section {
                    ZagSelfUpdateActionControl(state: updateActionState,
                                               disabled: true, complete: completeUpdate) {}
                }
            }

            if showsUpToDate {
                Section {
                    ZagSoftwareUpToDateView(release: coordinator.installedRelease) {
                        showsInstalledDetails = true
                    }
                    .zagUpToDateRow(upToDateLayout)
                }
            } else if coordinator.availableRelease == nil {
                if coordinator.pendingInstallation == nil {
                    Section {
                        discoveryStatusContent
                            .zagUpToDateRow(upToDateLayout)
                    }
                }
            } else {
            Section {
                if let release = coordinator.availableRelease {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(alignment: .center, spacing: 14) {
                            if let icon = UIImage(named: "AppIcon") ?? ZagSelfUpdateStatusView.installedAppIcon {
                                Image(uiImage: icon)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 60, height: 60)
                                    .clipShape(RoundedRectangle(cornerRadius: 13))
                            } else {
                                Image(systemName: "app.fill")
                                    .font(.system(size: 44))
                                    .frame(width: 60, height: 60)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(verbatim: ZagAppLanguage.template("Zag Store {0}", arguments: [ZagAppLanguage.argument(release.version)]))
                                        .font(.headline)
                                    Text(verbatim: ZagAppLanguage.template("Build {0}", arguments: [String(describing: release.build)]))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                ZagUpdateCrossfadeText(ZagAppLanguage.localized(ZagUpdateCardStatus.text(action: updateActionState,
                                                                                failure: updateCardFailure,
                                                                                size: releaseDownloadSize)))
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                if zagBetaChannel == "beta" || zagBetaChannel == "nightly" {
                                    Text(ZagUpdateChannelPresentation.title(for: zagBetaChannel))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        ZagUpdateReleaseNotesView(markdown: ZagUpdateReleaseNotes.whatsNew(from: release.releaseNotes) ?? "Release notes are not available for this update.", version: release.version, build: release.build)
                            .id([release.version, release.build, release.ipaURL.absoluteString, release.releaseNotes ?? ""])
                        Divider()
                        ZagUpdateTransferActionControl(state: updateActionState,
                                                   usesInstallerProgress: coordinator.pendingInstallation != nil && !coordinator.vpnShutdownPending,
                                                   disabled: coordinator.pendingInstallation != nil,
                                                   progress: installerPresentation.progress,
                                                   complete: completeUpdate) {
                            beginUpdate(release)
                        }

                        ZagSelfUpdateLearnMoreLink(tint: ZagWideGamutTint.color(hex: themeColorHex))

                        if let issue = userVisibleUpdateIssue {
                            Text(issue)
                                .font(.footnote)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                    }
                    .task(id: release.ipaURL) {
                        releaseDownloadSize = .checking
                        let size = await ZagUpdateDownloadSize.lookup(release.ipaURL)
                        // A newer release's lookup replaces this one.
                        if !Task.isCancelled { releaseDownloadSize = size }
                    }
                }
            }
            }

            if isAdmin && zagAdvancedSettingsUnlocked {
            Section {
                DisclosureGroup(ZagAppLanguage.localized("Advanced diagnostics and recovery"), isExpanded: $showAdvancedTools) {
                Section(ZagAppLanguage.localized("Authenticated Beta v2 — Test Only")) {
                    Button {
                        prepareAuthenticatedBetaTest()
                    } label: {
                        Label(v2TestBusy ? ZagAppLanguage.localized("Preparing Verified Beta…") : ZagAppLanguage.localized("Prepare & Verify Beta v2"), systemImage: "checkmark.shield")
                    }
                    .disabled(v2TestBusy || gate4.isGate4Running || coordinator.pendingInstallation != nil)
                    Text(v2TestStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let uuid = v2TestCandidate {
                        LabeledContent(ZagAppLanguage.localized("Signed candidate"), value: String(uuid.prefix(12)) + "…")
                        Button(ZagAppLanguage.localized("Review Beta v2 In-Place Update"), role: .destructive) {
                            guard v2TestRelease != nil, !installBusy,
                                  !gate4.isGate4Running,
                                  coordinator.pendingInstallation == nil else { return }
                            preparedCandidateUUID = uuid
                            preparedOfficialRelease = v2TestRelease
                            showInstallConfirmation = true
                        }
                        .disabled(installBusy || gate4.isGate4Running || coordinator.pendingInstallation != nil)
                        Text(verbatim: ZagAppLanguage.localized("Installation requires a separate explicit confirmation. No uninstall or fresh-install fallback."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text(verbatim: ZagAppLanguage.localized("Uses a separate test-only HTTPS manifest and isolated rollback history. The existing v1 updater is unchanged."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section(ZagAppLanguage.localized("Signing Identity Comparison")) {
                    Button(ZagAppLanguage.localized("Compare Installed and Signed Candidate")) {
                        compareIdentity()
                    }
                    Text(checkStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    ForEach(report, id: \.key) { item in
                        LabeledContent(item.key, value: item.value)
                    }
                    Text(verbatim: ZagAppLanguage.localized("Read-only structural diagnostics. No installation or data-preservation guarantee."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section(ZagAppLanguage.localized("Keychain Continuity Test")) {
                    Button(ZagAppLanguage.localized("Create Test Marker")) { createMarker() }
                    Button(ZagAppLanguage.localized("Verify Test Marker")) { verifyMarker() }
                    Text(markerStatus).font(.footnote).foregroundStyle(.secondary)
                    Text(verbatim: ZagAppLanguage.localized("Disposable device-only marker. Does not access existing certificates or credentials. Verify again after a future in-place update."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section(ZagAppLanguage.localized("Recovery Export — Repositories Only")) {
                    Button(ZagAppLanguage.localized("Prepare Repository Export")) { prepareRepositoryExport() }
                    if let url = exportURL {
                        ShareLink(item: url) { Label(ZagAppLanguage.localized("Share Repository Export"), systemImage: "square.and.arrow.up") }
                    }
                    Text(exportStatus).font(.footnote).foregroundStyle(.secondary)
                    Text(verbatim: ZagAppLanguage.localized("Exports repository names and sanitized URLs only. URL query strings and credentials are removed. Does not back up settings, databases, certificates, keys, or keychain items. Save the file outside Zag Store."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section(ZagAppLanguage.localized("Recovery Import — Validation")) {
                    Button(ZagAppLanguage.localized("Choose Repository Recovery File")) { showImportPicker = true }
                    Text(importStatus).font(.footnote).foregroundStyle(.secondary)
                    ForEach(Array(importPreview.enumerated()), id: \.offset) { item in
                        LabeledContent(item.element.name, value: item.element.url)
                    }
                    if !importPreview.isEmpty {
                        Button(ZagAppLanguage.localized("Restore Validated Repositories")) { confirmRepositoryRestore = true }
                            .disabled(repositoryRestoreBusy)
                    }
                    Text(verbatim: ZagAppLanguage.localized("Only after confirmation, validated URLs are submitted to Zag Store’s existing repository importer. Review Sources afterward; a successful handoff does not guarantee every remote repository loads."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section(ZagAppLanguage.localized("Settings Recovery Export")) {
                    Button(ZagAppLanguage.localized("Prepare Settings Export")) { exportSettings() }
                    if let url = settingsExportURL {
                        ShareLink(item: url) { Label(ZagAppLanguage.localized("Share Settings Export"), systemImage: "square.and.arrow.up") }
                    }
                    Text(settingsStatus).font(.footnote).foregroundStyle(.secondary)
                    Button(ZagAppLanguage.localized("Choose Settings Recovery File")) { showSettingsPicker = true }
                    Text(settingsImportStatus).font(.footnote).foregroundStyle(.secondary)
                    if let color = pendingThemeColor {
                        LabeledContent(ZagAppLanguage.localized("Restore theme colour"), value: color)
                        Button(ZagAppLanguage.localized("Restore Validated Theme Colour")) { confirmSettingsRestore = true }
                    }
                    Text(verbatim: ZagAppLanguage.localized("Only explicitly allowlisted non-sensitive settings are included. Certificates, tokens and keychain data are excluded."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section(ZagAppLanguage.localized("Pending Installation Recovery")) {
                    if let pending = coordinator.pendingInstallation {
                        LabeledContent(ZagAppLanguage.localized("Unverified attempt"), value: "\(pending.version) (Build \(pending.build))")
                        Button(ZagAppLanguage.localized("Clear Unverified Installation Record"), role: .destructive) {
                            showClearPendingConfirmation = true
                        }
                        .disabled(gate4.isGate4Running || installBusy)
                        Text(verbatim: ZagAppLanguage.localized("Clears only the pending self-update record. Does not remove apps or user data. Only use when no installation is active."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section(ZagAppLanguage.localized("Recovery Readiness")) {
                    Button(ZagAppLanguage.localized("Check Recovery Readiness")) { checkRecoveryReadiness() }
                    Text(readinessStatus).font(.footnote).foregroundStyle(.secondary)
                    ForEach(readinessDetails, id: \.key) { item in
                        LabeledContent(item.key, value: item.value)
                    }
                    Text(verbatim: ZagAppLanguage.localized("This check never installs or replaces the app. A candidate and readable marker do not establish a recovery procedure."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                }
            } footer: {
                Text(verbatim: ZagAppLanguage.localized("Optional troubleshooting and recovery tools. Normal updates should not require manual exports."))
            }
            }

            if isAdmin {
            Section(ZagAppLanguage.localized("Self-Update")) {
                gate4ProgressDisplay

                if coordinator.pendingInstallation != nil && !gate4.isGate4Running {
                    Label(ZagAppLanguage.localized("Installation is awaiting verification"), systemImage: "clock.arrow.circlepath")
                        .font(.footnote)
                    Text(verbatim: ZagAppLanguage.localized("Do not start another update until this installation is verified."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if installStatus.hasPrefix("FAILED") || installStatus.hasPrefix("UNVERIFIED") {
                    Text(installStatus)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }

                if zagAdvancedSettingsUnlocked {
                    DisclosureGroup(ZagAppLanguage.localized("Developer diagnostics")) {
                        zagDeveloperDiagnostics
                    }
                }
            }
            }

        }
        .modifier(ZagSelfUpdateSectionSpacing())
        .task(id: zagBetaChannel) {
            await coordinator.checkWhenOpeningUpdatePage()
        }
        .modifier(ZagSelfUpdateNavigationRegistration())
        .onChange(of: frameSamplingStage) { frameSampler.enter($0) }
        .onDisappear { frameSampler.enter(nil) }
        // A NavigationLink in the up-to-date row would make the whole row a
        // navigation cell (chevron, full-row highlight, off-centre label).
        .navigationDestination(isPresented: $showsInstalledDetails) {
            ZagInstalledVersionView(release: coordinator.installedRelease)
        }
        .zagUpToDateForm($upToDateLayout)
        .fileImporter(isPresented: $showImportPicker, allowedContentTypes: [.json]) { result in
            inspectRecoveryFile(result)
        }
        .fileImporter(isPresented: $showSettingsPicker, allowedContentTypes: [.json]) { result in
            inspectSettingsFile(result)
        }
        .confirmationDialog(ZagAppLanguage.localized("Restore repositories?"), isPresented: $confirmRepositoryRestore) {
            Button(ZagAppLanguage.localized("Import Validated Repositories")) { restoreValidatedRepositories() }
        } message: {
            Text(verbatim: ZagAppLanguage.template("Submit {0} validated URLs to the existing repository importer. Existing sources are not deliberately deleted.", arguments: [ZagAppLanguage.argument(importPreview.count)]))
        }
        .confirmationDialog(ZagAppLanguage.localized("Restore theme colour?"), isPresented: $confirmSettingsRestore) {
            Button(ZagAppLanguage.localized("Restore Theme Colour")) {
                if let color = pendingThemeColor {
                    UserDefaults.standard.set(color, forKey: "Feather.userTintColor")
                    settingsImportStatus = "RESTORED — theme colour " + color
                    pendingThemeColor = nil
                }
            }
        } message: {
            Text(verbatim: ZagAppLanguage.localized("Only the Zag Store theme colour will change. No signing data, repositories, or other settings will be modified."))
        }
        .confirmationDialog(ZagAppLanguage.localized("Clear unverified installation record?"), isPresented: $showClearPendingConfirmation, titleVisibility: .visible) {
            Button(ZagAppLanguage.localized("Clear Pending Record"), role: .destructive) {
                guard !gate4.isGate4Running && !installBusy else { return }
                coordinator.clearFailedHandoff()
                handoffReadiness = []
                installStatus = "Previous unverified record cleared; no installation performed"
            }
        } message: {
            Text(verbatim: ZagAppLanguage.localized("This only removes the old pending verification record. It cannot cancel a native installation already in progress or prove that the earlier replacement failed."))
        }
        .confirmationDialog(ZagAppLanguage.localized("Replace the installed Zag Store?"), isPresented: $showInstallConfirmation, titleVisibility: .visible) {
            Button(ZagAppLanguage.localized("Attempt In-Place Replacement"), role: .destructive) {
                guard let uuid = preparedCandidateUUID,
                      let release = preparedOfficialRelease,
                      !installBusy, !gate4.isGate4Running else { return }
                installBusy = true
                installStatus = "Submitting upgrade-only installation; app may close"
                Task { @MainActor in
                    defer { installBusy = false }
                    do {
                        let request: NSFetchRequest<Signed> = Signed.fetchRequest()
                        request.fetchLimit = 1
                        request.predicate = NSPredicate(format: "uuid == %@", uuid)
                        guard let candidate = try Storage.shared.context.fetch(request).first else {
                            installStatus = "FAILED — selected candidate missing"
                            return
                        }
                        try await coordinator.installVerifiedSignedUpdate(candidate, release: release, userConfirmedSelfReplacement: true)
                        installStatus = "Installer returned; reopen to verify actual replacement"
                    } catch {
                        installStatus = "UNVERIFIED — " + error.localizedDescription
                    }
                }
            }
        } message: {
            Text(verbatim: ZagAppLanguage.localized("Zag Store will attempt an in-place upgrade using the selected signed update. iOS may close the app during replacement. No automatic uninstall or fresh-install fallback will be attempted. Continue only if you have a recovery copy."))
        }
        .navigationTitle(ZagAppLanguage.localized("Zag Store Update"))
        .navigationBarTitleDisplayMode(.inline)
    }
}


// Diagnostics reuse the same spectrum renderer as the primary morphing control.
private struct ZagSelfUpdateRainbowProgress: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    let progress: Double
    var isIndeterminate = false

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        ZagUpdateSpectrumSurface(morph: 1, progress: isIndeterminate ? 1 : progress,
                                 theme: .accentColor, moving: true)
    }
}


// Automatic installation is still disabled; channel selection controls manual checks.
private struct ZagStoreUpdateAutomaticPreferencesView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @AppStorage("ZagStore.updatePreferences.automaticChecks.v1")
    private var enabled = true
    @AppStorage("ZagStore.updatePreferences.wifiDownload.v1")
    private var wifiDownload = false
    @ObservedObject private var coordinator = ZagSelfUpdateCoordinator.shared

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        Form {
            Section {
                Toggle(ZagAppLanguage.localized("Automatically Check for Updates"), isOn: $enabled)
                    .tint(.green)
                    .onChange(of: enabled) { _ in
                        coordinator.preferencesChanged()
                    }
                Toggle(ZagAppLanguage.localized("Download Updates on Wi-Fi"), isOn: $wifiDownload)
                    .tint(.green)
                    .disabled(!enabled)
                    .onChange(of: wifiDownload) { _ in
                        coordinator.preferencesChanged()
                    }
                if wifiDownload {
                    Text(coordinator.automaticDownloadStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text(verbatim: ZagAppLanguage.localized("Checks on launch and when returning to Zag Store. When enabled, downloads use Wi-Fi only and are SHA-256 verified. Signing and installation still require your approval. Downloads run while Zag Store is active."))
            }
        }
        .navigationTitle(ZagAppLanguage.localized("Automatic Updates"))
        .navigationBarTitleDisplayMode(.inline)
        .zagAccountCloseButton()
    }
}

private struct ZagStoreUpdateBetaPreferencesView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @AppStorage(ZagSelfUpdateCoordinator.UpdateChannel.preferenceKey)
    private var channel = ZagSelfUpdateCoordinator.UpdateChannel.defaultPreference

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        Form {
            Section {
                ForEach(["off", "beta", "nightly"], id: \.self) { option in
                    Button {
                        Task { @MainActor in
                            guard channel != option else { return }
                            channel = option
                            ZagSelfUpdateCoordinator.shared.preferencesChanged()
                        }
                    } label: {
                        HStack {
                            Text(ZagUpdateChannelPresentation.title(for: option))
                                .foregroundStyle(.primary)
                            Spacer()
                            if channel == option {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                }
            } footer: {
                Text(verbatim: ZagAppLanguage.localized("Select the release channel. Switching channels clears the previous update and checks the new channel when automatic checks are enabled."))
            }
        }
        .navigationTitle(ZagAppLanguage.localized("Release Channel"))
        .navigationBarTitleDisplayMode(.inline)
        .zagAccountCloseButton()
    }
}


private struct ZagSelfUpdateSectionSpacing: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @ViewBuilder
    func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        if #available(iOS 17.0, *) {
            content.listSectionSpacing(.custom(16))
        } else {
            content
        }
    }
}


// Software Update destinations are registered at the account
// navigation root. Other presentation hosts retain a local fallback.

extension ZagSelfUpdateDestination {
    @MainActor
    @ViewBuilder
    var screen: some View {
        switch self {
        case .automaticUpdates:
            ZagStoreUpdateAutomaticPreferencesView()
        case .releaseChannel:
            ZagStoreUpdateBetaPreferencesView()
        case .installedDetails:
            ZagInstalledVersionView(
                release: ZagSelfUpdateCoordinator.shared.installedRelease
            )
        }
    }
}

private struct ZagSelfUpdateNavigationRegistration: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagInsideAccountPopup)
    private var insideAccountPopup

    @ViewBuilder
    func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        if insideAccountPopup {
            content
        } else {
            content.navigationDestination(
                for: ZagSelfUpdateDestination.self
            ) { destination in
                destination.screen
            }
        }
    }
}
