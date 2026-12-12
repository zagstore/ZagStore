import Foundation
import Network
import UIKit
import IDeviceSwift

/// Drives the Zag VPN toolbar indicator from three independent layers:
/// - tunnel: whether the iPhone answers through the Zag VPN tunnel;
/// - device service: a connect-only check of the RemotePairing endpoint
///   (10.7.0.1:49152), the first connection every RPPairing session makes;
/// - RPPairing: timestamped results of real sessions (health checks and
///   installations), published by ZagRPPairingCore.
///
/// Nothing depends on Wi-Fi. Probes never overlap, a network change during a
/// probe is never lost, stale results are discarded, and no pairing
/// handshake is ever run just to update the toolbar.
@MainActor
final class ZagLocalVPNMonitor: ObservableObject {
	static let shared = ZagLocalVPNMonitor()

	@Published private(set) var model = ZagDeviceLinkModel()
	@Published private(set) var lastSuccess: Date?
	@Published private(set) var physicalNetworks: [String] = []

	private var scheduler = ZagDeviceProbeScheduler()
	private var probeTask: Task<Void, Never>?
	private var tickTask: Task<Void, Never>?
	private var debounceTask: Task<Void, Never>?
	private var observers: [NSObjectProtocol] = []
	private let pathMonitor = NWPathMonitor()
	private let pathQueue = DispatchQueue(label: "zag.localvpn.path")
	private var lastPortDiscovery = Date.distantPast
	private var started = false
	private var active = true

	private init() {}

	func startIfNeeded() {
		guard !started else { return }
		started = true
		active = UIApplication.shared.applicationState == .active

		observers.append(NotificationCenter.default.addObserver(
			forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
		) { [weak self] _ in
			Task { @MainActor [weak self] in
				self?.active = true
				self?.refresh()
			}
		})
		observers.append(NotificationCenter.default.addObserver(
			forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
		) { [weak self] _ in
			Task { @MainActor [weak self] in self?.suspend() }
		})
		observers.append(NotificationCenter.default.addObserver(
			forName: .zagDeviceLinkRecheckRequested, object: nil, queue: .main
		) { [weak self] _ in
			Task { @MainActor [weak self] in self?.refresh() }
		})
		observers.append(NotificationCenter.default.addObserver(
			forName: .zagRPPairingReadinessDidChange, object: nil, queue: .main
		) { [weak self] note in
			guard let readiness = note.object as? ZagRPPairingReadiness else { return }
			Task { @MainActor [weak self] in
				guard let self else { return }
				var next = self.model
				next.pairingEvent(readiness)
				self.apply(next)
				if case .verified(let date) = readiness,
				   self.lastSuccess != date {
					self.lastSuccess = date
				}
				self.scheduleTick()
			}
		})

		// Wi-Fi and cellular changes, and the VPN connecting or disconnecting,
		// arrive as path updates. Bursts are coalesced into one check.
		pathMonitor.pathUpdateHandler = { [weak self] path in
			let networks = Self.physicalNetworks(in: path)
			Task { @MainActor [weak self] in self?.pathChanged(networks) }
		}
		pathMonitor.start(queue: pathQueue)
		if active { refresh() }
	}

	/// Checks now, or right after the probe that is already running.
	func refresh() {
		guard active else { return }
		debounceTask?.cancel()
		tickTask?.cancel()
		// While a real RPPairing session runs, it is the evidence; a second
		// connection would only compete with it.
		if ZagRPPairingCore.shared.isRunning || ZagRPPairingCore.shared.isTransportBusy {
			scheduleTick()
			return
		}
		// A device operation checks the device services itself, possibly
		// while restarting Zag VPN; a badge probe now would only add a
		// connection. The badge is logged again when it finishes.
		if ZagDeviceOperationCoordinator.shared.isBusy {
			scheduleTick()
			return
		}
		guard let generation = scheduler.request() else { return }
		startProbe(generation)
	}

	/// Discard readiness from the old control endpoint and cancel its probe.
	func controlPortChanged(refreshImmediately: Bool = true) {
		debounceTask?.cancel()
		tickTask?.cancel()
		probeTask?.cancel()
		probeTask = nil
		scheduler.cancel()
		lastSuccess = nil
		var next = ZagDeviceLinkModel()
		next.networkChanged(to: physicalNetworks.first)
		apply(next)
		if refreshImmediately { refresh() } else { scheduleTick() }
	}

	func requestPortDiscovery() {
		lastPortDiscovery = .distantPast
		startIfNeeded()
		refresh()
	}

	/// A redacted report for physical-device testing. Runs one endpoint check
	/// and one legacy lockdown check, unless a real session is active.
	func makeReport(steps: [ZagDiagnosticStep], sessionFailure: String?, endpoint: ZagRPPairingEndpoint = .zagVPN, controlPort: UInt16 = ZagDeviceTransport.current.isLegacy ? ZagDeviceTransport.lockdownPort : ZagDeviceLink.rsdPort) async -> String {
		var endpointProbe: ZagEndpointProbeResult?
		var legacy: ZagDeviceProbeResult?
		var routeComparison = ""
		if !ZagRPPairingCore.shared.isRunning && !ZagRPPairingCore.shared.isTransportBusy {
			endpointProbe = await ZagEndpointProbe.connect(host: endpoint.address, port: controlPort)
			legacy = await ZagLockdownProbe.query()

            if ZagDeviceTransport.current.isLegacy {
                let unbound = await Task.detached(priority: .utility) {
                    HeartbeatManager.shared.checkSocketConnection(
                        timeoutInSeconds: 3,
                        bindLegacyTunnel: false
                    )
                }.value

                routeComparison = "\nLegacy interface-bound endpoint: "
                    + (endpointProbe.map { ZagDiagnosticReport.describe($0) }
                       ?? "Not checked")
                    + "\nLegacy default-route endpoint: "
                    + (unbound.isConnected ? "Connected" : (unbound.error ?? "No response"))
                    + "\nQueryType above uses the default route."
            }
		}
		return ZagDiagnosticReport.make(.init(
			generatedAt: Date(),
			iOSVersion: UIDevice.current.systemVersion,
			deviceModel: UIDevice.current.model,
			physicalNetworks: physicalNetworks,
			tunnelInterfaces: Self.tunnelInterfaceNames(),
			model: model,
			endpointProbe: endpointProbe,
			legacyLockdownProbe: legacy,
			steps: steps,
			sessionFailure: sessionFailure,
			endpoint: endpoint,
			controlPort: controlPort
		)) + routeComparison
	}

	private func pathChanged(_ networks: [String]) {
		if physicalNetworks != networks {
			physicalNetworks = networks
		}
		ZagLegacyMobileDataRecovery.shared.refresh(networks: networks)
		var next = model
		next.networkChanged(to: networks.first)
		apply(next)
		guard active else { return }
		debounceTask?.cancel()
		debounceTask = Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: 300_000_000)
			guard !Task.isCancelled else { return }
			self?.refresh()
		}
	}

	private func suspend() {
		active = false
		debounceTask?.cancel()
		tickTask?.cancel()
		probeTask?.cancel()
		probeTask = nil
		scheduler.cancel()
		var next = model
		next.probeAbandoned()
		apply(next)
	}

	private func startProbe(_ generation: Int) {
		let interfacePresent = !Self.tunnelInterfaceNames().isEmpty
		var next = model
		next.probeStarted()
		apply(next)
		let startedAt = Date()
		probeTask = Task { @MainActor [weak self] in
			guard let self else { return }
			let originalPort = ZagDeviceLink.rsdPort
			// iOS 16 has no RemotePairing endpoint; lockdown is its service port.
			let transport = ZagDeviceTransport.current
			let result = await ZagEndpointProbe.connect(port: transport.isLegacy ? transport.servicePort : originalPort)
			guard !Task.isCancelled, self.scheduler.running == generation else { return }
			if !transport.isLegacy, case .failed = result, interfacePresent, ZagDeviceLink.automaticControlPort,
			   ZagRPPairingCore.shared.hasSavedPairing,
			   !ZagRPPairingCore.shared.isRunning, !ZagRPPairingCore.shared.isTransportBusy,
			   !ZagDeviceOperationCoordinator.shared.isBusy,
			   Date().timeIntervalSince(self.lastPortDiscovery) >= 30 {
				self.lastPortDiscovery = Date()
				let candidate = await ZagLocalRemotePairingDiscovery().discover()
				guard !Task.isCancelled, self.scheduler.running == generation else { return }
				if let candidate, candidate != originalPort, ZagDeviceLink.automaticControlPort,
				   ZagDeviceLink.rsdPort == originalPort,
				   !ZagRPPairingCore.shared.isTransportBusy,
				   !ZagRPPairingCore.shared.isRunning,
				   !ZagDeviceOperationCoordinator.shared.isBusy {
					let check = await ZagEndpointProbe.connect(port: candidate)
					guard !Task.isCancelled, self.scheduler.running == generation else { return }
					if case .accepted = check, ZagDeviceLink.rsdPort == originalPort,
					   ZagRPPairingCore.shared.acceptDiscoveredControlPort(candidate) {
						// The connect-only probe is not authentication. Run exactly
						// one full Pair-Verify health check using the recovered port.
						ZagRPPairingCore.shared.startGate2Probe()
						return
					}
				}
			}
			self.finishProbe(generation, result: result, interfacePresent: interfacePresent, startedAt: startedAt)
		}
	}

	private func finishProbe(_ generation: Int, result: ZagEndpointProbeResult, interfacePresent: Bool, startedAt: Date) {
		let outcome = scheduler.finish(generation)
		guard outcome.accepted else { return }
		probeTask = nil
		let now = Date()
		var next = model
		next.probeFinished(result, interfacePresent: interfacePresent, startedAt: startedAt, finishedAt: now)
		next.expire(now: now)
		apply(next)
		if case .accepted = result { lastSuccess = now }
		if let queued = outcome.next {
			startProbe(queued)
			return
		}
		scheduleTick()
	}

	private func scheduleTick() {
		tickTask?.cancel()
		tickTask = nil

		// Readiness notifications can also arrive while backgrounded.
		// Do not recreate a polling task until the app becomes active.
		guard active else { return }

		let interval = model.pollInterval
		tickTask = Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
			guard !Task.isCancelled else { return }
			self?.refresh()
		}
	}

	/// Publishes only real changes, so SwiftUI does not re-render the
	/// toolbar for identical states.
	private func apply(_ next: ZagDeviceLinkModel) {
		if next != model { model = next }
		logBadgeState(after: "check")
	}

	private var lastBadgeLine: String?

	/// One app-log line whenever the toolbar badge, or anything it is
	/// decided from, changes, so a badge stuck on amber can be explained
	/// from an exported log. `force` logs even when nothing changed (after
	/// a device operation). Categories only: no
	/// addresses, credentials or times.
	func logBadgeState(after trigger: String, force: Bool = false) {
		let wifi = physicalNetworks.contains("Wi-Fi")
		let vpn = ZagVPNController.shared
		let running = ZagDeviceOperationCoordinator.shared.isBusy
		let badge = ZagLocalVPNBadge.make(
			model: model,
			wifiConnected: wifi,
			connectsAutomatically: vpn.connectsAutomatically,
			operationRunning: running
		)
		let pairing: String
		switch model.pairing {
		case .notChecked: pairing = "not checked"
		case .verified: pairing = "verified"
		case .failed(let kind, _): pairing = "failed (\(kind))"
		case .awaitingRevalidation: pairing = "awaiting revalidation"
		}
		let line = "Badge \(badge): indicator \(model.indicator); tunnel \(model.tunnel); "
			+ "service \(ZagDiagnosticReport.describe(model.service)); RPPairing \(pairing); "
			+ "networks [\(physicalNetworks.joined(separator: ", "))]; "
			+ "tunnel interface \(ZagTunnelInterface.containsLocalTunnel(ZagTunnelInterface.current()) ? "present" : "absent"); "
			+ "Zag VPN \(vpn.statusSummary); automatic \(vpn.connectsAutomatically ? "on" : "off"); operation running \(running ? "yes" : "no")"
		guard force || line != lastBadgeLine else { return }
		lastBadgeLine = line
		ZagLogger.shared.info("LocalVPN", "\(line) (after \(trigger))")
	}

	nonisolated static func physicalNetworks(in path: NWPath) -> [String] {
		path.availableInterfaces.compactMap { interface in
			switch interface.type {
			case .wifi: return "Wi-Fi"
			case .cellular: return "Cellular"
			case .wiredEthernet: return "Wired"
			default: return nil
			}
		}
	}

	static func tunnelInterfaceNames() -> [String] {
		ZagTunnelInterface.current()
			.filter { ZagTunnelInterface.isLocalTunnel(name: $0.name, ipv4: $0.ipv4) }
			.map(\.name)
	}
}

 
/// Short-lived Bonjour browse. Only service records resolving to an IPv4
/// address currently assigned to this iPhone's physical interface are eligible.
/// Neither service names nor other devices' advertised hosts become targets.
@MainActor
private final class ZagLocalRemotePairingDiscovery: NSObject,
    @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var advertisements: [ObjectIdentifier: (addresses: Set<String>, port: Int)] = [:]
    private var active = false
    private var overflow = false

    func discover() async -> UInt16? {
        active = true
        browser.delegate = self
        browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "local.")
        defer {
            active = false
            browser.delegate = nil
            browser.stop()
            for service in services {
                service.delegate = nil
                service.stop()
            }
        }
        do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return nil }
        guard !overflow, !Task.isCancelled else { return nil }
        let local = Set(ZagTunnelInterface.current().filter { $0.name.hasPrefix("en") }.map(\.ipv4))
        return ZagDeviceLink.discoveredControlPort(localAddresses: local, advertisements: Array(advertisements.values))
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard active else { return }
        guard !services.contains(where: { $0.name == service.name && $0.type == service.type && $0.domain == service.domain }) else { return }
        guard services.count < 24 else { overflow = true; return }
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 3)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        guard active else { return }
        for existing in services where existing.name == service.name && existing.type == service.type && existing.domain == service.domain {
            advertisements.removeValue(forKey: ObjectIdentifier(existing))
            existing.delegate = nil
            existing.stop()
        }
        services.removeAll { $0.name == service.name && $0.type == service.type && $0.domain == service.domain }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard active, services.contains(where: { $0 === sender }) else { return }
        let addresses = Set((sender.addresses ?? []).compactMap(Self.numericIPv4))
        advertisements[ObjectIdentifier(sender)] = (addresses, sender.port)
    }

    private static func numericIPv4(_ data: Data) -> String? {
        guard data.count >= MemoryLayout<sockaddr_in>.size, data.count <= MemoryLayout<sockaddr_storage>.size else { return nil }
        var storage = sockaddr_storage()
        _ = withUnsafeMutableBytes(of: &storage) { data.copyBytes(to: $0) }
        guard storage.ss_family == UInt8(AF_INET) else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
        }
        guard status == 0 else { return nil }
        return String(cString: host)
    }
}
