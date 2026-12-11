import Foundation
import UIKit

/// Every device operation (installation, update, refresh, removal) runs
/// through here: one at a time, with a Zag VPN lease, a device-service
/// check and, over Mobile Data, the measured adaptation described in
/// ZagDeviceOperationFlow. Supplies the real dependencies and publishes the
/// stage and decision log for the UI and diagnostics.
///
/// Mobile Data is never switched, no Shortcut is
/// run and Zag Store never leaves the foreground.
@MainActor
final class ZagDeviceOperationCoordinator: ObservableObject {
	static let shared = ZagDeviceOperationCoordinator()

	enum Operation: String {
		case install, uninstall, refresh, profiles, inventory
	}

	@Published private(set) var stage: ZagDeviceOperationStage = .idle
	/// The latest operation's decisions, for RPPairing Diagnostics.
	@Published private(set) var decisionLog: [String] = []
	@Published private(set) var lastAdapted = false

	private lazy var flow = ZagDeviceOperationFlow(environment: makeEnvironment())

	private init() {}

	var isBusy: Bool { flow.isBusy }

	/// Runs an installation. Throws the installer's error, or why it was not
	/// started (ZagDeviceOperationError).
	func install(jobID: String, bundleID: String? = nil, cancelRequested: @escaping () -> Bool = { false },
				 _ install: () async throws -> Void) async throws {
		try await perform(.install, jobID: jobID, cancelRequested: cancelRequested, install)
	}

	func perform(_ operation: Operation, jobID: String, cancelRequested: @escaping () -> Bool = { false },
				 _ body: () async throws -> Void) async throws {
		decisionLog = []
		record("\(operation.rawValue) \(jobID.prefix(8)) started")
		let outcome = await flow.run(purpose: Self.purpose(operation), cancelRequested: cancelRequested, operation: body)
		lastAdapted = outcome.adapted
		record("Result: \(outcome.succeeded ? "succeeded" : "failed")"
			+ (outcome.notAttempted.map { " (not attempted: \($0))" } ?? "")
			+ (outcome.adapted ? " via loopback anchor" : ""))
		ZagLocalVPNMonitor.shared.logBadgeState(after: "\(operation.rawValue) finished", force: true)
		ZagVPNController.shared.record(.operation, "\(Self.purpose(operation)): \(outcome.succeeded ? "completed" : "failed")")
		if let reason = outcome.notAttempted { throw reason }
		if let error = outcome.operationError { throw error }
	}

	private static func purpose(_ operation: Operation) -> String {
		switch operation {
		case .install: return "Installation"
		case .uninstall: return "Removal"
		case .refresh: return "Refresh"
		case .profiles: return "Profile installation"
		case .inventory: return "App inventory"
		}
	}

	/// Adds an operation step to the decision log and the app log.
	func note(_ line: String) { record(line) }

	private func record(_ line: String) {
		ZagLogger.shared.info("DeviceOperation", line)
		decisionLog.append(line)
		if decisionLog.count > 40 { decisionLog.removeFirst(decisionLog.count - 40) }
	}

	private func makeEnvironment() -> ZagDeviceOperationFlow.Environment {
		let vpn = ZagVPNController.shared
		return ZagDeviceOperationFlow.Environment(
			network: {
				ZagLocalVPNMonitor.shared.startIfNeeded()
				return ZagNetworkKind.classify(ZagLocalVPNMonitor.shared.physicalNetworks)
			},
			endpoint: {
				let transport = ZagDeviceTransport.current
				let port = transport.isLegacy ? transport.servicePort : ZagDeviceLink.rsdPort
				switch await ZagEndpointProbe.connect(port: port, timeout: 2) {
				case .accepted: return .reachable
				case .failed(.refused): return .refused
				case .failed: return .unreachable
				}
			},
			acquire: { purpose in
				let (id, own) = try await vpn.acquireLease(purpose)
				return (id, .init(ownTunnel: own))
			},
			release: { vpn.releaseLease($0) },
			setAnchor: { await vpn.setAnchor($0) },
			systemVersion: { UIDevice.current.systemVersion },
			loadEvidence: { vpn.cellularEvidence },
			saveEvidence: { vpn.recordCellularEvidence($0) },
			sleep: { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) },
			now: { Date() },
			stage: { [unowned self] in self.stage = $0 },
			log: { [unowned self] in self.record($0) }
		)
	}
}

/// Mobile Data Fix (removed) turned Mobile Data off through a Shortcut and
/// saved a recovery record first. A record left by an older build means
/// Mobile Data may still be off. Zag Store can't switch it on, so it says so
/// once, resolves the record by itself when Mobile Data is seen again, and
/// otherwise lets the user confirm. The record is never silently dropped.
@MainActor
final class ZagLegacyMobileDataRecovery: ObservableObject {
	static let shared = ZagLegacyMobileDataRecovery()

	static let recoveryKey = "ZagStore.mobileDataFix.recovery.v1"
	/// Settings of the retired feature, removed once nothing is pending.
	static let retiredKeys = ["ZagStore.mobileDataFix.automatic.v1", "ZagStore.mobileDataToggle.record.v1"]

	@Published private(set) var pending: Bool

	private init() {
		pending = UserDefaults.standard.object(forKey: Self.recoveryKey) != nil
		if !pending { Self.removeRetiredSettings() }
	}

	/// Called when the app becomes active and when networks change.
	func refresh(networks: [String]) {
		guard pending, networks.contains("Cellular") else { return }
		ZagLogger.shared.info("DeviceOperation", "Mobile Data is listed again; earlier recovery record resolved")
		resolve()
	}

	/// The user confirms Mobile Data is on.
	func resolve() {
		UserDefaults.standard.removeObject(forKey: Self.recoveryKey)
		Self.removeRetiredSettings()
		pending = false
	}

	private static func removeRetiredSettings() {
		for key in retiredKeys { UserDefaults.standard.removeObject(forKey: key) }
	}
}

extension ZagRPPairingCore {
	/// A health check the user asked for: Zag VPN connects for it, and
	/// returns to its previous state afterwards. If Zag VPN can't connect,
	/// the check still runs and reports the real failure.
	func startHealthCheckThroughZagVPN() {
		Task { @MainActor in
			let vpn = ZagVPNController.shared
			guard let (lease, _) = try? await vpn.acquireLease("Health check") else {
				startGate2Probe()
				return
			}
			defer { vpn.releaseLease(lease) }
			startGate2Probe()
			// Wait for the check to finish (it reports through gate2State).
			for _ in 0..<240 where isGate2Running || gate2State == .starting {
				try? await Task.sleep(nanoseconds: 250_000_000)
			}
		}
	}
}
