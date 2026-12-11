// Zag Transport Probe: research-only diagnostic, separate app identity.
// Runs the Rust probe against the device's own lockdown service on several
// local addresses, can create its own RemotePairing credentials on-device
// (reusing Zag Store's unmodified pairing engine), and can run the
// authenticated RemotePairing probe against the discovered endpoint.

import SwiftUI
import UniformTypeIdentifiers
import Network
import UIKit
import UserNotifications

struct ProbeTarget: Encodable {
	let label: String
	let addr: String
	var scope_id: UInt32? = nil
}

/// Shared on-disk locations. The RemotePairing credentials the engine writes
/// here feed the authenticated probe; nothing leaves this app.
enum ProbePaths {
	static var support: URL {
		let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
		try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		return dir
	}
	/// Imported legacy lockdown record (unchanged behaviour).
	static var importedPairing: URL { support.appendingPathComponent("pairing.plist") }
	/// RemotePairing credentials created on-device by the native engine.
	// The old probe used Stable's deterministic host identifier. Never reuse
	// its record or host IRK. Keep both old files untouched for investigation.
	static let nativeHostName = "Zag Probe"
	static let nativeHostIdentifier = "c1e983e1-d431-396d-8c7b-d986d4aa0b51"
	static var nativePairingDirectory: URL { support.appendingPathComponent("zag-probe-identity-v1", isDirectory: true) }
	static var nativePairing: URL { nativePairingDirectory.appendingPathComponent("rppairing.plist") }
	static var nativeHostIdentity: URL { nativePairingDirectory.appendingPathComponent("rppairing-host-identity.bin") }
	static var nativePairingExists: Bool {
		guard let data = try? Data(contentsOf: nativePairing),
			  let record = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
			  let identifier = record["identifier"] as? String else { return false }
		return identifier.lowercased() == nativeHostIdentifier
	}
}

/// On-device Bonjour discovery: does the device advertise any of its own
/// developer services to an app on the loopback/local domain, and on what
/// port? This answers whether a self-contained transport has any reachable
/// endpoint to aim at without a tunnel, separate from whether that endpoint
/// will then authenticate. Pure NWBrowser discovery; connects to nothing.
enum ServiceDiscovery {
	static let types = ["_remotepairing._tcp", "_apple-mobdev2._tcp", "_remoted._tcp", "_rdlink._tcp"]

	static func scan(timeout seconds: Double = 3) async -> [String] {
		await withTaskGroup(of: [String].self) { group in
			for type in types { group.addTask { await browse(type: type, seconds: seconds) } }
			var found: [String] = []
			for await lines in group { found.append(contentsOf: lines) }
			return found.isEmpty ? ["No device services discovered on the local domain"] : found.sorted()
		}
	}

	private static func browse(type: String, seconds: Double) async -> [String] {
		await withCheckedContinuation { continuation in
			let browser = NWBrowser(for: .bonjour(type: type, domain: nil), using: .init())
			let state = DiscoveryState()
			browser.browseResultsChangedHandler = { results, _ in
				for case let .service(name, _, _, _) in results.map({ $0.endpoint }) {
					state.insert("\(type): \(name)")
				}
			}
			browser.start(queue: .global())
			DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
				guard state.finish() else { return }
				browser.cancel()
				continuation.resume(returning: state.values())
			}
		}
	}

	/// Serialises the browser callback and the timeout reader.
	private final class DiscoveryState: @unchecked Sendable {
		private let lock = NSLock()
		private var seen = Set<String>()
		private var done = false
		func insert(_ value: String) { lock.lock(); seen.insert(value); lock.unlock() }
		func values() -> [String] { lock.lock(); defer { lock.unlock() }; return Array(seen) }
		func finish() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
	}
}

enum LocalInterfaces {
	typealias Entry = ProbeInterface

	static func current() -> [Entry] {
		var result: [Entry] = []
		var head: UnsafeMutablePointer<ifaddrs>?
		guard getifaddrs(&head) == 0, let first = head else { return result }
		defer { freeifaddrs(head) }
		var cursor: UnsafeMutablePointer<ifaddrs>? = first
		while let entry = cursor {
			defer { cursor = entry.pointee.ifa_next }
			guard let address = entry.pointee.ifa_addr else { continue }
			let family = Int32(address.pointee.sa_family)
			guard family == AF_INET || family == AF_INET6 else { continue }
			var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
			guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
			result.append(Entry(name: String(cString: entry.pointee.ifa_name), address: String(cString: host), isIPv6: family == AF_INET6))
		}
		return result
	}

	/// A utun with a 10.7.x.x address: the LocalDevVPN/StosVPN convention.
	static func localDevTunnel(_ entries: [Entry]) -> Entry? {
		entries.first { $0.name.hasPrefix("utun") && !$0.isIPv6 && $0.address.hasPrefix("10.7.") }
	}
}

// MARK: - Native pairing (reused unchanged from RPPairingCore via `zagcore`)

/// Publishes the pairable host on lo0 only, exactly as Stable Zag Store does.
/// A lo0-bound registration is returned by TXT-record browses (which the
/// Developer Mode pairing list needs) yet never leaves the device.
@MainActor
final class LoopbackHostAdvertiser {
	private var service: DNSServiceRef?
	private var ready: (() -> Void)?
	private var failure: ((String) -> Void)?
	private var confirmation: DispatchWorkItem?
	private static let confirmationTimeout: TimeInterval = 10

	func publish(rustPort: UInt16, identifier: String, txt: [String: String],
				 ready: @escaping () -> Void, failure: @escaping (String) -> Void) throws {
		stop()
		let txtRecord = NetService.data(fromTXTRecord: txt.mapValues { Data($0.utf8) })
		guard let length = UInt16(exactly: txtRecord.count) else {
			throw NSError(domain: "ZagLocalBonjour", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid pairing TXT record length."])
		}
		let loopback = if_nametoindex("lo0")
		guard loopback != 0 else {
			throw NSError(domain: "ZagLocalBonjour", code: -2, userInfo: [NSLocalizedDescriptionKey: "The device-local network interface is unavailable."])
		}
		var registered: DNSServiceRef?
		let status = txtRecord.withUnsafeBytes { bytes in
			DNSServiceRegister(&registered, DNSServiceFlags(kDNSServiceFlagsNoAutoRename), loopback,
							   identifier, "_remotepairing-pairable-host._tcp", "local.", nil,
							   rustPort.bigEndian, length, bytes.baseAddress,
							   { ref, _, error, _, _, _, context in
								   guard let context else { return }
								   MainActor.assumeIsolated {
									   Unmanaged<LoopbackHostAdvertiser>.fromOpaque(context).takeUnretainedValue().registrationResult(ref, error: error)
								   }
							   }, Unmanaged.passUnretained(self).toOpaque())
		}
		guard status == 0, let registered else {
			throw NSError(domain: "ZagLocalBonjour", code: Int(status), userInfo: [NSLocalizedDescriptionKey: description(status)])
		}
		service = registered
		self.ready = ready
		self.failure = failure
		let scheduled = DNSServiceSetDispatchQueue(registered, DispatchQueue.main)
		if scheduled != 0 { stop(); throw NSError(domain: "ZagLocalBonjour", code: Int(scheduled), userInfo: [NSLocalizedDescriptionKey: description(scheduled)]) }
		// mDNSResponder normally confirms within a second. Without a confirmation
		// the service is not discoverable; fail with the exact reason instead of
		// waiting silently until the engine's 180 s deadline.
		let pending = DispatchWorkItem { [weak self] in
			guard let self, self.service == registered, self.ready != nil else { return }
			let callback = self.failure
			self.stop()
			callback?("Device-local pairing advertisement was not confirmed within \(Int(Self.confirmationTimeout)) s. Check this app's Local Network permission (Settings ▸ this app) and retry.")
		}
		confirmation = pending
		DispatchQueue.main.asyncAfter(deadline: .now() + Self.confirmationTimeout, execute: pending)
	}

	private func registrationResult(_ ref: DNSServiceRef?, error: DNSServiceErrorType) {
		guard let ref, ref == service else { return }
		confirmation?.cancel(); confirmation = nil
		if error == 0 {
			let callback = ready; ready = nil; callback?()
		} else {
			let callback = failure
			stop()
			callback?(description(error))
		}
	}

	private func description(_ code: DNSServiceErrorType) -> String {
		switch code {
		case -65570: return "Device-local pairing advertisement blocked by Local Network policy (DNS-SD \(code)). Enable this app's Local Network permission in Settings and retry."
		case -65548: return "A previous pairing advertisement is still registered (DNS-SD \(code)). Wait a few seconds and retry."
		default: return code == 0 ? "" : "Device-local pairing advertisement failed (DNS-SD \(code))."
		}
	}

	func stop() {
		confirmation?.cancel(); confirmation = nil
		if let service { DNSServiceRefDeallocate(service) }
		service = nil; ready = nil; failure = nil
	}
}

/// Resolves the device's own `_remotepairing._tcp` to an on-device port, so
/// the authenticated probe can target it. Returns nil if nothing resolves.
final class RemotePairingResolver: NSObject, @unchecked Sendable, NetServiceBrowserDelegate, NetServiceDelegate {
	private let browser = NetServiceBrowser()
	private var pending: [NetService] = []
	private var continuation: CheckedContinuation<Int?, Never>?
	private var resumed = false

	func resolvePort(timeout seconds: Double = 4) async -> Int? {
		await withCheckedContinuation { c in
			continuation = c
			browser.delegate = self
			browser.schedule(in: .main, forMode: .common)
			browser.searchForServices(ofType: "_remotepairing._tcp", inDomain: "local.")
			DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.finish(nil) }
		}
	}

	private func finish(_ port: Int?) {
		if resumed { return }; resumed = true
		browser.stop()
		continuation?.resume(returning: port)
		continuation = nil
	}

	func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
		service.delegate = self
		pending.append(service)
		service.resolve(withTimeout: 3)
	}
	func netServiceDidResolveAddress(_ sender: NetService) {
		if sender.port > 0 { finish(sender.port) }
	}
	func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {}
}

/// Drives Zag Store's unmodified native pairing engine. The engine binds
/// loopback listeners and waits for the device to connect in; the app is the
/// pairing host (PIN shown at code 4). No tunnel is involved in pairing.
@MainActor
final class NativePairingModel: ObservableObject {
	static let shared = NativePairingModel()

	enum Phase: Equatable {
		case idle, starting, advertising, connected, pin(String), paired(String), failed(String)
	}

	@Published var phase: Phase = .idle
	@Published var pairingExists = ProbePaths.nativePairingExists
	@Published var gate2Running = false
	@Published var gate2Steps: [String] = []
	@Published var vpnPresent = false
	/// Full lifecycle trace surfaced in the report: every engine callback,
	/// advertisement outcome, background and lifecycle transition, with the
	/// stage it occurred in — so a cancellation shows its real cause.
	@Published var trace: [String] = []
	@Published var lastReason: String?

	private let advertiser = LoopbackHostAdvertiser()
	private var session: UInt64 = 0
	private var counter: UInt64 = 0
	private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
	private var backgroundGeneration = UUID()
	/// When an advertisement failure (or our own teardown) has already
	/// determined the outcome, the engine's later `-1 "Pairing cancelled"`
	/// must not overwrite the real reason.
	private var outcomeDecided = false
	private var incompleteProbe = false

	var isRunning: Bool {
		switch phase { case .starting, .advertising, .connected, .pin: return true; default: return false }
	}

	private func log(_ line: String) {
		let stamp = String(ISO8601DateFormatter.trace.string(from: Date()).suffix(12))
		trace.append("\(stamp)  \(redact(line))")
	}

	private func stageName(_ code: Int32) -> String {
		switch code {
		case 1: return "starting"; case 2: return "host-ready/advertise"; case 3: return "device-connected"
		case 4: return "pin-shown"; case 5: return "paired"; case -1: return "engine-failed"; default: return "code \(code)"
		}
	}

	func requestNotifications() {
		let returnAction = UNNotificationAction(identifier: "zag-rppairing-return", title: "Return to Probe", options: [.foreground])
		let category = UNNotificationCategory(identifier: "zag-rppairing-pin-category", actions: [returnAction], intentIdentifiers: [], options: [])
		UNUserNotificationCenter.current().setNotificationCategories([category])
		UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
	}

	func start() {
		guard !isRunning, !gate2Running, !pairingExists else { return }
		guard !FileManager.default.fileExists(atPath: ProbePaths.nativePairing.path) else {
			phase = .failed("Stored Zag Probe identity is invalid. Delete Native Credentials before creating a new Probe pairing.")
			return
		}
		vpnPresent = LocalInterfaces.localDevTunnel(LocalInterfaces.current()) != nil
		trace = []
		lastReason = nil
		outcomeDecided = false
		requestNotifications()
		beginBackgroundTime()
		counter &+= 1
		if counter == 0 { counter = 1 }
		session = counter
		phase = .starting
		log("start requested (session \(session), LocalDevVPN tunnel present=\(vpnPresent))")
		let started = ProbePaths.nativeHostName.withCString { host in
			ProbePaths.nativePairing.path.withCString { out in
				zag_rppairing_start_scoped(host, out, session, scopedPairingCallback)
			}
		}
		if !started {
			endBackgroundTime()
			session = 0
			phase = .failed("The pairing engine is unavailable or a previous attempt is still closing.")
			log("engine refused to start")
		}
	}

	/// User-initiated stop. Decides the outcome so the engine's echo is ignored.
	func cancel() {
		decideOutcome()
		if session != 0 { zag_rppairing_cancel_scoped(session) }
		session = 0
		advertiser.stop()
		endBackgroundTime()
		phase = .idle
		log("cancelled by user")
	}

	private func decideOutcome() { outcomeDecided = true }

	func deletePairing() {
		try? FileManager.default.removeItem(at: ProbePaths.nativePairing)
		try? FileManager.default.removeItem(at: ProbePaths.nativeHostIdentity)
		pairingExists = false
		phase = .idle
	}

	// MARK: Background assertion (mirrors Stable: keep lo0 advertising alive
	// while the user is in Settings doing Developer Mode pairing).

	private func beginBackgroundTime() {
		guard backgroundTask == .invalid else { return }
		let generation = UUID()
		backgroundGeneration = generation
		backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Zag Probe RPPairing") { [weak self] in
			Task { @MainActor in
				guard let self, self.backgroundGeneration == generation else { return }
				self.log("background assertion expired (iOS may suspend); not tearing down the transaction")
				self.endBackgroundTime()
			}
		}
		// UIKit backgroundTimeRemaining is not valid in the foreground and
		// may exceed Int.max. Do not read or convert it during startup.
		log(backgroundTask == .invalid ? "background assertion unavailable" : "background assertion armed")
	}

	private func endBackgroundTime() {
		backgroundGeneration = UUID()
		let task = backgroundTask
		backgroundTask = .invalid
		guard task != .invalid else { return }
		UIApplication.shared.endBackgroundTask(task)
	}

	func scenePhaseChanged(_ phase: ScenePhase) {
		guard isRunning else { return }
		log("app lifecycle: \(phase)")
		if phase == .active {
			// Re-arm the assertion after returning from Settings.
			endBackgroundTime(); beginBackgroundTime()
		}
	}

	fileprivate func receive(session: UInt64, code: Int32, message: String) {
		guard session == self.session else {
			log("ignored stale callback \(stageName(code)) from session \(session)")
			return
		}
		// Pairing PIN and raw host metadata are not diagnostic report content.
		let diagnosticMessage = (code == 2 || code == 4 || code == 5) ? "" : message
		log("engine → \(stageName(code))\(diagnosticMessage.isEmpty ? "" : ": \(diagnosticMessage)")")
		switch code {
		case 1: phase = .starting
		case 2: startAdvertising(from: message)
		case 3: phase = .connected
		case 4: presentPIN(message)
		case 5:
			decideOutcome()
			advertiser.stop()
			endBackgroundTime()
			self.session = 0
			pairingExists = ProbePaths.nativePairingExists
			let name = message.split(separator: "|", omittingEmptySubsequences: false).first.map(String.init) ?? "This device"
			phase = pairingExists ? .paired(name) : .failed("Pairing completed, but credentials were not saved.")
			UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["zag-rppairing-pin"])
			UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["zag-rppairing-pin"])
		case -1:
			// If an advertisement failure already set the real reason, keep it.
			advertiser.stop()
			endBackgroundTime()
			self.session = 0
			if outcomeDecided {
				log("engine reported \"\(message)\" after the outcome was already decided (\(lastReason ?? "see above"))")
			} else {
				lastReason = message
				phase = .failed(message)
			}
		default: break
		}
	}

	private func presentPIN(_ code: String) {
		phase = .pin(code)
		// The user is in Settings and cannot see this screen; deliver the code
		// as a time-sensitive notification, exactly as Stable Zag Store does.
		guard ZagPairingCode.valid(code) else { return }
		let content = UNMutableNotificationContent()
		content.title = "Pairing Code"
		content.body = code
		content.sound = .default
		content.categoryIdentifier = "zag-rppairing-pin-category"
		if #available(iOS 15.0, *) { content.interruptionLevel = .timeSensitive }
		UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "zag-rppairing-pin", content: content, trigger: nil))
	}

	private func startAdvertising(from payload: String) {
		let lines = payload.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
		guard lines.count >= 2, let port = UInt16(lines[0]), port > 0, !lines[1].isEmpty else {
			failAdvertisement("The pairing engine returned invalid listener metadata.")
			return
		}
		var txt: [String: String] = [:]
		for line in lines.dropFirst(2) {
			guard let sep = line.firstIndex(of: "=") else { continue }
			let key = String(line[..<sep])
			if !key.isEmpty { txt[key] = String(line[line.index(after: sep)...]) }
		}
		log("binding lo0 advertisement on port \(port)")
		do {
			try advertiser.publish(rustPort: port, identifier: lines[1], txt: txt,
				ready: { [weak self] in
					guard let self else { return }
					if case .starting = self.phase { self.phase = .advertising; self.log("lo0 advertisement confirmed; waiting for the device to connect") }
				},
				failure: { [weak self] message in
					guard let self else { return }
					switch self.phase { case .starting, .advertising: self.failAdvertisement(message); default: break }
				})
		} catch {
			failAdvertisement(error.localizedDescription)
		}
	}

	/// Records the real advertisement reason, then tears the engine down. The
	/// engine's subsequent "-1 Pairing cancelled" is suppressed by outcomeDecided.
	private func failAdvertisement(_ message: String) {
		lastReason = message
		log("advertisement failed: \(message)")
		decideOutcome()
		if session != 0 { zag_rppairing_cancel_scoped(session) }
		advertiser.stop()
		endBackgroundTime()
		phase = .failed(message)
	}

	// MARK: Authenticated probe (needs the device's RemotePairing endpoint)

	func runAuthenticatedProbe() {
		guard !gate2Running, !isRunning, pairingExists, ProbePaths.nativePairingExists else { return }
		if incompleteProbe && !Gate2Relay.shared.isTerminal() {
			gate2Steps.append("Previous probe has not finished. Wait for it or relaunch the Probe before retrying.")
			return
		}
		incompleteProbe = false
		gate2Running = true
		gate2Steps = ["Resolving the device's RemotePairing endpoint…"]
		let entries = LocalInterfaces.current()
		Task {
			let port = await RemotePairingResolver().resolvePort()
			let candidates = port.map { port in
				ProbeEndpoints.candidates(port: port, entries: entries, scopeIndex: { if_nametoindex($0) })
			} ?? []
			if candidates.isEmpty {
				await MainActor.run {
					self.gate2Steps.append(port == nil ? "No loopback _remotepairing._tcp endpoint resolved on-device." : "No endpoint candidates.")
					self.gate2Running = false
				}
				return
			}
			let bundle = Bundle.main.bundleIdentifier ?? "app.zagstore.research.transportprobe"
			for candidate in candidates {
				let label = candidate.label
				let endpoint = candidate.endpoint
				await MainActor.run { self.gate2Steps.append("— Trying \(label): \(redact(endpoint))") }
				Gate2Relay.shared.reset()
				let ok: Bool = endpoint.withCString { ep in
					ProbePaths.nativePairing.path.withCString { pp in
						bundle.withCString { rb in
							zag_gate2_probe(ep, pp, rb, gate2Callback)
						}
					}
				}
				if !ok { await MainActor.run { self.gate2Steps.append("  could not start") }; continue }
				let result = await Gate2Relay.shared.drain()
				await MainActor.run { self.gate2Steps.append(contentsOf: result.steps.map { "  \($0)" }) }
				if !result.terminal {
					await MainActor.run {
						self.incompleteProbe = true
						self.gate2Steps.append("Timed out waiting for a terminal callback. Remaining endpoints skipped to prevent overlapping sessions.")
					}
					break
				}
			}
			await MainActor.run { self.gate2Running = false }
		}
	}

	var report: String {
		let reportPhase: String
		if case .pin = phase { reportPhase = "PIN displayed (omitted)" }
		else { reportPhase = String(describing: phase) }
		return """
		Pairing host: Zag Probe (isolated identity)
		Native pairing phase: \(reportPhase)
		Outcome reason: \(lastReason ?? "—")
		Credentials present: \(pairingExists)
		LocalDevVPN tunnel at pairing time: \(vpnPresent)

		Lifecycle trace:
		\(trace.isEmpty ? "  (none)" : trace.map { "  \($0)" }.joined(separator: "\n"))

		Authenticated RemotePairing probe:
		\(gate2Steps.isEmpty ? "  (not run)" : gate2Steps.joined(separator: "\n"))
		"""
	}
}

/// Presentation-only validation of the 6-digit code (matches Stable).
enum ZagPairingCode {
	static func valid(_ code: String) -> Bool {
		code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
	}
}

extension ISO8601DateFormatter {
	static let trace: ISO8601DateFormatter = {
		let f = ISO8601DateFormatter()
		f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
		return f
	}()
}

/// Collects gate2 step callbacks (a bare C function pointer with no context)
/// until the probe thread finishes, then hands them back in order.
final class Gate2Relay: @unchecked Sendable {
	static let shared = Gate2Relay()
	private let lock = NSLock()
	private var steps: [String] = []
	private var terminal = false

	func reset() { lock.lock(); steps = []; terminal = false; lock.unlock() }
	func push(code: Int32, message: String) {
		lock.lock(); steps.append(redact("[\(code)] \(label(code)): \(message)")); if code == 113 || code == -2 { terminal = true }; lock.unlock()
	}
	func isTerminal() -> Bool { lock.lock(); defer { lock.unlock() }; return terminal }
	private func snapshot() -> (steps: [String], terminal: Bool) {
		lock.lock(); defer { lock.unlock() }
		return (steps, terminal)
	}
	func drain() async -> (steps: [String], terminal: Bool) {
		// Do not reset this unscoped callback relay until the previous run ends.
		for _ in 0..<300 {
			if isTerminal() { break }
			try? await Task.sleep(nanoseconds: 100_000_000)
		}
		return snapshot()
	}
	private func label(_ code: Int32) -> String {
		switch code {
		case 101: return "starting"; case 102: return "service reached"; case 103: return "initial handshake / pair-verify"
		case 114: return "initial handshake complete"; case 104: return "credentials verified"; case 105: return "TLS-PSK tunnel"; case 106: return "RSD handshake"
		case 107: return "device info"; case 108: return "installation_proxy"; case 109: return "app inventory"
		case 110: return "AFC"; case 111: return "staging write"; case 112: return "staging read-back"
		case 113: return "staging deleted (PASS)"; case -2: return "FAILURE"; default: return "step"
		}
	}
}

/// Redacts long hex identifiers and non-research IP literals from any string.
func redact(_ input: String) -> String {
	var s = input.replacingOccurrences(of: "[0-9A-Fa-f]{16,}(-[0-9A-Fa-f]{4,})*", with: "[id]", options: .regularExpression)
	s = s.replacingOccurrences(of: "\\b(?!10\\.7\\.|127\\.0\\.0\\.1)\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}\\b", with: "[addr]", options: .regularExpression)
	return s
}

// Bare C function pointers (no captured context): route to the shared models.
private func scopedPairingCallback(_ session: UInt64, _ code: Int32, _ message: UnsafePointer<CChar>?) {
	let text = message.map { String(cString: $0) } ?? ""
	Task { @MainActor in NativePairingModel.shared.receive(session: session, code: code, message: text) }
}
private func gate2Callback(_ code: Int32, _ message: UnsafePointer<CChar>?) {
	Gate2Relay.shared.push(code: code, message: message.map { String(cString: $0) } ?? "")
}

// MARK: - Raw stage probe (unchanged routing/auth picture per local address)

@MainActor
final class ProbeModel: ObservableObject {
	@Published var pairingImported = false
	@Published var running = false
	@Published var afcWrite = true
	@Published var throughput = false
	@Published var report = ""
	@Published var summary: [String] = []
	@Published var message: String?

	private var pairingURL: URL { ProbePaths.importedPairing }

	init() { pairingImported = FileManager.default.fileExists(atPath: pairingURL.path) }

	func importPairing(_ url: URL) {
		let scoped = url.startAccessingSecurityScopedResource()
		defer { if scoped { url.stopAccessingSecurityScopedResource() } }
		do {
			let data = try Data(contentsOf: url)
			guard (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any] else {
				message = "That file is not a pairing record."
				return
			}
			try data.write(to: pairingURL, options: [.atomic, .completeFileProtection])
			var values = URLResourceValues()
			values.isExcludedFromBackup = true
			var target = pairingURL
			try? target.setResourceValues(values)
			pairingImported = true
			message = "Pairing record imported. It stays in this app only."
		} catch {
			message = "Import failed: \(error.localizedDescription)"
		}
	}

	func deletePairing() {
		try? FileManager.default.removeItem(at: pairingURL)
		pairingImported = false
	}

	func run() {
		let entries = LocalInterfaces.current()
		var targets = [ProbeTarget(label: "Loopback IPv4 (127.0.0.1)", addr: "127.0.0.1"),
					   ProbeTarget(label: "Loopback IPv6 (::1)", addr: "::1")]
		if let wifi = entries.first(where: { $0.name == "en0" && !$0.isIPv6 }) {
			targets.append(ProbeTarget(label: "Own Wi-Fi address (en0)", addr: wifi.address))
		}
		// IPv6 link-local on en0, scoped to the interface index. Lets us see
		// whether the daemon treats a link-local peer differently from loopback.
		if let linkLocal = entries.first(where: { $0.name == "en0" && $0.isIPv6 && $0.address.hasPrefix("fe80") }) {
			let bare = linkLocal.address.split(separator: "%").first.map(String.init) ?? linkLocal.address
			targets.append(ProbeTarget(label: "Own link-local IPv6 (en0)", addr: bare, scope_id: if_nametoindex("en0")))
		}
		let tunnel = LocalInterfaces.localDevTunnel(entries)
		if let tunnel {
			targets.append(ProbeTarget(label: "Own tunnel address (utun)", addr: tunnel.address))
			targets.append(ProbeTarget(label: "Reflected peer 10.7.0.1 (LocalDevVPN)", addr: "10.7.0.1"))
		}
		struct Request: Encodable { let targets: [ProbeTarget]; let pairing_path: String?; let afc_write: Bool; let throughput_mib: UInt32 }
		let request = Request(targets: targets, pairing_path: pairingImported ? pairingURL.path : nil, afc_write: afcWrite, throughput_mib: afcWrite && throughput ? 32 : 0)
		guard let json = try? JSONEncoder().encode(request), let text = String(data: json, encoding: .utf8) else { return }

		running = true
		summary = []
		Task.detached {
			let discovered = await ServiceDiscovery.scan()
			let header = ([
				"Zag Probe report",
				"Date: \(ISO8601DateFormatter().string(from: Date()))",
				"iOS: \(await UIDevice.current.systemVersion)",
				"Wi-Fi interface present: \(entries.contains { $0.name == "en0" && !$0.isIPv6 } ? "yes" : "no")",
				"Cellular interface present: \(entries.contains { $0.name.hasPrefix("pdp_ip") } ? "yes" : "no")",
				"LocalDevVPN-style tunnel present: \(tunnel == nil ? "no" : "yes")",
				"Service discovery:",
			] + discovered.map { "  \($0)" }).joined(separator: "\n")
			let output: String = text.withCString { pointer in
				guard let result = zag_probe_run(pointer) else { return "{}" }
				defer { zag_probe_string_free(result) }
				return String(cString: result)
			}
			await MainActor.run {
				self.report = header + "\n\n" + output
				self.summary = ["Discovered: \(discovered.count == 1 && discovered[0].hasPrefix("No") ? "none" : "\(discovered.count) service(s)")"] + Self.summarise(output)
				self.running = false
			}
		}
	}

	nonisolated static func summarise(_ json: String) -> [String] {
		guard let data = json.data(using: .utf8),
			  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			  let targets = object["targets"] as? [[String: Any]] else { return ["Unreadable result"] }
		return targets.map { target in
			let label = target["label"] as? String ?? "?"
			let stages = target["stages"] as? [[String: Any]] ?? []
			let passed = stages.filter { $0["ok"] as? Bool == true }.count
			if let failing = target["first_failing_stage"] as? String {
				let reason = stages.first { $0["stage"] as? String == failing }?["category"] as? String ?? ""
				return "\(label): \(passed) stages passed, failed at \(failing): \(reason)"
			}
			return "\(label): all \(passed) stages passed"
		}
	}
}

struct ProbeView: View {
	@StateObject private var model = ProbeModel()
	@StateObject private var pairing = NativePairingModel.shared
	@Environment(\.scenePhase) private var scenePhase
	@State private var importing = false
	@State private var showTrace = false

	var body: some View {
		NavigationStack {
			List {
				#if ZAG_PROBE_TUNNEL
				ZagProbeVPNSection()
				#endif
				if #available(iOS 17.0, *) { nativePairingSection }
				Section {
					Label(model.pairingImported ? "Legacy record imported" : "No imported record", systemImage: model.pairingImported ? "checkmark.seal" : "seal")
					Button("Import Existing Pairing Record…") { importing = true }
					if model.pairingImported {
						Button("Delete Imported Copy", role: .destructive) { model.deletePairing() }
					}
				} header: {
					Text("Imported pairing (iOS 16 legacy)")
				} footer: {
					Text("On iOS 16, import your existing trusted lockdown pairing file. No new system pairing is created by this test.")
				}
				Section {
					Toggle("Temporary staging file test", isOn: $model.afcWrite)
					Toggle("Transfer speed test (32 MiB, temporary)", isOn: $model.throughput)
						.disabled(!model.afcWrite)
					Button(model.running ? "Running…" : "Run Stage Probe") { model.run() }
						.disabled(model.running)
				} header: {
					Text("Raw stage probe")
				} footer: {
					Text("Opens the device's lockdown service on each local address and reports which stage first fails, plus on-device Bonjour discovery. Shows routing vs authentication per address.")
				}
				if !model.summary.isEmpty {
					Section("Stage result") {
						ForEach(model.summary, id: \.self) { Text($0).font(.footnote) }
						Button("Copy Full Report") { UIPasteboard.general.string = model.report + "\n\n" + pairing.report }
					}
				}
			}
			.navigationTitle("Zag Probe")
			.fileImporter(isPresented: $importing, allowedContentTypes: [.propertyList, .xml, .data]) { result in
				if case .success(let url) = result { model.importPairing(url) }
			}
			.alert(model.message ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
				Button("OK", role: .cancel) {}
			}
			.sheet(isPresented: $showTrace) {
				NavigationStack {
					List { ForEach(pairing.trace, id: \.self) { Text($0).font(.caption.monospaced()) } }
						.navigationTitle("Lifecycle Trace")
						.toolbar { Button("Copy") { UIPasteboard.general.string = pairing.report } }
				}
			}
			.onChange(of: scenePhase) { pairing.scenePhaseChanged($0) }
			.onAppear { pairing.requestNotifications() }
		}
	}

	@ViewBuilder private var nativePairingSection: some View {
		Section {
			switch pairing.phase {
			case .idle:
				Label(pairing.pairingExists ? "RemotePairing credentials present" : "No native credentials", systemImage: pairing.pairingExists ? "checkmark.seal.fill" : "seal")
			case .starting: Text("Starting the pairing host…")
			case .advertising: Text("Advertising on loopback. Now open Settings ▸ Privacy & Security ▸ Developer Mode and choose Pair with Zag Probe. Keep the Probe running in the background.")
			case .connected: Text("Device connected. A pairing code is coming — it also arrives as a notification.")
			case .pin(let code): VStack(alignment: .leading, spacing: 4) {
				Text("Enter this code on the device:")
				Text(code).font(.largeTitle.monospacedDigit().bold())
				Text("Also delivered as a notification so you can read it from Settings.").font(.caption).foregroundStyle(.secondary)
			}
			case .paired(let name): Label("Paired with \(name)", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
			case .failed(let why): VStack(alignment: .leading, spacing: 4) {
				Label("Pairing did not complete", systemImage: "xmark.octagon").foregroundStyle(.red)
				Text(why).font(.footnote)
			}
			}
			if pairing.isRunning {
				Button("Cancel Pairing", role: .destructive) { pairing.cancel() }
			} else {
				if !pairing.pairingExists {
					Button("Create Zag Probe Pairing") { pairing.start() }
						.disabled(pairing.gate2Running)
				}
				if pairing.pairingExists {
					Button(pairing.gate2Running ? "Running authenticated probe…" : "Run Authenticated RemotePairing Probe") { pairing.runAuthenticatedProbe() }
						.disabled(pairing.gate2Running)
				}
				if FileManager.default.fileExists(atPath: ProbePaths.nativePairing.path) {
					Button("Delete Native Credentials", role: .destructive) { pairing.deletePairing() }
						.disabled(pairing.gate2Running)
				}
			}
			ForEach(pairing.gate2Steps, id: \.self) { Text($0).font(.caption.monospaced()) }
			if !pairing.trace.isEmpty {
				Button("View Lifecycle Trace (\(pairing.trace.count))") { showTrace = true }
			}
		} header: {
			Text("Native pairing (iOS 17+, reused from Zag Store)")
		} footer: {
			Text("Zag Probe has its own pairing identity. Old Probe records made under the Zag Store name are not reused. Pair only with Zag Probe in Developer Mode. The authenticated session is tested separately.")
		}
	}
}

@main
struct TransportProbeApp: App {
	var body: some Scene { WindowGroup { ProbeView() } }
}
