import SwiftUI
import NimbleViews
import IDeviceSwift
import UniformTypeIdentifiers

/// Installation on iOS/iPadOS 16: an imported lockdown pairing file,
/// Zag VPN and the lockdown heartbeat. Mirrors the RPPairing screen.
///
/// Every row only reads published state or enqueues work: device I/O runs
/// on worker threads with deadlines (ZagLegacyLockdownWorker), and the
/// heartbeat's `start` never waits. Presentations are attached once, to the
/// list itself, never to a group of sections.
struct ZagLegacyInstallationView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	@ObservedObject private var core = ZagRPPairingCore.shared
	@ObservedObject private var vpn = ZagLocalVPNMonitor.shared
	@StateObject private var heartbeat = ZagLegacyHeartbeatObserver()
	@ObservedObject private var running = ZagRunningInstallation.shared
	@State private var importing = false
	@State private var confirmingRemoval = false
	@State private var notice: Notice?
	@ObservedObject private var zagVPN = ZagVPNController.shared

	private struct Notice: Identifiable {
		let id = UUID()
		let title: String
		let message: String
	}

	static let pairingTypes: [UTType] = [.mobiledevicepairing, .xmlPropertyList, .propertyList]
	static let pairingGuideURL = URL(string: "https://github.com/claration/Impactor#pairing-file")

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		NBList(ZagAppLanguage.localized("Installation")) {
			statusSection
			pairingSection
			networkSection
			helpSection
			diagnosticsSection
		}
		.zagDeferredDestinations(for: Self.self)
		.tint(Color(hex: themeColorHex))
		.safeAreaInset(edge: .bottom) {
			Color.clear.frame(height: 48)
		}
		.fileImporter(isPresented: $importing, allowedContentTypes: Self.pairingTypes, allowsMultipleSelection: false) { result in
			importPairing(result)
		}
		.sheet(isPresented: $confirmingRemoval) {
			ZagRemovalConfirmationSheet(
				title: "Remove Pairing File?",
				message: "Zag Store will delete its copy of the pairing file and stop the heartbeat. Installed apps and Apple IDs are not affected. To revoke trust on the device, reset Location & Privacy or remove the pairing on the computer that created it.",
				destructiveTitle: "Remove",
				confirm: removePairing,
				cancel: { confirmingRemoval = false }
			)
			.modifier(ZagRemovalSheetPresentation())
		}
		.alert(item: $notice) { notice in
			Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .cancel(Text(verbatim: ZagAppLanguage.localized("OK"))))
		}
		.onAppear {
			ZagLocalVPNMonitor.shared.startIfNeeded()
			checkIfIdle()
		}
		.onReceive(NotificationCenter.default.publisher(for: .heartbeatInvalidHost)) { _ in
			notice = Notice(title: "Pairing Rejected", message: ZagLegacyInstallationText.rejected)
		}
	}

	// MARK: Sections

	private var statusSection: some View {
		Section {
			ZagInstallationStatusRow(title: "Method", systemImage: "cable.connector",
			                         value: "Pairing File", indicator: "iphone.gen1", color: .secondary)
			ZagInstallationStatusRow(title: "Pairing", usesPairingIcon: true,
			                         value: pairing.text, indicator: pairing.icon, color: pairing.color)
			ZagInstallationStatusRow(title: zagVPN.capability == .available ? "Zag VPN" : "External Tunnel", systemImage: "network",
			                         value: tunnel.text, indicator: tunnel.icon, color: tunnel.color)
			ZagInstallationStatusRow(title: "Device Services", systemImage: "arrow.down.app",
			                         value: connection.text, indicator: connection.icon, color: connection.color)
			ZagInstallationStatusRow(title: "Heartbeat", systemImage: "waveform.path.ecg",
			                         value: heartbeatState.text, indicator: heartbeatState.icon, color: heartbeatState.color)
			ZagInstallationStatusRow(title: "Developer Mode", developerModeIcon: true,
			                         value: developerMode.text, indicator: developerMode.icon, color: developerMode.color)
			ZagInstallationStatusRow(title: "Self-Renewal", systemImage: "arrow.triangle.2.circlepath",
			                         value: selfRenewal.text, indicator: selfRenewal.icon, color: selfRenewal.color)
		} header: {
			Text(verbatim: ZagAppLanguage.localized("Status"))
		} footer: {
			Text(ZagLegacyInstallationText.troubleshooting(
				hasPairing: core.hasSavedPairing,
				pairingRejected: pairingRejected,
				tunnelUp: tunnelUp,
				servicesVerified: servicesVerified,
				developerMode: core.legacyDeveloperMode
			))
			.fixedSize(horizontal: false, vertical: true)
		}
	}

	private var pairingSection: some View {
		Section {
			Button {
				importing = true
			} label: {
				Label(core.pairingFileExists ? ZagAppLanguage.localized("Replace Pairing File") : ZagAppLanguage.localized("Import Pairing File"), systemImage: "square.and.arrow.down")
					.labelStyle(ZagInstallationRowLabelStyle(tinted: false))
			}
			.disabled(core.isTransportBusy || core.isGate4Running)

			if let identity = core.pairedIdentity, core.hasSavedPairing {
				HStack {
					Label(identity.name, systemImage: identity.model.hasPrefix("iPad") ? "ipad" : "iphone")
						.labelStyle(ZagInstallationRowLabelStyle(tinted: true))
					Spacer()
					Text(identity.model)
						.font(ZagInstallationStatusStyle.font)
						.foregroundStyle(.secondary)
				}
				.accessibilityElement(children: .combine)
			}

			if core.pairingFileExists {
				Button(action: reconnect) {
					Label(core.isGate2Running ? ZagAppLanguage.localized("Checking…") : ZagAppLanguage.localized("Reconnect"), systemImage: "arrow.clockwise")
						.labelStyle(ZagInstallationRowLabelStyle(tinted: false))
				}
				.disabled(core.isGate2Running)

				Button(role: .destructive) {
					confirmingRemoval = true
				} label: {
					Label(ZagAppLanguage.localized("Remove Pairing File"), systemImage: "minus.circle")
						.labelStyle(ZagInstallationRowLabelStyle(tinted: false))
				}
				.foregroundStyle(.red)
				.disabled(core.isTransportBusy || core.isGate4Running)
			}
		} header: {
			Text(verbatim: ZagAppLanguage.localized("Pairing File"))
		} footer: {
			Text(verbatim: ZagAppLanguage.localized("iOS 16 installs through a lockdown pairing file created on a computer that has paired with this device. Replacing it keeps the current file until the new one is validated."))
				.fixedSize(horizontal: false, vertical: true)
		}
	}

	private var networkSection: some View {
		Section {
			if !tunnelUp, zagVPN.canConnect {
				Button {
					Task { _ = await zagVPN.connect() }
				} label: {
					Label(ZagAppLanguage.localized("Connect Zag VPN"), systemImage: "link")
						.labelStyle(ZagInstallationRowLabelStyle(tinted: false))
				}
			} else if tunnelUp {
				Label(ZagAppLanguage.localized("Zag VPN Connected"), systemImage: "checkmark.circle")
					.labelStyle(ZagInstallationRowLabelStyle(tinted: true))
					.foregroundStyle(.secondary)
			}
			NavigationLink {
				ZagVPNView()
			} label: {
				Label(zagVPN.usesExternalTunnel ? ZagAppLanguage.localized("External Tunnel") : ZagAppLanguage.localized("Zag VPN"), systemImage: "globe")
					.labelStyle(ZagInstallationRowLabelStyle(tinted: false))
			}
		} header: {
			Text(verbatim: ZagAppLanguage.localized("Connection"))
		} footer: {
			Text(verbatim: zagVPN.usesExternalTunnel ? ZagAppLanguage.template("Device services are reached at {0} through your external tunnel. Keep it connected while you rely on installation.", arguments: [String(describing: ZagDeviceLink.peerAddress)]) : ZagAppLanguage.template("Device services are reached at {0} through Zag VPN. The lockdown heartbeat needs Zag VPN connected; keep it connected while you rely on installation.", arguments: [String(describing: ZagDeviceLink.peerAddress)]))
		}
	}

	private var helpSection: some View {
		Section {
			Button {
				open(Self.pairingGuideURL)
			} label: {
				Label(ZagAppLanguage.localized("Pairing File Guide"), systemImage: "questionmark.circle")
					.labelStyle(ZagInstallationRowLabelStyle(tinted: false))
			}
		} header: {
			Text(verbatim: ZagAppLanguage.localized("Help"))
		}
	}

	private var diagnosticsSection: some View {
		Section {
			ZagDeferredNavigationLink(scope: Self.self) {
				ZagLegacyInstallationDiagnosticsView()
					.zagSettingsDestinationAvatar()
			} label: {
				Label(ZagAppLanguage.localized("Lockdown Diagnostics"), systemImage: "stethoscope")
					.labelStyle(ZagInstallationRowLabelStyle(tinted: false))
			}
		} header: {
			Text(verbatim: ZagAppLanguage.localized("Diagnostics"))
		} footer: {
			Text(verbatim: ZagAppLanguage.localized("Run the lockdown health check and inspect each stage, the heartbeat and the pairing record."))
		}
	}

	// MARK: Actions

	private func importPairing(_ result: Result<[URL], Error>) {
		switch result {
		case .success(let urls):
			guard let url = urls.first else { return }
			do {
				try FR.movePairing(url)
				notice = Notice(title: "Pairing File Imported",
				                message: "Zag Store is checking the connection. Keep Zag VPN connected.")
				core.startGate2Probe()
			} catch {
				notice = Notice(title: "Pairing File Not Imported", message: error.localizedDescription)
			}
		case .failure(let error):
			notice = Notice(title: "Pairing File Not Imported", message: error.localizedDescription)
		}
	}

	private func reconnect() {
		HeartbeatManager.shared.start(true)
		NotificationCenter.default.post(name: .zagDeviceLinkRecheckRequested, object: nil)
		core.startGate2Probe()
	}

	private func removePairing() {
		confirmingRemoval = false
		do {
			try core.forgetPairing()
		} catch {
			notice = Notice(title: "Pairing File Not Removed", message: error.localizedDescription)
		}
	}

	private func checkIfIdle() {
		guard core.pairingFileExists, !core.isGate2Running, core.gate2State == .idle else { return }
		core.startGate2Probe()
	}

	private func open(_ url: URL?) {
		guard let url else { return }
		UIApplication.shared.open(url, options: [:]) { opened in
			guard !opened else { return }
			notice = Notice(title: "Unable to Open", message: "No app can open this link.")
		}
	}

	// MARK: State

	private typealias RowState = (text: String, icon: String, color: Color)

	private var pairingRejected: Bool {
		if case .invalidPairing = heartbeat.status { return true }
		if case .failed(let message) = core.gate2State {
			return ZagRPPairingFailure.classify(message, installationStarted: false) == .pairingRejected
		}
		return false
	}

	private var servicesVerified: Bool {
		if case .complete = core.gate2State { return true }
		return false
	}

	private var tunnelUp: Bool {
		if case .reachable = vpn.model.service { return true }
		return servicesVerified
	}

	private var pairing: RowState {
		if !core.pairingFileExists { return ("Import Required", "exclamationmark.circle", .orange) }
		if !core.hasSavedPairing { return ("Invalid File", "xmark.octagon", .red) }
		if pairingRejected { return ("Rejected", "xmark.octagon", .red) }
		if core.pairedIdentity != nil && servicesVerified { return ("Verified", "checkmark.circle.fill", .green) }
		return ("Saved", "checkmark.circle", .secondary)
	}

	private var tunnel: RowState {
		if tunnelUp { return ("Connected", "checkmark.circle.fill", .green) }
		switch vpn.model.service {
		case .notChecked: return ("Checking…", "circle.dotted", .secondary)
		default: return (zagVPN.capability == .available ? "Not Connected" : "Off", "exclamationmark.circle", .orange)
		}
	}

	private var connection: RowState {
		switch core.gate2State {
		case .complete: return ("Connected", "checkmark.circle.fill", .green)
		case .idle: return core.pairingFileExists ? ("Not Checked", "circle", .secondary) : ("Pairing Required", "circle", .secondary)
		case .failed(let message):
			switch ZagRPPairingFailure.classify(message, installationStarted: false) {
			case .deviceUnreachable: return ("Unreachable", "wifi.exclamationmark", .orange)
			case .pairingRejected, .pairingFile: return ("Rejected", "xmark.octagon", .red)
			default: return ("Failed", "exclamationmark.triangle", .orange)
			}
		default: return ("Checking…", "circle.dotted", .secondary)
		}
	}

	private var heartbeatState: RowState {
		switch heartbeat.status {
		case .alive: return ("Active", "checkmark.circle.fill", .green)
		case .connecting: return ("Connecting…", "circle.dotted", .secondary)
		case .unreachable: return ("Waiting for VPN", "pause.circle", .orange)
		case .missingPairing: return ("No Pairing File", "circle", .secondary)
		case .invalidPairing: return ("Pairing Rejected", "xmark.octagon", .red)
		case .failed: return ("Retrying", "arrow.clockwise", .orange)
		case .idle, .disabled: return ("Stopped", "stop.circle", .secondary)
		}
	}

	private var selfRenewal: RowState {
		let state = ZagLegacyInstallationText.selfRenewal(freeAppleIDCopy: running.method == .personal,
		                                                   ownershipVerified: running.nativeUUID != nil)
		switch state {
		case .verified: return (state.text, "checkmark.circle.fill", .green)
		case .pairingOnly: return (state.text, "exclamationmark.circle", .orange)
		case .notApplicable: return (state.text, "minus.circle", .secondary)
		}
	}

	private var developerMode: RowState {
		switch core.legacyDeveloperMode {
		case .some(true): return ("On", "checkmark.circle.fill", .green)
		case .some(false): return ("Off", "exclamationmark.circle", .orange)
		case .none: return ("Not Checked", "circle", .secondary)
		}
	}
}

/// Publishes HeartbeatManager status changes on the main actor.
@MainActor
final class ZagLegacyHeartbeatObserver: ObservableObject {
	@Published private(set) var status: HeartbeatManager.Status
	@Published private(set) var lastBeat: Date?
	private var observers: [NSObjectProtocol] = []

	init() {
		status = HeartbeatManager.shared.status
		if case .alive(let date) = status { lastBeat = date }
		observers.append(NotificationCenter.default.addObserver(forName: .heartbeatStatusDidChange, object: nil, queue: .main) { [weak self] note in
			guard let status = note.object as? HeartbeatManager.Status else { return }
			MainActor.assumeIsolated {
				self?.status = status
				if case .alive(let date) = status { self?.lastBeat = date }
			}
		})
	}

	deinit {
		observers.forEach(NotificationCenter.default.removeObserver)
	}
}
