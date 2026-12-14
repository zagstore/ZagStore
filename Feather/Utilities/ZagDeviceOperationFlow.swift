import Foundation

// One device operation (install, update, refresh, removal, profile change)
// around the existing RPPairing call. Foundation only, every dependency
// injected, every path tested on the host. ZagDeviceOperationCoordinator
// supplies the real dependencies.
//
// Sequence:
// 1. Take a Zag VPN lease. Zag VPN connects automatically if needed and
//    allowed; a manual or compatible connection is used as it is.
// 2. Wait until the device service endpoint answers through the tunnel.
// 3. Run the operation. Cellular data stays on throughout; Zag Store never
//    switches Mobile Data, runs a Shortcut or leaves the app.
// 4. Release the lease; Zag VPN returns to its previous state afterwards.
//
// Mobile Data: on iOS 27.2–27.3 the device service endpoint refuses
// connections arriving through a local tunnel while Mobile Data is the
// active network (os error 61), and accepts them on Wi-Fi or with no network
// at all (docs/research/native-device-transport/EVIDENCE.md §7a). A refusal
// is a TCP reset from the iPhone itself, so the tunnel works; iOS's policy
// denies the connection. The tunnel interface inherits the cellular
// classification of the network it is delegated to.
//
// When that refusal is seen and Zag VPN owns the tunnel, the flow restarts
// Zag VPN once with its tunnel anchored on the loopback address rather than
// on the device address, and measures again. That is a public
// NEPacketTunnelNetworkSettings parameter. If the endpoint still refuses,
// the operation stops with the exact reason; nothing is installed and
// Mobile Data is never touched. The outcome is recorded per iOS version.

enum ZagNetworkKind: Equatable, Sendable {
	case wifi
	/// Mobile Data is listed and Wi-Fi is not.
	case cellular
	case none
	case other

	/// Any Wi-Fi wins; any number of cellular interfaces counts as cellular.
	static func classify(_ interfaces: [String]) -> ZagNetworkKind {
		if interfaces.contains("Wi-Fi") { return .wifi }
		if interfaces.contains("Cellular") { return .cellular }
		return interfaces.isEmpty ? .none : .other
	}
}

enum ZagDeviceEndpoint: Equatable, Sendable {
	case reachable
	/// The iPhone answered with a reset: reached, but denied.
	case refused
	/// Nothing answered.
	case unreachable
}

enum ZagDeviceOperationStage: Equatable, Sendable {
	case idle
	case connecting
	case checkingDevice
	case adaptingConnection
	case running
}

/// Why a device operation did not start. Every message says what happened
/// and what to do; none suggests a Shortcut.
enum ZagDeviceOperationError: LocalizedError, Equatable {
	case alreadyRunning
	case cancelled
	case vpnUnavailable(ZagVPNOwnership.Reason)
	case vpnDidNotConnect
	/// iOS refuses device services through the tunnel while Mobile Data is
	/// the active network.
	case cellularBlocked
	case deviceUnreachable

	var errorDescription: String? {
		switch self {
		case .alreadyRunning:
			return ZagAppLanguage.localized("Another installation or removal is in progress. Try again when it finishes.")
		case .cancelled:
			return ZagAppLanguage.localized("Cancelled. Nothing was installed or removed.")
		case .vpnUnavailable(.notInBuild):
			return ZagAppLanguage.localized("This copy of Zag Store can't use Zag VPN. Connect a compatible local tunnel, then try again.")
		case .vpnUnavailable(.permissionDenied):
			return ZagAppLanguage.localized("Zag VPN isn't allowed on this iPhone. Open Zag VPN in Settings and tap Allow, then try again.")
		case .vpnUnavailable(.automaticConnectionOff):
			return ZagAppLanguage.localized("Zag VPN isn't connected, and automatic connection is off. Connect Zag VPN, then try again.")
		case .vpnUnavailable(.otherVPNActive):
			return ZagAppLanguage.localized("Another VPN is connected. Zag Store won't replace it. Disconnect it, then try again.")
		case .vpnDidNotConnect:
			return ZagAppLanguage.localized("Zag VPN didn't connect. Nothing was installed or removed. Try again, or open Zag VPN for details.")
		case .cellularBlocked:
			return "iOS refuses device services through Zag VPN while Mobile Data is the active connection. Connect to Wi-Fi, or switch Mobile Data off in Control Center (Wi-Fi can stay off), then try again. Nothing was installed or removed."
		case .deviceUnreachable:
			return ZagAppLanguage.localized("Zag Store couldn't reach this iPhone's device services through Zag VPN. Nothing was installed or removed.")
		}
	}
}

/// The last measured outcome of the Mobile Data adaptation, per iOS version.
struct ZagCellularEvidence: Codable, Equatable, Sendable {
	enum Outcome: String, Codable, Sendable { case accepted, refused }
	var systemVersion: String
	var outcome: Outcome
	var measuredAt: Date
}

struct ZagDeviceOperationOutcome {
	var notAttempted: ZagDeviceOperationError?
	var operationError: Error?
	/// The operation ran through the loopback-anchored adaptation.
	var adapted = false
	var succeeded: Bool { notAttempted == nil && operationError == nil }
}

@MainActor
final class ZagDeviceOperationFlow {
	struct Lease {
		/// Zag Store's own tunnel carries this operation, so it may be adapted.
		var ownTunnel: Bool
	}

	struct Environment {
		var network: () -> ZagNetworkKind
		var endpoint: () async -> ZagDeviceEndpoint
		/// Takes a Zag VPN lease, connecting if needed. Throws
		/// ZagDeviceOperationError for a tunnel that can't be provided.
		var acquire: (String) async throws -> (UUID, Lease)
		var release: (UUID) -> Void
		/// Restarts Zag VPN with the anchor; true once it is connected again.
		var setAnchor: (ZagVPNAnchor) async -> Bool
		var systemVersion: () -> String
		var loadEvidence: () -> ZagCellularEvidence?
		var saveEvidence: (ZagCellularEvidence) -> Void
		var sleep: (TimeInterval) async -> Void
		var now: () -> Date
		var stage: (ZagDeviceOperationStage) -> Void
		var log: (String) -> Void
	}

	/// Waits between endpoint checks once the tunnel is up (about 7 s).
	static let endpointDelays: [TimeInterval] = [0, 0.4, 0.8, 1.5, 2, 2.5]
	/// A refusal on this iOS version within this period skips the adaptation.
	static let evidenceLifetime: TimeInterval = 7 * 24 * 3600

	private let env: Environment
	private(set) var isBusy = false
	private var cancelRequested: () -> Bool = { false }
	private var isCancelled: Bool { Task.isCancelled || cancelRequested() }

	init(environment: Environment) { env = environment }

	func run(purpose: String, cancelRequested: @escaping () -> Bool = { false },
			 operation: () async throws -> Void) async -> ZagDeviceOperationOutcome {
		guard !isBusy else {
			env.log("Rejected: another device operation is running")
			return .init(notAttempted: .alreadyRunning)
		}
		isBusy = true
		self.cancelRequested = cancelRequested
		defer {
			isBusy = false
			self.cancelRequested = { false }
			env.stage(.idle)
		}

		env.stage(.connecting)
		let leaseID: UUID, lease: Lease
		do {
			(leaseID, lease) = try await env.acquire(purpose)
		} catch let error as ZagDeviceOperationError {
			env.log("\(purpose): no tunnel (\(error))")
			return .init(notAttempted: error)
		} catch {
			env.log("\(purpose): no tunnel (\(error.localizedDescription))")
			return .init(notAttempted: .vpnDidNotConnect)
		}
		defer { env.release(leaseID) }
		if isCancelled { return .init(notAttempted: .cancelled) }

		env.stage(.checkingDevice)
		let network = env.network()
		var endpoint = await waitForEndpoint()
		env.log("\(purpose): network \(network), device services \(endpoint)")
		if isCancelled { return .init(notAttempted: .cancelled) }

		var adapted = false
		if endpoint == .refused, network == .cellular {
			guard lease.ownTunnel, adaptationAllowed() else {
				env.log("Mobile Data blocks device services; adaptation \(lease.ownTunnel ? "skipped (refused before on this iOS version)" : "unavailable (not Zag VPN)")")
				return .init(notAttempted: .cellularBlocked)
			}
			env.stage(.adaptingConnection)
			env.log("Mobile Data blocks device services; trying the loopback-anchored tunnel")
			if await env.setAnchor(.loopback) {
				endpoint = await waitForEndpoint()
			}
			let outcome: ZagCellularEvidence.Outcome = endpoint == .reachable ? .accepted : .refused
			env.saveEvidence(.init(systemVersion: env.systemVersion(), outcome: outcome, measuredAt: env.now()))
			env.log("Loopback anchor over Mobile Data: \(outcome)")
			guard endpoint == .reachable else {
				_ = await env.setAnchor(.device)
				return .init(notAttempted: .cellularBlocked)
			}
			adapted = true
		}
		if isCancelled {
			if adapted { _ = await env.setAnchor(.device) }
			return .init(notAttempted: .cancelled)
		}

		// Anything other than a confirmed Mobile Data refusal goes to the
		// operation, whose own RPPairing error is more precise than a probe.
		env.stage(.running)
		var operationError: Error?
		do {
			try await operation()
			env.log("\(purpose): succeeded")
		} catch {
			operationError = error
			env.log("\(purpose): failed (\(error.localizedDescription))")
		}
		if adapted { _ = await env.setAnchor(.device) }
		return .init(operationError: operationError, adapted: adapted)
	}

	private func adaptationAllowed() -> Bool {
		guard let evidence = env.loadEvidence(), evidence.systemVersion == env.systemVersion(),
			  evidence.outcome == .refused else { return true }
		return env.now().timeIntervalSince(evidence.measuredAt) > Self.evidenceLifetime
	}

	/// Waits for an answer. A refusal is an answer, but on a tunnel that has
	/// only just connected it may be transient, so it is confirmed twice.
	private func waitForEndpoint() async -> ZagDeviceEndpoint {
		var last = ZagDeviceEndpoint.unreachable
		var refusals = 0
		for delay in Self.endpointDelays {
			if delay > 0 { await env.sleep(delay) }
			if isCancelled { return last }
			last = await env.endpoint()
			switch last {
			case .reachable: return .reachable
			case .refused:
				refusals += 1
				if refusals >= 2 { return .refused }
			case .unreachable: break
			}
		}
		return last
	}
}
