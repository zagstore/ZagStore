import SwiftUI
import NetworkExtension

/// Zag VPN: the one page for the built-in local tunnel, opened from Settings,
/// the Avatar popup, Installation and the toolbar status. Everything shown
/// is measured: the tunnel's state from iOS, device services from the link
/// monitor, counters from the tunnel itself. A connected tunnel alone is
/// never shown as ready; device services have to answer.
struct ZagVPNView: View {
	@ObservedObject private var vpn = ZagVPNController.shared
	@ObservedObject private var link = ZagLocalVPNMonitor.shared
	@ObservedObject private var operations = ZagDeviceOperationCoordinator.shared
	@AppStorage("Feather.userTintColor") private var themeColorHex = "#0090FF"
	@Environment(\.zagInsideAccountPopup) private var insideAccountPopup
	@Environment(\.zagAccountClose) private var closeAccount
	@Environment(\.dynamicTypeSize) private var typeSize
	@Environment(\.horizontalSizeClass) private var sizeClass
	@State private var sheet: Sheet?
	@State private var copied = false

	enum Sheet: String, Identifiable {
		case history, diagnostics, configuration
		var id: String { rawValue }
	}

	private var tint: Color { Color(hex: themeColorHex) }

	// MARK: State

	private var presentationInput: ZagVPNPresentation.Input {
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

	private var presentation: ZagVPNPresentation { .make(presentationInput) }

	// MARK: Body

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 26) {
				hero
				readinessTiles
				if let notice = recoveryNotice { noticeCard(notice) }
				automationSection
				sessionSection
				endpointsSection
				historySection
				aboutFooter
			}
			.frame(maxWidth: 720)
			.padding(.horizontal, ZagListLayout.horizontalInset)
			.padding(.top, 8)
			.frame(maxWidth: .infinity)
		}
		.zagDockClearance()
		.zagWallpaperSurface()
		.navigationTitle("Zag VPN")
		.navigationBarTitleDisplayMode(.inline)
		.toolbar { toolbar }
		// Buttons are monochrome like the rest of Zag Store; state colours,
		// the globe and destructive roles keep their own colours.
		.tint(.primary)
		.refreshable { await refresh() }
		.onAppear {
			vpn.start()
			link.startIfNeeded()
			vpn.startStatistics()
		}
		.onDisappear { vpn.stopStatistics() }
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

	private func refresh() async {
		await vpn.reload()
		link.refresh()
	}

	// MARK: Toolbar

	/// Back (or the popup's back) stays first; History and Diagnostics lead,
	/// Configuration and More trail, then the popup's X.
	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		ToolbarItemGroup(placement: .topBarLeading) {
			Button { sheet = .history } label: { Image(systemName: "clock.arrow.circlepath") }
				.accessibilityLabel("Connection History")
			Button { sheet = .diagnostics } label: { Image(systemName: "stethoscope") }
				.accessibilityLabel("Diagnostics")
		}
		ToolbarItemGroup(placement: .topBarTrailing) {
			Button { sheet = .configuration } label: { Image(systemName: "slider.horizontal.3") }
				.accessibilityLabel("Configuration")
				.disabled(vpn.capability != .available)
			Menu {
				Button { Task { await refresh() } } label: { Label("Check Again", systemImage: "arrow.clockwise") }
				Button {
					UIPasteboard.general.string = vpn.diagnosticReport()
					copied = true
				} label: { Label(copied ? "Report Copied" : "Copy Diagnostic Report", systemImage: copied ? "checkmark" : "doc.on.doc") }
				ShareLink(item: vpn.diagnosticReport()) { Label("Share Diagnostic Report", systemImage: "square.and.arrow.up") }
				if !vpn.configuration.isStandard {
					Divider()
					Button(role: .destructive) { Task { _ = await vpn.resetConfiguration() } } label: {
						Label("Reset Configuration", systemImage: "arrow.uturn.backward")
					}
				}
			} label: { Image(systemName: "ellipsis.circle") }
				.accessibilityLabel("More")
			if insideAccountPopup, let closeAccount {
				Button(action: closeAccount) { Image(systemName: "xmark") }
					.tint(.primary)
					.accessibilityLabel("Close")
			}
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
				Text("Zag VPN")
					.font(.system(.largeTitle, design: .rounded).weight(.bold))
				HStack(spacing: 8) {
					stateBadge(presentation)
					if vpn.isConnected, let since = vpn.connectedDate {
						TimelineView(.periodic(from: .now, by: 1)) { context in
							Text(Self.duration(since: since, now: context.date))
								.font(.subheadline.monospacedDigit())
								.foregroundStyle(.secondary)
						}
						.accessibilityLabel("Connected for \(Self.duration(since: since, now: Date()))")
					}
				}
				Text(presentation.detail)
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
		return Label(presentation.title, systemImage: symbol)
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
					Label(vpn.ownership.isInUse ? "In Use" : "Disconnect", systemImage: "stop.fill")
						.frame(maxWidth: 280)
						.padding(.vertical, 4)
				}
				.buttonStyle(.bordered)
				.buttonBorderShape(.capsule)
				.controlSize(.large)
				.disabled(!vpn.canDisconnect)
			} else {
				Button {
					Task { _ = await vpn.connect() }
				} label: {
					HStack(spacing: 8) {
						if vpn.busy { ProgressView().controlSize(.small).tint(Color(uiColor: .systemBackground)) }
						Text(vpn.busy ? "Connecting…" : (vpn.permission == .granted ? "Connect" : "Allow & Connect"))
					}
					.foregroundStyle(Color(uiColor: .systemBackground))
					.frame(maxWidth: 280)
					.padding(.vertical, 4)
				}
				.buttonStyle(.borderedProminent)
				.buttonBorderShape(.capsule)
				.controlSize(.large)
				.disabled(!vpn.canConnect || vpn.otherVPN == .different)
			}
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
			tile("Tunnel", value: tunnelValue, symbol: "point.3.connected.trianglepath.dotted", tone: vpn.isConnected ? .green : (vpn.isActive ? .orange : .secondary))
			tile("Device Services", value: servicesValue.0, symbol: "iphone.radiowaves.left.and.right", tone: servicesValue.1)
			tile("Network", value: networkValue, symbol: networkSymbol, tone: .secondary)
		}
	}

	private var tunnelValue: String {
		if vpn.capability != .available { return vpn.otherVPN == .compatibleTunnel ? "Other app" : "Unavailable" }
		if vpn.otherVPN == .compatibleTunnel && !vpn.isActive { return "Other app" }
		return vpn.statusTitle
	}

	private var servicesValue: (String, Color) {
		switch link.model.service {
		case .reachable: return ("Reachable", .green)
		case .unreachable(.refused, _): return ("Refused", .orange)
		case .unreachable, .noResponse: return (vpn.isActive ? "No answer" : "Not reached", vpn.isActive ? .orange : .secondary)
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
		if vpn.capability == .notEntitled {
			return Notice(title: "Packet Tunnel not granted",
						  message: "The provisioning profile this copy was signed with doesn't include Network Extensions, so iOS won't run Zag VPN. Sign with a profile that includes Packet Tunnel, or use a compatible local tunnel.",
						  symbol: "lock.shield", color: .orange)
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
				Text(notice.title).font(.subheadline.weight(.semibold))
				Text(notice.message)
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
			ZagSectionHeading(title: "Automatic Connection")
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
						Text(vpn.inUseBy.isEmpty ? stageText : "In use: " + vpn.inUseBy.joined(separator: ", "))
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
		case .connecting: return "Connecting for a device operation…"
		case .checkingDevice: return "Checking device services…"
		case .adaptingConnection: return "Adapting the tunnel for Mobile Data…"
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
			ZagSectionHeading(title: "Live Session")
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
							Text("Last packet").foregroundStyle(.secondary)
							Spacer()
							Text(last, style: .relative) + Text(" ago")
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
		if !vpn.isConnected { return "Counters appear while Zag VPN is connected." }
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
			ZagSectionHeading(title: "Endpoints")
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
			ZagSectionHeading(title: "Recent Activity", action: vpn.history.count > 4 ? { sheet = .history } : nil, chevron: vpn.history.count > 4)
			ZagActivityGroup {
				if vpn.history.isEmpty {
					Text("Connections and automatic changes appear here.")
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

	private var aboutFooter: some View {
		Text("Zag VPN is a local tunnel, not a privacy VPN. It only carries traffic between Zag Store and this \(ZagDeviceWording.noun)'s device services; websites and other apps keep using your normal connection.")
			.font(.footnote)
			.foregroundStyle(.secondary)
			.fixedSize(horizontal: false, vertical: true)
			.padding(.horizontal, 4)
	}
}

// MARK: - History

struct ZagVPNEventRow: View {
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
	@ObservedObject private var vpn = ZagVPNController.shared
	@Environment(\.dismiss) private var dismiss
	@State private var confirmClear = false

	var body: some View {
		List {
			if vpn.history.isEmpty {
				Text("No connection history yet.").foregroundStyle(.secondary)
			}
			ForEach(vpn.history) { event in
				ZagVPNEventRow(event: event)
					.listRowInsets(EdgeInsets())
			}
		}
		.navigationTitle("Connection History")
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			ToolbarItem(placement: .topBarLeading) {
				Button(role: .destructive) { confirmClear = true } label: { Text("Clear") }
					.disabled(vpn.history.isEmpty)
			}
			ToolbarItem(placement: .topBarTrailing) {
				Button { dismiss() } label: { Image(systemName: "xmark") }
					.accessibilityLabel("Close")
			}
		}
		.confirmationDialog("Clear connection history?", isPresented: $confirmClear, titleVisibility: .visible) {
			Button("Clear History", role: .destructive) { vpn.clearHistory() }
		}
	}
}

// MARK: - Diagnostics

struct ZagVPNDiagnosticsView: View {
	@ObservedObject private var vpn = ZagVPNController.shared
	@ObservedObject private var link = ZagLocalVPNMonitor.shared
	@ObservedObject private var operations = ZagDeviceOperationCoordinator.shared
	@Environment(\.dismiss) private var dismiss
	@State private var copied = false

	var body: some View {
		List {
			Section("Zag VPN") {
				LabeledContent("Capability", value: capabilityText)
				LabeledContent("Permission", value: vpn.permission.rawValue.capitalized)
				LabeledContent("Status", value: vpn.statusTitle)
				LabeledContent("Anchor", value: vpn.anchor == .loopback ? "Loopback" : "Device address")
				LabeledContent("Other VPN", value: otherText)
				LabeledContent("Automation owns connection", value: vpn.ownership.automationOwnsConnection ? "Yes" : "No")
			}
			Section("Device Services") {
				LabeledContent("Result", value: ZagDiagnosticReport.describe(link.model.service))
				if let ms = link.model.lastResponseMilliseconds { LabeledContent("Response", value: "\(ms) ms") }
				LabeledContent("Networks", value: link.physicalNetworks.isEmpty ? "None" : link.physicalNetworks.joined(separator: ", "))
			}
			if let evidence = vpn.cellularEvidence {
				Section {
					LabeledContent("iOS", value: evidence.systemVersion)
					LabeledContent("Loopback anchor", value: evidence.outcome == .accepted ? "Accepted" : "Refused")
					LabeledContent("Measured", value: evidence.measuredAt.formatted(date: .abbreviated, time: .shortened))
				} header: {
					Text("Mobile Data Measurement")
				} footer: {
					Text("Recorded the last time device services were refused over Mobile Data and Zag VPN tried its loopback anchor.")
				}
			}
			if !operations.decisionLog.isEmpty {
				Section("Last Device Operation") {
					ForEach(Array(operations.decisionLog.enumerated()), id: \.offset) { _, line in
						Text(line).font(.footnote.monospaced()).textSelection(.enabled)
					}
				}
			}
			Section {
				Button {
					UIPasteboard.general.string = vpn.diagnosticReport()
					copied = true
				} label: { Label(copied ? "Report Copied" : "Copy Diagnostic Report", systemImage: copied ? "checkmark" : "doc.on.doc") }
				ShareLink(item: vpn.diagnosticReport()) { Label("Share Diagnostic Report", systemImage: "square.and.arrow.up") }
			} footer: {
				Text("Aggregate values only: no addresses of other networks, no identifiers and no packet contents.")
			}
		}
		.navigationTitle("Diagnostics")
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Button { dismiss() } label: { Image(systemName: "xmark") }
					.accessibilityLabel("Close")
			}
		}
	}

	private var capabilityText: String {
		switch vpn.capability {
		case .available: return "Available"
		case .notInBuild: return "Not in this build"
		case .notEntitled: return "Packet Tunnel not granted"
		}
	}

	private var otherText: String {
		switch vpn.otherVPN {
		case .none: return "None"
		case .compatibleTunnel: return "Compatible local tunnel"
		case .different: return "Another VPN"
		}
	}
}

// MARK: - Configuration

/// The tunnel configuration editor. Values are validated as typed against
/// this iPhone's transport and current networks; only a valid configuration
/// can be saved, and a connected tunnel is reconnected with it (or after
/// the running device operation).
struct ZagVPNConfigurationView: View {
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
		Form {
			Section {
				addressField("Tunnel Address", text: $interfaceText, field: .interface)
				addressField("Device Address", text: $deviceText, field: .device)
				Toggle("Allow Intermediate Addresses", isOn: $allowIntermediate)
					.toggleStyle(SwitchToggleStyle(tint: Color(hex: UserDefaults.standard.string(forKey: "Feather.userTintColor") ?? "#0090FF")))
			} header: {
				Text("Addresses")
			} footer: {
				Text("IPv4 with an optional prefix, for example 10.7.0.1/32. The device address is where Zag Store reaches this \(ZagDeviceWording.noun)'s services. Intermediate addresses allow a device address inside a larger network (10.7.0.5/24).")
			}
			Section {
				Picker("Routing", selection: $route) {
					Text("Device Only (Recommended)").tag(ZagVPNConfiguration.RoutePolicy.excludeDefault)
					Text("Device Route Only").tag(ZagVPNConfiguration.RoutePolicy.deviceRouteOnly)
				}
				Toggle("System MTU", isOn: $systemMTU)
					.toggleStyle(SwitchToggleStyle(tint: Color(hex: UserDefaults.standard.string(forKey: "Feather.userTintColor") ?? "#0090FF")))
				if !systemMTU {
					HStack {
						Text("MTU")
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
				Text("Routing")
			} footer: {
				Text("Device Only also tells iOS to keep the default route outside the tunnel, so internet traffic never enters Zag VPN. MTU 1500 is the tested default.")
			}
			if let validation {
				let general = (validation.errors + validation.warnings).filter { $0.field == .general }
				if !general.isEmpty { Section { issueRows(general) } }
			} else if loaded {
				Section { Label("Enter valid IPv4 addresses and an MTU.", systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
			}
			Section {
				Button {
					save()
				} label: {
					HStack {
						Text(vpn.isActive ? "Save and Apply" : "Save")
						Spacer()
						if saving { ProgressView() }
					}
				}
				.disabled(saving || validation?.isValid != true || candidate == vpn.configuration)
				Button("Reset to Standard", role: .destructive) {
					load(.standard)
				}
				.disabled(candidate == .standard)
			} footer: {
				if let result { Text(resultText(result)) }
			}
		}
		.navigationTitle("Configuration")
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Button { dismiss() } label: { Image(systemName: "xmark") }
					.accessibilityLabel("Close")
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
		case .saved: return "Saved. It applies the next time Zag VPN connects."
		case .applied: return "Saved and applied. Zag VPN reconnected with the new configuration."
		case .deferred: return "Saved. Zag VPN reconnects with it when the current device operation finishes."
		case .invalid: return "Not saved: the configuration isn't valid."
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
