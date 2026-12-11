// Zag Transport Probe: research-only diagnostic, separate app identity.
// Runs the Rust probe against the device's own lockdown service on several
// local addresses, can create its own RemotePairing credentials on-device
// (reusing Zag Store's unmodified pairing engine), and can run the
// authenticated RemotePairing probe against the discovered endpoint.

import SwiftUI
import UniformTypeIdentifiers
import Network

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
	static var nativePairing: URL { support.appendingPathComponent("rppairing.plist") }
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
	struct Entry { let name: String; let address: String; let isIPv6: Bool }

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
									   Unmanaged<LoopbackHostAdvertiser>.fromOpaque(context).takeUnretainedValue().registrationResult(error)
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
	}

	private func registrationResult(_ error: DNSServiceErrorType) {
		if error == 0 { ready?() } else { failure?(description(error)) }
	}

	private func description(_ code: DNSServiceErrorType) -> String {
		switch code {
		case -65570: return "Device-local pairing advertisement blocked by Local Network policy (DNS-SD \(code)). Check this app's Local Network permission and retry."
		case -65548: return "A previous pairing advertisement is still registered (DNS-SD \(code)). Wait a few seconds and retry."
		default: return code == 0 ? "" : "Device-local pairing advertisement failed (DNS-SD \(code))."
		}
	}

	func stop() {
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
	@Published var pairingExists = FileManager.default.fileExists(atPath: ProbePaths.nativePairing.path)
	@Published var gate2Running = false
	@Published var gate2Steps: [String] = []
	@Published var vpnPresent = false

	private let advertiser = LoopbackHostAdvertiser()
	private var session: UInt64 = 0
	private var counter: UInt64 = 0

	var isRunning: Bool {
		switch phase { case .starting, .advertising, .connected, .pin: return true; default: return false }
	}

	func start() {
		guard !isRunning else { return }
		vpnPresent = LocalInterfaces.localDevTunnel(LocalInterfaces.current()) != nil
		counter &+= 1
		if counter == 0 { counter = 1 }
		session = counter
		phase = .starting
		let started = "Zag Store".withCString { host in
			ProbePaths.nativePairing.path.withCString { out in
				zag_rppairing_start_scoped(host, out, session, scopedPairingCallback)
			}
		}
		if !started { phase = .failed("The pairing engine is unavailable or a previous attempt is still closing.") }
	}

	func cancel() {
		if session != 0 { zag_rppairing_cancel_scoped(session) }
		advertiser.stop()
		phase = .idle
	}

	func deletePairing() {
		try? FileManager.default.removeItem(at: ProbePaths.nativePairing)
		try? FileManager.default.removeItem(at: ProbePaths.support.appendingPathComponent("rppairing-host-identity.bin"))
		pairingExists = false
		phase = .idle
	}

	fileprivate func receive(session: UInt64, code: Int32, message: String) {
		guard session == self.session else { return }
		switch code {
		case 1: phase = .starting
		case 2: startAdvertising(from: message)
		case 3: phase = .connected
		case 4: phase = .pin(message)
		case 5:
			advertiser.stop()
			pairingExists = FileManager.default.fileExists(atPath: ProbePaths.nativePairing.path)
			let name = message.split(separator: "|", omittingEmptySubsequences: false).first.map(String.init) ?? "This device"
			phase = pairingExists ? .paired(name) : .failed("Pairing completed, but credentials were not saved.")
		case -1:
			advertiser.stop()
			phase = .failed(message)
		default: break
		}
	}

	private func startAdvertising(from payload: String) {
		let lines = payload.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
		guard lines.count >= 2, let port = UInt16(lines[0]), port > 0, !lines[1].isEmpty else {
			cancel(); phase = .failed("The pairing engine returned invalid listener metadata."); return
		}
		var txt: [String: String] = [:]
		for line in lines.dropFirst(2) {
			guard let sep = line.firstIndex(of: "=") else { continue }
			let key = String(line[..<sep])
			if !key.isEmpty { txt[key] = String(line[line.index(after: sep)...]) }
		}
		do {
			try advertiser.publish(rustPort: port, identifier: lines[1], txt: txt,
				ready: { [weak self] in if case .starting = self?.phase { self?.phase = .advertising } },
				failure: { [weak self] message in
					guard let self else { return }
					switch self.phase { case .starting, .advertising: self.cancel(); self.phase = .failed(message); default: break }
				})
		} catch {
			cancel(); phase = .failed(error.localizedDescription)
		}
	}

	// MARK: Authenticated probe (needs the device's RemotePairing endpoint)

	func runAuthenticatedProbe() {
		guard !gate2Running, pairingExists else { return }
		gate2Running = true
		gate2Steps = ["Resolving the device's RemotePairing endpoint…"]
		let entries = LocalInterfaces.current()
		let tunnel = LocalInterfaces.localDevTunnel(entries)
		Task {
			let port = await RemotePairingResolver().resolvePort()
			var candidates: [(String, String)] = []
			if let port { candidates.append(("loopback (self-contained, no VPN)", "127.0.0.1:\(port)")) }
			if tunnel != nil, let port { candidates.append(("LocalDevVPN peer 10.7.0.1", "10.7.0.1:\(port)")) }
			if candidates.isEmpty {
				await MainActor.run {
					self.gate2Steps.append(port == nil ? "No loopback _remotepairing._tcp endpoint resolved on-device." : "No endpoint candidates.")
					self.gate2Running = false
				}
				return
			}
			let bundle = Bundle.main.bundleIdentifier ?? "app.zagstore.research.transportprobe"
			for (label, endpoint) in candidates {
				await MainActor.run { self.gate2Steps.append("— Trying \(label): \(endpoint)") }
				Gate2Relay.shared.reset()
				let ok: Bool = endpoint.withCString { ep in
					ProbePaths.nativePairing.path.withCString { pp in
						bundle.withCString { rb in
							zag_gate2_probe(ep, pp, rb, gate2Callback)
						}
					}
				}
				if !ok { await MainActor.run { self.gate2Steps.append("  could not start") }; continue }
				let steps = await Gate2Relay.shared.drain()
				await MainActor.run { self.gate2Steps.append(contentsOf: steps.map { "  \($0)" }) }
			}
			await MainActor.run { self.gate2Running = false }
		}
	}

	var report: String {
		"Native pairing phase: \(phase)\nCredentials present: \(pairingExists)\nLocalDevVPN tunnel at pairing time: \(vpnPresent)\n\nAuthenticated RemotePairing probe:\n" + gate2Steps.joined(separator: "\n")
	}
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
	private func isTerminal() -> Bool { lock.lock(); defer { lock.unlock() }; return terminal }
	private func snapshot() -> [String] { lock.lock(); defer { lock.unlock() }; return steps }
	func drain() async -> [String] {
		// Wait up to ~20s for a terminal step, polling the shared buffer.
		for _ in 0..<200 {
			if isTerminal() { break }
			try? await Task.sleep(nanoseconds: 100_000_000)
		}
		return snapshot()
	}
	private func label(_ code: Int32) -> String {
		switch code {
		case 101: return "starting"; case 102: return "service reached"; case 103: return "pair-verify"
		case 104: return "credentials verified"; case 105: return "TLS-PSK tunnel"; case 106: return "RSD handshake"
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
				"Zag Transport Probe report",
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
	@State private var importing = false

	var body: some View {
		NavigationStack {
			List {
				nativePairingSection
				Section {
					Label(model.pairingImported ? "Legacy record imported" : "No imported record", systemImage: model.pairingImported ? "checkmark.seal" : "seal")
					Button("Import Existing Pairing Record…") { importing = true }
					if model.pairingImported {
						Button("Delete Imported Copy", role: .destructive) { model.deletePairing() }
					}
				} header: {
					Text("Imported pairing (iOS 16 legacy)")
				} footer: {
					Text("For the legacy lockdown path, import the same pairing file Zag Store uses. On iOS 17+, create pairing above instead.")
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
			.navigationTitle("Transport Probe")
			.fileImporter(isPresented: $importing, allowedContentTypes: [.propertyList, .xml, .data]) { result in
				if case .success(let url) = result { model.importPairing(url) }
			}
			.alert(model.message ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
				Button("OK", role: .cancel) {}
			}
		}
	}

	@ViewBuilder private var nativePairingSection: some View {
		Section {
			switch pairing.phase {
			case .idle:
				Label(pairing.pairingExists ? "RemotePairing credentials present" : "No native credentials", systemImage: pairing.pairingExists ? "checkmark.seal.fill" : "seal")
			case .starting: Text("Starting the pairing host…")
			case .advertising: Text("Waiting for this device to connect. Open Settings ▸ General ▸ VPN & Device Management (Developer Mode pairing).")
			case .connected: Text("Device connected. A code will appear.")
			case .pin(let code): Text("Enter this code on the device: \(code)").font(.title3.monospacedDigit().bold())
			case .paired(let name): Label("Paired with \(name)", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
			case .failed(let why): Label(why, systemImage: "xmark.octagon").foregroundStyle(.red)
			}
			if pairing.isRunning {
				Button("Cancel Pairing", role: .destructive) { pairing.cancel() }
			} else {
				Button("Create Pairing on This Device") { pairing.start() }
				if pairing.pairingExists {
					Button(pairing.gate2Running ? "Running authenticated probe…" : "Run Authenticated RemotePairing Probe") { pairing.runAuthenticatedProbe() }
						.disabled(pairing.gate2Running)
					Button("Delete Native Credentials", role: .destructive) { pairing.deletePairing() }
				}
			}
			ForEach(pairing.gate2Steps, id: \.self) { Text($0).font(.caption.monospaced()) }
		} header: {
			Text("Native pairing (iOS 17+, reused from Zag Store)")
		} footer: {
			Text("Creates credentials on-device with no VPN: this app advertises a pairable host on loopback and the device connects in. The separate authenticated probe afterwards connects out to the device's RemotePairing endpoint — that step is where a tunnel may be required.")
		}
	}
}

@main
struct TransportProbeApp: App {
	var body: some Scene { WindowGroup { ProbeView() } }
}
