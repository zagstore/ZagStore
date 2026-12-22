//
//  FeatherApp.swift
//  Feather
//
//  Created by samara on 10.04.2025.
//

import SwiftUI
import UIKit
import Nuke
import IDeviceSwift
import OSLog
import BackgroundTasks
import CoreData
import AltSourceKit
import NimbleJSON

@main
struct FeatherApp: App {
	@UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
	private let storage = Storage.shared

	@AppStorage(ZagAppLanguage.preferenceKey)
	private var appLanguagePreference =
		ZagAppLanguage.initialize().rawValue

	@AppStorage(ZagPersonalTranslations.revisionKey)
	private var translationRevision = 0
    @Environment(\.scenePhase) private var translationScenePhase

	private var appLanguage: ZagAppLanguage {
		ZagAppLanguage.effective(
			ZagAppLanguage(rawValue: appLanguagePreference)
				?? .defaultLanguage
		)
	}

	init() {
        ZagAppLanguage.initialize()
		ZagRuntimeText.install()
#if ZAG_RUNTIME_SECURITY_LAB || ZAG_RUNTIME_LAB_LEGACY_IMPORT
		ZagRuntimeText.enableLaboratoryPresentation()
#endif
#if ZAG_RUNTIME_SECURITY_LAB
		ZagRuntimeCredentialBoundary.seedSyntheticCredential()
#endif
		if !ZagRuntimeCredentialBoundary.purgeLegacySharedSigningMaterial() {
			NSLog("Zag runtime remains locked: shared signing material could not be cleared")
		}
#if ZAG_RUNTIME_LAB_LEGACY_IMPORT
		ZagContainerInstallAction.enableLabLegacyImport()
#endif
		// Before any view or update check reads the channel.
		ZagUpdateChannelPreference.migrateToStableDefaultIfNeeded()
		if storage.storeLoadSucceeded { ZagOnboardingProgress.adoptExistingInstallation() }
	}

	var body: some Scene {
		WindowGroup {
			Group {
				if storage.storeLoadSucceeded {
					FeatherOperationalRoot(storage: storage)
				} else {
					VStack(spacing: 18) {
						Image(systemName: "externaldrive.badge.exclamationmark")
							.font(.system(size: 44)).foregroundStyle(.secondary)
						Text(verbatim: ZagAppLanguage.localized("Library Unavailable")).font(.title2.bold())
						Text(verbatim: ZagAppLanguage.localized("Zag Store could not open its local library. Your existing apps, certificates and library files have not been automatically deleted. Unlock your device, check available storage, then close and reopen Zag Store. If the issue persists, contact support before deleting the app."))
							.font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
					}
					.padding(28)
					.frame(maxWidth: 480)
					.frame(maxWidth: .infinity, maxHeight: .infinity)
					.onAppear { ZagStartupDiagnostics.mark("ui.storage-recovery") }
				}
			}
            .task(id: "\(appLanguage.rawValue)|\(translationScenePhase == .active)") {
                guard translationScenePhase == .active else { return }
                // Process-local discovery cache is empty on every cold start.
                ZagOfficialTranslations.shared.scheduleChecks(preferred: appLanguage.rawValue)
            }
			.environment(\.locale, appLanguage.locale)
			.environment(\.zagTranslationRevision, translationRevision)
			.environment(
				\.layoutDirection,
				appLanguage.isRightToLeft ? .rightToLeft : .leftToRight
			)
		}
	}
}

// The operational hierarchy (including its StateObjects and handoff
// modifiers) is never constructed while the persistent library is unavailable.
private struct FeatherOperationalRoot: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @StateObject private var launch = ZagPairingLaunchCoordinator()
	@Environment(\.scenePhase) private var scenePhase
	
	let heartbeat = HeartbeatManager.shared
	
	@StateObject var downloadManager = DownloadManager.shared
	let storage: Storage
	@AppStorage(ZagOnboardingProgress.completedKey) private var onboardingComplete = false
	/// The Setup Guide at the pairing step, after the saved pairing was
	/// removed. (Settings opens the full guide itself.)
	@State private var setupGuide: ZagOnboardingModel.Step?

	init(storage: Storage) {
		self.storage = storage
	}
	
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

			ZStack {
				ZagWallpaperBackground()

                // Shown once per installation; afterwards pairing stays optional,
                // as in Settings.
                if !onboardingComplete {
                    ZagOnboardingView(pairingRejected: launch.policy.status == .invalid) {
                        onboardingComplete = true
                        if !launch.policy.canEnterMain { launch.skip() }
                    }
                        .allowsHitTesting(launch.policy.splashFinished)
                        .accessibilityHidden(!launch.policy.splashFinished)
                } else {
                VariedTabbarView()
					.environment(\.managedObjectContext, storage.context)
					.modifier(ZagLegacyMobileDataBanner())
					.zagPairingRepairPrompt()
					.zagFloatingBanner { edge in
						// Manual transfers float above the app rather than
						// resizing the tab/navigation hierarchy.
						DownloadHeaderView(downloadManager: downloadManager, edge: edge)
							.padding(Edge.Set(edge), 4)
							.zagFoldAvoiding()
							.transition(.move(edge: edge).combined(with: .opacity))
						}
                }
				ZagAnimatedLaunchOverlay()
			}
            .fullScreenCover(item: $setupGuide) { start in
                ZagOnboardingView(pairingRejected: launch.policy.status == .invalid, start: start, close: {
                    if start == .pairing { ZagOnboardingProgress.pairingPending = false }
                    setupGuide = nil
                }) {
                    setupGuide = nil
                }
            }
            // Removing the pairing offers guided pairing at the next launch;
            // the rest of setup stays completed.
            .onChange(of: launch.policy.hasSavedPairing) { saved in
                if !saved && onboardingComplete { ZagOnboardingProgress.pairingPending = true }
            }
            #if ZAG_BYOC_HANDOFF
            .modifier(ZagCertificateHandoffPresenter())
            #endif
            #if os(iOS) && canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
            .modifier(ZagAutomaticIdentitySetupModifier(ready: launch.policy.splashFinished))
            #endif
            .onOpenURL { url in
                guard url.absoluteString.utf8.count <= 4 * 1024 * 1024 else { return }
                // Build 88: Home Screen and Shortcuts launches (validated by Containers).
                if ZagHomeScreenLaunch.claims(url) {
                    ZagHomeScreenLaunch.route(url)
                    return
                }
                // The host opens this Store copy without claiming the shared zagstore scheme.
                if ZagContainerHandoff.replyScheme.hasPrefix("zagstore-"),
                   url.absoluteString == ZagContainerHandoff.replyScheme + "://apps" {
                    launch.enqueue(ZagStoreURL.apps)
                    drainPendingURLs()
                    return
                }
                if ZagContainerHandoff.receive(url) { return }
                #if ZAG_BYOC_HANDOFF
                if let link = ZagCertificateHandoff.Link.parse(url) {
                    ZagCertificateHandoffCenter.shared.open(link)
                    return
                }
                #endif
                launch.enqueue(url)
                drainPendingURLs()
            }
            .task {
                ZagStartupDiagnostics.mark("ui.operational-task")
                // iOS 16 keeps the lockdown pairing alive with the heartbeat.
                // Enabled by the device gateway; start only enqueues work.
                if ZagRPPairingCore.shared.transport.isLegacy {
                    HeartbeatManager.shared.start()
                }
                ZagMainThreadStallMonitor.shared.start()
                // Restores Zag VPN after an interrupted operation and, when
                // chosen, connects it on launch.
                ZagVPNController.shared.start()
                // Apps rows' files load in the background, ready before Apps is opened.
                ZagLibraryPresentation.shared.start()
                launch.setSceneActive(scenePhase == .active)
                launch.startIfNeeded()
                // Setup was finished earlier: pairing stays optional, as in Settings.
                if onboardingComplete && !launch.policy.canEnterMain { launch.skip() }
                await ZagLaunchGate.shared.waitUntilSplashFinishes()
                launch.finishSplash()
                ZagStartupDiagnostics.mark("ui.splash-finished")
                offerPairingGuideIfNeeded()
				ZagBatchQuickActions.shared.setMainReady(launch.policy.canEnterMain)
                drainPendingURLs()
            }
            // Only a TCP-accepted RemotePairing endpoint is a recovery edge.
            // A tunnel may be operational while the service refuses connections.
            .onReceive(ZagLocalVPNMonitor.shared.$model.map { model -> Bool in
                if case .reachable = model.service { return true }
                return false
            }.removeDuplicates()) { reachable in
                launch.serviceReachabilityChanged(reachable)
            }
            .onChange(of: scenePhase) { phase in
                launch.setSceneActive(phase == .active)
                if phase == .background { ZagStartupDiagnostics.mark("app.background") }
				if phase == .active {
                    // Also after the splash: a scene that was in the background when
                    // it ended still holds the portrait request until refreshed.
                    // Requests are sent only when a scene's mask changes.
                    ZagLaunchOrientation.refresh()
					ZagBatchQuickActions.shared.drain()
					ZagAppleIDExpirationNotifications.shared.reconcile()
				}
			}
            .onChange(of: launch.policy.canEnterMain) { ready in
				ZagBatchQuickActions.shared.setMainReady(ready && launch.policy.splashFinished)
                Task { @MainActor in
                    await Task.yield()
                    drainPendingURLs()
                }
            }
			.animation(.smooth, value: downloadManager.manualDownloads.description)
			.onAppear { ZagInventorySnapshotRecorder.shared.start() }
            .onAppear {
                NotificationCenter.default.post(
                    name: Notification.Name("ZagStore.importBannerVisibilityDidChange"),
                    object: nil,
                    userInfo: ["visible": !downloadManager.manualDownloads.isEmpty]
                )
            }
            .onChange(of: downloadManager.manualDownloads.isEmpty) { isEmpty in
                NotificationCenter.default.post(
                    name: Notification.Name("ZagStore.importBannerVisibilityDidChange"),
                    object: nil,
                    userInfo: ["visible": !isEmpty]
                )
            }
			.onReceive(NotificationCenter.default.publisher(for: .heartbeatInvalidHost)) { _ in
				DispatchQueue.main.async {
					UIAlertController.showAlertWithOk(
						title: "InvalidHostID",
						message: ZagAppLanguage.localized("Your pairing file is invalid and is incompatible with your device, please import a valid pairing file.")
					)
				}
			}
			// dear god help me
			.onAppear {
				if let style = UIUserInterfaceStyle(rawValue: UserDefaults.standard.integer(forKey: "Feather.userInterfaceStyle")) {
					UIApplication.topViewController()?.view.window?.overrideUserInterfaceStyle = style
				}
				
				UIApplication.topViewController()?.view.window?.tintColor = UIColor(Color(hex: UserDefaults.standard.string(forKey: "Feather.userTintColor") ?? "#3F8EF7"))
			}
			.modifier(ZagDuoSceneOrientationReader())
			.zagHingePostureReader()
	}
	
    /// Once per removal (or once for an installation updated without a
    /// pairing), the guide opens at the pairing step; Not Now ends it.
    /// Existing users who finished setup before Zag VPN existed see its
    /// step once, without the rest of the welcome.
    private func offerPairingGuideIfNeeded() {
        if onboardingComplete, !ZagOnboardingProgress.vpnIntroduced, ZagVPNController.isAvailable {
            ZagOnboardingProgress.vpnIntroduced = true
            if ZagVPNController.shared.permission != .granted {
                setupGuide = .vpn
                return
            }
        }
        guard onboardingComplete, !ZagRPPairingCore.shared.hasSavedPairing else { return }
        let decided = UserDefaults.standard.object(forKey: ZagOnboardingProgress.pairingPendingKey) != nil
        guard !decided || ZagOnboardingProgress.pairingPending else { return }
        ZagOnboardingProgress.pairingPending = true
        setupGuide = .pairing
    }

    private func drainPendingURLs() {
        for url in launch.takeURLs() { _handleURL(url) }
    }

    private func _handleURL(_ url: URL) {
        guard let action = ZagDeepLink.parse(url) else {
            showLinkError("This link is incomplete or is not supported by Zag Store.")
            return
        }
        switch action {
        case .navigate:
            _ = ZagStoreRouter.open(url)
        case .returnFromVPN:
            break
        case .disabledExport:
            // "export-certificate" remains deliberately disabled for compatibility.
            ZagLogger.shared.warning("DeepLink", "Ignored external certificate export request")
        case .source(let remote):
            confirmLink("Add Source?", message: "Add a repository from \(remote.host ?? "this website")?") {
                FR.handleSource(remote.absoluteString) { }
            }
        case .download(let remote):
            confirmLink("Download App?", message: "Download an app from \(remote.host ?? "this website")? You can review and sign it in Apps before installing.") {
                _ = DownloadManager.shared.startDownload(from: remote)
            }
        case .certificate(let certificate):
            confirmLink("Import Signing Certificate?", message: "This link contains a signing identity. Import it only if you trust where it came from.") {
                importLinkedCertificate(certificate)
            }
        case .package(let file):
            importLinkedPackage(file)
        }
    }

    private func confirmLink(_ title: String, message: String, action: @escaping () -> Void) {
        guard let presenter = UIApplication.topViewController(), !(presenter is UIAlertController) else { return }
        UIAlertController.showAlertWithCancel(presenter, title: title, message: message, actions: [
            UIAlertAction(title: ZagAppLanguage.localized("Continue"), style: .default) { _ in action() }
        ])
    }

    private func showLinkError(_ message: String) {
        guard let presenter = UIApplication.topViewController(), !(presenter is UIAlertController) else { return }
        UIAlertController.showAlertWithOk(presenter, title: "Unable to Open Link", message: message)
    }

    private func importLinkedCertificate(_ certificate: ZagDeepLink.Certificate) {
        // The same validation as manual import (signing identity, profile,
        // duplicates), off the main thread; the validated bytes are stored.
        let existing = Set(Storage.shared.getAllCertificates().compactMap {
            Storage.shared.getProvisionFileDecoded(for: $0)?.UUID.lowercased()
        })
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                ZagCertificateImportValidation.validate(p12: certificate.p12, profile: certificate.provision,
                                                        password: certificate.password, existingUUIDs: existing)
            }.value
            guard let validated = result.validated else {
                showLinkError(result.message)
                return
            }
            FR.handleCertificateFiles(validated) { error in
                if let error { showLinkError(error.localizedDescription) }
                else { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            }
        }
    }

    private func importLinkedPackage(_ file: URL) {
        let scoped = file.startAccessingSecurityScopedResource()
        // Files must be explicitly granted by the document provider, or delivered
        // to the app's Inbox. An arbitrary sandbox path in a URL grants no access.
        let inbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Inbox", isDirectory: true)
        guard let resolved = ZagDeepLink.importLocation(file, grantedScope: scoped, inbox: inbox) else {
            if scoped { file.stopAccessingSecurityScopedResource() }
            showLinkError("Choose an IPA from Files using Import in Apps.")
            return
        }
        var importedUUID: String?
        FR.handlePackageFile(resolved, importedUUID: { importedUUID = $0 }) { error in
            if scoped { file.stopAccessingSecurityScopedResource() }
            if let error {
                showLinkError(error.localizedDescription)
            } else {
                ZagAppOperationRecorder.recordImport(uuid: importedUUID)
            }
        }
    }

}


@MainActor
final class ZagLaunchGate {
    static let shared = ZagLaunchGate()
    private var completed = false
    var isFinished: Bool { completed }
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilSplashFinishes() async {
        // No splash means no playback lifecycle to release the launch gate.
        // Unblock repository refresh even if the overlay never appears.
        if !ZagSplashPreferences.isEnabled {
            finish()
            return
        }
        if completed { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func finish() {
        guard !completed else { return }
        ZagStartupDiagnostics.mark("ui.interactive")
        ZagPerformanceMonitor.shared.markInteractive()
        completed = true
        // All normal/skip/disabled/fallback exits share this release.
        ZagLaunchOrientation.refresh()
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
        NotificationCenter.default.post(
            name: .zagLaunchSplashVisibilityDidChange,
            object: nil,
            userInfo: ["visible": false]
        )
        // After the interface is interactive; returns at once (website-signed copies only).
        ZagFirstLaunchReporter.launchBecameInteractive()
        // Foreground usage activity; independent of the report above, returns at once.
        ZagActivityReporter.launchBecameInteractive()
        #if ZAG_LIVE_EXPERIMENT
        // G5 experiment builds only: the campaign's launch checks (E5, C1–C4, C7).
        ZagLiveExperimentLaunch.run()
        #endif
    }
}

enum ZagSplashPreferences {
    static let enabledKey = "ZagStore.animatedSplashEnabled"
    static var isEnabled: Bool {
        // Opt-out: existing installations see the animation by default.
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }
}

/// The system launch frame is the exact first frame of the Kling master.
/// On normal cold starts, Zag Store
/// plays the ORIGINAL 5-second cinematic master (including its audio track).
/// A precise, native text reveal is layered above the unmodified video.
/// Reduced Motion and missing bundled video fall back to the existing
/// colour-preserving still/native Core Animation path.
private struct ZagAnimatedLaunchOverlay: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var updateCoordinator = ZagSelfUpdateCoordinator.shared
    @AppStorage(ZagSplashPreferences.enabledKey) private var enabled = true
    @AppStorage("ZagStore.splashSoundEnabled") private var soundEnabled = true
    @State private var opacity: Double = 1
    @State private var exitRequested = false
    @State private var dismissed = false
    @State private var videoFadeStarted = false
    @State private var skipVideoRequested = false
    @State private var presentation = ZagSplashOrientationPolicy.Presentation.awaitingPortrait
    @State private var sceneOrientation = ZagSplashOrientationPolicy.SceneOrientation.unknown
    @State private var portraitWaitExpired = false

    // Read once per process: a change of history must not swap the splash mid-launch.
    private static let videoAvoided = ZagLaunchHistory.shared.prefersCoreAnimationSplash

    private var playsVideo: Bool {
        !reduceMotion && ZagCinematicSplashView.available && !Self.videoAvoided
    }

    /// Info.plist keeps iPhone scenes portrait; only iPad needs to check.
    private var requiresPortraitCheck: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        Group {
            // The launch gate is one-shot for the process lifetime. Changing
            // Settings must never recreate the video or restart its audio.
            if enabled && !dismissed && !ZagLaunchGate.shared.isFinished {
                Group {
                    if presentation != .animated {
                        // The system launch screen's own image, so a scene
                        // still rotating to portrait never shows animation.
                        // Filled within the proposed size, never enlarging the root stack.
                        Color.clear
                            .overlay {
                                Image("ZagSplashVideoFirstFrame")
                                    .resizable()
                                    .scaledToFill()
                            }
                            .clipped()
                    } else if playsVideo {
                        ZagCinematicSplashView(
                            soundEnabled: soundEnabled,
                            skipRequested: skipVideoRequested,
                            onExitReady: beginVideoFade,
                            onFinished: finishVideo,
                            postUpdateMessage: { updateCoordinator.postUpdateMessage },
                            onPostUpdateMessageDisplayed: acknowledgePostUpdateMessage
                        )
                        // A transparent full-screen gesture surface: no Skip
                        // affordance competes with the original Z artwork.
                        .overlay {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { skipVideoRequested = true }
                                .accessibilityLabel(ZagAppLanguage.localized("Skip introduction"))
                                .accessibilityAddTraits(.isButton)
                        }
                    } else {
                        ZagSplashAnimationStage(
                            reduceMotion: reduceMotion,
                            exiting: exitRequested,
                            postUpdateMessage: { updateCoordinator.postUpdateMessage },
                            onPostUpdateMessageDisplayed: acknowledgePostUpdateMessage
                        )
                    }
                }
                .ignoresSafeArea()
                .background {
                    ZagSceneOrientationProbe { sceneOrientation = $0 }
                        .ignoresSafeArea()
                }
                .opacity(opacity)
                .allowsHitTesting(true)
                .onAppear {
                    ZagLaunchOrientation.refresh()
                    advancePresentation()
                }
                // Keep the invisible Skip introduction button reachable to
                // VoiceOver; the video itself has no announced elements.
            }
        }
        .onChange(of: sceneOrientation) { _ in advancePresentation() }
        .onChange(of: portraitWaitExpired) { _ in advancePresentation() }
        // A scene disconnected mid-splash must not leave the launch gate (and
        // the iPad portrait request) held for the rest of the process.
        .onDisappear { complete() }
        .task {
            guard enabled else { return }
            try? await Task.sleep(for: .milliseconds(Int64(ZagSplashOrientationPolicy.portraitWait * 1000)))
            guard !Task.isCancelled else { return }
            portraitWaitExpired = true
        }
        .task {
            // Every splash path ends: a stalled decoder, a rendering view that
            // never lays out, or a lost completion callback cannot hold launch.
            guard enabled else { return }
            try? await Task.sleep(for: .milliseconds(Int64(ZagSplashOrientationPolicy.maximumDuration * 1000)))
            guard !Task.isCancelled, !dismissed else { return }
            ZagStartupDiagnostics.mark("splash.watchdog")
            complete()
        }
        .task(id: presentation) {
            guard enabled else {
                complete()
                return
            }
            guard presentation == .animated else { return }
            ZagStartupDiagnostics.mark(playsVideo ? "splash.video" : "splash.core-animation")
            // Video completion comes from AVPlayerItemDidPlayToEndTime, not
            // an approximation that can drift with decode/startup latency.
            if playsVideo { return }

            if reduceMotion {
                try? await Task.sleep(for: .milliseconds(370))
            } else {
                try? await Task.sleep(
                    for: .milliseconds(Int64(
                        ZagSplashTimeline.heroHoldEnd * 1000
                    ))
                )
                guard !Task.isCancelled, !dismissed else { return }
                exitRequested = true
                let gap = ZagSplashTimeline.screenFadeStart
                    - ZagSplashTimeline.heroHoldEnd
                try? await Task.sleep(
                    for: .milliseconds(Int64(gap * 1000))
                )
            }

            guard !Task.isCancelled, !dismissed else { return }
            withAnimation(.easeInOut(
                duration: reduceMotion
                    ? 0.01 : ZagSplashTimeline.screenFadeDuration
            )) {
                opacity = 0
            }
            try? await Task.sleep(
                for: .milliseconds(Int64(
                    (reduceMotion ? 0.02 :
                        ZagSplashTimeline.finish
                            - ZagSplashTimeline.screenFadeStart) * 1000
                ))
            )
            guard !Task.isCancelled, !dismissed else { return }
            complete()
        }
        .onChange(of: enabled) { value in
            if !value { complete() }
        }
    }

    private func beginVideoFade() {
        guard !dismissed, !videoFadeStarted else { return }
        videoFadeStarted = true
        // The motto has already withdrawn. Now the unmodified video
        // dissolves into the real, fully-mounted Zag Store interface.
        withAnimation(.easeInOut(duration: 0.28)) {
            opacity = 0
        }
    }

    private func finishVideo() {
        guard !dismissed else { return }
        let wasFading = videoFadeStarted
        beginVideoFade()
        Task { @MainActor in
            // Normally the video finishes 0.28 s after the exit cue. If it
            // ends unexpectedly, let the same transition complete first.
            try? await Task.sleep(for: .milliseconds(
                wasFading ? 55 : 310
            ))
            complete()
        }
    }

    private func advancePresentation() {
        guard enabled, !dismissed else { return }
        let next = ZagSplashOrientationPolicy.next(
            presentation, requiresPortraitCheck: requiresPortraitCheck,
            scene: sceneOrientation, waitExpired: portraitWaitExpired
        )
        guard next != presentation else { return }
        if next == .skip {
            // Never rotate the animation: withdraw it at once, in either
            // orientation, and let the app appear in the scene's orientation.
            ZagStartupDiagnostics.mark(presentation == .animated ? "splash.left-portrait" : "splash.portrait-unavailable")
            opacity = 0
            complete()
        }
        presentation = next
    }

    private func acknowledgePostUpdateMessage(_ message: ZagPostUpdateMessage) {
        guard opacity > 0.5, !dismissed, !exitRequested, !videoFadeStarted else { return }
        updateCoordinator.acknowledgePostUpdateMessageDisplayed(message)
    }

    private func complete() {
        guard !dismissed else { return }
        dismissed = true
        ZagLaunchGate.shared.finish()
    }
}

/// The system owns scene geometry. Request portrait while the cinematic
/// intro is visible, without opting out of iPad multitasking or using KVC.
/// After launch the original iPad orientation set is restored immediately.
/// The request can be declined (windowed iPadOS); the overlay then never
/// shows animation in landscape (ZagSplashOrientationPolicy).
@MainActor
private enum ZagLaunchOrientation {
    /// The mask last requested for each scene session, so activation and
    /// re-appearance never repeat a request (no rotation oscillation).
    private static var requested: [String: UIInterfaceOrientationMask.RawValue] = [:]

    static var mask: UIInterfaceOrientationMask {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return .portrait }
        if Storage.shared.storeLoadSucceeded, ZagSplashPreferences.isEnabled,
           !ZagLaunchGate.shared.isFinished { return .portrait }
        return .all
    }

    static func mask(for window: UIWindow?) -> UIInterfaceOrientationMask {
        if UIDevice.current.userInterfaceIdiom == .pad { return mask }
        guard let scene = window?.windowScene, ZagDuoSceneOrientation.isKnown(scene),
              ZagLaunchGate.shared.isFinished else { return .portrait }
        return [.portrait, .landscapeLeft, .landscapeRight]
    }

    static func refresh() {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            ZagDuoSceneOrientation.refresh()
            return
        }
        let allowed = mask
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        requested = requested.filter { key, _ in scenes.contains { $0.session.persistentIdentifier == key } }
        for scene in scenes
            where scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive {
            let key = scene.session.persistentIdentifier
            guard requested[key] != allowed.rawValue else { continue }
            requested[key] = allowed.rawValue
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            // On windowed iPadOS this is a request, not a guaranteed lock.
            // No retries or forced physical-device orientation.
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: allowed)) { _ in
                if allowed == .portrait { ZagStartupDiagnostics.mark("orientation.portrait-declined") }
            }
        }
    }
}

/// Reports the hosting scene's orientation to the splash overlay: at first
/// layout, and whenever rotation or a window resize changes its geometry.
private struct ZagSceneOrientationProbe: UIViewRepresentable {
    let changed: (ZagSplashOrientationPolicy.SceneOrientation) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.changed = changed
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.changed = changed
    }

    final class ProbeView: UIView {
        var changed: ((ZagSplashOrientationPolicy.SceneOrientation) -> Void)?
        private var reported: ZagSplashOrientationPolicy.SceneOrientation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        private func report() {
            guard let window, let scene = window.windowScene else { return }
            let interface = scene.effectiveGeometry.interfaceOrientation
            let orientation = ZagSplashOrientationPolicy.orientation(
                interfaceIsPortrait: interface == .unknown ? nil : interface.isPortrait,
                size: window.bounds.size
            )
            guard orientation != .unknown, orientation != reported else { return }
            reported = orientation
            // Never mutate SwiftUI state from inside a layout pass.
            DispatchQueue.main.async { [weak self] in self?.changed?(orientation) }
        }
    }
}

// Foldable orientation is a scene property, not a global phone/iPad heuristic.
// A real hinge reading is required; ordinary iPhones remain portrait-only.
@MainActor
private enum ZagDuoSceneOrientation {
    private static var known: Set<String> = []
    private static var applied: [String: UIInterfaceOrientationMask.RawValue] = [:]

    static func isKnown(_ scene: UIWindowScene) -> Bool {
        known.contains(scene.session.persistentIdentifier)
    }

    static func observe(_ scene: UIWindowScene) {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        known.insert(scene.session.persistentIdentifier)
        refresh()
    }

    static func refresh() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let live = Set(scenes.map { $0.session.persistentIdentifier })
        known.formIntersection(live)
        applied = applied.filter { live.contains($0.key) }
        for scene in scenes where isKnown(scene) {
            guard scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive,
                  let window = scene.windows.first else { continue }
            let key = scene.session.persistentIdentifier
            let allowed = ZagLaunchOrientation.mask(for: window)
            guard applied[key] != allowed.rawValue else { continue }
            applied[key] = allowed.rawValue
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            // Do not force a particular rotation. UIKit selects the geometry.
        }
    }
}

private struct ZagDuoSceneOrientationReader: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagHingePosture) private var posture
    func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        content.background {
            ZagDuoSceneProbe(hasHinge: posture.status != .unavailable)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

@MainActor
private struct ZagDuoSceneProbe: UIViewRepresentable {
    let hasHinge: Bool
    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.hasHinge = hasHinge
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: Probe, context: Context) {
        view.hasHinge = hasHinge
        view.report()
    }
    final class Probe: UIView {
        var hasHinge = false
        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }
        func report() {
            guard hasHinge else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.hasHinge, let scene = self.window?.windowScene else { return }
                ZagDuoSceneOrientation.observe(scene)
            }
        }
    }
}

class AppDelegate: NSObject, UIApplicationDelegate {
    @MainActor
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        ZagLaunchOrientation.mask(for: window)
    }

	func application(
		_ application: UIApplication,
		configurationForConnecting session: UISceneSession,
		options: UIScene.ConnectionOptions
	) -> UISceneConfiguration {
		let configuration = session.configuration
		if Storage.shared.storeLoadSucceeded {
			if let shortcut = options.shortcutItem { _ = ZagBatchQuickActions.shared.receive(shortcut) }
			configuration.delegateClass = ZagBatchSceneDelegate.self
		}
		return configuration
	}

	func application(
		_ application: UIApplication,
		performActionFor shortcutItem: UIApplicationShortcutItem,
		completionHandler: @escaping (Bool) -> Void
	) {
		guard Storage.shared.storeLoadSucceeded else { completionHandler(false); return }
		completionHandler(ZagBatchQuickActions.shared.receive(shortcutItem))
	}

	func application(
		_ application: UIApplication,
		didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
	) -> Bool {
		ZagStartupDiagnostics.mark("delegate.begin")
		// Evidence for a launch that ended early (crash or watchdog), in
		// the existing logs and diagnostic report. Fixed stage names only.
		if let summary = ZagLaunchHistory.shared.previousLaunchSummary {
			ZagLogger.shared.warning("Startup", summary)
		}
		guard Storage.shared.storeLoadSucceeded else {
			ZagStartupDiagnostics.mark("delegate.recovery-only")
			return true
		}
		// App Activity's log marks where it starts, so earlier history and
		// new events never overlap. Off the main thread: launch never waits.
		DispatchQueue.global(qos: .utility).async { ZagAppOperationLog.shared.begin() }
		// This is the earliest stable app-delegate milestone. Store the
		// monotonic timestamp only if diagnostics were enabled previously.
		if UserDefaults.standard.bool(forKey: ZagPerformanceSettings.enabledKey) {
			let launchStarted = ProcessInfo.processInfo.systemUptime
			Task { @MainActor in
				ZagPerformanceMonitor.shared.markLaunchStarted(at: launchStarted)
			}
		}
		let shortcut = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem
		if let shortcut { _ = ZagBatchQuickActions.shared.receive(shortcut) }
		application.shortcutItems = [ZagBatchOperation.update, .refresh].map {
			UIApplicationShortcutItem(type: $0.shortcutType, localizedTitle: $0.title,
				localizedSubtitle: nil, icon: UIApplicationShortcutIcon(systemImageName: $0.icon), userInfo: nil)
		}
		_createPipeline()
		ZagStartupDiagnostics.mark("delegate.pipeline-ready")
		_createDocumentsDirectories()
		ResetView.clearWorkCache()
		ZagStartupDiagnostics.mark("delegate.directories-ready")
		_addDefaultCertificates()
		ZagCertificateArchive.migrateStoredRecords()
		ZagStartupDiagnostics.mark("delegate.certificate-migration-scheduled")
		ZagAppleIDExpirationNotifications.shared.register()
		ZagBackgroundUpdateRefresh.shared.register()
		ZagBackgroundUpdateRefresh.shared.applySchedulingPreference()
		ZagStartupDiagnostics.mark("delegate.background-ready")
		application.isIdleTimerDisabled = UserDefaults.standard.bool(
			forKey: "ZagStore.disableIdleTimeout"
		)
		return true
	}
	
	private func _createPipeline() {
		DataLoader.sharedUrlCache.diskCapacity = 0
		
		let pipeline = ImagePipeline {
			let dataLoader: DataLoader = {
				let config = URLSessionConfiguration.default
				config.urlCache = nil
				return DataLoader(configuration: config)
			}()
			let dataCache = try? DataCache(name: "thewonderofyou.Feather.datacache") // disk cache
			let imageCache = Nuke.ImageCache() // memory cache
			dataCache?.sizeLimit = 500 * 1024 * 1024
			imageCache.costLimit = 100 * 1024 * 1024
			$0.dataCache = dataCache
			$0.imageCache = imageCache
			$0.dataLoader = dataLoader
			$0.dataCachePolicy = .automatic
			$0.isStoringPreviewsInMemoryCache = false
		}
		
		ImagePipeline.shared = pipeline
	}
	
	private func _createDocumentsDirectories() {
		let fileManager = FileManager.default

		let directories: [URL] = [
			fileManager.archives,
			fileManager.certificates,
			fileManager.signed,
			fileManager.unsigned
		]
		
		for url in directories {
			try? fileManager.createDirectoryIfNeeded(at: url)
		}
	}
	
	private func _addDefaultCertificates() {
		guard
			UserDefaults.standard.bool(forKey: "feather.didImportDefaultCertificates") == false,
			let signingAssetsURL = Bundle.main.url(forResource: "signing-assets", withExtension: nil)
		else {
			return
		}
		
		do {
			let folderContents = try FileManager.default.contentsOfDirectory(
				at: signingAssetsURL,
				includingPropertiesForKeys: nil,
				options: .skipsHiddenFiles
			)
			
			for folderURL in folderContents {
				guard folderURL.hasDirectoryPath else { continue }
				
				let certName = folderURL.lastPathComponent
				
				let p12Url = folderURL.appendingPathComponent("cert.p12")
				let provisionUrl = folderURL.appendingPathComponent("cert.mobileprovision")
				let passwordUrl = folderURL.appendingPathComponent("cert.txt")
				
				guard
					FileManager.default.fileExists(atPath: p12Url.path),
					FileManager.default.fileExists(atPath: provisionUrl.path),
					FileManager.default.fileExists(atPath: passwordUrl.path)
				else {
					Logger.misc.warning("Skipping \(certName): missing required files")
					continue
				}
				
				guard let password = ZagSigningAssetPassword.decode(try Data(contentsOf: passwordUrl)) else {
					Logger.misc.warning("Skipping \(certName): cert.txt is not UTF-8 text")
					continue
				}
				
				Task { @MainActor in
					let result = await FR.validateCertificateFiles(p12URL: p12Url, provisionURL: provisionUrl, password: password)
					guard let validated = result.validated else {
						Logger.misc.warning("Skipping \(certName): \(result.message, privacy: .public)")
						return
					}
					FR.handleCertificateFiles(validated, certificateName: certName, isDefault: true) { error in
						if let error { Logger.misc.error("Could not add \(certName): \(error.localizedDescription)") }
					}
				}
			}
			UserDefaults.standard.set(true, forKey: "feather.didImportDefaultCertificates")
		} catch {
			Logger.misc.error("Failed to list signing-assets: \(error)")
		}
	}

	
	func applicationDidEnterBackground(_ application: UIApplication) {
		guard Storage.shared.storeLoadSucceeded else { return }
		ZagBackgroundUpdateRefresh.shared.applySchedulingPreference()
		if ZagRPPairingCore.shared.isRunning {
			ZagRPPairingCore.shared.refreshPairingBackgroundTime()
		}
	}

	func applicationDidBecomeActive(_ application: UIApplication) {
		guard Storage.shared.storeLoadSucceeded else { return }
		ZagBatchQuickActions.shared.drain()
		ZagAppleIDExpirationNotifications.shared.reconcile()
		if ZagRPPairingCore.shared.isRunning {
			ZagRPPairingCore.shared.refreshPairingBackgroundTime()
		}
	}

}


// MARK: - Zag Store Background Update Refresh

final class ZagBackgroundUpdateRefresh {
	static let shared = ZagBackgroundUpdateRefresh()

	private let taskIdentifier = "com.cwd43.gu29.background-update-check"
	private var registrationAttempted = false
	private var registered = false
	private let refreshInterval: TimeInterval = 60 * 60 * 4
	private let dataService = NBFetchService()
	static let enabledKey = "ZagStore.backgroundUpdatesEnabled"
	static let automaticPreparationKey = "ZagStore.automaticUpdatePreparation"
	static let automaticInstallationKey = "ZagStore.automaticUpdateInstallation"

	private init() {}

	private var schedulingEnabled: Bool {
		UserDefaults.standard.bool(forKey: Self.enabledKey) ||
		UserDefaults.standard.bool(forKey: ZagAppleIDMaintenancePolicy.automaticKey)
	}

	func register() {
		guard !registrationAttempted else { return }
		registrationAttempted = true
		let permitted = Bundle.main.object(forInfoDictionaryKey: ZagBackgroundTaskIdentifiers.permittedKey) as? [String] ?? []
		guard permitted.contains(taskIdentifier) else {
			ZagStartupDiagnostics.mark("background.refresh-not-permitted")
			return
		}
		registered = BGTaskScheduler.shared.register(
			forTaskWithIdentifier: taskIdentifier,
			using: nil
		) { task in
			guard let refreshTask = task as? BGAppRefreshTask else {
				task.setTaskCompleted(success: false)
				return
			}
			self.handle(refreshTask)
		}
		ZagStartupDiagnostics.mark(registered ? "background.refresh-registered" : "background.refresh-refused")
	}

	func applySchedulingPreference() {
		if schedulingEnabled {
			schedule()
		} else {
			cancel()
		}
	}

	func cancel() {
		guard registered else { return }
		BGTaskScheduler.shared.cancel(
			taskRequestWithIdentifier: taskIdentifier
		)
		Logger.misc.info("[Zag Store Background] Background updates disabled")
	}

	func schedule() {
		guard registered else { return }
		guard schedulingEnabled else {
			cancel()
			return
		}

		BGTaskScheduler.shared.cancel(
			taskRequestWithIdentifier: taskIdentifier
		)

		let request = BGAppRefreshTaskRequest(
			identifier: taskIdentifier
		)
		request.earliestBeginDate = Date(
			timeIntervalSinceNow: refreshInterval
		)

		do {
			try BGTaskScheduler.shared.submit(request)
			Logger.misc.info(
				"[Zag Store Background] Update refresh scheduled"
			)
		} catch {
			Logger.misc.error(
				"[Zag Store Background] Schedule failed: \(error.localizedDescription)"
			)
		}
	}

	private func handle(_ task: BGAppRefreshTask) {
		// Every execution schedules the next opportunity before doing network
		// work, so an expiration or termination does not break the chain.
		schedule()

		// iOS requires exactly one completion, including when the task expires.
		// Without it the system reduces future background refresh time.
		let completion = ZagOnceCompletion { success in
			task.setTaskCompleted(success: success)
		}

		let work = Task {
			let defaults = UserDefaults.standard
			var refreshSucceeded = true
			if defaults.bool(forKey: ZagAppleIDMaintenancePolicy.automaticKey), !Task.isCancelled {
				let result = await ZagBatchCoordinator.shared.run(.refresh, origin: .automatic)
				refreshSucceeded = !result.needsAttention
			}
			let success: Bool
			if defaults.bool(forKey: Self.enabledKey), !Task.isCancelled {
				success = await refreshRepositoriesAndUpdates()
			} else {
				success = true
			}
			completion.complete(success: success && refreshSucceeded && !Task.isCancelled)
		}

		task.expirationHandler = {
			work.cancel()
			if completion.complete(success: false) {
				Logger.misc.warning("[Zag Store Background] Update refresh expired before finishing")
			}
		}
	}

	func refreshNow() async -> Bool {
		await refreshRepositoriesAndUpdates()
	}

	private func refreshRepositoriesAndUpdates() async -> Bool {
		let snapshotStartedAt = Date()
		let sources = Storage.shared.getSources()
		guard !sources.isEmpty else {
			await MainActor.run {
				UpdateManager.shared.refresh(repositories: [])
			}
			return true
		}

		var repositories: [ASRepository] = []

		await withTaskGroup(of: ASRepository?.self) { group in
			for source in sources {
				guard let url = source.sourceURL else { continue }

				group.addTask {
					await withCheckedContinuation { continuation in
						self.dataService.fetch(from: url) {
							(result: Result<ASRepository, Error>) in
							switch result {
							case .success(let repository):
								continuation.resume(returning: repository)
							case .failure:
								continuation.resume(returning: nil)
							}
						}
					}
				}
			}

			for await repository in group {
				if let repository {
					repositories.append(repository)
				}
			}
		}

		guard !Task.isCancelled else { return false }

		// Never publish a partial repository snapshot. A transient source
		// failure would otherwise make valid updates disappear until the next
		// successful refresh. The last complete snapshot remains authoritative.
		guard repositories.count == sources.count else {
			Logger.misc.warning(
				"[Zag Store Background] Incomplete refresh: \(repositories.count)/\(sources.count) repositories. Keeping previous update state."
			)
			return false
		}

		let completedRepositories = repositories

		await MainActor.run {
			// Dropped if a foreground refresh started later and already
			// published: an older snapshot never replaces a newer one.
			UpdateManager.shared.refresh(
				repositories: completedRepositories,
				snapshotStartedAt: snapshotStartedAt
			)
		}

		guard !Task.isCancelled else { return false }

		if UserDefaults.standard.bool(forKey: Self.automaticPreparationKey) {
			let updates = await MainActor.run { UpdateManager.shared.updates }
			for update in updates {
				guard !Task.isCancelled else { return false }
				do {
					let signedUUID = try await ZagUpdateTransactionManager.shared.prepareAsync(update, interactive: false)
					Logger.misc.info("[Zag Store Background] Prepared update for \(update.app.currentName)")

					if UserDefaults.standard.bool(forKey: Self.automaticInstallationKey) {
						if try await ZagUpdateTransactionManager.shared.installPreparedUpdate(signedUUID: signedUUID) {
							Logger.misc.info("[Zag Store Background] Installed update for \(update.app.currentName)")
						}
					}
				} catch {
					Logger.misc.error("[Zag Store Background] Automatic update failed for \(update.app.currentName): \(error.localizedDescription)")
				}
			}
		}

		Logger.misc.info(
			"[Zag Store Background] Refreshed \(repositories.count) repositories"
		)
		return true
	}
}
