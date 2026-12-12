import Foundation
import NetworkExtension
import UIKit

// Zag VPN, Zag Store's built-in local tunnel. One controller and one state
// model for every screen (the Zag VPN page in Settings and in the Avatar
// popup, onboarding, Devices) and for device operations, which take leases
// through `withDeviceAccess`.
//
// Zag VPN only manages its own configuration. Another app's VPN is never
// started, stopped or replaced.

/// One connection history entry. Kept on this iPhone only; no addresses of
/// other networks, no identifiers.
struct ZagVPNEvent: Codable, Identifiable, Equatable {
	enum Kind: String, Codable {
		case connected, disconnected, failed, configured, permissionGranted, permissionDenied
		case automaticConnect, automaticRestore, reconnect, adaptation, operation
	}
	var id = UUID()
	let date: Date
	let kind: Kind
	let detail: String
}

@MainActor
final class ZagVPNController: ObservableObject {
	static let shared = ZagVPNController()

	enum Capability: Equatable {
		/// The extension is embedded and the signature grants Packet Tunnel.
		case available
		/// No ZagTunnel extension in this build.
		case notInBuild
		/// The embedded provisioning profile does not grant Packet Tunnel
		/// (for example a free Personal Team).
		case notEntitled
	}

	enum Permission: String, Codable {
		case unknown, granted, denied
	}

	enum OtherVPN: Equatable {
		case none
		/// A compatible local device tunnel (10.7.x.x) that is not Zag VPN.
		case compatibleTunnel
		/// A different VPN, which Zag VPN would replace if started.
		case different
	}

	struct Preferences: Codable, Equatable {
		var connectOnLaunch = false
		var connectForOperations = true
		var restoreAfterOperations = true
	}

	// MARK: Published state

	@Published private(set) var status: NEVPNStatus = .invalid
	@Published private(set) var connectedDate: Date?
	@Published private(set) var busy = false
	@Published private(set) var lastError: String?
	@Published private(set) var permission: Permission
	@Published private(set) var configuration: ZagVPNConfiguration
	@Published private(set) var applied: ZagVPNConfiguration
	@Published private(set) var pendingApply = false
	@Published private(set) var anchor: ZagVPNAnchor = .device
	@Published private(set) var statistics: ZagVPNProviderStatistics?
	@Published private(set) var statisticsUnavailable = false
	@Published private(set) var history: [ZagVPNEvent]
	@Published private(set) var otherVPN: OtherVPN = .none
	@Published private(set) var cellularEvidence: ZagCellularEvidence?
	@Published var preferences: Preferences {
		didSet {
			guard preferences != oldValue else { return }
			if oldValue.connectOnLaunch && !preferences.connectOnLaunch { launchUserOverride = true }
			ownership.policy.connectForOperations = preferences.connectForOperations
			ownership.policy.restoreAfterOperations = preferences.restoreAfterOperations
			Self.store(preferences, Self.preferencesKey)
		}
	}
	@Published private(set) var ownership: ZagVPNOwnership

	let capability: Capability

	private var manager: NETunnelProviderManager?
	private var restoreTask: Task<Void, Never>?
	private var statisticsTask: Task<Void, Never>?
	private var statusObserver: NSObjectProtocol?
	private var lastStatus: NEVPNStatus = .invalid
	/// Set while Zag Store itself stops the tunnel, so the drop isn't
	/// treated as unexpected.
	private var expectingDisconnect = false
	private var selfUpdateShutdownLease: UUID?
	private var selfUpdateShutdownInProgress: Bool {
		guard let id = selfUpdateShutdownLease else { return false }
		return ownership.leases[id] == "Zag Store update"
	}
	private var started = false
	// One foreground launch decision per process, never an always-on policy.
	private var launchTask: Task<Void, Never>?
	private var launchEvaluated = false
	private var launchUserOverride = false
	// Capture an observed failed start even when polling misses .connecting.
	private var launchFailureGeneration: UInt64 = 0

	private static let preferencesKey = "ZagStore.vpn.preferences.v1"
	private static let historyKey = "ZagStore.vpn.history.v1"
	private static let permissionKey = "ZagStore.vpn.permission.v1"
	private static let automationKey = "ZagStore.vpn.automationOwned.v1"
	private static let evidenceKey = "ZagStore.vpn.cellularEvidence.v1"
	static let historyLimit = 150

	private init() {
		capability = Self.detectCapability()
		configuration = ZagVPNSavedConfiguration.load()
		applied = ZagVPNAppliedConfiguration.current
		preferences = Self.load(Preferences.self, Self.preferencesKey) ?? Preferences()
		history = Self.load([ZagVPNEvent].self, Self.historyKey) ?? []
		permission = Self.load(Permission.self, Self.permissionKey) ?? .unknown
		cellularEvidence = Self.load(ZagCellularEvidence.self, Self.evidenceKey)
		var policy = ZagVPNOwnership.Policy()
		let stored = Self.load(Preferences.self, Self.preferencesKey) ?? Preferences()
		policy.connectForOperations = stored.connectForOperations
		policy.restoreAfterOperations = stored.restoreAfterOperations
		ownership = ZagVPNOwnership(policy: policy,
									automationOwnsConnection: UserDefaults.standard.bool(forKey: Self.automationKey))
	}

	// MARK: Capability

	nonisolated static var providerID: String? {
		guard let appID = Bundle.main.bundleIdentifier,
			  let root = Bundle.main.builtInPlugInsURL,
			  let bundle = Bundle(url: root.appendingPathComponent("ZagTunnel.appex")),
			  bundle.bundleIdentifier == appID + ".Tunnel" else { return nil }
		return bundle.bundleIdentifier
	}

	/// Zag VPN can be offered: the extension is present and, when the app
	/// carries a provisioning profile, that profile grants Packet Tunnel.
	nonisolated static var isAvailable: Bool { detectCapability() == .available }

	nonisolated static func detectCapability() -> Capability {
		guard providerID != nil else { return .notInBuild }
		let profile = Bundle.main.bundleURL
			.appendingPathComponent("embedded.mobileprovision")

		switch ZagTunnelExtensionCompatibility.profileCapability(at: profile) {
		case .absent, .granted:
			// Profile-free development installations remain supported.
			return .available
		case .denied, .unreadable:
			return .notEntitled
		}
	}

	/// The Entitlements dictionary of this app's own embedded profile. The
	/// profile is a CMS envelope around an XML property list; only that
	/// plist is read.
	nonisolated static func embeddedProfileEntitlements() -> [String: Any]? {
		guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
			  let data = try? Data(contentsOf: url),
			  let start = data.range(of: Data("<?xml".utf8)),
			  let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
			  let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil),
			  let dictionary = plist as? [String: Any] else { return nil }
		return dictionary["Entitlements"] as? [String: Any]
	}

	/// The team that signed this copy, from its own embedded profile.
	nonisolated static func embeddedProfileTeamName() -> String? {
		guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
			  let data = try? Data(contentsOf: url),
			  let start = data.range(of: Data("<?xml".utf8)),
			  let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
			  let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any]
		else { return nil }
		return plist["TeamName"] as? String
	}

	/// External tunnel mode: Zag VPN can't run in this copy, so device
	/// services are reached through another app's local tunnel.
	var usesExternalTunnel: Bool { capability != .available }

	/// Why this copy needs an external tunnel, from its actual signature.
	var externalTunnelReason: String {
		switch capability {
		case .available:
			return ""
		case .notEntitled:
			let team = Self.embeddedProfileTeamName().map { " (\($0))" } ?? ""
			return "This copy of Zag Store is signed with a provisioning profile\(team) that doesn't provide a verifiable Packet Tunnel entitlement. Free Apple ID profiles never include it, so Zag Store reaches this \(ZagDeviceWording.noun)'s services through a local tunnel app instead."
		case .notInBuild:
			return "This copy of Zag Store doesn't include the Zag VPN extension, which needs a signing identity with the Packet Tunnel capability. Zag Store reaches this \(ZagDeviceWording.noun)'s services through a local tunnel app instead."
		}
	}

	// MARK: Derived state

	var isActive: Bool { [.connected, .connecting, .reasserting].contains(status) }
	var isConnected: Bool { status == .connected }
	var canConnect: Bool {
		capability == .available && !busy && (status == .invalid || status == .disconnected)
	}
	var canDisconnect: Bool { isActive && !busy && ownership.userMayDisconnect }
	var inUseBy: [String] { ownership.purposes }
	/// Zag VPN will connect by itself when a device operation needs it.
	var connectsAutomatically: Bool {
		capability == .available && permission != .denied && preferences.connectForOperations && otherVPN != .different
	}
	/// One word for logs.
	var statusSummary: String {
		switch status {
		case .connected: return "connected"
		case .connecting, .reasserting: return "connecting"
		case .disconnecting: return "disconnecting"
		case .disconnected: return "disconnected"
		default: return capability == .available ? "not set up" : "unavailable"
		}
	}

	var statusTitle: String {
		switch status {
		case .invalid: return permission == .denied ? "Not Allowed" : "Not Set Up"
		case .disconnected: return "Disconnected"
		case .connecting: return "Connecting"
		case .connected: return "Connected"
		case .reasserting: return "Reconnecting"
		case .disconnecting: return "Disconnecting"
		@unknown default: return "Unknown"
		}
	}

	// MARK: Lifecycle

	/// Loads and observes Zag VPN. Launch connection is evaluated once, when
	/// the app is active and iOS has had time to settle its VPN configuration.
	func start() {
		guard !started else { return }
		started = true
		statusObserver = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
			Task { @MainActor in self?.statusChanged() }
		}
		NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
			Task { @MainActor in
				guard let self else { return }
				if !self.launchEvaluated {
					self.scheduleLaunchEvaluation()
					return
				}
				// Don't reload a manager while the launch connection is starting.
				guard self.launchTask == nil else { return }
				await self.reload()
				if self.ownership.automationOwnsConnection, !self.ownership.isInUse, self.ownership.batchHolds == 0,
				   self.isActive, self.restoreTask == nil {
					self.scheduleRestore(after: 2)
				}
			}
		}
		scheduleLaunchEvaluation()
	}

	private func scheduleLaunchEvaluation() {
		guard !launchEvaluated, launchTask == nil,
		      UIApplication.shared.applicationState == .active else { return }
		launchTask = Task { @MainActor [weak self] in
			guard let self else { return }
			defer { self.launchTask = nil }
			await self.evaluateLaunchConnection()
		}
	}

	private func evaluateLaunchConnection() async {
		// A foreground launch may initially see stale utun interfaces or a
		// transitional status left by the outgoing provider during replacement.
		// Re-read those states for a bounded interval; never stop another VPN.
		for attempt in 0...8 {
			guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
			guard !launchUserOverride else { launchEvaluated = true; return }
			guard !busy, !ownership.isInUse, ownership.batchHolds == 0 else {
				launchEvaluated = true
				if preferences.connectOnLaunch { record(.operation, "Connect on Launch skipped: device operation already active") }
				return
			}
			await reload()
			guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
			guard !launchUserOverride, !busy, !ownership.isInUse, ownership.batchHolds == 0,
			      !selfUpdateShutdownInProgress else {
				launchEvaluated = true
				return
			}
			guard preferences.connectOnLaunch else {
				launchEvaluated = true
				if ownership.automationOwnsConnection, isActive { scheduleRestore(after: 2) }
				else if !isActive { setAutomationOwnership(false) }
				return
			}
			guard capability == .available, permission != .denied else {
				launchEvaluated = true
				record(.operation, "Connect on Launch skipped: VPN unavailable or not allowed")
				return
			}
			if isConnected {
				// A connection explicitly requested on launch must not be
				// undone by a stale operation-owned restoration timer.
				launchEvaluated = true
				keepConnected()
				record(.operation, "Connect on Launch: already connected")
				return
			}
			if status == .disconnected || status == .invalid {
				if otherVPN == .none {
					launchEvaluated = true
					keepConnected()
					record(.automaticConnect, "Connect on Launch")
					await connectOnLaunchWithRetry()
					return
				}
			}
			if attempt < 8 {
				do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
			}
		}
		launchEvaluated = true
		record(.operation, "Connect on Launch skipped: status=\(statusSummary), other VPN=\(otherVPN)")
	}

	/// A failed provider start can be transient after app replacement. Limit
	/// recovery to this foreground launch, not every foreground activation.
	private func connectOnLaunchWithRetry() async {
		if await connect(origin: .launch) { return }
		record(.failed, "Connect on Launch: " + (lastError ?? "connection did not start"))
		for (index, delay) in [UInt64(1_000_000_000), UInt64(3_000_000_000)].enumerated() {
			guard launchRetryAllowed else { return }
			record(.operation, "Connect on Launch: retry \(index + 1) scheduled in \(delay / 1_000_000_000)s")
			do { try await Task.sleep(nanoseconds: delay) } catch { return }
			guard launchRetryAllowed else { return }
			await reload()
			guard launchRetryAllowed else { return }
			if isConnected { return }
			// Never stop a transitional session or replace any other VPN.
			guard status == .disconnected, otherVPN == .none else { return }
			keepConnected()
			record(.automaticConnect, "Connect on Launch retry \(index + 1)/2")
			if await connect(origin: .launch) { return }
			record(.failed, "Connect on Launch retry \(index + 1): " + (lastError ?? "connection did not start"))
		}
	}

	private var launchRetryAllowed: Bool {
		!Task.isCancelled && UIApplication.shared.applicationState == .active &&
		preferences.connectOnLaunch && !launchUserOverride && !busy &&
		capability == .available && permission == .granted &&
		!ownership.isInUse && ownership.batchHolds == 0 &&
		!selfUpdateShutdownInProgress
	}

	/// Reloads Zag VPN's saved configuration from iOS.
	func reload() async {
		refreshOtherVPN()
		guard capability == .available, let id = Self.providerID else { return }
		do {
			let own = try await NETunnelProviderManager.loadAllFromPreferences().filter { Self.matches($0, id: id) }
			if own.count > 1 {
				// Keep the first, remove duplicates left by earlier builds.
				for extra in own.dropFirst() { try? await extra.removeFromPreferences() }
			}
			manager = own.first
			if manager != nil, permission != .granted { setPermission(.granted) }
		} catch {
			lastError = error.localizedDescription
		}
		updateStatus()
	}

	private static func matches(_ candidate: NETunnelProviderManager, id: String) -> Bool {
		(candidate.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == id
	}

	private func updateStatus() {
		let next = manager?.connection.status ?? .invalid
		if status != next { status = next }
		let nextDate = next == .connected
			? manager?.connection.connectedDate : nil

		if connectedDate != nextDate {
			connectedDate = nextDate
		}

		refreshOtherVPN()
	}

	/// Do not compete with iOS replacing this app after Upgrade has been
	/// acknowledged. This is scoped to the exclusive self-update lease;
	/// it neither disconnects the tunnel nor affects other app installs.
	private var acknowledgedSelfUpdateInProgress: Bool {
		let core = ZagRPPairingCore.shared
		return ownership.purposes == ["Zag Store update"] && ownership.batchHolds == 0
			&& core.isGate4Running && core.gate4UpgradeAcknowledged
	}

	private func statusChanged() {
		let previous = lastStatus
		let previousOtherVPN = otherVPN

		updateStatus()
		lastStatus = status

		guard previous != status || previousOtherVPN != otherVPN else {
			return
		}

		// The monitor already observes this notification. Sending a
		// second direct refresh would unnecessarily queue another probe.
		NotificationCenter.default.post(name: .zagDeviceLinkRecheckRequested, object: nil)

		// External VPN changes refresh device readiness, but must not
		// enter our own provider's reconnect or ownership logic.
		guard previous != status else { return }

		switch status {
		case .connected:
			if previous != .connected { record(.connected, anchor == .loopback ? "Loopback anchor" : "Ready") }
		case .disconnected:
			guard previous == .connected || previous == .reasserting || previous == .disconnecting || previous == .connecting else { return }
			if expectingDisconnect {
				expectingDisconnect = false
				record(.disconnected, "Disconnected")
				ownership.disconnected()
				persistOwnership()
				return
			}
			if previous == .connecting {
				launchFailureGeneration &+= 1
				record(.failed, "The connection didn't start")
			} else {
				record(.disconnected, "Disconnected by iOS")
			}
			fetchDisconnectReason()
			if selfUpdateShutdownInProgress || acknowledgedSelfUpdateInProgress {
				record(.operation, "VPN stopped during self-update handoff; leaving replacement to iOS")
			} else if ownership.unexpectedDisconnect() {
				let updateOnly = ownership.purposes == ["Zag Store update"]
				Task { @MainActor in
					// An acknowledgement or completion may have arrived while queued.
					if updateOnly {
						guard self.ownership.purposes.contains("Zag Store update"),
							  !self.selfUpdateShutdownInProgress,
							  !self.acknowledgedSelfUpdateInProgress else { return }
					}
					self.record(.reconnect, "Reconnecting for \(self.ownership.purposes.joined(separator: ", "))")
					await self.connect(origin: .operation)
				}
			}
			persistOwnership()
		default:
			break
		}
	}

	/// iOS's own reason for the last disconnect, when it gives one.
	private func fetchDisconnectReason() {
		manager?.connection.fetchLastDisconnectError { [weak self] error in
			guard let error else { return }
			Task { @MainActor in
				self?.lastError = error.localizedDescription
				self?.record(.failed, error.localizedDescription)
			}
		}
	}

	// MARK: Other VPNs

	/// Another app's VPN has an IPv4 utun interface while Zag VPN is down.
	private func refreshOtherVPN() {
		guard !isActive else {
			if otherVPN != .none { otherVPN = .none }
			return
		}
		let tunnels = ZagTunnelInterface.current().filter { $0.name.hasPrefix("utun") && !$0.ipv4.hasPrefix("169.254.") }
		let next: OtherVPN
		if tunnels.contains(where: { ZagTunnelInterface.isLocalTunnel(name: $0.name, ipv4: $0.ipv4) }) {
			next = .compatibleTunnel
		} else if !tunnels.isEmpty {
			next = .different
		} else {
			next = .none
		}
		if otherVPN != next { otherVPN = next }
	}

	// MARK: Permission and configuration install

	/// Creates or updates Zag VPN's configuration in iOS. The first time,
	/// iOS asks the user to allow it. Returns whether it is allowed.
	@discardableResult
	func installConfiguration() async -> Bool {
		guard capability == .available, let id = Self.providerID else { return false }
		busy = true
		defer { busy = false; updateStatus() }
		do {
			let selected = try await managerForWriting(id: id)
			try await save(selected, configuration: configuration, id: id)
			manager = selected
			setPermission(.granted)
			lastError = nil
			return true
		} catch {
			handleSaveError(error)
			return false
		}
	}

	private func managerForWriting(id: String) async throws -> NETunnelProviderManager {
		if let manager { return manager }
		let own = try await NETunnelProviderManager.loadAllFromPreferences().filter { Self.matches($0, id: id) }
		return own.first ?? NETunnelProviderManager()
	}

	private func save(_ selected: NETunnelProviderManager, configuration: ZagVPNConfiguration, id: String) async throws {
		let proto = NETunnelProviderProtocol()
		proto.providerBundleIdentifier = id
		proto.serverAddress = "Zag VPN"
		proto.providerConfiguration = configuration.providerConfiguration
		selected.protocolConfiguration = proto
		selected.localizedDescription = "Zag VPN"
		selected.isEnabled = true
		selected.isOnDemandEnabled = false
		try await selected.saveToPreferences()
		try await selected.loadFromPreferences()
	}

	private func handleSaveError(_ error: Error) {
		let nsError = error as NSError
		if nsError.domain == NEVPNErrorDomain, nsError.code == NEVPNError.configurationReadWriteFailed.rawValue
			|| nsError.localizedDescription.localizedCaseInsensitiveContains("permission") {
			setPermission(.denied)
			lastError = "iOS didn't allow Zag VPN. Tap Allow Zag VPN to ask again."
		} else {
			lastError = error.localizedDescription
			record(.failed, error.localizedDescription)
		}
	}

	private func setPermission(_ value: Permission) {
		guard permission != value else { return }
		permission = value
		Self.store(value, Self.permissionKey)
		record(value == .granted ? .permissionGranted : .permissionDenied,
			   value == .granted ? "Configuration allowed" : "Configuration not allowed")
	}

	// MARK: Connect and disconnect

	enum Origin { case user, operation, launch }

	/// Connects Zag VPN. Never replaces a different VPN.
	@discardableResult
	func connect(origin: Origin = .user, anchor requestedAnchor: ZagVPNAnchor = .device) async -> Bool {
		guard !selfUpdateShutdownInProgress else { return false }
		guard capability == .available, let id = Self.providerID else { return false }
		// Another caller is already connecting: an operation waits for that
		// connection instead of failing; a second tap does nothing.
		if busy {
			guard origin == .operation, requestedAnchor == anchor else { return false }
			return await waitForStatus([.connected], timeout: 14)
		}
		refreshOtherVPN()
		guard otherVPN == .none else {
			lastError = "Another VPN is connected. Zag VPN won't replace it. You can continue using a compatible external tunnel."
			return false
		}
		if origin == .user {
			launchUserOverride = true
			ownership.userTookOwnership(); persistOwnership(); cancelRestore()
		}
		if isConnected && requestedAnchor == anchor { return true }
		busy = true
		lastError = nil
		defer { busy = false; updateStatus() }
		do {
			let selected = try await managerForWriting(id: id)
			let stored = (selected.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration
			if !pendingApply, ZagVPNConfiguration(providerConfiguration: stored) == configuration, selected.isEnabled {
				// Already saved as is; no need to write preferences again.
			} else {
				try await save(selected, configuration: configuration, id: id)
			}
			manager = selected
			setPermission(.granted)
			guard !Task.isCancelled else { return false }

			if selected.connection.status != .disconnected && selected.connection.status != .invalid {
				expectingDisconnect = true
				selected.connection.stopVPNTunnel()

				guard await waitForStatus(
					[.disconnected, .invalid], timeout: 6
				) else {
					lastError = "The previous Zag VPN connection hasn't stopped. Try again once it disconnects."
					return false
				}
			}

			guard !Task.isCancelled else { return false }
			// Snapshot before starting: a fast .connecting -> .disconnected
			// notification can arrive between the 150 ms status samples.
			let launchFailureBaseline: UInt64? = origin == .launch ? launchFailureGeneration : nil
			try selected.connection.startVPNTunnel(options: [ZagVPNConfiguration.anchorKey: requestedAnchor.rawValue as NSString])
			anchor = requestedAnchor
			applied = configuration
			ZagVPNAppliedConfiguration.record(configuration)
			pendingApply = false
			let connected = await waitForStatus([.connected], timeout: 12, launchFailureBaseline: launchFailureBaseline)
			if !connected, origin != .launch || lastError == nil { lastError = "Zag VPN didn't connect." }
			updateStatus()
			return connected
		} catch {
			handleSaveError(error)
			return false
		}
	}

	/// Experimental self-replacement escape hatch. Never stop an external
	/// VPN or another operation's connection. A sent request is not proof of
	/// acceptance; the coordinator must retain pending executable verification.
	@discardableResult
	func stopForUnacknowledgedSelfUpdate() -> Bool {
		let core = ZagRPPairingCore.shared
		guard capability == .available, !busy, !selfUpdateShutdownInProgress,
		      ownership.leases.count == 1, ownership.batchHolds == 0,
		      let lease = ownership.leases.first, lease.value == "Zag Store update",
		      core.isGate4Running, core.gate4SelfUpdateCommandSent,
		      !core.gate4UpgradeAcknowledged, core.gate4State == .upgradeSubmitted,
		      let manager, let id = Self.providerID, Self.matches(manager, id: id),
		      manager.connection.status == .connected else { return false }
		selfUpdateShutdownLease = lease.key
		cancelRestore()
		expectingDisconnect = true
		// Keep the lease, but don't restore or reconnect this intentionally stopped tunnel.
		ownership.userTookOwnership()
		persistOwnership()
		core.recordSelfUpdateVPNShutdown()
		record(.operation, "Stopping Zag VPN for Zag Store replacement after Upgrade transmission")
		manager.connection.stopVPNTunnel()
		updateStatus()
		return true
	}

    var shouldDeferSelfUpdateRestart: Bool {
        ownership.purposes == ["Zag Store update"] &&
            (isActive || status == .disconnecting || selfUpdateShutdownInProgress)
    }

    // Query the owned manager directly; a cached status is not sufficient.
    var selfUpdateTunnelIsStopped: Bool {
        guard let manager, let id = Self.providerID, Self.matches(manager, id: id) else { return false }
        return manager.connection.status == .disconnected
    }

    func confirmSelfUpdateTunnelStopped() async -> Bool {
        guard await waitForStatus([.disconnected], timeout: 12) else { return false }
        updateStatus()
        return selfUpdateTunnelIsStopped
    }

	/// Disconnects Zag VPN unless a device operation is using it.
	@discardableResult
	func disconnect() -> Bool {
		guard ownership.userMayDisconnect, let manager else {
			lastError = "Zag VPN is in use by \(ownership.purposes.joined(separator: ", ")). It disconnects when that finishes."
			return false
		}
		launchUserOverride = true
		cancelRestore()
		expectingDisconnect = true
		manager.connection.stopVPNTunnel()
		ownership.disconnected()
		persistOwnership()
		updateStatus()
		return true
	}

	private func waitForStatus(_ targets: Set<NEVPNStatus>, timeout: TimeInterval,
							   launchFailureBaseline: UInt64? = nil) async -> Bool {
		let deadline = Date().addingTimeInterval(timeout)
		var sawProgress = false
		while Date() < deadline {
			guard !Task.isCancelled else { return false }
			guard let current = manager?.connection.status else { return false }
			if targets.contains(current) { return true }
			if let baseline = launchFailureBaseline, current == .disconnected,
			   launchFailureGeneration != baseline {
				// The status observer saw a failed launch attempt; do not wait
				// another 12 seconds for a transition that already happened.
				return false
			}
			if [.connecting, .reasserting].contains(current) { sawProgress = true }
			// Started, then stopped by itself: a failure, not worth waiting out.
			if sawProgress, current == .disconnected, !targets.contains(.disconnected) { return false }
			do {
				try await Task.sleep(nanoseconds: 150_000_000)
			} catch {
				return false
			}
		}

		guard !Task.isCancelled else { return false }
		return manager.map { targets.contains($0.connection.status) } ?? false
	}

	// MARK: Configuration

	/// Validates against this iPhone's transport and current networks.
	func validate(_ candidate: ZagVPNConfiguration) -> ZagVPNConfiguration.Validation {
		candidate.validate(in: .init(legacyTransport: ZagDeviceTransport.current.isLegacy,
									  physicalNetworks: Self.physicalIPv4Networks()))
	}

	enum ApplyResult: Equatable { case saved, applied, deferred, invalid }

	/// Saves a valid configuration. If Zag VPN is connected and idle it
	/// reconnects with it now; during a device operation it waits.
	func apply(_ candidate: ZagVPNConfiguration) async -> ApplyResult {
		guard validate(candidate).isValid else { return .invalid }
		configuration = candidate
		ZagVPNSavedConfiguration.save(candidate)
		record(.configured, candidate.isStandard ? "Standard configuration" : "Custom configuration")
		guard candidate != applied else { pendingApply = false; return .saved }
		pendingApply = true
		guard isActive else { return .saved }
		guard !ownership.isInUse else { return .deferred }
		let ok = await connect(origin: .user)
		return ok ? .applied : .saved
	}

	func resetConfiguration() async -> ApplyResult {
		await apply(.standard)
	}

	private static func physicalIPv4Networks() -> [ZagIPv4CIDR] {
		var result: [ZagIPv4CIDR] = []
		var head: UnsafeMutablePointer<ifaddrs>?
		guard getifaddrs(&head) == 0, let first = head else { return result }
		defer { freeifaddrs(head) }
		var cursor: UnsafeMutablePointer<ifaddrs>? = first
		while let entry = cursor {
			defer { cursor = entry.pointee.ifa_next }
			let name = String(cString: entry.pointee.ifa_name)
			guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") || name.hasPrefix("bridge"),
				  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
				  let mask = entry.pointee.ifa_netmask else { continue }
			let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
			let maskValue = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
			let prefix = maskValue.nonzeroBitCount
			let octets = [24, 16, 8, 0].map { UInt8((ip >> UInt32($0)) & 0xFF) }
			if let cidr = ZagIPv4CIDR(octets: octets, prefix: prefix) { result.append(cidr) }
		}
		return result
	}

	// MARK: Device operation leases

	/// Runs `body` with Zag VPN available for device services. Connects
	/// automatically when needed and allowed; restores the previous state
	/// after the last lease. A batch wraps all its items in one call.
	func withDeviceAccess<T>(_ purpose: String, _ body: () async throws -> T) async throws -> T {
		let (id, _) = try await acquireLease(purpose)
		defer { releaseLease(id) }
		return try await body()
	}

	/// Takes a lease. Throws ZagDeviceOperationError when no tunnel can be
	/// provided. `ownTunnel` is true when Zag VPN carries the traffic.
	func acquireLease(_ purpose: String) async throws -> (UUID, ownTunnel: Bool) {
		guard !selfUpdateShutdownInProgress else { throw ZagDeviceOperationError.vpnDidNotConnect }
		cancelRestore()
		refreshOtherVPN()
		if status == .invalid, capability == .available { await reload() }
		let id = UUID()
		let situation = ZagVPNOwnership.Situation(
			zagVPNAvailable: capability == .available,
			permissionDenied: permission == .denied,
			zagVPNActive: isActive,
			otherVPNActive: otherVPN != .none,
			otherVPNCompatible: otherVPN == .compatibleTunnel)
		let action = ownership.acquire(id, purpose: purpose, situation: situation)
		persistOwnership()
		switch action {
		case .useExisting:
			if status != .connected, !(await waitForStatus([.connected], timeout: 10)) {
				releaseLease(id)
				throw ZagDeviceOperationError.vpnDidNotConnect
			}
			return (id, true)
		case .useOtherVPN:
			return (id, false)
		case .connect:
			record(.automaticConnect, purpose)
			if await connect(origin: .operation) { return (id, true) }
			releaseLease(id)
			throw ZagDeviceOperationError.vpnDidNotConnect
		case .unavailable(let reason):
			releaseLease(id)
			// Without Zag VPN in this build, the operation may still work over
			// a tunnel this check cannot see; let it report its own error.
			if reason == .notInBuild { return (UUID(), false) }
			throw ZagDeviceOperationError.vpnUnavailable(reason)
		}
	}

	/// Runs a batch (Refresh All, Update All) so Zag VPN, once connected
	/// for its first device step, stays connected until the batch ends.
	func withBatch<T>(_ body: () async throws -> T) async rethrows -> T {
		ownership.beginBatch()
		persistOwnership()
		defer {
			let action = ownership.endBatch()
			persistOwnership()
			if case .scheduleRestore(let grace) = action { scheduleRestore(after: grace) }
		}
		return try await body()
	}

	func releaseLease(_ id: UUID) {
		if selfUpdateShutdownLease == id { selfUpdateShutdownLease = nil }
		let action = ownership.release(id)
		persistOwnership()
		if case .scheduleRestore(let grace) = action { scheduleRestore(after: grace) }
	}

	/// Restarts Zag VPN with a different tunnel anchor, keeping its leases
	/// and ownership. Used by the Mobile Data adaptation.
	func setAnchor(_ next: ZagVPNAnchor) async -> Bool {
		guard capability == .available else { return false }
		if next == anchor, isConnected { return true }
		record(.adaptation, next == .loopback ? "Trying the loopback anchor" : "Standard anchor restored")
		return await connect(origin: .operation, anchor: next)
	}

	func recordCellularEvidence(_ evidence: ZagCellularEvidence) {
		cellularEvidence = evidence
		Self.store(evidence, Self.evidenceKey)
	}

	private func scheduleRestore(after grace: TimeInterval) {
		cancelRestore()
		restoreTask = Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: UInt64(grace * 1_000_000_000))
			guard let self, !Task.isCancelled else { return }
			defer { self.restoreTask = nil }
			guard self.ownership.restoreDue() else { return }
			self.persistOwnership()
			if self.isActive, let manager = self.manager {
				self.expectingDisconnect = true
				manager.connection.stopVPNTunnel()
				self.record(.automaticRestore, "Disconnected after device operations")
			}
			if self.pendingApply == false, self.anchor != .device { self.anchor = .device }
		}
	}

	private func cancelRestore() {
		restoreTask?.cancel()
		restoreTask = nil
	}

	private func setAutomationOwnership(_ value: Bool) {
		if !value { ownership.disconnected() }
		persistOwnership()
	}

	private func persistOwnership() {
		UserDefaults.standard.set(ownership.automationOwnsConnection, forKey: Self.automationKey)
		objectWillChange.send()
	}

	/// The user keeps an automatic connection connected.
	func keepConnected() {
		ownership.userTookOwnership()
		persistOwnership()
		cancelRestore()
	}

	// MARK: Statistics

	/// Polls the provider's aggregate counters while a screen shows them.
	func startStatistics() {
		guard capability == .available,
		      statisticsTask == nil else { return }

		statisticsTask = Task { @MainActor [weak self] in
			while !Task.isCancelled {
				await self?.readStatistics()
				try? await Task.sleep(nanoseconds: 1_500_000_000)
			}
		}
	}

	func stopStatistics() {
		statisticsTask?.cancel()
		statisticsTask = nil
	}

	private func readStatistics() async {
		guard isConnected, let session = manager?.connection as? NETunnelProviderSession else {
			if !isActive {
				if statistics != nil { statistics = nil }
				if statisticsUnavailable { statisticsUnavailable = false }
			}
			return
		}

		let observedConnectionDate = connectedDate

		let data: Data? = await withCheckedContinuation { continuation in
			let once = ZagOnceGate()
			do {
				try session.sendProviderMessage(ZagVPNProviderStatistics.request) { response in
					if once.take() { continuation.resume(returning: response) }
				}
			} catch {
				if once.take() { continuation.resume(returning: nil) }
			}
			Task {
				try? await Task.sleep(nanoseconds: 1_200_000_000)
				if once.take() { continuation.resume(returning: nil) }
			}
		}
		// Ignore late replies after the screen has disappeared,
		// the application has backgrounded or the tunnel has restarted.
		guard !Task.isCancelled,
		      isConnected,
		      connectedDate == observedConnectionDate else {
			return
		}

		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .secondsSince1970
		if let data, let value = try? decoder.decode(ZagVPNProviderStatistics.self, from: data) {
			if value != statistics { statistics = value }
			if statisticsUnavailable { statisticsUnavailable = false }
		} else {
			if !statisticsUnavailable { statisticsUnavailable = true }
		}
	}

	// MARK: History

	func record(_ kind: ZagVPNEvent.Kind, _ detail: String) {
		history.insert(ZagVPNEvent(date: Date(), kind: kind, detail: detail), at: 0)
		if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
		Self.store(history, Self.historyKey)
		ZagLogger.shared.info("Zag VPN", "\(kind.rawValue): \(detail)")
	}

	func clearHistory() {
		history = []
		UserDefaults.standard.removeObject(forKey: Self.historyKey)
	}

	/// Plain-text report for support. Aggregate values only.
	func diagnosticReport() -> String {
		var lines = ["Zag VPN diagnostics", "Generated: \(Date().formatted(.iso8601))",
					 "iOS: \(UIDevice.current.systemVersion)",
					 "Capability: \(capability)", "Permission: \(permission.rawValue)",
					 "Status: \(statusTitle)", "Anchor: \(anchor.rawValue)",
					 "Connect on Launch: \(preferences.connectOnLaunch)", "Launch evaluated: \(launchEvaluated)",
					 "Saved configuration: \(configuration.providerConfiguration.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))",
					 "Applied configuration: \(applied.providerConfiguration.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))",
					 "Other VPN: \(otherVPN)", "Leases: \(ownership.purposes.joined(separator: ", "))",
					 "Automation owns connection: \(ownership.automationOwnsConnection)",
					 "Networks: \(ZagLocalVPNMonitor.shared.physicalNetworks.joined(separator: ", "))"]
		if let evidence = cellularEvidence {
			lines.append("Mobile Data adaptation: \(evidence.outcome.rawValue) on iOS \(evidence.systemVersion), \(evidence.measuredAt.formatted(.iso8601))")
		}
		if let stats = statistics {
			lines.append("Packets in/reflected/dropped: \(stats.packetsIn)/\(stats.packetsReflected)/\(stats.packetsDropped); bytes \(stats.bytesIn)/\(stats.bytesReflected); rejected writes \(stats.rejectedWrites)")
		} else {
			lines.append("Provider statistics: \(statisticsUnavailable ? "no answer" : "not read")")
		}
		lines.append("")
		lines.append("History:")
		lines += history.prefix(60).map { "\($0.date.formatted(.iso8601)) \($0.kind.rawValue): \($0.detail)" }
		return lines.joined(separator: "\n")
	}

	// MARK: Storage

	private static func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
		UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
	}

	private static func store<T: Encodable>(_ value: T, _ key: String) {
		if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
	}
}

/// Resumes a continuation at most once across racing callbacks.
final class ZagOnceGate: @unchecked Sendable {
	private let lock = NSLock()
	private var taken = false
	func take() -> Bool {
		lock.lock(); defer { lock.unlock() }
		if taken { return false }
		taken = true
		return true
	}
}
