//
//  InstallationView.swift
//  Feather
//
//  Created by samara on 3.06.2025.
//

import SwiftUI
import NimbleViews
import UniformTypeIdentifiers

// MARK: - View
struct InstallationView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision)
    private var zagRuntimeTranslationRevision
    @AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"

    // The same transport the device gateway uses for every operation.
    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = zagRuntimeTranslationRevision
        if ZagDeviceTransport.current.isLegacy {
            ZagLegacyInstallationView()
        } else {
            NBList(ZagAppLanguage.localized("Installation")) {
                RPPairingView()
            }
            .zagDeferredDestinations(for: RPPairingView.self)
            .tint(Color(hex: themeColorHex))
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: 48)
            }
        }
    }
}


private struct RPPairingView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@StateObject private var pairingCore = ZagRPPairingCore.shared
	@ObservedObject private var vpn = ZagVPNController.shared
    @ObservedObject private var pairingVerification = ZagRPPairingLaunchService.shared
	@State private var showGate4Importer = false
    @State private var showModernCandidateImporter = false
    @State private var activateModernCandidate = false
	@State private var showUnpairConfirmation = false
    @State private var cleanupFeedback: CleanupFeedback?
    private enum CleanupFeedback { case removed, failed(String) }
	@State private var unpairError: String?
    @State private var localRemovalMessage: String?
	@State private var pairingExportURL: URL?
	@State private var pairingExportError: String?
	@State private var pairingDocumentController: UIDocumentInteractionController?

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Section {
			directStatusRow(
				"Pairing",
				titleSystemImage: "iphone.radiowaves.left.and.right",
                usesPairingIcon: true,
				value: pairingCore.localPairingCleanupPending ? "Cleanup Required" : (pairingCore.hasSavedPairing ? "Saved Locally" : "Setup Required"),
				systemImage: pairingCore.hasSavedPairing ? "checkmark.circle.fill" : "exclamationmark.circle",
				color: pairingCore.hasSavedPairing ? .green : .orange
			)

			// Zag VPN, or the external tunnel this copy uses; the same page.
			NavigationLink {
				ZagVPNView()
			} label: {
				directStatusRow(
					vpn.usesExternalTunnel ? "External Tunnel" : "Zag VPN",
					titleSystemImage: "network",
					value: zagVPNStatusText,
					systemImage: tunnelVerified ? "checkmark.circle.fill" : (vpn.isConnected ? "circle.dotted" : "globe"),
					color: tunnelVerified ? .green : (vpn.usesExternalTunnel ? .orange : .accentColor)
				)
			}

			directStatusRow(
				"Installation",
				titleSystemImage: "arrow.down.app",
				value: directInstallStatusText,
				systemImage: directInstallStatusIcon,
				color: directInstallStatusColor
			)

            ZagDeveloperModeGuidanceView()
		} header: {
			Text(verbatim: ZagAppLanguage.localized("Status"))
		} footer: {
			Text(verbatim: vpn.usesExternalTunnel ? ZagAppLanguage.localized("Direct installation needs pairing and your external tunnel. This copy's signature can't run Zag VPN; see Zag VPN for why.") : ZagAppLanguage.template("Direct installation needs pairing and Zag VPN. Zag VPN connects by itself while Zag Store talks to this {0}, unless you change that in Zag VPN.", arguments: [String(describing: ZagDeviceWording.noun)]))
		}

		Section {
			Button(role: (pairingCore.pairingFileExists || pairingCore.localPairingCleanupPending) ? .destructive : nil) {
				if (pairingCore.pairingFileExists || pairingCore.localPairingCleanupPending) {
					showUnpairConfirmation = true
				} else {
					pairingCore.start()
				}
			} label: {
				Label {
					Text(
						verbatim: (pairingCore.pairingFileExists || pairingCore.localPairingCleanupPending) ? (pairingCore.localPairingCleanupPending ? ZagAppLanguage.localized("Retry Local Cleanup") : ZagAppLanguage.localized("Forget Local Pairing")) : (pairingCore.isRunning ? ZagAppLanguage.template("Waiting for This {0}…", arguments: [String(describing: ZagDeviceWording.noun)]) : ZagAppLanguage.template("Pair This {0}", arguments: [String(describing: ZagDeviceWording.noun)]))
					)
				} icon: {
					if (pairingCore.pairingFileExists || pairingCore.localPairingCleanupPending) {
						ZStack(alignment: .bottomTrailing) {
							ZagPairingIcon().frame(width: 25, height: 25)
							Image(systemName: "minus.circle.fill")
								.font(.system(size: 9, weight: .bold))
								.background(Circle().fill(Color(uiColor: .systemBackground)).padding(1))
								.offset(x: 4, y: 3)
						}
					} else {
						ZagPairingIcon().frame(width: 25, height: 25)
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.foregroundStyle((pairingCore.pairingFileExists || pairingCore.localPairingCleanupPending) ? Color.red : Color.accentColor)
			.disabled(pairingCore.isRunning)
            .sheet(isPresented: $showUnpairConfirmation, onDismiss: presentCleanupFeedback) {
                ZagLocalPairingConfirmationPopup(
                    confirm: confirmLocalCleanup,
                    cancel: { showUnpairConfirmation = false }
                )
                .modifier(ZagRemovalSheetPresentation())
            }

            if !pairingCore.pairingFileExists && !pairingCore.localPairingCleanupPending {
                Button {
                    activateModernCandidate = true
                    showModernCandidateImporter = true
                } label: {
                    Label(ZagAppLanguage.localized("Import Pairing File"), systemImage: "doc.badge.plus")
                }
                .disabled(pairingCore.modernCandidateRunning || pairingCore.isTransportBusy || pairingCore.isRunning || pairingCore.isGate2Running)
            }
            Button {
                activateModernCandidate = false
                showModernCandidateImporter = true
            } label: {
                Label(ZagAppLanguage.localized("Verify Computer Pairing (Test)"), systemImage: "checkmark.shield")
            }
            .disabled(pairingCore.modernCandidateRunning || pairingCore.isTransportBusy || pairingCore.isRunning || pairingCore.isGate2Running || pairingCore.localPairingCleanupPending)
            .fileImporter(isPresented: $showModernCandidateImporter, allowedContentTypes: [.propertyList], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    pairingCore.verifyModernCandidate(from: url, activate: activateModernCandidate)
                }
            }
            if pairingCore.modernCandidateRunning { ProgressView(ZagAppLanguage.localized("Verifying candidate…")) }
            if let result = pairingCore.modernCandidateResult {
                Text(result).font(.footnote).textSelection(.enabled)
            }

			HStack {
				Label(ZagAppLanguage.localized("Pairing File"), systemImage: "doc.badge.gearshape")
				Spacer()
				Text(verbatim: pairingCore.pairingFileExists ? ZagAppLanguage.localized("Saved") : ZagAppLanguage.localized("Not Saved"))
                    .font(ZagInstallationStatusStyle.font)
					.foregroundStyle(pairingCore.pairingFileExists ? .green : .secondary)
				ZagInstallationStatusIndicator(systemName: pairingCore.pairingFileExists ? "checkmark.circle.fill" : "circle")
					.foregroundStyle(pairingCore.pairingFileExists ? .green : .secondary)
					.frame(width: 22, alignment: .center)
			}

			if pairingCore.pairingFileExists {
				if let pairingExportURL {
					ShareLink(item: pairingExportURL) {
						Label(ZagAppLanguage.localized("Export Pairing File"), systemImage: "square.and.arrow.up")
					}
				} else {
					Button {
						do {
							pairingExportURL = try pairingCore.pairingFileForExport()
						} catch {
							pairingExportError = error.localizedDescription
						}
					} label: {
						Label(ZagAppLanguage.localized("Export Pairing File"), systemImage: "square.and.arrow.up")
					}
				}
			}

			if case .pin(let pin) = pairingCore.state {
				VStack(spacing: 5) {
					Text(verbatim: ZagAppLanguage.localized("PAIRING CODE"))
						.font(.caption.weight(.semibold))
						.foregroundStyle(.secondary)
					Text(pin)
						.font(.system(size: 32, weight: .semibold, design: .monospaced))
						.textSelection(.enabled)
                    Button {
                        guard let code = ZagPairingCodeNotification.validCode(pin) else { return }
                        UIPasteboard.general.setItems(
                            [[UTType.utf8PlainText.identifier: code]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)]
                        )
                    } label: {
                        Label(ZagAppLanguage.localized("Copy Pairing Code"), systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint(ZagAppLanguage.localized("Copies on this device for two minutes. Paste in Settings if the field supports it."))
				}
				.frame(maxWidth: .infinity)
				.padding(.vertical, 8)
			}

			if case .failed(let error) = pairingCore.state {
				Text(error)
					.font(.footnote)
					.foregroundStyle(.red)
					.textSelection(.enabled)
			}

		} header: {
			Text(verbatim: ZagAppLanguage.localized("Control"))
		} footer: {
            Text(pairingFooter)
                .fixedSize(horizontal: false, vertical: true)
		}

		Section {
			ZagDeferredNavigationLink(scope: RPPairingView.self) {
				RPPairingDiagnosticsView()
                    .zagSettingsDestinationAvatar()
			} label: {
				Label(ZagAppLanguage.localized("RPPairing Diagnostics"), systemImage: "stethoscope")
			}
		} header: {
			Text(verbatim: ZagAppLanguage.localized("Diagnostics"))
		} footer: {
			Text(verbatim: ZagAppLanguage.localized("Run the complete RPPairing health check, inspect every device-service stage, and access the controlled installation test."))
		}


		.alert(ZagAppLanguage.localized("Unable to Export Pairing File"), isPresented: Binding(
			get: { pairingExportError != nil },
			set: { if !$0 { pairingExportError = nil } }
		)) {
			Button(ZagAppLanguage.localized("OK"), role: .cancel) { pairingExportError = nil }
		} message: {
			Text(pairingExportError ?? "")
		}

        .alert(ZagAppLanguage.localized("Local Pairing Removed"), isPresented: Binding(
            get: { localRemovalMessage != nil },
            set: { if !$0 { localRemovalMessage = nil } }
        )) {
            Button(ZagAppLanguage.localized("OK"), role: .cancel) { localRemovalMessage = nil }
        } message: {
            Text((localRemovalMessage ?? "") + "\n\n" + ZagLocalPairingRemoval.systemRemovalInstructions)
        }

		.alert(ZagAppLanguage.localized("Local Cleanup Incomplete"), isPresented: Binding(
			get: { unpairError != nil },
			set: { if !$0 { unpairError = nil } }
		)) {
			Button(ZagAppLanguage.localized("OK"), role: .cancel) { unpairError = nil }
		} message: {
			Text(unpairError ?? "")
		}


		.onAppear {
			if pairingCore.pairingFileExists && !pairingCore.localPairingCleanupPending &&
			   !pairingCore.isGate2Running &&
			   pairingCore.gate2State == .idle {
				pairingCore.startGate2Probe()
			}
		}

		.fileImporter(
			isPresented: $showGate4Importer,
			allowedContentTypes: [.data],
			allowsMultipleSelection: false
		) { result in
			switch result {
			case .success(let urls):
				guard let url = urls.first else { return }
				do {
					try pairingCore.installGate4IPA(at: url)
				} catch {
					// Copy/import errors are surfaced here; transport/install errors
					// are reported by the Gate 4 callback state.
					print("Gate 4 IPA import failed: \(error)")
				}
			case .failure(let error):
				print("Gate 4 file importer failed: \(error)")
			}
		}
	}

	private func openPairingFileInAnotherApp(_ url: URL) {
		let controller = UIDocumentInteractionController(url: url)
		pairingDocumentController = controller

		guard let scene = UIApplication.shared.connectedScenes
			.compactMap({ $0 as? UIWindowScene })
			.first(where: { $0.activationState == .foregroundActive }),
			let window = scene.windows.first(where: { $0.isKeyWindow }),
			let rootView = window.rootViewController?.view
		else {
			pairingExportError = "Unable to present the app chooser."
			pairingDocumentController = nil
			return
		}

		if !controller.presentOpenInMenu(
			from: CGRect(x: rootView.bounds.midX, y: rootView.bounds.midY, width: 1, height: 1),
			in: rootView,
			animated: true
		) {
			pairingExportError = "No compatible app is available to open this pairing file."
			pairingDocumentController = nil
		}
	}

    private func confirmLocalCleanup() {
        showUnpairConfirmation = false
        do {
            try pairingCore.forgetPairing()
            cleanupFeedback = .removed
        } catch { cleanupFeedback = .failed(error.localizedDescription) }
    }

    private func presentCleanupFeedback() {
        guard let feedback = cleanupFeedback else { return }
        cleanupFeedback = nil
        // Keep the operation in the confirmed action, as before. Only its alert
        // waits for the custom sheet to finish dismissing.
        switch feedback {
        case .removed: localRemovalMessage = ZagLocalPairingRemoval.localOnlyMessage
        case .failed(let message): unpairError = message
        }
    }

	private var zagVPNStatusText: String {
		if tunnelVerified { return "Connected" }
		if vpn.isActive { return ZagAppLanguage.localized(vpn.statusTitle) }
		if vpn.usesExternalTunnel { return vpn.otherVPN == .none ? "Off" : "Not Answering" }
		return vpn.connectsAutomatically ? "Automatic" : "Off"
	}

	private var tunnelVerified: Bool {
		switch pairingCore.gate2State {
		case .lockdown, .pairing, .pairRecord, .coreDevice, .rsd, .deviceInfo, .installationProxy, .installedApps, .afc, .stagingWrite, .stagingVerify, .complete:
			return true
		default:
			return false
		}
	}

	private var tunnelStatusText: String {
		if tunnelVerified { return "Connected" }
		if pairingCore.isGate2Running { return "Checking…" }
		return "Run Health Check"
	}

	private var tunnelStatusIcon: String {
		tunnelVerified ? "checkmark.circle.fill" : (pairingCore.isGate2Running ? "circle.dotted" : "network")
	}

	private var tunnelStatusColor: Color {
		tunnelVerified ? .green : .secondary
	}

	private var directInstallStatusText: String {
		pairingCore.pairingFileExists && tunnelVerified ? "Ready" : "Check Required"
	}

	private var directInstallStatusIcon: String {
		pairingCore.pairingFileExists && tunnelVerified ? "checkmark.circle.fill" : "circle"
	}

    private var pairingFooter: String {
        let verified: Bool
        if case .verified = pairingVerification.currentVerification {
            verified = !pairingCore.localPairingCleanupPending && pairingCore.pairingFileExists
        } else {
            verified = false
        }
        return verified
            ? "Settings App → Privacy & Security → Developer Mode → Zag Store"
            : "Settings App → Privacy & Security → Developer Mode → Pair with Zag Store"
    }

	private var directInstallStatusColor: Color {
		pairingCore.pairingFileExists && tunnelVerified ? .green : .secondary
	}

	@ViewBuilder
	private func directStatusRow(
		_ title: String,
		titleSystemImage: String,
        usesPairingIcon: Bool = false,
		value: String,
		systemImage: String,
		color: Color
	) -> some View {
		HStack {
			Label {
                Text(title).foregroundStyle(.primary)
            } icon: {
                if usesPairingIcon {
                    ZagPairingIcon().frame(width: 25, height: 25).foregroundStyle(.tint)
                } else {
                    Image(systemName: titleSystemImage)
                        .frame(width: 25, height: 25, alignment: .center)
                        .foregroundStyle(.tint)
                }
            }
                .labelStyle(.titleAndIcon)
			Spacer()
			Text(value)
                .font(ZagInstallationStatusStyle.font)
				.foregroundStyle(color)
			ZagInstallationStatusIndicator(systemName: systemImage)
				.foregroundStyle(color)
				.frame(width: 22, alignment: .center)
		}
	}

	private var statusText: String {
		switch pairingCore.state {
		case .idle:
			return ZagAppLanguage.localized("Ready for on-device Remote Pairing")
		case .starting:
			return ZagAppLanguage.localized("Starting pairing host…")
		case .advertising:
			return "Advertising — waiting for this \(ZagDeviceWording.noun)"
		case .connected:
			return "This \(ZagDeviceWording.noun) connected"
		case .pin:
			return ZagAppLanguage.localized("Enter the code when iOS asks")
		case .paired:
			return ZagAppLanguage.localized("Remote Pairing complete")
		case .failed:
			return ZagAppLanguage.localized("Remote Pairing failed")
		}
	}

	private var statusIcon: String {
		switch pairingCore.state {
		case .paired:
			return "checkmark.circle.fill"
		case .failed:
			return "exclamationmark.triangle.fill"
		case .starting, .advertising, .connected, .pin:
			return "antenna.radiowaves.left.and.right"
		case .idle:
			return "network"
		}
	}

	private var statusColor: Color {
		switch pairingCore.state {
		case .paired:
			return .green
		case .failed:
			return .red
		default:
			return .secondary
		}
	}
}



struct RPPairingDiagnosticsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@StateObject private var pairingCore = ZagRPPairingCore.shared
	@FetchRequest(
		entity: Signed.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \Signed.date, ascending: false)],
		animation: .snappy
	) private var signedApps: FetchedResults<Signed>

	@State private var showGate4SignedPicker = false
	@State private var showInstalledAppsInventory = false
	@State private var inventoryError: String?
	@State private var healthMessage: String?
	@State private var controlPortInput = String(ZagDeviceLink.rsdPort)
	@AppStorage(ZagDeviceLink.manualControlPortKey) private var manualControlPort = false
	@State private var reportState: ReportState = .idle

	private enum ReportState { case idle, preparing, copied }
	@State private var traceState: ReportState = .idle
	@ObservedObject private var operations = ZagDeviceOperationCoordinator.shared
	@State private var operationLogCopied = false
	@State private var traceSummary: [String] = []

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		NBList(ZagAppLanguage.localized("RPPairing Diagnostics")) {
			Section {
				LabeledContent(ZagAppLanguage.localized("Port Selection"), value: manualControlPort ? "Manual" : "Automatic")
				Button(ZagAppLanguage.localized("Use Automatic Port Discovery")) {
					guard pairingCore.useAutomaticControlPort() else {
						healthMessage = "Wait until the current device operation finishes."
						return
					}
					controlPortInput = String(ZagDeviceLink.rsdPort)
				}
				LabeledContent(ZagAppLanguage.localized("RemotePairing Port")) {
					TextField("49152", text: $controlPortInput)
						.keyboardType(.numberPad)
						.multilineTextAlignment(.trailing)
						.font(.body.monospacedDigit())
						.accessibilityLabel(ZagAppLanguage.localized("RemotePairing port"))
				}
				Button(ZagAppLanguage.localized("Apply Port")) {
					guard let port = UInt16(controlPortInput), port != 0 else {
						healthMessage = "Enter a valid TCP port from 1 to 65535."
						return
					}
					guard pairingCore.selectControlPort(port) else {
						healthMessage = "Wait until the current device operation finishes."
						return
					}
					controlPortInput = String(port)
				}
				Button(ZagAppLanguage.localized("Use Default Port")) {
					guard pairingCore.selectControlPort(ZagDeviceLink.defaultControlPort) else {
						healthMessage = "Wait until the current device operation finishes."
						return
					}
					controlPortInput = String(ZagDeviceLink.defaultControlPort)
				}
				LabeledContent(ZagAppLanguage.localized("Selected Endpoint"), value: ZagDeviceLink.controlEndpoint(address: ZagDeviceLink.peerAddress))
			} header: {
				Text(verbatim: ZagAppLanguage.localized("RemotePairing Endpoint"))
			} footer: {
				Text(verbatim: ZagAppLanguage.template("Automatic mode keeps the last selected port and looks for this {0}’s Bonjour advertisement when the connection fails. Apply Port or Use Default Port switches to manual mode. If discovery is unavailable, connect to Wi-Fi and allow Local Network access. Pairing credentials are preserved.", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]))
			}
			.disabled(pairingCore.isRunning || pairingCore.isGate2Running || pairingCore.isTransportBusy || operations.isBusy)
			.onChange(of: pairingCore.gate2ControlPort) { port in
				if !manualControlPort { controlPortInput = String(port) }
			}

			Section {
				gate2Row("Pairing Credentials", complete: pairingCore.pairingFileExists)
				gate2Row("Zag VPN / RPPairing", stage: .lockdown)
				gate2Row("RPPairing Pair-Verify", stage: .pairRecord)
				gate2Row("TLS-PSK Device Tunnel", stage: .coreDevice)
				gate2Row("RSD", stage: .rsd)
				gate2Row("Installation Proxy", stage: .installationProxy)
				gate2Row("Installed Apps Lookup", stage: .installedApps)
				gate2Row("AFC", stage: .afc)
				gate2Row("PublicStaging Write", stage: .stagingWrite)
				gate2Row("PublicStaging Verify", stage: .stagingVerify)
				gate2Row("Cleanup", stage: .cleanup)

				if case .complete(let name, let model, let version, let build, let userAppCount, let zagStoreFound) = pairingCore.gate2State {
					LabeledContent(ZagAppLanguage.localized("Device")) {
						VStack(alignment: .trailing, spacing: 2) {
							Text(name)
							if !model.isEmpty { Text(model).font(.caption).foregroundStyle(.secondary) }
							if !version.isEmpty { Text(verbatim: ZagAppLanguage.template("iOS {0}{1}", arguments: [ZagAppLanguage.argument(version), ZagAppLanguage.argument(build.isEmpty ? "" : " (\(build))")])).font(.caption).foregroundStyle(.secondary) }
						}
					}
					LabeledContent(ZagAppLanguage.localized("User Apps")) { Text("\(userAppCount)") }
					LabeledContent(ZagAppLanguage.localized("Zag Store")) {
						Label(zagStoreFound ? ZagAppLanguage.localized("Found") : ZagAppLanguage.localized("Not Found"), systemImage: zagStoreFound ? "checkmark.circle.fill" : "exclamationmark.circle")
							.foregroundStyle(zagStoreFound ? .green : .orange)
					}
				}

				if case .failed(let error) = pairingCore.gate2State {
					Text(error).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
				}

				Button {
					guard pairingCore.pairingFileExists else {
						healthMessage = "Pair this \(ZagDeviceWording.noun) first. The full health check needs saved RPPairing credentials before it can test Zag VPN, Pair-Verify, RSD, Installation Proxy and AFC."
						return
					}
					pairingCore.startHealthCheckThroughZagVPN()
				} label: {
					Label(pairingCore.isGate2Running ? ZagAppLanguage.localized("Running Health Check…") : ZagAppLanguage.localized("Run Full Health Check"), systemImage: pairingCore.isGate2Running ? "wave.3.right" : "stethoscope")
				}
				.disabled(pairingCore.isGate2Running)

				Button {
					guard pairingCore.pairingFileExists else {
						healthMessage = "Pair this \(ZagDeviceWording.noun) first."
						return
					}
					pairingCore.startGate2Probe(endpoint: .loopbackExperimental)
				} label: {
					Label(ZagAppLanguage.localized("Run Loopback Health Check (Experimental)"), systemImage: "flask")
				}
				.disabled(pairingCore.isGate2Running)

				if pairingCore.gate2Endpoint != .zagVPN || pairingCore.gate2ControlPort != ZagDeviceLink.defaultControlPort {
					LabeledContent(ZagAppLanguage.localized("Target")) {
						Text("\(pairingCore.gate2Endpoint.address):\(pairingCore.gate2ControlPort)")
							.font(.footnote.monospaced())
					}
				}
				if let last = pairingCore.gate2Steps.last, !pairingCore.isGate2Running {
					LabeledContent(ZagAppLanguage.localized("Duration")) { Text(verbatim: ZagAppLanguage.template("{0} ms", arguments: [ZagAppLanguage.argument(last.elapsedMilliseconds)])) }
				}

				Button {
					reportState = .preparing
					Task { @MainActor in
						let report = await ZagLocalVPNMonitor.shared.makeReport(
							steps: pairingCore.gate2Steps,
							sessionFailure: pairingCore.gate2Failure,
							endpoint: pairingCore.gate2Endpoint,
							controlPort: pairingCore.gate2ControlPort
						)
						UIPasteboard.general.string = report
						reportState = .copied
					}
				} label: {
					switch reportState {
					case .idle: Label(ZagAppLanguage.localized("Copy Diagnostic Report"), systemImage: "doc.on.doc")
					case .preparing: Label(ZagAppLanguage.localized("Preparing Report…"), systemImage: "hourglass")
					case .copied: Label(ZagAppLanguage.localized("Report Copied"), systemImage: "checkmark")
					}
				}
				.disabled(pairingCore.isGate2Running || reportState == .preparing)
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Health Checks"))
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("Zag VPN connects for the check. This verifies pairing, Pair-Verify, TLS-PSK, RSD, Installation Proxy, app lookup, and AFC/PublicStaging write-read-cleanup. The copied report includes the network type, timings and the first failing step, without device names, identifiers or keys."))
			}

			Section {
				Button {
					traceState = .preparing
					Task { @MainActor in
						guard !pairingCore.isTransportBusy else {
							traceSummary = ["A device session is running. Try again when it finishes."]
							traceState = .idle
							return
						}
						let result = await ZagTransportTrace.run()
						traceSummary = ZagTransportTrace.findings(result)
						UIPasteboard.general.string = ZagTransportTrace.report(
							result,
							deviceSummary: "\(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)"
						)
						traceState = .copied
					}
				} label: {
					switch traceState {
					case .idle: Label(ZagAppLanguage.localized("Run Connection Trace"), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
					case .preparing: Label(ZagAppLanguage.localized("Tracing…"), systemImage: "hourglass")
					case .copied: Label(ZagAppLanguage.localized("Trace Copied"), systemImage: "checkmark")
					}
				}
				.disabled(traceState == .preparing || pairingCore.isGate2Running)

				ForEach(traceSummary, id: \.self) { finding in
					Text(finding).font(.footnote).textSelection(.enabled)
				}
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Connection Trace"))
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("Tests whether TCP crosses Zag VPN and how the RemotePairing port answers on this network, then copies a redacted trace. Nothing is sent on these connections. Run it on Wi-Fi and on mobile data and compare."))
			}

			if !operations.decisionLog.isEmpty {
				Section {
					ForEach(Array(operations.decisionLog.enumerated()), id: \.offset) { _, line in
						Text(line)
							.font(.footnote.monospaced())
							.textSelection(.enabled)
					}
					Button {
						UIPasteboard.general.string = "Last device operation\n" + operations.decisionLog.joined(separator: "\n")
						operationLogCopied = true
					} label: {
						Label(operationLogCopied ? ZagAppLanguage.localized("Log Copied") : ZagAppLanguage.localized("Copy Operation Log"), systemImage: operationLogCopied ? "checkmark" : "doc.on.doc")
					}
				} header: {
					Text(verbatim: ZagAppLanguage.localized("Last Device Operation"))
				} footer: {
					Text(verbatim: ZagAppLanguage.localized("How Zag VPN and the device services were checked before the last installation, update, refresh or removal."))
				}
			}

			Section {
				Button {
					refreshInstalledAppsInventory()
				} label: {
					Label(
						pairingCore.installedAppsState == .refreshing ? ZagAppLanguage.localized("Refreshing Installed Apps…") : ZagAppLanguage.localized("View Installed App Versions"),
						systemImage: "list.bullet.rectangle"
					)
				}
				.disabled(!pairingCore.pairingFileExists || pairingCore.installedAppsState == .refreshing)

				if case .loaded(let count) = pairingCore.installedAppsState {
					LabeledContent(ZagAppLanguage.localized("Last Inventory")) { Text(verbatim: ZagAppLanguage.counted("{0} apps", count: count, fallback: ZagAppLanguage.formatted("\(count) apps"))) }
				}

				if let debugKeys = pairingCore.installedAppsDebugKeys, !debugKeys.isEmpty {
					VStack(alignment: .leading, spacing: 4) {
						Text(verbatim: ZagAppLanguage.localized("Returned Metadata Keys"))
							.font(.caption.weight(.semibold))
							.foregroundStyle(.secondary)
						Text(debugKeys)
							.font(.caption.monospaced())
							.textSelection(.enabled)
					}
				}
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Installed App Inventory"))
			} footer: {
				Text(verbatim: ZagAppLanguage.template("Reads the actual user-app inventory from installation_proxy and shows the bundle identifier, installed version and build reported by this {0}.", arguments: [String(describing: ZagDeviceWording.noun)]))
			}

			Section {
				Button {
					do {
						try pairingCore.listSharedDocuments(bundleID: "com.SideStore.SideStore")
					} catch {
						healthMessage = error.localizedDescription
					}
				} label: {
					Label(
						pairingCore.houseArrestRunning ? ZagAppLanguage.localized("Testing SideStore Documents…") : ZagAppLanguage.localized("Test SideStore Documents"),
						systemImage: "folder.badge.gearshape"
					)
				}
				.disabled(!pairingCore.pairingFileExists || pairingCore.houseArrestRunning)

				Button {
					do {
						try pairingCore.installPairingFileInSideStore()
					} catch {
						healthMessage = error.localizedDescription
					}
				} label: {
					Label(
						pairingCore.houseArrestPairingInstallRunning ? ZagAppLanguage.localized("Installing Pairing File…") : ZagAppLanguage.localized("Install Pairing File in SideStore"),
						systemImage: "doc.badge.arrow.up"
					)
				}
				.disabled(
					!pairingCore.pairingFileExists ||
					pairingCore.houseArrestPairingInstallRunning ||
					pairingCore.houseArrestRunning
				)

				if let status = pairingCore.houseArrestPairingInstallStatus {
					Text(status)
						.font(.footnote)
						.foregroundStyle(status == "SideStore pairing file installed" ? .green : .secondary)
						.textSelection(.enabled)
				}

				if let error = pairingCore.houseArrestPairingInstallError {
					Text(error)
						.font(.footnote)
						.foregroundStyle(.red)
						.textSelection(.enabled)
				}

				if let bundleID = pairingCore.houseArrestBundleID {
					LabeledContent(ZagAppLanguage.localized("Resolved Bundle ID")) {
						Text(bundleID).font(.caption).textSelection(.enabled)
					}
				}

				if let error = pairingCore.houseArrestError {
					Text(error).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
				} else if !pairingCore.houseArrestDocuments.isEmpty {
					ForEach(pairingCore.houseArrestDocuments, id: \.self) { entry in
						Label(entry, systemImage: "doc")
							.font(.caption)
							.textSelection(.enabled)
					}
				} else if pairingCore.houseArrestBundleID != nil && !pairingCore.houseArrestRunning {
					Text(verbatim: ZagAppLanguage.localized("Documents is accessible and currently empty."))
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
			} header: {
				Text(verbatim: ZagAppLanguage.localized("House Arrest Test"))
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("Read-only diagnostic. Vends SideStore's shared Documents domain through House Arrest and lists its contents without modifying files."))
			}

			Section {
				LabeledContent(ZagAppLanguage.localized("Status")) { Text(gate4StatusText).foregroundStyle(gate4StatusColor) }
				if case .progress(let percent) = pairingCore.gate4State {
					ProgressView(value: Double(percent), total: 100) { Text(verbatim: ZagAppLanguage.localized("Installing")) } currentValueLabel: { Text("\(percent)%") }
				}
				if case .failed(let error) = pairingCore.gate4State {
					Text(error).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
				}
				Button {
					showGate4SignedPicker = true
				} label: {
					Label(ZagAppLanguage.localized("Run Installation Test…"), systemImage: "shippingbox")
				}
				.disabled(
					pairingCore.isGate4Running ||
					!pairingCore.pairingFileExists ||
					signedApps.isEmpty
				)
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Installation Test"))
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("Select an app already signed by Zag Store. Diagnostics creates a temporary IPA and runs it through the complete RPPairing direct-install path."))
			}
		}
		.alert(ZagAppLanguage.localized("Health Check"), isPresented: Binding(
			get: { healthMessage != nil },
			set: { if !$0 { healthMessage = nil } }
		)) {
			Button(ZagAppLanguage.localized("OK"), role: .cancel) { healthMessage = nil }
		} message: {
			Text(healthMessage ?? "")
		}
		.sheet(isPresented: $showInstalledAppsInventory) {
			NavigationStack {
				List {
					ForEach(pairingCore.installedApps.values.sorted { $0.bundleID.localizedCaseInsensitiveCompare($1.bundleID) == .orderedAscending }, id: \.bundleID) { app in
						VStack(alignment: .leading, spacing: 4) {
							Text(app.bundleID)
								.font(.body.weight(.medium))
								.textSelection(.enabled)
							HStack(spacing: 8) {
								Text(verbatim: ZagAppLanguage.template("Version: {0}", arguments: [String(describing: app.version.isEmpty ? "—" : app.version)]))
								Text(verbatim: ZagAppLanguage.template("Build: {0}", arguments: [String(describing: app.build.isEmpty ? "—" : app.build)]))
							}
							.font(.caption)
							.foregroundStyle(.secondary)
						}
						.padding(.vertical, 2)
					}
				}
				.navigationTitle(ZagAppLanguage.localized("Installed Apps"))
				.navigationBarTitleDisplayMode(.inline)
				.toolbar {
					ToolbarItem(placement: .confirmationAction) {
						Button(ZagAppLanguage.localized("Done")) { showInstalledAppsInventory = false }
					}
				}
			}
		}
		.alert(ZagAppLanguage.localized("Installed Apps Lookup"), isPresented: Binding(
			get: { inventoryError != nil },
			set: { if !$0 { inventoryError = nil } }
		)) {
			Button(ZagAppLanguage.localized("OK"), role: .cancel) { inventoryError = nil }
		} message: {
			Text(inventoryError ?? "")
		}
		.sheet(isPresented: $showGate4SignedPicker) {
			NavigationStack {
				List {
					ForEach(signedApps, id: \.objectID) { app in
						Button {
							showGate4SignedPicker = false
							runGate4InstallationTest(with: app)
						} label: {
							VStack(alignment: .leading, spacing: 4) {
								Text(verbatim: app.name ?? ZagAppLanguage.localized("Unknown App"))
									.foregroundStyle(.primary)

								HStack(spacing: 6) {
									if let version = app.version, !version.isEmpty {
										Text(version)
									}

									if let identifier = app.identifier, !identifier.isEmpty {
										Text(identifier)
									}
								}
								.font(.caption)
								.foregroundStyle(.secondary)
							}
						}
						.disabled(app.identifier == "com.cwd43.gu29")
					}
				}
				.navigationTitle(ZagAppLanguage.localized("Choose Signed App"))
				.navigationBarTitleDisplayMode(.inline)
				.toolbar {
					ToolbarItem(placement: .cancellationAction) {
						Button(ZagAppLanguage.localized("Cancel")) {
							showGate4SignedPicker = false
						}
					}
				}
			}
		}
	}

	private func refreshInstalledAppsInventory() {
		do {
			try pairingCore.refreshInstalledApps { result in
				DispatchQueue.main.async {
					switch result {
					case .success:
						showInstalledAppsInventory = true
					case .failure(let error):
						inventoryError = error.localizedDescription
					}
				}
			}
		} catch {
			inventoryError = error.localizedDescription
		}
	}

	private func runGate4InstallationTest(with app: Signed) {
		Task {
			do {
				let archive = ArchiveHandler(app: app)

				try await archive.move()
				let packageURL = try await archive.archive()

				try pairingCore.installGate4IPA(at: packageURL)
			} catch {
				await MainActor.run {
					healthMessage = "Installation test preparation failed: \(error.localizedDescription)"
				}
			}
		}
	}

	private var gate4StatusText: String {
		switch pairingCore.gate4State {
		case .idle: return ZagAppLanguage.localized("Ready for installation test")
		case .starting: return ZagAppLanguage.localized("Starting RPPairing…")
		case .pairVerified: return ZagAppLanguage.localized("Pair-Verify complete")
		case .tunnel: return ZagAppLanguage.localized("TLS-PSK tunnel established")
		case .rsd: return ZagAppLanguage.localized("RSD established")
		case .installing: return ZagAppLanguage.localized("Staging and installing…")
		case .uploading(let percent): return "Uploading signed IPA — \(percent)%"
		case .staged: return ZagAppLanguage.localized("Signed IPA staged and verified")
		case .upgradeSubmitted: return ZagAppLanguage.localized("Upgrade submitted to iOS")
		case .progress(let percent): return "Installing — \(percent)%"
		case .complete: return "Installation complete"
		case .failed: return ZagAppLanguage.localized("Installation failed")
		}
	}

	private var gate4StatusColor: Color {
		switch pairingCore.gate4State {
		case .complete: return .green
		case .failed: return .red
		default: return .secondary
		}
	}

	private enum Gate2Stage {
		case lockdown
		case pairRecord
		case coreDevice
		case rsd
		case installationProxy
		case installedApps
		case afc
		case stagingWrite
		case stagingVerify
		case cleanup
	}

	@ViewBuilder
	private func gate2Row(_ title: String, complete: Bool) -> some View {
		HStack(spacing: 10) {
			Image(systemName: complete ? "checkmark.circle.fill" : "circle")
				.foregroundStyle(complete ? .green : .secondary)
			Text(title)
		}
	}

	@ViewBuilder
	private func gate2Row(_ title: String, stage: Gate2Stage) -> some View {
		let status = gate2Status(for: stage)
		HStack(spacing: 10) {
			Image(systemName: status.icon)
				.foregroundStyle(status.color)
			Text(title)
			Spacer()
			if status.active {
				ProgressView()
					.controlSize(.small)
			}
		}
	}

	private func gate2Status(for stage: Gate2Stage) -> (icon: String, color: Color, active: Bool) {
		let rank: Int
		let failed: Bool
		switch pairingCore.gate2State {
		case .idle: rank = 0; failed = false
		case .starting: rank = 0; failed = false
		case .lockdown: rank = 1; failed = false
		case .pairing: rank = 1; failed = false
		case .pairRecord: rank = 2; failed = false
		case .coreDevice: rank = 3; failed = false
		case .rsd: rank = 4; failed = false
		case .deviceInfo: rank = 5; failed = false
		case .installationProxy: rank = 5; failed = false
		case .installedApps: rank = 6; failed = false
		case .afc: rank = 7; failed = false
		case .stagingWrite: rank = 8; failed = false
		case .stagingVerify: rank = 9; failed = false
		case .complete: rank = 11; failed = false
		case .failed: rank = -1; failed = true
		}

		let target: Int
		switch stage {
		case .lockdown: target = 1
		case .pairRecord: target = 2
		case .coreDevice: target = 3
		case .rsd: target = 4
		case .installationProxy: target = 5
		case .installedApps: target = 6
		case .afc: target = 7
		case .stagingWrite: target = 8
		case .stagingVerify: target = 9
		case .cleanup: target = 10
		}

		if rank > target || rank == 11 {
			return ("checkmark.circle.fill", .green, false)
		}
		if rank == target {
			return ("circle.dotted", .secondary, true)
		}
		if failed {
			return ("exclamationmark.circle", .red, false)
		}
		return ("circle", .secondary, false)
	}

}

