import SwiftUI
import NetworkExtension

// Shared presentation for the full dashboard and the small navigation globe.
// The controller remains the sole authority for tunnel capability and ownership.
@MainActor
extension ZagVPNPresentation {
	static func dashboardInput(vpn: ZagVPNController, link: ZagLocalVPNMonitor) -> ZagVPNPresentation.Input {
		var input = ZagVPNPresentation.Input()
		input.available = vpn.capability == .available
		input.permissionDenied = vpn.permission == .denied
		switch vpn.status {
		case .connected: input.tunnel = .on
		case .connecting, .reasserting: input.tunnel = .connecting
		case .disconnecting: input.tunnel = .disconnecting
		default: input.tunnel = .off
		}
		switch link.model.service {
		case .reachable: input.services = .reachable
		case .unreachable(.refused, _): input.services = .refused
		case .unreachable, .noResponse: input.services = .unreachable
		case .notChecked: input.services = link.model.checking ? .checking : .unknown
		}
		input.cellular = ZagNetworkKind.classify(link.physicalNetworks) == .cellular
		input.otherTunnel = vpn.otherVPN == .compatibleTunnel
		input.otherVPN = vpn.otherVPN == .different
		input.connectsAutomatically = vpn.connectsAutomatically
		return input
	}


	static func dashboard(vpn: ZagVPNController, link: ZagLocalVPNMonitor) -> ZagVPNPresentation {
		.make(dashboardInput(vpn: vpn, link: link))
	}

	static func displaysExternalVPN(_ vpn: ZagVPNController) -> Bool {
		vpn.usesExternalTunnel || (!vpn.isActive && vpn.otherVPN != .none)
	}
}

/// Zag VPN: the one page for the built-in local tunnel, opened from Settings,
/// the Avatar popup, Installation and the toolbar status. Everything shown
/// is measured: the tunnel's state from iOS, device services from the link
/// monitor, counters from the tunnel itself. A connected tunnel alone is
/// never shown as ready; device services have to answer.
struct ZagVPNView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject private var vpn = ZagVPNController.shared
	@ObservedObject private var link = ZagLocalVPNMonitor.shared
	@ObservedObject private var operations = ZagDeviceOperationCoordinator.shared
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	@Environment(\.zagInsideAccountPopup) private var insideAccountPopup
	@Environment(\.zagAccountClose) private var closeAccount
	@Environment(\.dismiss) private var dismiss
	@Environment(\.dynamicTypeSize) private var typeSize
	@Environment(\.horizontalSizeClass) private var sizeClass
	@Environment(\.scenePhase) private var scenePhase
	@State private var isVisible = false
	@State private var sheet: Sheet?
	@State private var copied = false

	enum Sheet: String, Identifiable {
		case history, diagnostics, configuration
		var id: String { rawValue }
	}

	private var tint: Color { Color(hex: themeColorHex) }

	// MARK: State

	private var presentation: ZagVPNPresentation { .dashboard(vpn: vpn, link: link) }
	private var providerTitle: String {
		ZagVPNPresentation.displaysExternalVPN(vpn) ? ZagAppLanguage.localized("External VPN") : ZagAppLanguage.localized("Zag VPN")
	}

	// MARK: Body

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		ScrollView {
			VStack(alignment: .leading, spacing: 26) {
				hero
				readinessTiles
				if let notice = recoveryNotice { noticeCard(notice) }
				if vpn.usesExternalTunnel {
					// External tunnel mode: only what works in this copy.
					externalTunnelSection
				} else {
					automationSection
					sessionSection
				}
				if !vpn.usesExternalTunnel { endpointsSection }
				if !vpn.usesExternalTunnel || !vpn.history.isEmpty { historySection }
				aboutFooter
			}
			.frame(maxWidth: 720)
			.padding(.horizontal, ZagListLayout.horizontalInset)
			.padding(.top, 8)
			.frame(maxWidth: .infinity)
		}
		.zagDockClearance()
		.zagWallpaperSurface()
		.navigationTitle(sizeClass == .regular ? providerTitle : "")
		.navigationBarTitleDisplayMode(.inline)
		.navigationBarBackButtonHidden(true)
		.toolbar { toolbar }
		// Secondary tools stay monochrome; the primary actions set their own tint.
		.tint(.primary)
		.refreshable { await refresh() }
		.onAppear {
			isVisible = true
			vpn.start()
			link.startIfNeeded()
			updateStatisticsPolling()
		}
		.onChange(of: scenePhase) { _ in
			updateStatisticsPolling()
		}
		.onDisappear {
			isVisible = false
			vpn.stopStatistics()
		}
		.sheet(item: $sheet) { sheet in
			NavigationStack {
				switch sheet {
				case .history: ZagVPNHistoryView()
				case .diagnostics: ZagVPNDiagnosticsView()
				case .configuration: ZagVPNConfigurationView()
				}
			}
			.tint(.primary)
		}
	}

	private func updateStatisticsPolling() {
		if isVisible,
		   scenePhase == .active,
		   !vpn.usesExternalTunnel {
			vpn.startStatistics()
		} else {
			vpn.stopStatistics()
		}
	}

	private func refresh() async {
		await vpn.reload()
		link.refresh()
	}

	// MARK: Toolbar

	/// One leading tool group and a separate native Close button. The hero
	/// provides the title on compact screens so tools do not crowd it.
	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		ToolbarItemGroup(placement: .topBarLeading) {
			Button { sheet = .history } label: { Image(systemName: "clock.arrow.circlepath") }
				.accessibilityLabel(ZagAppLanguage.localized("Connection History"))
			Button { sheet = .diagnostics } label: { Image(systemName: "stethoscope") }
				.accessibilityLabel(ZagAppLanguage.localized("Diagnostics"))
			if !vpn.usesExternalTunnel {
				Button { sheet = .configuration } label: { ZagNavigationZSlidersGlyph() }
					.accessibilityLabel(ZagAppLanguage.localized("Configuration"))
			}
			Menu {
				if insideAccountPopup, closeAccount != nil {
					Button { dismiss() } label: { Label(ZagAppLanguage.localized("Back"), systemImage: "chevron.left") }
					Divider()
				}
				Button { Task { await refresh() } } label: { Label(ZagAppLanguage.localized("Check Again"), systemImage: "arrow.clockwise") }
				Button {
					UIPasteboard.general.string = vpn.diagnosticReport()
					copied = true
				} label: { Label(copied ? ZagAppLanguage.localized("Report Copied") : ZagAppLanguage.localized("Copy Diagnostic Report"), systemImage: copied ? "checkmark" : "doc.on.doc") }
				ShareLink(item: vpn.diagnosticReport()) { Label(ZagAppLanguage.localized("Share Diagnostic Report"), systemImage: "square.and.arrow.up") }
				if !vpn.usesExternalTunnel, !vpn.configuration.isStandard {
					Divider()
					Button(role: .destructive) { Task { _ = await vpn.resetConfiguration() } } label: {
						Label(ZagAppLanguage.localized("Reset Configuration"), systemImage: "arrow.uturn.backward")
					}
				}
			} label: { Image(systemName: "ellipsis.circle") }
				.accessibilityLabel(ZagAppLanguage.localized("More"))
		}
		ToolbarItem(placement: .topBarTrailing) {
			Button {
				if insideAccountPopup, let closeAccount { closeAccount() }
				else { dismiss() }
			} label: {
				Image(systemName: "xmark")
					.font(.system(size: 16, weight: .semibold))
			}
			.tint(.primary)
			.accessibilityLabel(ZagAppLanguage.localized("Close"))
		}
	}

	// MARK: Hero

	private var hero: some View {
		let presentation = presentation
		let globeSize: CGFloat = sizeClass == .regular ? 280 : 230
		return VStack(spacing: 14) {
			ZagVPNGlobe(visual: presentation.visual, tint: tint, size: globeSize)
				.padding(.top, 4)
			VStack(spacing: 6) {
				Text(providerTitle)
					.font(.system(.largeTitle, design: .rounded).weight(.bold))
				HStack(spacing: 8) {
					stateBadge(presentation)
					if vpn.isConnected, let since = vpn.connectedDate {
						TimelineView(.periodic(from: .now, by: 1)) { context in
							Text(Self.duration(since: since, now: context.date))
								.font(.subheadline.monospacedDigit())
								.foregroundStyle(.secondary)
						}
						.accessibilityLabel(ZagAppLanguage.template("Connected for {0}", arguments: [String(describing: Self.duration(since: since, now: Date()))]))
					}
				}
				Text(verbatim: ZagAppLanguage.localized(presentation.detail))
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)
					.fixedSize(horizontal: false, vertical: true)
					.frame(maxWidth: 420)
			}
			primaryButton
		}
		.frame(maxWidth: .infinity)
		.accessibilityElement(children: .contain)
	}

	private func stateBadge(_ presentation: ZagVPNPresentation) -> some View {
		let color: Color
		let symbol: String
		switch presentation.visual {
		case .connected: color = .green; symbol = "checkmark.circle.fill"
		case .limited: color = .orange; symbol = "exclamationmark.triangle.fill"
		case .disconnected: color = .secondary; symbol = "circle.dashed"
		}
		return Label(ZagAppLanguage.localized(presentation.title), systemImage: symbol)
			.font(.subheadline.weight(.semibold))
			.foregroundStyle(color)
			.padding(.horizontal, 10)
			.padding(.vertical, 5)
			.background(color.opacity(0.14), in: Capsule())
	}

	@ViewBuilder
	private var primaryButton: some View {
		if vpn.capability == .available {
			if vpn.isActive {
				Button {
					_ = vpn.disconnect()
				} label: {
					Label(vpn.ownership.isInUse ? ZagAppLanguage.localized("In Use") : ZagAppLanguage.localized("Disconnect"), systemImage: "stop.fill")
                        .font(.system(size: 21, weight: .bold))
						.foregroundStyle(Color.white)
						.frame(maxWidth: 280)
						.padding(.vertical, 4)
				}
				.buttonStyle(.borderedProminent)
				.tint(Color(uiColor: .systemRed))
				.buttonBorderShape(.capsule)
				.controlSize(.large)
				.disabled(!vpn.canDisconnect)
			} else {
				Button {
					Task { _ = await vpn.connect() }
				} label: {
					HStack(spacing: 8) {
						if vpn.busy { ProgressView().controlSize(.small).tint(.white) }
						Text(verbatim: vpn.busy ? ZagAppLanguage.localized("Connecting…") : (vpn.permission == .granted ? ZagAppLanguage.localized("Connect") : ZagAppLanguage.localized("Allow & Connect")))
                            .font(.system(size: 21, weight: .bold))
					}
					.foregroundStyle(Color.white)
					.frame(maxWidth: 280)
					.padding(.vertical, 4)
				}
				.buttonStyle(.borderedProminent)
				.tint(Color(uiColor: .systemBlue))
				.buttonBorderShape(.capsule)
				.controlSize(.large)
				.disabled(!vpn.canConnect || vpn.otherVPN != .none)
			}
		} else {
			// External tunnel mode: the one action that works here.
			Button {
				Task { await refresh() }
			} label: {
				HStack(spacing: 8) {
					if link.model.checking { ProgressView().controlSize(.small).tint(.white) }
					Text(verbatim: link.model.checking ? ZagAppLanguage.localized("Checking…") : ZagAppLanguage.localized("Check Device Services"))
				}
				.foregroundStyle(Color.white)
				.frame(maxWidth: 280)
				.padding(.vertical, 4)
			}
			.buttonStyle(.borderedProminent)
			.tint(Color(uiColor: .systemBlue))
			.buttonBorderShape(.capsule)
			.controlSize(.large)
			.disabled(link.model.checking)
		}
	}

	static func duration(since start: Date, now: Date) -> String {
		let seconds = max(0, Int(now.timeIntervalSince(start)))
		let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
		return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
	}

	// MARK: Readiness

	private var readinessTiles: some View {
		let columns = typeSize.isAccessibilitySize ? [GridItem(.flexible())] : Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
		return LazyVGrid(columns: columns, spacing: 10) {
			tile(vpn.usesExternalTunnel ? "External Tunnel" : "Tunnel", value: tunnelValue, symbol: "point.3.connected.trianglepath.dotted", tone: tunnelTone)
			tile("Device Services", value: servicesValue.0, symbol: "iphone.radiowaves.left.and.right", tone: servicesValue.1)
			tile("Network", value: networkValue, symbol: networkSymbol, tone: .secondary)
		}
	}

	private var servicesReachable: Bool {
		if case .reachable = link.model.service { return true }
		return false
	}

	private var tunnelTone: Color {
		if vpn.usesExternalTunnel { return vpn.otherVPN == .none ? .secondary : (servicesReachable ? .green : .orange) }
		return vpn.isConnected ? .green : (vpn.isActive ? .orange : .secondary)
	}

	private var tunnelValue: String {
		if vpn.usesExternalTunnel {
			switch vpn.otherVPN {
			case .compatibleTunnel: return "On"
			case .different: return "Other VPN"
			case .none: return "Off"
			}
		}
		if vpn.otherVPN == .compatibleTunnel && !vpn.isActive { return ZagAppLanguage.localized("Other app") }
		return ZagAppLanguage.localized(vpn.statusTitle)
	}

	private var servicesValue: (String, Color) {
		switch link.model.service {
		case .reachable: return ("Reachable", .green)
		case .unreachable(.refused, _): return ("Refused", .orange)
		case .unreachable, .noResponse:
			let tunnelUp = vpn.usesExternalTunnel ? vpn.otherVPN != .none : vpn.isActive
			return (tunnelUp ? "No answer" : "Not reached", tunnelUp ? .orange : .secondary)
		case .notChecked: return (link.model.checking ? "Checking…" : "Not checked", .secondary)
		}
	}

	private var networkValue: String {
		switch ZagNetworkKind.classify(link.physicalNetworks) {
		case .wifi: return "Wi-Fi"
		case .cellular: return "Mobile Data"
		case .none: return "Offline"
		case .other: return link.physicalNetworks.first ?? "Other"
		}
	}

	private var networkSymbol: String {
		switch ZagNetworkKind.classify(link.physicalNetworks) {
		case .wifi: return "wifi"
		case .cellular: return "antenna.radiowaves.left.and.right"
		case .none: return "wifi.slash"
		case .other: return "network"
		}
	}

	private func tile(_ title: String, value: String, symbol: String, tone: Color) -> some View {
		VStack(alignment: .leading, spacing: 8) {
			Image(systemName: symbol)
				.font(.system(size: 17, weight: .semibold))
				.foregroundStyle(tint)
			VStack(alignment: .leading, spacing: 1) {
				Text(value)
					.font(.headline)
					.foregroundStyle(tone == .secondary ? .primary : tone)
					.lineLimit(2)
					.minimumScaleFactor(0.8)
				Text(title)
					.font(.footnote.weight(.semibold))
					.foregroundStyle(.secondary)
			}
		}
		.frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
		.padding(12)
		.background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
		.accessibilityElement(children: .combine)
	}

	// MARK: Recovery

	private struct Notice { let title: String; let message: String; let symbol: String; let color: Color }

	private var recoveryNotice: Notice? {
		if vpn.usesExternalTunnel {
			// The signing explanation is the External Tunnel section itself.
			if (vpn.otherVPN != .none), case .unreachable(.refused, _) = link.model.service,
			   ZagNetworkKind.classify(link.physicalNetworks) == .cellular {
				return Notice(title: "Mobile Data", message: ZagDeviceOperationError.cellularBlocked.localizedDescription,
							  symbol: "antenna.radiowaves.left.and.right.slash", color: .orange)
			}
			return nil
		}
		if vpn.permission == .denied {
			return Notice(title: "VPN configuration not allowed",
						  message: "Tap Allow & Connect and choose Allow when iOS asks. Zag VPN only adds a local route to this device.",
						  symbol: "hand.raised", color: .orange)
		}
		if vpn.otherVPN == .different {
			return Notice(title: "Another VPN is connected",
						  message: "iOS runs one VPN at a time. Zag VPN won't replace it; disconnect it in Settings › VPN first.",
						  symbol: "network.badge.shield.half.filled", color: .orange)
		}
		if let error = vpn.lastError {
			return Notice(title: "Zag VPN", message: error, symbol: "exclamationmark.triangle", color: .orange)
		}
		if vpn.isConnected, case .unreachable(.refused, _) = link.model.service,
		   ZagNetworkKind.classify(link.physicalNetworks) == .cellular {
			var message = ZagDeviceOperationError.cellularBlocked.localizedDescription
			if let evidence = vpn.cellularEvidence {
				message += " Last measured on iOS \(evidence.systemVersion): \(evidence.outcome == .accepted ? "the loopback-anchored tunnel worked" : "the loopback-anchored tunnel was refused too")."
			}
			return Notice(title: "Mobile Data", message: message, symbol: "antenna.radiowaves.left.and.right.slash", color: .orange)
		}
		return nil
	}

	private func noticeCard(_ notice: Notice) -> some View {
		HStack(alignment: .top, spacing: 12) {
			Image(systemName: notice.symbol)
				.font(.title3)
				.foregroundStyle(notice.color)
				.frame(width: 28)
			VStack(alignment: .leading, spacing: 3) {
				Text(verbatim: ZagAppLanguage.localized(notice.title)).font(.subheadline.weight(.semibold))
				Text(verbatim: ZagAppLanguage.localized(notice.message))
					.font(.footnote)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
			Spacer(minLength: 0)
		}
		.padding(14)
		.background(notice.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
		.overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(notice.color.opacity(0.25)))
	}

	// MARK: Automation

	private var automationSection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("Automatic Connection"))
			ZagActivityGroup {
				toggleRow("Connect for Installations", detail: "Installs, updates, refreshes and removals connect Zag VPN when they need this device.",
						  isOn: preference(\.connectForOperations))
				ZagActivityDivider(leading: 16)
				toggleRow("Restore Afterwards", detail: "When Zag Store connected it, disconnect again once the work is done.",
						  isOn: preference(\.restoreAfterOperations))
				ZagActivityDivider(leading: 16)
				toggleRow("Connect on Launch", detail: "Connect whenever Zag Store opens.", isOn: preference(\.connectOnLaunch))
				if !vpn.inUseBy.isEmpty || operations.stage != .idle {
					ZagActivityDivider(leading: 16)
					HStack(spacing: 10) {
						ProgressView().controlSize(.small)
						Text(verbatim: vpn.inUseBy.isEmpty ? stageText : ZagAppLanguage.localized("In use: ") + vpn.inUseBy.joined(separator: ", "))
							.font(.subheadline)
						Spacer()
					}
					.padding(.horizontal, 16)
					.padding(.vertical, 12)
				}
			}
			.disabled(vpn.capability != .available)
		}
	}

	private var stageText: String {
		switch operations.stage {
		case .idle: return ""
		case .connecting: return ZagAppLanguage.localized("Connecting for a device operation…")
		case .checkingDevice: return ZagAppLanguage.localized("Checking device services…")
		case .adaptingConnection: return ZagAppLanguage.localized("Adapting the tunnel for Mobile Data…")
		case .running: return "Device operation in progress"
		}
	}

	private func preference(_ key: WritableKeyPath<ZagVPNController.Preferences, Bool>) -> Binding<Bool> {
		Binding(get: { vpn.preferences[keyPath: key] }, set: { vpn.preferences[keyPath: key] = $0 })
	}

	private func toggleRow(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
		Toggle(isOn: isOn) {
			VStack(alignment: .leading, spacing: 2) {
				Text(title).font(.body)
				Text(detail)
					.font(.footnote)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
		// Switches keep the accent: a monochrome track hides the thumb in dark mode.
		.toggleStyle(SwitchToggleStyle(tint: tint))
		.padding(.horizontal, 16)
		.padding(.vertical, 12)
	}

	// MARK: Session

	@ViewBuilder
	private var sessionSection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("Live Session"))
			ZagActivityGroup {
				if let stats = vpn.statistics, vpn.isConnected {
					let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: typeSize.isAccessibilitySize ? 1 : 2)
					LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
						metric("Packets In", "\(stats.packetsIn)")
						metric("Reflected", "\(stats.packetsReflected)")
						metric("Received", ByteCountFormatter.string(fromByteCount: Int64(clamping: stats.bytesIn), countStyle: .memory))
						metric("Returned", ByteCountFormatter.string(fromByteCount: Int64(clamping: stats.bytesReflected), countStyle: .memory))
						metric("TCP / UDP", "\(stats.tcpPackets) / \(stats.udpPackets)")
						metric("Dropped", "\(stats.packetsDropped + stats.rejectedWrites)")
					}
					.padding(16)
					if let last = stats.lastPacketAt {
						ZagActivityDivider(leading: 16)
						HStack {
							Text(verbatim: ZagAppLanguage.localized("Last packet")).foregroundStyle(.secondary)
							Spacer()
							Text(last, style: .relative) + Text(verbatim: ZagAppLanguage.localized(" ago"))
						}
						.font(.subheadline)
						.padding(.horizontal, 16)
						.padding(.vertical, 12)
					}
				} else {
					Text(sessionPlaceholder)
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.frame(maxWidth: .infinity, alignment: .leading)
						.padding(16)
				}
			}
		}
	}

	private var sessionPlaceholder: String {
		if !vpn.isConnected { return ZagAppLanguage.localized("Counters appear while Zag VPN is connected.") }
		return vpn.statisticsUnavailable ? "The tunnel didn't report its counters." : "Reading counters…"
	}

	private func metric(_ title: String, _ value: String) -> some View {
		VStack(alignment: .leading, spacing: 2) {
			Text(value)
				.font(.system(.title3, design: .rounded).weight(.semibold))
				.monospacedDigit()
				.lineLimit(1)
				.minimumScaleFactor(0.7)
			Text(title).font(.footnote).foregroundStyle(.secondary)
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.accessibilityElement(children: .combine)
	}

	// MARK: Endpoints

	private var endpointsSection: some View {
		let config = vpn.isActive ? vpn.applied : vpn.configuration
		return VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("Endpoints"))
			ZagActivityGroup {
				valueRow("Tunnel Address", config.interface.description)
				ZagActivityDivider(leading: 16)
				valueRow("Device Address", config.device.description)
				ZagActivityDivider(leading: 16)
				valueRow("Routing", config.route == .excludeDefault ? "Device only · internet outside" : "Device route only")
				ZagActivityDivider(leading: 16)
				valueRow("MTU", { if case .fixed(let value) = config.mtu { return "\(value)" } else { return "System" } }())
				if vpn.isConnected, vpn.anchor == .loopback {
					ZagActivityDivider(leading: 16)
					valueRow("Anchor", "Loopback (Mobile Data adaptation)")
				}
				if vpn.pendingApply {
					ZagActivityDivider(leading: 16)
					valueRow("Saved Changes", "Apply on next connection")
				}
			}
		}
	}

	private func valueRow(_ title: String, _ value: String) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 12) {
			Text(title)
			Spacer(minLength: 8)
			Text(value)
				.foregroundStyle(.secondary)
				.monospacedDigit()
				.multilineTextAlignment(.trailing)
				.textSelection(.enabled)
		}
		.font(.body)
		.padding(.horizontal, 16)
		.padding(.vertical, 12)
		.accessibilityElement(children: .combine)
	}

	// MARK: History

	private var historySection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("Recent Activity"), action: vpn.history.count > 4 ? { sheet = .history } : nil, chevron: vpn.history.count > 4)
			ZagActivityGroup {
				if vpn.history.isEmpty {
					Text(verbatim: ZagAppLanguage.localized("Connections and automatic changes appear here."))
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.frame(maxWidth: .infinity, alignment: .leading)
						.padding(16)
				} else {
					ForEach(Array(vpn.history.prefix(4).enumerated()), id: \.element.id) { index, event in
						if index > 0 { ZagActivityDivider(leading: 64) }
						ZagVPNEventRow(event: event)
					}
				}
			}
		}
	}

	// MARK: External tunnel

	private var externalTunnelSection: some View {
		VStack(alignment: .leading, spacing: 8) {
			ZagSectionHeading(title: ZagAppLanguage.localized("External Tunnel"), subtitle: "Used by this copy of Zag Store")
			ZagActivityGroup {
				VStack(alignment: .leading, spacing: 14) {
					HStack(alignment: .top, spacing: 12) {
						Image(systemName: "signature")
							.font(.title3)
							.foregroundStyle(.secondary)
							.frame(width: 28)
							.accessibilityHidden(true)
						VStack(alignment: .leading, spacing: 4) {
							Text(verbatim: ZagAppLanguage.localized("Why an external tunnel")).font(.subheadline.weight(.semibold))
							Text(vpn.externalTunnelReason)
								.font(.footnote)
								.foregroundStyle(.secondary)
								.fixedSize(horizontal: false, vertical: true)
						}
					}
					ZagActivityDivider(leading: 40)
					externalStep(1, "Open your local tunnel app and connect it.", done: vpn.otherVPN != .none)
					externalStep(2, "Zag Store checks device services through it.", done: servicesReachable)
					externalStep(3, "Install, update and refresh apps as usual. Zag Store never changes or disconnects the tunnel.", done: false)
				}
				.padding(16)
			}
			Text(verbatim: ZagAppLanguage.template("Installs, updates, refreshes and removals use the same device operations as Zag VPN; only the route to this {0}'s services differs. To use Zag VPN, install the VPN-enabled edition with a compatible signing identity and provisioning profile.", arguments: [String(describing: ZagDeviceWording.noun)]))
				.font(.footnote)
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)
				.padding(.horizontal, 4)
		}
	}

	private func externalStep(_ number: Int, _ text: String, done: Bool) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 12) {
			ZStack {
				Circle().fill(done ? Color.green.opacity(0.18) : Color.secondary.opacity(0.14))
				if done {
					Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.green)
				} else {
					Text("\(number)").font(.caption.weight(.bold)).foregroundStyle(.secondary)
				}
			}
			.frame(width: 24, height: 24)
			.accessibilityHidden(true)
			Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
			Spacer(minLength: 0)
		}
		.accessibilityElement(children: .combine)
		.accessibilityValue(done ? "Done" : "")
	}

	private var aboutFooter: some View {
		Text(verbatim: vpn.usesExternalTunnel ? ZagAppLanguage.localized("Zag VPN pages show the external tunnel's real state. Zag Store reads it but never starts, stops or reconfigures another app's VPN.") : ZagAppLanguage.template("Zag VPN is a local tunnel, not a privacy VPN. It only carries traffic between Zag Store and this {0}'s device services; websites and other apps keep using your normal connection.", arguments: [String(describing: ZagDeviceWording.noun)]))
			.font(.footnote)
			.foregroundStyle(.secondary)
			.fixedSize(horizontal: false, vertical: true)
			.padding(.horizontal, 4)
	}
}

// MARK: - History

struct ZagVPNEventRow: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	let event: ZagVPNEvent

	private var style: (String, Color, String) {
		switch event.kind {
		case .connected: return ("checkmark.circle.fill", .green, "Connected")
		case .disconnected: return ("stop.circle", .secondary, "Disconnected")
		case .failed: return ("exclamationmark.triangle.fill", .orange, "Failed")
		case .configured: return ("slider.horizontal.3", .blue, "Configuration saved")
		case .permissionGranted: return ("hand.thumbsup.fill", .green, "Permission granted")
		case .permissionDenied: return ("hand.raised.fill", .orange, "Permission refused")
		case .automaticConnect: return ("bolt.circle.fill", .purple, "Connected automatically")
		case .automaticRestore: return ("arrow.uturn.backward.circle", .secondary, "Restored")
		case .reconnect: return ("arrow.clockwise.circle", .orange, "Reconnected")
		case .adaptation: return ("antenna.radiowaves.left.and.right", .orange, "Mobile Data adaptation")
		case .operation: return ("arrow.down.app", .blue, "Device operation")
		}
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		let style = style
		HStack(alignment: .top, spacing: 12) {
			ZagCalendarTile(date: event.date, now: Date(), width: 36)
			VStack(alignment: .leading, spacing: 2) {
				HStack(spacing: 6) {
					Image(systemName: style.0).foregroundStyle(style.1)
					Text(style.2).font(.subheadline.weight(.semibold))
				}
				if !event.detail.isEmpty {
					Text(event.detail)
						.font(.footnote)
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
				}
				Text(event.date.formatted(date: .omitted, time: .shortened))
					.font(.caption)
					.foregroundStyle(.tertiary)
			}
			Spacer(minLength: 0)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 10)
		.accessibilityElement(children: .combine)
	}
}

struct ZagVPNHistoryView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject private var vpn = ZagVPNController.shared
	@Environment(\.dismiss) private var dismiss
	@State private var confirmClear = false

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		List {
			if vpn.history.isEmpty {
				Text(verbatim: ZagAppLanguage.localized("No connection history yet.")).foregroundStyle(.secondary)
			}
			ForEach(vpn.history) { event in
				ZagVPNEventRow(event: event)
					.listRowInsets(EdgeInsets())
			}
		}
		.navigationTitle(ZagAppLanguage.localized("Connection History"))
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			ToolbarItem(placement: .topBarLeading) {
				Button(role: .destructive) { confirmClear = true } label: { Text(verbatim: ZagAppLanguage.localized("Clear")) }
					.disabled(vpn.history.isEmpty)
			}
			ToolbarItem(placement: .topBarTrailing) {
				Button { dismiss() } label: { Image(systemName: "xmark") }
					.accessibilityLabel(ZagAppLanguage.localized("Close"))
			}
		}
		.confirmationDialog(ZagAppLanguage.localized("Clear connection history?"), isPresented: $confirmClear, titleVisibility: .visible) {
			Button(ZagAppLanguage.localized("Clear History"), role: .destructive) { vpn.clearHistory() }
		}
	}
}

// MARK: - Diagnostics

struct ZagVPNDiagnosticsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject private var vpn = ZagVPNController.shared
	@ObservedObject private var link = ZagLocalVPNMonitor.shared
	@ObservedObject private var operations = ZagDeviceOperationCoordinator.shared
	@Environment(\.dismiss) private var dismiss
	@State private var copied = false

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		List {
			Section(ZagAppLanguage.localized("Zag VPN")) {
				LabeledContent(ZagAppLanguage.localized("Capability"), value: capabilityText)
				LabeledContent(ZagAppLanguage.localized("Permission"), value: vpn.permission.rawValue.capitalized)
				LabeledContent(ZagAppLanguage.localized("Status"), value: ZagAppLanguage.localized(vpn.statusTitle))
				LabeledContent(ZagAppLanguage.localized("Anchor"), value: vpn.anchor == .loopback ? "Loopback" : "Device address")
				LabeledContent(ZagAppLanguage.localized("Other VPN"), value: otherText)
				LabeledContent(ZagAppLanguage.localized("Automation owns connection"), value: vpn.ownership.automationOwnsConnection ? "Yes" : "No")
			}
			Section(ZagAppLanguage.localized("Device Services")) {
				LabeledContent(ZagAppLanguage.localized("Result"), value: ZagDiagnosticReport.describe(link.model.service))
				if let ms = link.model.lastResponseMilliseconds { LabeledContent(ZagAppLanguage.localized("Response"), value: "\(ms) ms") }
				LabeledContent(ZagAppLanguage.localized("Networks"), value: link.physicalNetworks.isEmpty ? "None" : link.physicalNetworks.joined(separator: ", "))
			}
			if let evidence = vpn.cellularEvidence {
				Section {
					LabeledContent(ZagAppLanguage.localized("iOS"), value: evidence.systemVersion)
					LabeledContent(ZagAppLanguage.localized("Loopback anchor"), value: evidence.outcome == .accepted ? "Accepted" : "Refused")
					LabeledContent(ZagAppLanguage.localized("Measured"), value: evidence.measuredAt.formatted(date: .abbreviated, time: .shortened))
				} header: {
					Text(verbatim: ZagAppLanguage.localized("Mobile Data Measurement"))
				} footer: {
					Text(verbatim: ZagAppLanguage.localized("Recorded the last time device services were refused over Mobile Data and Zag VPN tried its loopback anchor."))
				}
			}
			if !operations.decisionLog.isEmpty {
				Section(ZagAppLanguage.localized("Last Device Operation")) {
					ForEach(Array(operations.decisionLog.enumerated()), id: \.offset) { _, line in
						Text(line).font(.footnote.monospaced()).textSelection(.enabled)
					}
				}
			}
			Section {
				Button {
					UIPasteboard.general.string = vpn.diagnosticReport()
					copied = true
				} label: { Label(copied ? ZagAppLanguage.localized("Report Copied") : ZagAppLanguage.localized("Copy Diagnostic Report"), systemImage: copied ? "checkmark" : "doc.on.doc") }
				ShareLink(item: vpn.diagnosticReport()) { Label(ZagAppLanguage.localized("Share Diagnostic Report"), systemImage: "square.and.arrow.up") }
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("Aggregate values only: no addresses of other networks, no identifiers and no packet contents."))
			}
		}
		.navigationTitle(ZagAppLanguage.localized("Diagnostics"))
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Button { dismiss() } label: { Image(systemName: "xmark") }
					.accessibilityLabel(ZagAppLanguage.localized("Close"))
			}
		}
	}

	private var capabilityText: String {
		switch vpn.capability {
		case .available: return "Available"
		case .notInBuild: return ZagAppLanguage.localized("Not in this build")
		case .notEntitled: return ZagAppLanguage.localized("Packet Tunnel not granted")
		}
	}

	private var otherText: String {
		switch vpn.otherVPN {
		case .none: return "None"
		case .compatibleTunnel: return ZagAppLanguage.localized("Compatible local tunnel")
		case .different: return ZagAppLanguage.localized("Another VPN")
		}
	}
}

// MARK: - Configuration

/// The tunnel configuration editor. Values are validated as typed against
/// this iPhone's transport and current networks; only a valid configuration
/// can be saved, and a connected tunnel is reconnected with it (or after
/// the running device operation).
struct ZagVPNConfigurationView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@ObservedObject private var vpn = ZagVPNController.shared
	@Environment(\.dismiss) private var dismiss
	@State private var interfaceText = ""
	@State private var deviceText = ""
	@State private var allowIntermediate = true
	@State private var route = ZagVPNConfiguration.RoutePolicy.excludeDefault
	@State private var systemMTU = false
	@State private var mtuText = "1500"
	@State private var result: ZagVPNController.ApplyResult?
	@State private var saving = false
	@State private var loaded = false

	private var candidate: ZagVPNConfiguration? {
		guard let interface = ZagIPv4CIDR(interfaceText.trimmingCharacters(in: .whitespaces), defaultPrefix: 32),
			  let device = ZagIPv4CIDR(deviceText.trimmingCharacters(in: .whitespaces), defaultPrefix: 32) else { return nil }
		let mtu: ZagVPNConfiguration.MTU
		if systemMTU { mtu = .system } else {
			guard let value = Int(mtuText.trimmingCharacters(in: .whitespaces)) else { return nil }
			mtu = .fixed(value)
		}
		return ZagVPNConfiguration(interface: interface, device: device, allowIntermediateAddresses: allowIntermediate, route: route, mtu: mtu)
	}

	private var validation: ZagVPNConfiguration.Validation? { candidate.map(vpn.validate) }

	private func issues(_ field: ZagVPNConfiguration.Issue.Field) -> [ZagVPNConfiguration.Issue] {
		guard let validation else { return [] }
		return (validation.errors + validation.warnings).filter { $0.field == field }
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		Form {
			Section {
				addressField("Tunnel Address", text: $interfaceText, field: .interface)
				addressField("Device Address", text: $deviceText, field: .device)
				Toggle(ZagAppLanguage.localized("Allow Intermediate Addresses"), isOn: $allowIntermediate)
					.toggleStyle(SwitchToggleStyle(tint: Color(hex: UserDefaults.standard.string(forKey: "Feather.userTintColor") ?? "#0090FF")))
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Addresses"))
			} footer: {
				Text(verbatim: ZagAppLanguage.template("IPv4 with an optional prefix, for example 10.7.0.1/32. The device address is where Zag Store reaches this {0}'s services. Intermediate addresses allow a device address inside a larger network (10.7.0.5/24).", arguments: [ZagAppLanguage.argument(ZagDeviceWording.noun)]))
			}
			Section {
				Picker(ZagAppLanguage.localized("Routing"), selection: $route) {
					Text(verbatim: ZagAppLanguage.localized("Device Only (Recommended)")).tag(ZagVPNConfiguration.RoutePolicy.excludeDefault)
					Text(verbatim: ZagAppLanguage.localized("Device Route Only")).tag(ZagVPNConfiguration.RoutePolicy.deviceRouteOnly)
				}
				Toggle(ZagAppLanguage.localized("System MTU"), isOn: $systemMTU)
					.toggleStyle(SwitchToggleStyle(tint: Color(hex: UserDefaults.standard.string(forKey: "Feather.userTintColor") ?? "#0090FF")))
				if !systemMTU {
					HStack {
						Text(verbatim: ZagAppLanguage.localized("MTU"))
						Spacer()
						TextField("1500", text: $mtuText)
							.keyboardType(.numberPad)
							.multilineTextAlignment(.trailing)
							.monospacedDigit()
							.frame(maxWidth: 120)
					}
				}
				issueRows(issues(.mtu) + issues(.route))
			} header: {
				Text(verbatim: ZagAppLanguage.localized("Routing"))
			} footer: {
				Text(verbatim: ZagAppLanguage.localized("Device Only also tells iOS to keep the default route outside the tunnel, so internet traffic never enters Zag VPN. MTU 1500 is the tested default."))
			}
			if let validation {
				let general = (validation.errors + validation.warnings).filter { $0.field == .general }
				if !general.isEmpty { Section { issueRows(general) } }
			} else if loaded {
				Section { Label(ZagAppLanguage.localized("Enter valid IPv4 addresses and an MTU."), systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
			}
			Section {
				Button {
					save()
				} label: {
					HStack {
						Text(verbatim: vpn.isActive ? ZagAppLanguage.localized("Save and Apply") : ZagAppLanguage.localized("Save"))
						Spacer()
						if saving { ProgressView() }
					}
				}
				.disabled(saving || validation?.isValid != true || candidate == vpn.configuration)
				Button(ZagAppLanguage.localized("Reset to Standard"), role: .destructive) {
					load(.standard)
				}
				.disabled(candidate == .standard)
			} footer: {
				if let result { Text(resultText(result)) }
			}
		}
		.navigationTitle(ZagAppLanguage.localized("Configuration"))
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Button { dismiss() } label: { Image(systemName: "xmark") }
					.accessibilityLabel(ZagAppLanguage.localized("Close"))
			}
		}
		.onAppear {
			guard !loaded else { return }
			load(vpn.configuration)
			loaded = true
		}
	}

	private func load(_ config: ZagVPNConfiguration) {
		interfaceText = config.interface.description
		deviceText = config.device.description
		allowIntermediate = config.allowIntermediateAddresses
		route = config.route
		switch config.mtu {
		case .system: systemMTU = true
		case .fixed(let value): systemMTU = false; mtuText = "\(value)"
		}
		result = nil
	}

	private func save() {
		guard let candidate else { return }
		saving = true
		Task { @MainActor in
			result = await vpn.apply(candidate)
			saving = false
		}
	}

	private func resultText(_ result: ZagVPNController.ApplyResult) -> String {
		switch result {
		case .saved: return ZagAppLanguage.localized("Saved. It applies the next time Zag VPN connects.")
		case .applied: return ZagAppLanguage.localized("Saved and applied. Zag VPN reconnected with the new configuration.")
		case .deferred: return ZagAppLanguage.localized("Saved. Zag VPN reconnects with it when the current device operation finishes.")
		case .invalid: return ZagAppLanguage.localized("Not saved: the configuration isn't valid.")
		}
	}

	private func addressField(_ title: String, text: Binding<String>, field: ZagVPNConfiguration.Issue.Field) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			HStack {
				Text(title)
				Spacer()
				TextField("10.7.0.1/32", text: text)
					.keyboardType(.numbersAndPunctuation)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.multilineTextAlignment(.trailing)
					.monospacedDigit()
			}
			issueRows(issues(field))
		}
	}

	@ViewBuilder
	private func issueRows(_ list: [ZagVPNConfiguration.Issue]) -> some View {
		let errors = Set(validation?.errors ?? [])
		ForEach(list, id: \.self) { issue in
			Label(issue.message, systemImage: errors.contains(issue) ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
				.font(.footnote)
				.foregroundStyle(errors.contains(issue) ? .red : .orange)
		}
	}
}


/// Shared signature-Z navigation sliders. The tracks are true light/dark ink.
struct ZagNavigationZSlidersGlyph: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision)
    private var zagRuntimeTranslationRevision
    @Environment(\.colorScheme) private var colorScheme
    var selected = false
    @AppStorage("Feather.userTintColor") private var tintHex = "#0090FF"

    private var ink: Color { colorScheme == .dark ? .white : .black }

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = zagRuntimeTranslationRevision
        Canvas { context, size in
            let unit = min(size.width, size.height) / 100
            let offsetX = (size.width - 100 * unit) / 2
            let offsetY = (size.height - 100 * unit) / 2

            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(
                    x: offsetX + x * unit,
                    y: offsetY + y * unit
                )
            }

            let rows: [(y: CGFloat, x: CGFloat)] = [
                (24, 55),
                (50, 34),
                (76, 13)
            ]

            context.drawLayer { layer in
                for row in rows {
                    var rail = Path()

                    rail.move(to: point(13, row.y))
                    rail.addLine(to: point(87, row.y))

                    layer.stroke(
                        rail,
                        with: .foreground,
                        style: StrokeStyle(
                            lineWidth: 4 * unit,
                            lineCap: .round
                        )
                    )
                }

                for row in rows {
                    let origin = point(row.x, row.y - 10)

                    let knob = Path(
                        roundedRect: CGRect(
                            x: origin.x,
                            y: origin.y,
                            width: 32 * unit,
                            height: 20 * unit
                        ),
                        cornerRadius: 6 * unit
                    )

                    layer.fill(knob, with: .foreground)
                }

                // The Z marks are actual transparent cutouts.
                layer.blendMode = .destinationOut

                for row in rows {
                    var mark = Path()

                    mark.move(to: point(row.x + 7, row.y - 5))
                    mark.addLine(to: point(row.x + 25, row.y - 5))
                    mark.addLine(to: point(row.x + 7, row.y + 5))
                    mark.addLine(to: point(row.x + 25, row.y + 5))

                    layer.stroke(
                        mark,
                        with: .color(.black),
                        style: StrokeStyle(
                            lineWidth: 3.2 * unit,
                            lineCap: .round,
                            lineJoin: .round
                        )
                    )
                }
            }
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
    }
}
