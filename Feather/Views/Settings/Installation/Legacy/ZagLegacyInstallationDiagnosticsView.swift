import SwiftUI
import NimbleViews
import IDeviceSwift

/// Developer diagnostics for the iOS 16 lockdown transport. Reads published
/// state only; the health check and report run off the main thread.
struct ZagLegacyInstallationDiagnosticsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	@ObservedObject private var core = ZagRPPairingCore.shared
	@StateObject private var heartbeat = ZagLegacyHeartbeatObserver()
	@State private var report: String?
	@State private var buildingReport = false

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		NBList(ZagAppLanguage.localized("Lockdown Diagnostics")) {
			Section {
				row("Transport", ZagDeviceTransport.current.displayName)
				row("System", "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
				row("Endpoint", "\(ZagDeviceLink.peerAddress):\(ZagDeviceTransport.lockdownPort)")
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Transport"))
			}

			Section {
				row("Pairing File", core.pairingFileExists ? (core.hasSavedPairing ? "Valid" : "Invalid") : "Missing")
				if let record = core.legacyRecord {
					row("Host", String(record.hostID.prefix(8)) + "…")
					row("Device in File", claimText(record))
				}
				row("Verified Device", core.pairedIdentity.map { "\($0.model) · \(String($0.udid.prefix(8)))…" } ?? "Not Verified")
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Pairing Record"))
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("The device is verified only by a lockdown session that the device accepted, never from the file's contents."))
			}

			Section {
				row("Status", heartbeatText)
				if let beat = heartbeat.lastBeat {
					row("Last Heartbeat", beat.formatted(date: .omitted, time: .standard))
				}
				Button {
					HeartbeatManager.shared.start(true)
				} label: {
					Label(ZagAppLanguage.localized("Restart Heartbeat"), systemImage: "arrow.counterclockwise")
				}
				.disabled(!core.pairingFileExists)
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Heartbeat"))
			}

			Section {
				Button {
					core.startGate2Probe()
				} label: {
					Label(core.isGate2Running ? ZagAppLanguage.localized("Checking…") : ZagAppLanguage.localized("Run Health Check"), systemImage: "stethoscope")
				}
				.disabled(!core.pairingFileExists || core.isGate2Running)
				ForEach(Array(core.gate2Steps.enumerated()), id: \.offset) { _, step in
					VStack(alignment: .leading, spacing: 2) {
						HStack {
							Text(step.stage).foregroundStyle(step.failed ? .red : .primary)
							Spacer()
							Text(verbatim: ZagAppLanguage.template("{0} ms", arguments: [ZagAppLanguage.argument(step.elapsedMilliseconds)])).foregroundStyle(.secondary).monospacedDigit()
						}
						if !step.detail.isEmpty {
							Text(step.detail).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
						}
					}
				}
				if let failure = core.gate2Failure {
					Text(failure).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
				}
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Health Check"))
			}

			Section {
				Button {
					copyReport()
				} label: {
					Label(buildingReport ? ZagAppLanguage.localized("Preparing Report…") : ZagAppLanguage.localized("Copy Diagnostic Report"), systemImage: "doc.on.clipboard")
				}
				.disabled(buildingReport)
				if let report {
					Text(report).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
				}
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Report"))
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("Redacted: no device name or full identifiers are included."))
			}
		}
		.tint(Color(hex: themeColorHex))
	}

	private func row(_ title: String, _ value: String) -> some View {
		HStack {
			Text(title)
			Spacer()
			Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
		}
	}

	private func claimText(_ record: ZagLegacyPairingRecord) -> String {
		guard let claimed = record.claimedUDID else { return ZagAppLanguage.localized("Not Stated") }
		guard let verified = core.pairedIdentity?.udid else { return ZagAppLanguage.localized("Not Yet Checked") }
		return claimed.caseInsensitiveCompare(verified) == .orderedSame ? "Matches" : "Different Device"
	}

	private var heartbeatText: String {
		switch heartbeat.status {
		case .disabled: return "Disabled"
		case .idle: return "Idle"
		case .missingPairing: return "No Pairing File"
		case .invalidPairing(let detail): return "Rejected: \(detail)"
		case .unreachable(let detail): return "Unreachable: \(detail)"
		case .connecting: return "Connecting"
		case .alive: return "Active"
		case .failed(let detail): return "Retrying: \(detail)"
		}
	}

	private func copyReport() {
		buildingReport = true
		Task { @MainActor in
			let text = await ZagLocalVPNMonitor.shared.makeReport(steps: core.gate2Steps, sessionFailure: core.gate2Failure)
				+ "\nHeartbeat: \(heartbeatText)\nTransport: \(ZagDeviceTransport.current.rawValue)"
			UIPasteboard.general.string = text
			report = text
			buildingReport = false
		}
	}
}

/// Device diagnostics for the selected transport. Entry points outside the
/// Installation screen use this, so iOS 16 never opens RemotePairing tools.
struct ZagDeviceDiagnosticsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		if ZagDeviceTransport.current.isLegacy {
			ZagLegacyInstallationDiagnosticsView()
		} else {
			RPPairingDiagnosticsView()
		}
	}
}
