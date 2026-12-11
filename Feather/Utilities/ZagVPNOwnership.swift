import Foundation

// Who owns Zag VPN's connection, and what to do when device operations
// start and finish. Foundation only, every decision tested on the host.
//
// Rules:
// - A device operation holds a lease for as long as it talks to the device.
//   A batch places a hold for its whole run: Zag VPN still connects only when
//   the first item reaches the device (not while downloading or signing),
//   and is never stopped between items.
// - If Zag VPN is not connected when the first lease is taken, automation
//   connects it and owns that connection. A connection the user made, or one
//   that was already up, is never owned by automation and never disconnected
//   by it.
// - When the last lease is released, an automation-owned connection is
//   restored to disconnected after a short grace period (a new lease in that
//   time cancels it), if the restore policy allows.
// - Nobody disconnects while a lease is held: the Disconnect control is
//   refused, and an unexpected drop is reconnected once per lease.
// - Another VPN (not Zag VPN) is never started, stopped or replaced.

struct ZagVPNOwnership: Equatable {
	struct Policy: Equatable {
		/// Connect Zag VPN automatically for device operations.
		var connectForOperations = true
		/// Disconnect again afterwards if automation connected it.
		var restoreAfterOperations = true
		/// Seconds between the last lease ending and the restore.
		var restoreGrace: TimeInterval = 20
	}

	/// What the controller found when a lease was requested.
	struct Situation: Equatable {
		/// Zag VPN's own extension is in this build and usable.
		var zagVPNAvailable: Bool
		/// iOS has refused, or the user denied, Zag VPN's configuration.
		var permissionDenied = false
		/// Zag VPN is connected or connecting.
		var zagVPNActive: Bool
		/// Another VPN is connected (a compatible tunnel or something else).
		var otherVPNActive: Bool
		/// That other VPN is a compatible local device tunnel. A different
		/// VPN is never replaced: starting Zag VPN would disconnect it.
		var otherVPNCompatible = false
	}

	enum AcquireAction: Equatable {
		/// The tunnel is already there; just use it.
		case useExisting
		/// Connect Zag VPN; automation owns the connection.
		case connect
		/// Another VPN is active; use it as it is.
		case useOtherVPN
		/// Cannot provide a tunnel; the reason is for the user.
		case unavailable(Reason)
	}

	enum Reason: Equatable {
		case notInBuild
		case permissionDenied
		case automaticConnectionOff
		case otherVPNActive
	}

	enum ReleaseAction: Equatable {
		case none
		/// Disconnect after `restoreGrace` unless a lease is taken first.
		case scheduleRestore(TimeInterval)
	}

	private(set) var leases: [UUID: String] = [:]
	/// Running batches. While held, the last lease ending restores nothing.
	private(set) var batchHolds = 0
	/// Automation started the current connection and may end it.
	private(set) var automationOwnsConnection = false
	/// Leases that already reconnected after an unexpected drop.
	private(set) var reconnectedLeases: Set<UUID> = []
	var policy = Policy()

	var isInUse: Bool { !leases.isEmpty }
	private var idle: Bool { leases.isEmpty && batchHolds == 0 }
	var purposes: [String] { Array(leases.values).sorted() }

	init(policy: Policy = Policy(), automationOwnsConnection: Bool = false) {
		self.policy = policy
		self.automationOwnsConnection = automationOwnsConnection
	}

	mutating func acquire(_ id: UUID, purpose: String, situation: Situation) -> AcquireAction {
		leases[id] = purpose
		if situation.zagVPNActive { return .useExisting }
		if situation.otherVPNActive {
			// Without Zag VPN (free Apple ID builds) an external tunnel is the
			// only route to the device, so it is tried rather than refused.
			return situation.otherVPNCompatible || !situation.zagVPNAvailable ? .useOtherVPN : .unavailable(.otherVPNActive)
		}
		guard situation.zagVPNAvailable else { return .unavailable(.notInBuild) }
		guard !situation.permissionDenied else { return .unavailable(.permissionDenied) }
		guard policy.connectForOperations else { return .unavailable(.automaticConnectionOff) }
		automationOwnsConnection = true
		return .connect
	}

	mutating func release(_ id: UUID) -> ReleaseAction {
		leases.removeValue(forKey: id)
		reconnectedLeases.remove(id)
		guard idle, automationOwnsConnection, policy.restoreAfterOperations else { return .none }
		return .scheduleRestore(policy.restoreGrace)
	}

	mutating func beginBatch() { batchHolds += 1 }

	/// The batch finished; restores like the release of a last lease.
	mutating func endBatch() -> ReleaseAction {
		batchHolds = max(0, batchHolds - 1)
		guard idle, automationOwnsConnection, policy.restoreAfterOperations else { return .none }
		return .scheduleRestore(policy.restoreGrace)
	}

	/// The grace period ended. True when the controller should disconnect.
	mutating func restoreDue() -> Bool {
		guard idle, automationOwnsConnection, policy.restoreAfterOperations else { return false }
		automationOwnsConnection = false
		return true
	}

	/// The user connected, or chose to keep the connection: never undone by
	/// automation.
	mutating func userTookOwnership() {
		automationOwnsConnection = false
	}

	/// The user may disconnect only when no operation needs the tunnel.
	var userMayDisconnect: Bool { leases.isEmpty }

	/// Zag VPN dropped. Returns true when it should be reconnected: an
	/// operation still needs it and has not already reconnected once.
	mutating func unexpectedDisconnect() -> Bool {
		guard !leases.isEmpty else {
			automationOwnsConnection = false
			return false
		}
		guard leases.keys.contains(where: { !reconnectedLeases.contains($0) }) else { return false }
		reconnectedLeases.formUnion(leases.keys)
		return true
	}

	/// The user disconnected (or the system did) with no lease held.
	mutating func disconnected() {
		if leases.isEmpty { automationOwnsConnection = false }
	}
}

/// What the Zag VPN page shows, from measured state only. Three visual
/// states: connected (tunnel up and device services answered), limited
/// (tunnel up or starting, device services not confirmed) and disconnected.
/// A connected tunnel alone is never shown as fully connected.
struct ZagVPNPresentation: Equatable, Sendable {
	enum Visual: Equatable, Sendable { case connected, limited, disconnected }

	enum Tunnel: Equatable, Sendable { case off, connecting, on, disconnecting }
	enum Services: Equatable, Sendable { case unknown, checking, reachable, refused, unreachable }

	struct Input: Equatable, Sendable {
		var available = true
		var permissionDenied = false
		var tunnel: Tunnel = .off
		var services: Services = .unknown
		var cellular = false
		/// A compatible local tunnel from another app is active.
		var otherTunnel = false
		/// A different (non-local) VPN is active.
		var otherVPN = false
		var connectsAutomatically = true
	}

	let visual: Visual
	let title: String
	let detail: String

	static func make(_ i: Input) -> ZagVPNPresentation {
		guard i.available else { return external(i) }
		switch i.tunnel {
		case .on:
			switch i.services {
			case .reachable:
				return .init(visual: .connected, title: "Connected", detail: "Device services answered through Zag VPN.")
			case .refused where i.cellular:
				return .init(visual: .limited, title: "Limited",
							 detail: "iOS refuses device services through the tunnel while Mobile Data is the active connection. Connect to Wi-Fi to install.")
			case .refused:
				return .init(visual: .limited, title: "Limited", detail: "The tunnel is up, but this device refused the device-service connection.")
			case .unreachable:
				return .init(visual: .limited, title: "Limited", detail: "The tunnel is up, but device services didn't answer.")
			case .checking, .unknown:
				return .init(visual: .limited, title: "Checking", detail: "The tunnel is up. Checking device services…")
			}
		case .connecting:
			return .init(visual: .limited, title: "Connecting", detail: "Starting the local tunnel…")
		case .disconnecting:
			return .init(visual: .limited, title: "Disconnecting", detail: "Stopping the local tunnel…")
		case .off:
			if i.otherTunnel {
				return .init(visual: .limited, title: "Compatible Tunnel",
							 detail: "Another app's local tunnel is connected. Zag Store uses it as it is.")
			}
			if i.otherVPN {
				return .init(visual: .disconnected, title: "Another VPN Is On",
							 detail: "Zag VPN won't replace another VPN. Disconnect it to use Zag VPN.")
			}
			if i.permissionDenied {
				return .init(visual: .disconnected, title: "Not Allowed",
							 detail: "Allow the VPN configuration when iOS asks, to let Zag VPN reach this device.")
			}
			return .init(visual: .disconnected, title: "Disconnected",
						 detail: i.connectsAutomatically
							? "Connects by itself when Zag Store installs, updates or removes apps."
							: "Connect to install, update or remove apps.")
		}
	}

	/// External tunnel mode: this copy of Zag Store can't run Zag VPN, so a
	/// tunnel from another app carries device services. Its interface says
	/// it is up; only a device-service answer makes it "Connected".
	private static func external(_ i: Input) -> ZagVPNPresentation {
		let up = i.otherTunnel || i.otherVPN
		guard up else {
			return .init(visual: .disconnected, title: "External Tunnel Off",
						 detail: "Turn on your local tunnel app to install, update or remove apps.")
		}
		switch i.services {
		case .reachable:
			return .init(visual: .connected, title: "External Tunnel",
						 detail: "Device services answered through your external tunnel.")
		case .refused where i.cellular:
			return .init(visual: .limited, title: "Limited",
						 detail: "iOS refuses device services through the tunnel while Mobile Data is the active connection. Connect to Wi-Fi to install.")
		case .refused, .unreachable:
			return .init(visual: .limited, title: "Limited",
						 detail: i.otherTunnel
							? "Your external tunnel is on, but device services didn't answer."
							: "A VPN is on, but device services didn't answer through it. Use a local device tunnel.")
		case .checking, .unknown:
			return .init(visual: .limited, title: "Checking", detail: "Your external tunnel is on. Checking device services…")
		}
	}
}
