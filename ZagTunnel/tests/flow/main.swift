import Foundation

// Host tests for the device operation flow (Zag VPN lease, device check,
// Mobile Data adaptation). No Shortcut, no Mobile Data switching.
var failures = 0, passes = 0
func check(_ condition: Bool, _ name: String, line: Int = #line) {
	if condition { passes += 1 } else { failures += 1; print("FAIL [\(line)]: \(name)") }
}

@MainActor final class Harness {
	var network = ZagNetworkKind.wifi
	var endpoints: [ZagDeviceEndpoint] = []
	var endpointAfterLoopback: [ZagDeviceEndpoint] = []
	var anchor = ZagVPNAnchor.device
	var anchors: [ZagVPNAnchor] = []
	var acquireError: ZagDeviceOperationError?
	var ownTunnel = true
	var leases: [UUID] = []
	var released: [UUID] = []
	var evidence: ZagCellularEvidence?
	var stages: [ZagDeviceOperationStage] = []
	var probes = 0
	var setAnchorSucceeds = true

	lazy var flow = ZagDeviceOperationFlow(environment: .init(
		network: { self.network },
		endpoint: {
			self.probes += 1
			if self.anchor == .loopback, !self.endpointAfterLoopback.isEmpty { return self.endpointAfterLoopback.removeFirst() }
			return self.endpoints.isEmpty ? .reachable : (self.endpoints.count == 1 ? self.endpoints[0] : self.endpoints.removeFirst())
		},
		acquire: { _ in
			if let error = self.acquireError { throw error }
			let id = UUID(); self.leases.append(id)
			return (id, .init(ownTunnel: self.ownTunnel))
		},
		release: { self.released.append($0) },
		setAnchor: { anchor in self.anchors.append(anchor); if self.setAnchorSucceeds { self.anchor = anchor }; return self.setAnchorSucceeds },
		systemVersion: { "27.3" },
		loadEvidence: { self.evidence },
		saveEvidence: { self.evidence = $0 },
		sleep: { _ in },
		now: { Date(timeIntervalSince1970: 1_000_000) },
		stage: { self.stages.append($0) },
		log: { _ in }
	))
}

@MainActor func run() async {
	// Wi-Fi: straight through, lease released.
	var h = Harness()
	var ran = false
	var outcome = await h.flow.run(purpose: "Install") { ran = true }
	check(outcome.succeeded && ran && !outcome.adapted, "Wi-Fi runs directly")
	check(h.leases.count == 1 && h.released == h.leases, "lease always released")
	check(h.anchors.isEmpty, "no adaptation on Wi-Fi")
	check(h.stages.last == .idle, "ends idle")

	// Cellular but endpoint reachable: no adaptation.
	h = Harness(); h.network = .cellular
	outcome = await h.flow.run(purpose: "Install") {}
	check(outcome.succeeded && h.anchors.isEmpty, "reachable over cellular needs nothing")

	// Cellular refusal, loopback adaptation works: runs, then restores anchor.
	h = Harness(); h.network = .cellular; h.endpoints = [.refused]; h.endpointAfterLoopback = [.reachable]
	ran = false
	outcome = await h.flow.run(purpose: "Install") { ran = true }
	check(outcome.succeeded && ran && outcome.adapted, "adapted operation runs")
	check(h.anchors == [.loopback, .device], "anchor restored after adapted operation")
	check(h.evidence?.outcome == .accepted, "acceptance recorded")
	check(h.stages.contains(.adaptingConnection), "adapting stage shown")

	// Cellular refusal, adaptation also refused: blocked, nothing runs.
	h = Harness(); h.network = .cellular; h.endpoints = [.refused]; h.endpointAfterLoopback = [.refused]
	ran = false
	outcome = await h.flow.run(purpose: "Install") { ran = true }
	check(outcome.notAttempted == .cellularBlocked && !ran, "blocked over cellular, nothing installed")
	check(h.anchors == [.loopback, .device], "anchor restored after failed adaptation")
	check(h.evidence?.outcome == .refused && h.released.count == 1, "refusal recorded and lease released")

	// Recent refusal on this iOS version: skip adaptation entirely.
	let recent = ZagCellularEvidence(systemVersion: "27.3", outcome: .refused, measuredAt: Date(timeIntervalSince1970: 1_000_000 - 3600))
	h = Harness(); h.network = .cellular; h.endpoints = [.refused]; h.evidence = recent
	outcome = await h.flow.run(purpose: "Install") {}
	check(outcome.notAttempted == .cellularBlocked && h.anchors.isEmpty, "known refusal skips the restart")
	// Old evidence, or another iOS version: tries again.
	h = Harness(); h.network = .cellular; h.endpoints = [.refused]; h.endpointAfterLoopback = [.reachable]
	h.evidence = ZagCellularEvidence(systemVersion: "27.2", outcome: .refused, measuredAt: recent.measuredAt)
	outcome = await h.flow.run(purpose: "Install") {}
	check(outcome.succeeded && h.anchors.first == .loopback, "other iOS version is measured again")

	// Not our tunnel: never restarted.
	h = Harness(); h.network = .cellular; h.endpoints = [.refused]; h.ownTunnel = false
	outcome = await h.flow.run(purpose: "Install") {}
	check(outcome.notAttempted == .cellularBlocked && h.anchors.isEmpty, "another tunnel is never restarted")

	// A single transient refusal right after connecting is retried.
	h = Harness(); h.network = .cellular; h.endpoints = [.refused, .reachable]
	outcome = await h.flow.run(purpose: "Install") {}
	check(outcome.succeeded && h.anchors.isEmpty, "transient refusal is not treated as a block")

	// Refused on Wi-Fi: the operation runs and reports its own error.
	h = Harness(); h.endpoints = [.refused]
	ran = false
	outcome = await h.flow.run(purpose: "Install") { ran = true }
	check(ran && h.anchors.isEmpty, "Wi-Fi refusal left to the operation")

	// Tunnel unavailable: not attempted, nothing leased.
	h = Harness(); h.acquireError = .vpnUnavailable(.permissionDenied)
	ran = false
	outcome = await h.flow.run(purpose: "Install") { ran = true }
	check(outcome.notAttempted == .vpnUnavailable(.permissionDenied) && !ran && h.released.isEmpty, "permission denied stops early")

	// Operation failure is returned, lease still released.
	struct Boom: Error {}
	h = Harness()
	outcome = await h.flow.run(purpose: "Install") { throw Boom() }
	check(outcome.operationError is Boom && h.released.count == 1, "operation error surfaced")

	// Cancellation before running.
	h = Harness()
	ran = false
	outcome = await h.flow.run(purpose: "Install", cancelRequested: { true }) { ran = true }
	check(outcome.notAttempted == .cancelled && !ran && h.released.count == 1, "cancel before running")

	// Re-entrancy is refused.
	h = Harness()
	var inner: ZagDeviceOperationOutcome?
	_ = await h.flow.run(purpose: "Outer") { inner = await h.flow.run(purpose: "Inner") {} }
	check(inner?.notAttempted == .alreadyRunning, "concurrent operation refused")

	// Messages never mention Shortcuts.
	for error in [ZagDeviceOperationError.cellularBlocked, .vpnDidNotConnect, .deviceUnreachable, .vpnUnavailable(.otherVPNActive)] {
		check(!(error.errorDescription ?? "").localizedCaseInsensitiveContains("shortcut"), "no Shortcut wording")
	}
	check(ZagNetworkKind.classify(["Cellular", "Wi-Fi"]) == .wifi && ZagNetworkKind.classify(["Cellular"]) == .cellular
		  && ZagNetworkKind.classify([]) == .none, "network classification")
}

await run()

// MARK: - Zag VPN page presentation

do {
	typealias P = ZagVPNPresentation
	func p(_ build: (inout P.Input) -> Void) -> P { var i = P.Input(); build(&i); return P.make(i) }
	check(p { $0.tunnel = .on; $0.services = .reachable }.visual == .connected, "presentation: tunnel and services is connected")
	check(p { $0.tunnel = .on; $0.services = .unknown }.visual == .limited, "presentation: a tunnel alone is never fully connected")
	check(p { $0.tunnel = .on; $0.services = .refused; $0.cellular = true }.detail.contains("Mobile Data"), "presentation: the Mobile Data block is named")
	check(p { $0.tunnel = .on; $0.services = .unreachable }.visual == .limited, "presentation: no answer is limited")
	check(p { $0.tunnel = .connecting }.visual == .limited && p { $0.tunnel = .connecting }.title == "Connecting", "presentation: connecting is limited")
	check(p { $0.tunnel = .off }.visual == .disconnected, "presentation: off is disconnected")
	check(p { $0.tunnel = .off; $0.otherTunnel = true }.title == "Compatible Tunnel", "presentation: another app's tunnel is never called Zag VPN")
	check(p { $0.available = false }.visual == .disconnected && p { $0.available = false }.title == "External Tunnel Off", "presentation: external mode without a tunnel is off")
	check(p { $0.available = false; $0.otherTunnel = true; $0.services = .reachable }.visual == .connected, "presentation: external tunnel with answering services is connected")
	check(p { $0.available = false; $0.otherTunnel = true; $0.services = .unknown }.visual == .limited, "presentation: an external tunnel alone is not readiness")
	check(p { $0.available = false; $0.otherVPN = true; $0.services = .unreachable }.visual == .limited, "presentation: an unrecognised VPN is limited until services answer")
	check(p { $0.available = false; $0.otherTunnel = true; $0.services = .refused; $0.cellular = true }.detail.contains("Mobile Data"), "presentation: external tunnel over Mobile Data is explained")
	check(![p { $0.available = false }, p { $0.available = false; $0.otherTunnel = true; $0.services = .reachable }].contains { $0.title.contains("Zag VPN") }, "presentation: an external tunnel is never called Zag VPN")
	check(p { $0.permissionDenied = true }.title == "Not Allowed", "presentation: refused permission")
	check(p { $0.otherVPN = true }.title == "Another VPN Is On", "presentation: another VPN is respected")
	check(!p { $0.connectsAutomatically = false }.detail.contains("by itself"), "presentation: no automatic claim when it is off")
	check([P.Visual.connected, .limited, .disconnected].count == Set<P.Visual>([p { $0.tunnel = .on; $0.services = .reachable }.visual, p { $0.tunnel = .connecting }.visual, p { $0.tunnel = .off }.visual]).count, "presentation: three distinct visual states")
}

print("ZagDevice operation flow tests: \(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
