// Zag Transport Probe: research-only diagnostic, separate app identity.
// Runs the Rust probe against the device's own lockdown service on several
// local addresses and shows which stage first fails on each.

import SwiftUI
import UniformTypeIdentifiers
import Network

struct ProbeTarget: Encodable {
	let label: String
	let addr: String
	var scope_id: UInt32? = nil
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

@MainActor
final class ProbeModel: ObservableObject {
	@Published var pairingImported = false
	@Published var running = false
	@Published var afcWrite = true
	@Published var throughput = false
	@Published var report = ""
	@Published var summary: [String] = []
	@Published var message: String?

	private var pairingURL: URL {
		let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
		try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		return dir.appendingPathComponent("pairing.plist")
	}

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
	@State private var importing = false

	var body: some View {
		NavigationStack {
			List {
				Section {
					Label(model.pairingImported ? "Pairing record imported" : "No pairing record", systemImage: model.pairingImported ? "checkmark.seal" : "seal")
					Button("Import Existing Pairing Record…") { importing = true }
					if model.pairingImported {
						Button("Delete Imported Copy", role: .destructive) { model.deletePairing() }
					}
				} header: {
					Text("Pairing")
				} footer: {
					Text("Reuses your existing lockdown pairing file. Nothing is paired, replaced or sent anywhere. Without it, only the unauthenticated stages run.")
				}
				Section {
					Toggle("Temporary staging file test", isOn: $model.afcWrite)
					Toggle("Transfer speed test (32 MiB, temporary)", isOn: $model.throughput)
						.disabled(!model.afcWrite)
					Button(model.running ? "Running…" : "Run Probe") { model.run() }
						.disabled(model.running)
				} footer: {
					Text("The staging test writes 64 bytes to /PublicStaging, reads them back, deletes the file and verifies it is gone. The optional speed test writes one 32 MiB temporary file the same way and removes it. No apps or profiles are changed.")
				}
				if !model.summary.isEmpty {
					Section("Result") {
						ForEach(model.summary, id: \.self) { Text($0).font(.footnote) }
						Button("Copy Full Report") { UIPasteboard.general.string = model.report }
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
}

@main
struct TransportProbeApp: App {
	var body: some Scene { WindowGroup { ProbeView() } }
}
