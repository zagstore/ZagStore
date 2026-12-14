import SwiftUI
import Combine
import CoreData
import Nuke

// Devices: this device, whether Zag Store is ready to use on it, and storage.
//
// The former page showed battery, storage and the system version two or three
// times each (metric tiles, a storage bar, "Device Information" and "System
// Status"). Each fact now has one place:
// - Overview: name, software version and one readiness line;
// - Readiness: pairing, connection, signing and Developer Mode, with Manage
//   Pairing (the existing Installation screen) and an explicit Check Now;
// - Storage: one device bar with Zag Store's share, then Zag Store Storage;
// - About This Device: hardware facts, each measured or from the model list.

struct ZagDevicesPage: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@StateObject private var storage = ZagStorageModel.shared
	@ObservedObject private var pairingCore = ZagRPPairingCore.shared
	@ObservedObject private var verification = ZagRPPairingLaunchService.shared
	@ObservedObject private var link = ZagLocalVPNMonitor.shared
	@ObservedObject private var vpn = ZagVPNController.shared
	/// Signing readiness from the native Apple ID catalog and certificates,
	/// recomputed on sign-in, sign-out, account switching, certificate and
	/// Signing Method changes.
	@ObservedObject private var signingMonitor = ZagSigningReadinessMonitor.shared
	@State private var battery = ZagBatterySnapshot.unavailable
	@State private var showAllFacts = false
	@State private var checkRequestedAt: Date?
	@Environment(\.dynamicTypeSize) private var typeSize
	/// Inside the Avatar popup the popup's own close button and back
	/// navigation replace the Avatar, which would otherwise open the popup
	/// again from within itself.
	@Environment(\.zagInsideAccountPopup) private var insideAccountPopup

	/// Title and value side by side, or stacked at accessibility text sizes.
	private var rowLayout: AnyLayout {
		typeSize.isAccessibilitySize
			? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
			: AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
	}

	private static let model = ZagDeviceModelCatalogue.model(
		identifier: ZagDeviceSystem.hardwareIdentifier,
		simulatorIdentifier: ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]
	)

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ScrollView {
			VStack(alignment: .leading, spacing: 26) {
				overview
				readinessSection
				storageSection
				aboutSection
			}
			.padding(.horizontal, ZagListLayout.horizontalInset)
			.padding(.top, 14)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.zagDockClearance()
		.zagWallpaperSurface()
		.refreshable {
			storage.refresh(force: true)
			requestCheck()
		}
		.onAppear {
			link.startIfNeeded()
			signingMonitor.refresh()
			storage.refresh(force: false)
			battery = ZagBatterySnapshot.read()
		}
		.onDisappear { ZagBatterySnapshot.stopMonitoring() }
		.onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in battery = ZagBatterySnapshot.read() }
		.onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in battery = ZagBatterySnapshot.read() }
		.navigationTitle(ZagAppLanguage.localized("Devices"))
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			ToolbarItem(placement: .principal) { ZagLocalVPNToolbarStatus() }
			if !insideAccountPopup {
				ToolbarItem(placement: .topBarTrailing) {
					ZagProfileToolbarButton()
						.tint(.primary)
						.padding(.trailing, -2)
				}
			}
		}
	}

	// MARK: Readiness inputs

	private var readiness: ZagDeviceReadiness {
		let pairing: ZagDeviceReadiness.Pairing
		if pairingCore.localPairingCleanupPending {
			pairing = .cleanupPending
		} else if !pairingCore.hasSavedPairing {
			pairing = pairingCore.pairingFileExists ? .invalid : .missing
		} else {
			switch (verification.currentVerification, link.model.pairing) {
			case (.invalid, _): pairing = .invalid
			case (_, .verified(let date)): pairing = .verified(date)
			case (.verified, _): pairing = .verified(link.lastSuccess ?? Date())
			case (.failed, _), (.timedOut, _): pairing = .unverified("The last check didn't finish.")
			default: pairing = .saved
			}
		}
		let connection: ZagDeviceReadiness.Connection
		switch link.model.indicator {
		case .on: connection = .connected(link.model.service.date ?? link.model.pairing.date)
		case .warning: connection = .problem("This device refused the connection.")
		case .checking: connection = .checking
		case .off:
			connection = link.model.service == .notChecked && link.model.tunnel == .unknown ? .notChecked : .disconnected
		}
		var readiness = ZagDeviceReadiness(pairing: pairing, connection: connection, signing: signingMonitor.readiness)
		readiness.connectsAutomatically = vpn.connectsAutomatically
		return readiness
	}

	private var isChecking: Bool {
		link.model.checking || verification.isBusy
	}

	/// Only on request: the link monitor already polls on its own schedule,
	/// and a pairing verification opens a real session, so it never runs
	/// because the view redrew.
	private func requestCheck() {
		checkRequestedAt = Date()
		signingMonitor.refresh()
		link.refresh()
		if !ZagDeviceTransport.current.isLegacy, verification.hasPairingRecord, !verification.isBusy {
			verification.verify()
		}
	}

	// MARK: Overview

	private var overview: some View {
		let readiness = readiness
		return HStack(alignment: .center, spacing: 16) {
			Image(systemName: Self.model.artwork.rawValue)
				.font(.system(size: 40, weight: .light))
				.foregroundStyle(.primary)
				.frame(width: 52, height: 64)
				.accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 3) {
				Text(Self.model.displayName)
					.font(.title2.weight(.bold))
					.lineLimit(2)
				Text("\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
					.font(.subheadline)
					.foregroundStyle(.secondary)
				HStack(spacing: 6) {
					Circle()
						.fill(color(readiness.level))
						.frame(width: 8, height: 8)
					Text(readiness.headline)
						.font(.subheadline.weight(.medium))
						.foregroundStyle(.primary)
				}
				.padding(.top, 4)
				.accessibilityElement(children: .combine)
			}
			Spacer(minLength: 0)
		}
		.accessibilityElement(children: .contain)
	}

	private func color(_ level: ZagDeviceReadiness.Level) -> Color {
		switch level {
		case .ready: return .green
		case .attention: return .orange
		case .actionRequired: return .red
		}
	}

	// MARK: Readiness

	private var readinessSection: some View {
		let readiness = readiness
		let now = Date()
		let signing = readiness.signing
		return VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("Readiness"))
			ZagActivityGroup {
				statusRow("Pairing", value: readiness.pairingText,
						  detail: pairingDetail(readiness, now: now),
						  tone: tone(for: readiness.pairing))
				ZagActivityDivider(leading: 16)
				statusRow("Zag VPN", value: zagVPNText, detail: zagVPNDetail, tone: zagVPNTone)
				ZagActivityDivider(leading: 16)
				statusRow("Device Services", value: readiness.connectionText,
						  detail: connectionDetail(readiness, now: now),
						  tone: tone(for: readiness.connection, automatic: readiness.connectsAutomatically))
				ZagActivityDivider(leading: 16)
				signingRow(signing)
				ZagActivityDivider(leading: 16)
				// iOS doesn't let apps read Developer Mode, so the row claims
				// nothing about it; where to check is all it says.
				statusRow("Developer Mode", value: "Check in Settings", detail: nil, tone: .neutral)
				if ZagTrollStorePreference.enabled {
					ZagActivityDivider(leading: 16)
					statusRow("TrollStore", value: "Enabled", detail: "Turned on in Settings; Zag Store can't confirm TrollStore is installed.", tone: .neutral)
				}
				ZagActivityDivider(leading: 16)
				HStack(spacing: 12) {
					NavigationLink {
						InstallationView()
					} label: {
						Text(verbatim: ZagAppLanguage.localized("Manage Pairing"))
							.font(.body.weight(.semibold))
							.frame(maxWidth: .infinity)
					}
					.buttonStyle(.bordered)
					.buttonBorderShape(.capsule)
					Button {
						requestCheck()
					} label: {
						HStack(spacing: 6) {
							if isChecking { ProgressView().controlSize(.small) }
							Text(verbatim: isChecking ? ZagAppLanguage.localized("Checking…") : ZagAppLanguage.localized("Check Now"))
						}
						.font(.body.weight(.semibold))
						.frame(maxWidth: .infinity)
					}
					.buttonStyle(.bordered)
					.buttonBorderShape(.capsule)
					.disabled(isChecking || pairingCore.localPairingCleanupPending)
				}
				.padding(14)
			}
			Text(verbatim: ZagDeviceTransport.current.isLegacy
				 ? ZagAppLanguage.localized("This version of iOS uses lockdown pairing and Zag VPN for installation.")
				 : ZagAppLanguage.localized("This version of iOS uses RemotePairing and Zag VPN for installation."))
				.font(.footnote)
				.foregroundStyle(.secondary)
				.padding(.horizontal, 4)
		}
	}

	private enum Tone { case good, neutral, warning, action }

	private func tone(for pairing: ZagDeviceReadiness.Pairing) -> Tone {
		switch pairing {
		case .verified: return .good
		case .saved: return .neutral
		case .unverified: return .warning
		case .missing, .cleanupPending, .invalid: return .action
		}
	}

	private func tone(for connection: ZagDeviceReadiness.Connection, automatic: Bool) -> Tone {
		switch connection {
		case .connected: return .good
		case .checking, .notChecked: return .neutral
		case .problem: return .warning
		case .disconnected: return automatic ? .neutral : .warning
		}
	}

	// Zag VPN on its own row: a connected tunnel says nothing about the
	// device services or the pairing, which have their own rows.
	private var zagVPNText: String {
		switch vpn.capability {
		case .notInBuild, .notEntitled:
			return vpn.otherVPN == .compatibleTunnel ? "Compatible tunnel" : "Unavailable"
		case .available:
			if vpn.isActive { return ZagAppLanguage.localized(vpn.statusTitle) }
			if vpn.otherVPN == .compatibleTunnel { return "Compatible tunnel" }
			if vpn.permission == .denied { return ZagAppLanguage.localized("Not allowed") }
			return vpn.connectsAutomatically ? "Connects when needed" : "Off"
		}
	}

	private var zagVPNDetail: String? {
		if vpn.capability != .available {
			return vpn.otherVPN == .compatibleTunnel
				? "Another local tunnel is connected; Zag Store uses it as it is."
				: "This copy of Zag Store was installed without Zag VPN."
		}
		if vpn.permission == .denied { return ZagAppLanguage.localized("Open Zag VPN and tap Allow.") }
		if !vpn.inUseBy.isEmpty { return "In use: " + vpn.inUseBy.joined(separator: ", ") }
		return nil
	}

	private var zagVPNTone: Tone {
		if vpn.isConnected { return .good }
		if vpn.capability != .available { return vpn.otherVPN == .compatibleTunnel ? .good : .warning }
		if vpn.permission == .denied { return .action }
		return vpn.connectsAutomatically ? .neutral : .warning
	}

	private func signingRow(_ signing: ZagSigningReadiness) -> some View {
		switch signing.state {
		case .ready(let summary):
			return statusRow("Signing", value: "Ready", detail: summary, tone: .good)
		case .needsAction(let reason):
			return statusRow("Signing", value: signing.usableMethods.isEmpty ? "Not set up" : "Needs attention",
							 detail: reason, tone: .action)
		}
	}

	private func pairingDetail(_ readiness: ZagDeviceReadiness, now: Date) -> String? {
		switch readiness.pairing {
		case .missing: return ZagAppLanguage.localized("Pair this device in Manage Pairing to install apps.")
		case .cleanupPending: return ZagAppLanguage.localized("A previous pairing is still being removed. Open Manage Pairing to finish.")
		case .invalid: return ZagAppLanguage.localized("The saved pairing was not accepted. Open Manage Pairing to pair again.")
		case .verified(let date): return ZagDeviceReadiness.freshness(of: date, now: now).map { "Verified \($0)" }
		case .saved: return ZagAppLanguage.localized("Saved on this device. Check Now verifies it.")
		case .unverified(let reason): return reason
		}
	}

	private func connectionDetail(_ readiness: ZagDeviceReadiness, now: Date) -> String? {
		switch readiness.connection {
		case .connected(let date): return ZagDeviceReadiness.freshness(of: date, now: now).map { "Reachable · checked \($0)" } ?? "Reachable"
		case .problem(let detail): return detail + " Open Zag VPN for details."
		case .disconnected:
			return readiness.connectsAutomatically
				? "Checked when Zag VPN connects for an installation."
				: "Connect Zag VPN to install apps."
		case .notChecked, .checking: return nil
		}
	}

	private func statusRow(_ title: String, value: String, detail: String?, tone: Tone) -> some View {
		let alignment: HorizontalAlignment = typeSize.isAccessibilitySize ? .leading : .trailing
		let textAlignment: TextAlignment = typeSize.isAccessibilitySize ? .leading : .trailing
		return rowLayout {
			Text(title)
				.font(.body)
			if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
			VStack(alignment: alignment, spacing: 2) {
				Text(value)
					.font(.body)
					.foregroundStyle(color(tone))
					.multilineTextAlignment(textAlignment)
				if let detail {
					Text(detail)
						.font(.footnote)
						.foregroundStyle(.secondary)
						.multilineTextAlignment(textAlignment)
						.fixedSize(horizontal: false, vertical: true)
				}
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(.horizontal, 16)
		.padding(.vertical, 12)
		.accessibilityElement(children: .combine)
	}

	private func color(_ tone: Tone) -> Color {
		switch tone {
		case .good: return .green
		case .neutral: return .secondary
		case .warning: return .orange
		case .action: return .red
		}
	}

	// MARK: Storage

	private var storageSection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("Storage"))
			ZagActivityGroup {
				VStack(alignment: .leading, spacing: 12) {
					ZagDeviceStorageBar(report: storage.report, measuring: storage.isMeasuring)
				}
				.padding(16)
				ZagActivityDivider(leading: 16)
				NavigationLink {
					ZagStorageDetailView()
				} label: {
					HStack {
						Text(verbatim: ZagAppLanguage.localized("Zag Store Storage"))
							.foregroundStyle(.primary)
						Spacer()
						if let report = storage.report {
							Text(ZagStorageFormat.bytes(report.total))
								.foregroundStyle(.secondary)
								.monospacedDigit()
						}
						Image(systemName: "chevron.forward")
							.font(.footnote.weight(.semibold))
							.foregroundStyle(.tertiary)
					}
					.padding(.horizontal, 16)
					.padding(.vertical, 13)
					.contentShape(Rectangle())
				}
				.buttonStyle(ZagActivityRowButtonStyle())
			}
		}
	}

	// MARK: About

	private var aboutSection: some View {
		let facts = aboutFacts
		let shown = showAllFacts ? facts : Array(facts.prefix(4))
		return VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("About This Device"))
			ZagActivityGroup {
				ForEach(Array(shown.enumerated()), id: \.element.id) { index, fact in
					rowLayout {
						Text(verbatim: ZagAppLanguage.localized(fact.title))
						if !typeSize.isAccessibilitySize { Spacer(minLength: 12) }
						Text(fact.value + (fact.source == .modelList ? " †" : ""))
							.foregroundStyle(.secondary)
							.multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
							.textSelection(.enabled)
					}
					.frame(maxWidth: .infinity, alignment: .leading)
					.padding(.horizontal, 16)
					.padding(.vertical, 12)
					.accessibilityElement(children: .combine)
					if index < shown.count - 1 || facts.count > 4 { ZagActivityDivider(leading: 16) }
				}
				if facts.count > 4 {
					Button {
						withAnimation(.easeInOut(duration: 0.2)) { showAllFacts.toggle() }
					} label: {
						Text(verbatim: showAllFacts ? ZagAppLanguage.localized("Show Less") : ZagAppLanguage.localized("Show All"))
							.font(.body.weight(.medium))
							.frame(maxWidth: .infinity, alignment: .leading)
							.padding(.horizontal, 16)
							.padding(.vertical, 12)
							.contentShape(Rectangle())
					}
					.buttonStyle(ZagActivityRowButtonStyle())
				}
			}
			Text(verbatim: Self.model.marketingName == nil
				 ? ZagAppLanguage.localized("This model isn't in Zag Store's model list yet, so only measured details are shown.")
				 : ZagAppLanguage.localized("† From Zag Store's model list. Other details are read from this device."))
				.font(.footnote)
				.foregroundStyle(.secondary)
				.padding(.horizontal, 4)
		}
	}

	private var aboutFacts: [ZagDeviceFact] {
		let screen = UIScreen.main
		var facts = ZagDeviceProfile.facts(
			model: Self.model,
			systemName: UIDevice.current.systemName,
			systemVersion: UIDevice.current.systemVersion,
			build: ZagDeviceSystem.osBuild,
			architecture: ZagDeviceSystem.architecture,
			physicalMemory: ProcessInfo.processInfo.physicalMemory,
			volumeTotal: storage.report?.volume?.total,
			display: ZagDeviceDisplayInfo(pixelWidth: Int(screen.nativeBounds.width), pixelHeight: Int(screen.nativeBounds.height), scale: Double(screen.nativeScale)),
			byteFormatter: ZagStorageFormat.bytes
		)
		if let text = battery.description {
			facts.insert(ZagDeviceFact(title: "Battery", value: text, source: .measured), at: min(facts.count, 2))
		}
		return facts
	}
}

// MARK: - Supporting values

private struct ZagBatterySnapshot: Equatable {
	let level: Float
	let state: UIDevice.BatteryState

	static let unavailable = ZagBatterySnapshot(level: -1, state: .unknown)

	/// Battery monitoring is on only while Devices is visible.
	static func read() -> ZagBatterySnapshot {
		UIDevice.current.isBatteryMonitoringEnabled = true
		return ZagBatterySnapshot(level: UIDevice.current.batteryLevel, state: UIDevice.current.batteryState)
	}

	static func stopMonitoring() { UIDevice.current.isBatteryMonitoringEnabled = false }

	var description: String? {
		guard level >= 0, state != .unknown else { return nil }
		let percent = "\(Int((level * 100).rounded()))%"
		switch state {
		case .charging: return percent + ", charging"
		case .full: return percent + ", charged"
		default: return percent
		}
	}
}

enum ZagStorageFormat {
	static func bytes(_ value: Int64) -> String {
		ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
	}
}

// MARK: - Storage model

/// Measures storage in the background, keeps the last result while
/// re-measuring, and never measures because a view redrew.
@MainActor
final class ZagStorageModel: ObservableObject {
	static let shared = ZagStorageModel()

	@Published private(set) var report: ZagStorageReport?
	@Published private(set) var isMeasuring = false
	@Published private(set) var lastError: String?

	/// A result younger than this is reused when Devices reappears.
	static let reuseInterval: TimeInterval = 5 * 60
	private var task: Task<Void, Never>?

	private static var cacheURL: URL {
		(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
			.appendingPathComponent("ZagStorageReport.json")
	}

	init() {
		if let data = try? Data(contentsOf: Self.cacheURL),
		   let saved = try? JSONDecoder().decode(ZagStorageReport.self, from: data) {
			report = saved
		}
	}

	var layout: ZagStorageLayout {
		ZagStorageLayout.standard(container: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
								  bundle: Bundle.main.bundleURL, bundleIdentifier: Bundle.main.bundleIdentifier)
	}

	func refresh(force: Bool) {
		if !force, let report, Date().timeIntervalSince(report.measuredAt) < Self.reuseInterval { return }
		if isMeasuring && !force { return }
		task?.cancel()
		isMeasuring = true
		let layout = layout
		task = Task { [weak self] in
			let outcome = await Task.detached(priority: .utility) { () -> Result<ZagStorageReport, Error> in
				let volume = ZagStorageScanner.volumeCapacity(at: layout.container)
				return Result { try ZagStorageScanner.measure(layout: layout, volume: volume) }
			}.value
			guard let self, !Task.isCancelled else { return }
			self.isMeasuring = false
			switch outcome {
			case .success(let report):
				self.report = report
				self.lastError = nil
				if let data = try? JSONEncoder().encode(report) { try? data.write(to: Self.cacheURL, options: .atomic) }
			case .failure(let error):
				if !(error is ZagStorageScanner.Cancelled) { self.lastError = error.localizedDescription }
			}
		}
	}

	func cancel() {
		task?.cancel()
		isMeasuring = false
	}

	/// Signing, installing, updating or downloading in progress.
	var operationsActive: Bool { ZagActiveOperations.any }
}

// MARK: - Device bar

private struct ZagDeviceStorageBar: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let report: ZagStorageReport?
	let measuring: Bool

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		VStack(alignment: .leading, spacing: 10) {
			HStack(alignment: .firstTextBaseline) {
				if let volume = report?.volume {
					Text(verbatim: ZagAppLanguage.template("{0} of {1} used", arguments: [String(describing: ZagStorageFormat.bytes(volume.used)), String(describing: ZagStorageFormat.bytes(volume.total))]))
						.font(.body.weight(.semibold))
						.monospacedDigit()
				} else {
					Text(verbatim: measuring ? ZagAppLanguage.localized("Measuring…") : ZagAppLanguage.localized("Storage unavailable"))
						.font(.body.weight(.semibold))
				}
				Spacer()
				if measuring && report != nil { ProgressView().controlSize(.small) }
			}
			ZagSegmentedBar(segments: segments)
				.frame(height: 12)
				.redacted(reason: report == nil ? .placeholder : [])
			HStack(spacing: 14) {
				ForEach(segments.filter { $0.title != nil }, id: \.id) { segment in
					HStack(spacing: 5) {
						Circle().fill(segment.color).frame(width: 8, height: 8)
						Text(verbatim: segment.title.map { ZagAppLanguage.localized($0) } ?? "")
							.font(.footnote)
							.foregroundStyle(.secondary)
					}
					.accessibilityElement(children: .combine)
					.accessibilityLabel("\(segment.title ?? ""), \(ZagStorageFormat.bytes(segment.bytes))")
				}
			}
			if let volume = report?.volume, let purgeable = volume.purgeableEstimate {
				Text(verbatim: ZagAppLanguage.template("{0} available now. iOS can free up to {1} more when needed.", arguments: [String(describing: ZagStorageFormat.bytes(volume.available)), String(describing: ZagStorageFormat.bytes(purgeable))]))
					.font(.footnote)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
	}

	private var segments: [ZagSegmentedBar.Segment] {
		guard let parts = report?.deviceSegments() else {
			return [.init(id: "empty", title: nil, bytes: 1, color: Color.primary.opacity(0.08))]
		}
		return [
			.init(id: "zag", title: "Zag Store", bytes: parts.zagStore, color: .accentColor),
			.init(id: "other", title: "Other Usage", bytes: parts.other, color: Color(uiColor: .systemGray2)),
			.init(id: "free", title: "Available", bytes: parts.available, color: Color.primary.opacity(0.08)),
		]
	}
}

/// A rounded bar of proportional segments; a non-zero segment is always at
/// least a sliver wide so small figures stay visible.
struct ZagSegmentedBar: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	struct Segment: Equatable {
		let id: String
		let title: String?
		let bytes: Int64
		let color: Color
	}
	let segments: [Segment]

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		GeometryReader { geometry in
			let total = max(1, segments.reduce(Int64(0)) { $0 + max(0, $1.bytes) })
			let spacing: CGFloat = 1.5
			let usable = max(0, geometry.size.width - spacing * CGFloat(max(0, segments.count - 1)))
			HStack(spacing: spacing) {
				ForEach(segments, id: \.id) { segment in
					let fraction = CGFloat(Double(max(0, segment.bytes)) / Double(total))
					Rectangle()
						.fill(segment.color)
						.frame(width: segment.bytes > 0 ? max(3, usable * fraction) : 0)
				}
			}
			.frame(width: geometry.size.width, alignment: .leading)
			.clipShape(Capsule())
		}
		.animation(.easeInOut(duration: 0.35), value: segments.map(\.bytes))
		.accessibilityHidden(true)
	}
}

// MARK: - Zag Store storage

struct ZagStorageDetailView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject private var storage = ZagStorageModel.shared
	@State private var pending: ZagStorageCleanupAction?
	@State private var working = false
	@State private var message: String?

	private static let palette: [ZagStorageCategory: Color] = [
		.appBundle: .accentColor, .importedApps: .orange, .signedApps: .green, .exportedPackages: .teal,
		.temporary: .yellow, .artworkCaches: .pink, .repositoryCaches: .purple, .otherCaches: .indigo,
		.logs: .brown, .signingAndPairing: .red, .appData: .gray,
	]

	private var measured: [(ZagStorageCategory, ZagStorageAmount)] {
		guard let report = storage.report else { return [] }
		return ZagStorageCategory.allCases
			.map { ($0, report.amount($0)) }
			.filter { $0.1.bytes > 0 }
			.sorted { $0.1.bytes > $1.1.bytes }
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		List {
			Section {
				VStack(alignment: .leading, spacing: 10) {
					HStack(alignment: .firstTextBaseline) {
						Text(verbatim: storage.report.map { ZagStorageFormat.bytes($0.total) } ?? ZagAppLanguage.localized("Measuring…"))
							.font(.title2.weight(.bold))
							.monospacedDigit()
						Spacer()
						if storage.isMeasuring { ProgressView() }
					}
					ZagSegmentedBar(segments: measured.map {
						.init(id: $0.0.rawValue, title: $0.0.title, bytes: $0.1.bytes, color: Self.palette[$0.0] ?? .gray)
					})
					.frame(height: 12)
					if let report = storage.report {
						Text(verbatim: ZagAppLanguage.template("Measured {0}. Sizes are disk space allocated to Zag Store's own files; apps installed on this device are not included.", arguments: [ZagAppLanguage.argument(report.measuredAt.formatted(.relative(presentation: .named)))]))
							.font(.footnote)
							.foregroundStyle(.secondary)
							.fixedSize(horizontal: false, vertical: true)
					}
				}
				.padding(.vertical, 4)
			}

			Section(ZagAppLanguage.localized("Categories")) {
				ForEach(measured, id: \.0) { category, amount in
					HStack(alignment: .firstTextBaseline, spacing: 10) {
						Circle().fill(Self.palette[category] ?? .gray).frame(width: 9, height: 9)
						VStack(alignment: .leading, spacing: 2) {
							Text(verbatim: ZagAppLanguage.localized(category.title))
							Text(verbatim: ZagAppLanguage.localized(category.explanation))
								.font(.footnote)
								.foregroundStyle(.secondary)
								.fixedSize(horizontal: false, vertical: true)
						}
						Spacer(minLength: 8)
						Text(ZagStorageFormat.bytes(amount.bytes))
							.foregroundStyle(.secondary)
							.monospacedDigit()
					}
					.accessibilityElement(children: .combine)
				}
			}

			Section {
				ForEach(ZagStorageCleanupAction.allCases, id: \.self) { action in
					let size = action.estimatedBytes(storage.report)
					Button {
						if size > 0 { pending = action }
					} label: {
						HStack {
							VStack(alignment: .leading, spacing: 2) {
								Text(verbatim: ZagAppLanguage.localized(action.title))
								Text(verbatim: ZagAppLanguage.localized(action.subtitle))
									.font(.footnote)
									.foregroundStyle(.secondary)
									.fixedSize(horizontal: false, vertical: true)
							}
							Spacer(minLength: 8)
							Text(verbatim: size > 0 ? ZagStorageFormat.bytes(size) : ZagAppLanguage.localized("None"))
								.foregroundStyle(.secondary)
								.monospacedDigit()
						}
					}
					.disabled(size == 0 || working || (action.needsIdle && storage.operationsActive))
				}
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Manage Storage"))
			} footer: {
				Text(verbatim: storage.operationsActive
					 ? ZagAppLanguage.localized("Some items are unavailable while Zag Store is signing, installing or downloading.")
					 : ZagAppLanguage.localized("Certificates, pairing, signed apps needed for renewal, accounts, settings and history are never removed here."))
			}
			if let message {
				Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
			}
		}
		.navigationTitle(ZagAppLanguage.localized("Zag Store Storage"))
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Button {
					storage.refresh(force: true)
				} label: { Image(systemName: "arrow.clockwise") }
				.disabled(storage.isMeasuring)
				.accessibilityLabel(ZagAppLanguage.localized("Measure Again"))
			}
		}
		.onAppear { storage.refresh(force: false) }
		.confirmationDialog(pending?.confirmationTitle ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible) {
			if let action = pending {
				Button(action.confirmationButton, role: action.isValuable ? .destructive : nil) { run(action) }
			}
			Button(ZagAppLanguage.localized("Cancel"), role: .cancel) { pending = nil }
		} message: {
			if let action = pending {
				Text(action.confirmationMessage(bytes: action.estimatedBytes(storage.report)))
			}
		}
	}

	private func run(_ action: ZagStorageCleanupAction) {
		pending = nil
		guard !(action.needsIdle && storage.operationsActive) else {
			message = "Try again when signing, installing and downloads have finished."
			return
		}
		working = true
		let layout = storage.layout
		Task {
			let removed = await action.perform(layout: layout)
			if removed > 0 {
				// Only a cleanup the user asked for, with the space it freed.
				ZagAppOperationRecorder.record(ZagAppOperationEvent(kind: .storageCleaned, name: action.activityName, bytes: removed))
			}
			working = false
			message = removed > 0 ? "Freed about \(ZagStorageFormat.bytes(removed))." : "Nothing was removed."
			storage.refresh(force: true)
		}
	}
}

enum ZagStorageCleanupAction: CaseIterable, Hashable {
	case caches, temporary, logs, downloadedApps, exportedPackages

	/// What was cleaned, as App Activity names it.
	var activityName: String {
		switch self {
		case .caches: return ZagAppLanguage.localized("Artwork & Repository Cache")
		case .temporary: return ZagAppLanguage.localized("Temporary Files")
		case .logs: return ZagAppLanguage.localized("Diagnostic Log")
		case .downloadedApps: return ZagAppLanguage.localized("Downloaded Apps")
		case .exportedPackages: return ZagAppLanguage.localized("Exported Packages")
		}
	}

	var title: String {
		switch self {
		case .caches: return ZagAppLanguage.localized("Clear Artwork & Repository Cache")
		case .temporary: return ZagAppLanguage.localized("Remove Leftover Temporary Files")
		case .logs: return ZagAppLanguage.localized("Clear Diagnostic Log")
		case .downloadedApps: return ZagAppLanguage.localized("Remove Downloaded Apps")
		case .exportedPackages: return ZagAppLanguage.localized("Remove Exported Packages")
		}
	}

	var subtitle: String {
		switch self {
		case .caches: return ZagAppLanguage.localized("Downloaded again when needed.")
		case .temporary: return ZagAppLanguage.localized("Working files untouched for over 6 hours.")
		case .logs: return ZagAppLanguage.localized("Startup history used for crash investigation is kept.")
		case .downloadedApps: return ZagAppLanguage.localized("Imported and downloaded apps. Signed copies stay in Apps.")
		case .exportedPackages: return ZagAppLanguage.localized("IPA files you exported to Files.")
		}
	}

	var isValuable: Bool { self == .downloadedApps || self == .exportedPackages }
	var needsIdle: Bool { self != .logs }

	var confirmationTitle: String { title + "?" }
	var confirmationButton: String { isValuable ? "Remove" : "Clear" }

	func confirmationMessage(bytes: Int64) -> String {
		let amount = ZagStorageFormat.bytes(bytes)
		switch self {
		case .downloadedApps: return "This removes about \(amount). You'll need to download or import these apps again to sign them. Signed apps and installed apps are not affected."
		case .exportedPackages: return "This removes about \(amount) of exported IPA files from Zag Store's folder in Files."
		default: return "This frees about \(amount)."
		}
	}

	/// The recoverable amount, from the last measurement.
	func estimatedBytes(_ report: ZagStorageReport?) -> Int64 {
		guard let report else { return 0 }
		switch self {
		case .caches: return report.amount(.artworkCaches).bytes + report.amount(.repositoryCaches).bytes
		case .temporary: return report.amount(.temporary).bytes
		case .logs: return report.amount(.logs).bytes > 0 ? max(1, ZagLoggerSize.current) : 0
		case .downloadedApps: return report.amount(.importedApps).bytes
		case .exportedPackages: return report.amount(.exportedPackages).bytes
		}
	}

	/// Performs the cleanup with the existing stores; returns bytes measured
	/// before removal of what was actually removed (best effort).
	@MainActor
	func perform(layout: ZagStorageLayout) async -> Int64 {
		let container = layout.container
		switch self {
		case .caches:
			let folders = ZagStorageCleanupPolicy.disposableCacheFolders(container: container)
			let before = await Self.size(of: folders + [container.appendingPathComponent("Library/Caches/thewonderofyou.Feather.datacache")])
			URLCache.shared.removeAllCachedResponses()
			if let dataCache = ImagePipeline.shared.configuration.dataCache as? DataCache { dataCache.removeAll() }
			if let imageCache = ImagePipeline.shared.configuration.imageCache as? Nuke.ImageCache { imageCache.removeAll() }
			await Task.detached(priority: .utility) {
				for folder in folders { try? FileManager.default.removeItem(at: folder) }
			}.value
			return before
		case .temporary:
			guard !ZagStorageModel.shared.operationsActive else { return 0 }
			let entries = ZagStorageCleanupPolicy.abandonedTemporaryEntries(
				in: FileManager.default.temporaryDirectory, now: Date(), operationsActive: false)
			let before = await Self.size(of: entries)
			await Task.detached(priority: .utility) {
				for entry in entries { try? FileManager.default.removeItem(at: entry) }
			}.value
			return before
		case .logs:
			let before = ZagLoggerSize.current
			ZagLogger.shared.clear()
			return before
		case .downloadedApps:
			guard !ZagStorageModel.shared.operationsActive else { return 0 }
			let before = await Self.size(of: [FileManager.default.unsigned])
			let request = Imported.fetchRequest()
			for app in (try? Storage.shared.context.fetch(request)) ?? [] {
				Storage.shared.deleteApp(for: app)
			}
			return before
		case .exportedPackages:
			guard !ZagStorageModel.shared.operationsActive else { return 0 }
			let archives = FileManager.default.archives
			let entries = (try? FileManager.default.contentsOfDirectory(at: archives, includingPropertiesForKeys: nil)) ?? []
			let before = await Self.size(of: entries)
			await Task.detached(priority: .utility) {
				for entry in entries { try? FileManager.default.removeItem(at: entry) }
			}.value
			return before
		}
	}

	private static func size(of urls: [URL]) async -> Int64 {
		await Task.detached(priority: .utility) {
			urls.reduce(Int64(0)) { total, url in
				let layout = ZagStorageLayout(container: url, bundle: URL(fileURLWithPath: "/nonexistent-bundle"), rules: [])
				let report = try? ZagStorageScanner.measure(layout: layout, volume: nil, isCancelled: { false })
				return total + (report?.total ?? 0)
			}
		}.value
	}
}

private enum ZagLoggerSize {
	static var current: Int64 {
		let attributes = try? FileManager.default.attributesOfItem(atPath: ZagLogger.shared.logURL.path)
		return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
	}
}
