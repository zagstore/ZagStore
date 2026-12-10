// Zag Transport Lab: research-only app with its own bundle identity.
// WireGuard-compatible loopback endpoint, authenticated validation through
// Zag Store's own device core, self-update lifecycle and transfer benchmark.
// It never signs, never talks to Apple, never pairs, and only installs the
// disposable bench payload or itself.

import SwiftUI
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins

// MARK: - Constants

enum Lab {
	static let peer = "10.7.0.1"
	static let wireGuardClientAddress = "10.7.1.1"
	static var isModern: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 17 }
	static var bundleID: String { Bundle.main.bundleIdentifier ?? "" }
	static var support: URL {
		let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
		try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
		return url
	}
	static var pairingURL: URL { support.appendingPathComponent("pairing.plist") }
	static var journalURL: URL { support.appendingPathComponent("journal.log") }
	static var markerURL: URL { support.appendingPathComponent("self-update-marker.json") }
}

// MARK: - Rust bridge

func rustString(_ pointer: UnsafeMutablePointer<CChar>?) -> String {
	guard let pointer else { return "" }
	defer { zag_lab_string_free(pointer) }
	return String(cString: pointer)
}

func rustJSON(_ pointer: UnsafeMutablePointer<CChar>?) -> [String: Any] {
	let text = rustString(pointer)
	return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? ["raw": text]
}

func jsonString(_ object: [String: Any]) -> String {
	String(data: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), encoding: .utf8) ?? "{}"
}

/// Append-only journal, flushed per line: self-update terminates the process
/// mid-operation, so the last events must already be on disk.
enum Journal {
	private static let lock = NSLock()
	static func write(_ line: String) {
		let stamp = ISO8601DateFormatter.lab.string(from: Date())
		let entry = "\(stamp) \(line)\n"
		lock.lock(); defer { lock.unlock() }
		if !FileManager.default.fileExists(atPath: Lab.journalURL.path) {
			FileManager.default.createFile(atPath: Lab.journalURL.path, contents: nil)
		}
		guard let handle = try? FileHandle(forWritingTo: Lab.journalURL) else { return }
		defer { try? handle.close() }
		_ = try? handle.seekToEnd()
		try? handle.write(contentsOf: Data(entry.utf8))
		try? handle.synchronize()
	}
	static func read() -> String { (try? String(contentsOf: Lab.journalURL)) ?? "" }
}

extension ISO8601DateFormatter {
	static let lab: ISO8601DateFormatter = {
		let f = ISO8601DateFormatter()
		f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
		return f
	}()
}

/// One device operation at a time; C callbacks land here.
final class LabEvents: @unchecked Sendable {
	static let shared = LabEvents()
	private let lock = NSLock()
	private var terminal: Set<Int32> = []
	private var continuation: CheckedContinuation<(Int32, String, [(Int32, String, TimeInterval)]), Never>?
	private var events: [(Int32, String, TimeInterval)] = []
	private var started = Date()
	var onEvent: ((Int32, String) -> Void)?

	func begin(terminal: Set<Int32>) async -> (Int32, String, [(Int32, String, TimeInterval)]) {
		await withCheckedContinuation { c in
			lock.lock()
			self.terminal = terminal
			self.continuation = c
			self.events = []
			self.started = Date()
			lock.unlock()
		}
	}

	func prepare(terminal: Set<Int32>) {
		lock.lock(); self.terminal = terminal; self.events = []; self.started = Date(); lock.unlock()
	}

	func receive(_ code: Int32, _ message: String) {
		Journal.write("event \(code) \(LabRedact.text(message))")
		lock.lock()
		events.append((code, message, Date().timeIntervalSince(started)))
		let done = terminal.contains(code) || code < 0
		let c = done ? continuation : nil
		if done { continuation = nil }
		let snapshot = events
		lock.unlock()
		DispatchQueue.main.async { self.onEvent?(code, message) }
		c?.resume(returning: (code, message, snapshot))
	}

	func snapshot() -> [(Int32, String, TimeInterval)] { lock.lock(); defer { lock.unlock() }; return events }
}

let labCallback: ZagLabCallback = { code, message in
	LabEvents.shared.receive(code, message.map { String(cString: $0) } ?? "")
}

enum LabRedact {
	/// Removes long hex runs (identifiers, keys) and non-research IP literals.
	static func text(_ input: String) -> String {
		var s = input.replacingOccurrences(of: "[0-9A-Fa-f]{16,}(-[0-9A-Fa-f]{4,})*", with: "[id]", options: .regularExpression)
		s = s.replacingOccurrences(of: "\\b(?!10\\.7\\.|127\\.0\\.0\\.1)\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}\\b", with: "[addr]", options: .regularExpression)
		return s
	}
}

// MARK: - Keychain

enum LabKeychain {
	static func set(_ value: String, for key: String) {
		let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "zag.transport.lab", kSecAttrAccount as String: key]
		SecItemDelete(base as CFDictionary)
		var add = base
		add[kSecValueData as String] = Data(value.utf8)
		add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
		SecItemAdd(add as CFDictionary, nil)
	}
	static func get(_ key: String) -> String? {
		let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "zag.transport.lab", kSecAttrAccount as String: key, kSecReturnData as String: true]
		var out: CFTypeRef?
		guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
		return String(data: data, encoding: .utf8)
	}
	static func delete(_ key: String) {
		SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "zag.transport.lab", kSecAttrAccount as String: key] as CFDictionary)
	}
}

// MARK: - Model

enum LabTransport: String, CaseIterable, Identifiable {
	case localDevVPN = "LocalDevVPN"
	case wireGuard = "WireGuard (in-app endpoint)"
	var id: String { rawValue }
}

@MainActor
final class LabModel: ObservableObject {
	@Published var transport: LabTransport = LabTransport(rawValue: UserDefaults.standard.string(forKey: "transport") ?? "") ?? .wireGuard {
		didSet { UserDefaults.standard.set(transport.rawValue, forKey: "transport"); applyTransport() }
	}
	@Published var pairingImported = FileManager.default.fileExists(atPath: Lab.pairingURL.path)
	@Published var keysExist = LabKeychain.get("endpointPrivate") != nil
	@Published var clientKeyPending = LabKeychain.get("clientPrivate") != nil
	@Published var stats: [String: Any] = [:]
	@Published var busy: String?
	@Published var results: [String] = []
	@Published var selfUpdateOutcome: String?
	@Published var benchExport: URL?
	@Published var benchSummary: [String] = []
	@Published var holdBackgroundAssertion = true
	@Published var message: String?
	private var statsTimer: Timer?
	private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

	init() {
		zag_lab_set_bundle_id(Lab.bundleID)
		Journal.write("launch build=\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") iOS=\(UIDevice.current.systemVersion) transport=\(transport.rawValue)")
		applyTransport()
		checkSelfUpdateMarker()
		statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
			Task { @MainActor in self?.refreshStats() }
		}
	}

	var port: UInt16 {
		if let stored = UserDefaults.standard.object(forKey: "wgPort") as? Int { return UInt16(stored) }
		let chosen = Int.random(in: 49_152...65_000)
		UserDefaults.standard.set(chosen, forKey: "wgPort")
		return UInt16(chosen)
	}

	func applyTransport() {
		guard transport == .wireGuard, let priv = LabKeychain.get("endpointPrivate"), let pub = LabKeychain.get("clientPublic") else {
			zag_wg_stop()
			return
		}
		let config: [String: Any] = ["port": Int(port), "endpoint_private": priv, "client_public": pub, "preshared": LabKeychain.get("preshared") ?? "", "client_address": Lab.wireGuardClientAddress, "peer_address": Lab.peer]
		let result = rustJSON(zag_wg_start(jsonString(config)))
		Journal.write("wg start \((result["ok"] as? Bool) == true ? "ok" : "failed \(result["error"] ?? "")") port=\(port)")
	}

	func refreshStats() { stats = rustJSON(zag_wg_stats()) }

	func scenePhaseChanged(_ phase: ScenePhase) {
		Journal.write("scene \(phase) endpoint=\(stats["running"] as? Bool == true ? "running" : "stopped") reflected=\(stats["packets_reflected"] ?? 0)")
		if phase == .active { applyTransport() }
	}

	// MARK: Keys and configuration

	func generateKeys() {
		let keys = rustJSON(zag_wg_generate_keys())
		guard let ep = keys["endpoint_private"] as? String, let epub = keys["endpoint_public"] as? String,
			  let cp = keys["client_private"] as? String, let cpub = keys["client_public"] as? String, let psk = keys["preshared"] as? String else { return }
		LabKeychain.set(ep, for: "endpointPrivate"); LabKeychain.set(epub, for: "endpointPublic")
		LabKeychain.set(cpub, for: "clientPublic"); LabKeychain.set(psk, for: "preshared")
		LabKeychain.set(cp, for: "clientPrivate")
		keysExist = true; clientKeyPending = true
		Journal.write("wg keys generated on device (new installation keys)")
		zag_wg_stop(); applyTransport()
	}

	var wireGuardConfig: String? {
		guard let cp = LabKeychain.get("clientPrivate"), let epub = LabKeychain.get("endpointPublic"), let psk = LabKeychain.get("preshared") else { return nil }
		return """
		[Interface]
		PrivateKey = \(cp)
		Address = \(Lab.wireGuardClientAddress)/32

		[Peer]
		PublicKey = \(epub)
		PresharedKey = \(psk)
		AllowedIPs = \(Lab.peer)/32
		Endpoint = 127.0.0.1:\(port)
		"""
	}

	/// After WireGuard has imported the configuration, the client private key
	/// is no longer needed here.
	func forgetClientKey() {
		LabKeychain.delete("clientPrivate")
		clientKeyPending = false
		Journal.write("wg client private key deleted from the lab")
	}

	// MARK: Pairing

	func importPairing(_ url: URL) {
		let scoped = url.startAccessingSecurityScopedResource()
		defer { if scoped { url.stopAccessingSecurityScopedResource() } }
		guard let data = try? Data(contentsOf: url), (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any] else {
			message = "That file is not a pairing record."; return
		}
		try? data.write(to: Lab.pairingURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
		var values = URLResourceValues(); values.isExcludedFromBackup = true
		var target = Lab.pairingURL; try? target.setResourceValues(values)
		pairingImported = true
		Journal.write("pairing record copy imported (\(Lab.isModern ? "RemotePairing" : "lockdown"))")
	}

	// MARK: Background assertion

	private func holdAssertion(_ reason: String) {
		guard holdBackgroundAssertion, backgroundTask == .invalid else { return }
		backgroundTask = UIApplication.shared.beginBackgroundTask(withName: reason) { [weak self] in
			Journal.write("background assertion expired")
			Task { @MainActor in self?.releaseAssertion() }
		}
	}
	private func releaseAssertion() {
		if backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(backgroundTask); backgroundTask = .invalid }
	}

	private func record(_ line: String) {
		let clean = LabRedact.text(line)
		results.insert("\(ISO8601DateFormatter.lab.string(from: Date()).suffix(13)) \(clean)", at: 0)
		Journal.write("result \(clean)")
	}

	// MARK: Validation

	func verify() async {
		guard pairingImported else { message = "Import the existing pairing record first."; return }
		busy = "Verifying"; defer { busy = nil }
		holdAssertion("verify"); defer { releaseAssertion() }
		let started = Date()
		if Lab.isModern {
			let waiter = Task.detached { await LabEvents.shared.begin(terminal: [113]) }
			try? await Task.sleep(nanoseconds: 50_000_000)
			guard zag_gate2_probe(Lab.peer, Lab.pairingURL.path, Lab.bundleID, labCallback) else { record("verify: could not start"); return }
			let (code, msg, events) = await waiter.value
			let stages = events.map { "\($0.0)@\(Int($0.2 * 1000))ms" }.joined(separator: " ")
			record("verify [\(transport.rawValue)] \(code == 113 ? "PASS" : "FAIL: \(msg)") in \(Int(Date().timeIntervalSince(started) * 1000)) ms; stages \(stages)")
			if let inventory = events.first(where: { $0.0 == 109 }) { record("inventory \(inventory.1.split(separator: "|").first ?? "?") user apps") }
		} else {
			let request = jsonString(["peer": Lab.peer, "pairing_path": Lab.pairingURL.path, "afc_write": true])
			let result = await Task.detached { rustJSON(zag_lab_legacy_verify(request)) }.value
			let stages = (result["stages"] as? [[Any]] ?? []).map { s in "\(s[0]) \((s[1] as? Bool) == true ? "ok" : "FAIL") \(s[2])ms \(s[3])" }
			record("verify [\(transport.rawValue)] " + stages.joined(separator: "; "))
		}
	}

	func profileRoundTrip() async {
		guard pairingImported, let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let bytes = try? Data(contentsOf: profile) else {
			message = "Pairing record or embedded profile missing."; return
		}
		busy = "Installing profile"; defer { busy = nil }
		holdAssertion("profile"); defer { releaseAssertion() }
		let started = Date()
		if Lab.isModern {
			let work = FileManager.default.temporaryDirectory.appendingPathComponent("profiles-\(UUID().uuidString)")
			let input = work.appendingPathComponent("in"), output = work.appendingPathComponent("out")
			try? FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
			try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
			try? bytes.write(to: input.appendingPathComponent("lab.mobileprovision"))
			let waiter = Task.detached { await LabEvents.shared.begin(terminal: [603]) }
			try? await Task.sleep(nanoseconds: 50_000_000)
			guard zag_install_profiles(Lab.peer, Lab.pairingURL.path, output.path, input.path, labCallback) else { record("profile: could not start"); return }
			let (code, msg, _) = await waiter.value
			let readBack = (try? FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)) ?? []
			let present = readBack.contains { (try? Data(contentsOf: $0)) == bytes }
			record("profile install+readback [\(transport.rawValue)] \(code == 603 && present ? "PASS" : "FAIL \(msg)"): \(readBack.count) profiles read back, own profile present=\(present), \(Int(Date().timeIntervalSince(started) * 1000)) ms")
			try? FileManager.default.removeItem(at: work)
		} else {
			let request = jsonString(["peer": Lab.peer, "pairing_path": Lab.pairingURL.path, "profile_path": profile.path])
			let result = await Task.detached { rustJSON(zag_lab_legacy_profile(request)) }.value
			record("profile install+readback [\(transport.rawValue)] \((result["ok"] as? Bool) == true ? "PASS \(result["result"] ?? "")" : "FAIL \(result["error"] ?? "")")")
		}
	}

	// MARK: Self-update

	func selfUpdate() async {
		guard pairingImported else { message = "Import the existing pairing record first."; return }
		busy = "Self-update"
		let ipa = FileManager.default.temporaryDirectory.appendingPathComponent("lab-self.ipa")
		let package = rustJSON(zag_lab_package(jsonString(["app_dir": Bundle.main.bundlePath, "out": ipa.path, "level": 0])))
		guard (package["ok"] as? Bool) == true else { record("self-update packaging failed: \(package["error"] ?? "")"); busy = nil; return }
		let marker: [String: Any] = ["started": Date().timeIntervalSince1970, "transport": transport.rawValue, "assertion": holdBackgroundAssertion, "launches": UserDefaults.standard.integer(forKey: "launches")]
		try? JSONSerialization.data(withJSONObject: marker).write(to: Lab.markerURL, options: .atomic)
		Journal.write("self-update start transport=\(transport.rawValue) assertion=\(holdBackgroundAssertion) bytes=\(package["bytes"] ?? 0)")
		holdAssertion("self-update")
		if Lab.isModern {
			// Zag Store's own production self-update path (zag_gate4_install),
			// pointed at this app's bundle ID.
			let waiter = Task.detached { await LabEvents.shared.begin(terminal: [207, 211]) }
			try? await Task.sleep(nanoseconds: 50_000_000)
			guard zag_gate4_install(Lab.peer, Lab.pairingURL.path, ipa.path, labCallback) else { record("self-update could not start"); busy = nil; releaseAssertion(); return }
			let (code, msg, _) = await waiter.value
			Journal.write("self-update reached \(code) \(LabRedact.text(msg)); releasing assertion and waiting for iOS")
		} else {
			LabEvents.shared.prepare(terminal: [211])
			let request = jsonString(["modern": false, "peer": Lab.peer, "pairing_path": Lab.pairingURL.path, "ipa_path": ipa.path, "self_update": true])
			let result = await Task.detached { rustJSON(zag_lab_stage_upgrade(request, labCallback)) }.value
			Journal.write("self-update call returned \(LabRedact.text(jsonString(result)))")
		}
		releaseAssertion()
		busy = "Waiting for iOS to replace the app"
	}

	func checkSelfUpdateMarker() {
		let launches = UserDefaults.standard.integer(forKey: "launches") + 1
		UserDefaults.standard.set(launches, forKey: "launches")
		guard let data = try? Data(contentsOf: Lab.markerURL), let marker = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
		try? FileManager.default.removeItem(at: Lab.markerURL)
		let elapsed = Date().timeIntervalSince1970 - ((marker["started"] as? Double) ?? 0)
		let lastEvents = Journal.read().split(separator: "\n").filter { $0.contains(" event 2") }.suffix(4).map { String($0.split(separator: " ").dropFirst().joined(separator: " ")) }
		let outcome = "self-update: relaunched \(Int(elapsed)) s after start (launch \(launches)); container and pairing copy preserved=\(FileManager.default.fileExists(atPath: Lab.pairingURL.path)); transport=\(marker["transport"] ?? "?"); last events before termination: \(lastEvents.joined(separator: " | "))"
		selfUpdateOutcome = outcome
		Journal.write(outcome)
		// Recovery: readiness must come back without user action.
		Task { @MainActor in
			try? await Task.sleep(nanoseconds: 1_500_000_000)
			let start = Date()
			await verify()
			record("post-update readiness re-verified \(Int(Date().timeIntervalSince(start) * 1000)) ms after relaunch check")
		}
	}

	// MARK: Benchmark

	func runBench() async {
		guard pairingImported, let export = benchExport else { message = "Import the pairing record and the bench payload export first."; return }
		busy = "Benchmark"; defer { busy = nil }
		holdAssertion("bench"); defer { releaseAssertion() }
		benchSummary = []
		let work = FileManager.default.temporaryDirectory.appendingPathComponent("bench")
		try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
		LabEvents.shared.prepare(terminal: [])
		LabEvents.shared.onEvent = { [weak self] code, text in
			guard code == 702, let data = text.data(using: .utf8), let run = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
			Task { @MainActor in self?.benchSummary.append(Self.describe(run)) }
		}
		defer { LabEvents.shared.onEvent = nil }
		let request = jsonString(["export_zip": export.path, "work_dir": work.path, "modern": Lab.isModern, "peer": Lab.peer, "pairing_path": Lab.pairingURL.path])
		let result = await Task.detached { rustJSON(zag_lab_bench(request, labCallback)) }.value
		if let report = result["report"] { record("bench report " + jsonString(["report": report])) } else { record("bench failed: \(result["error"] ?? "")") }
		try? FileManager.default.removeItem(at: work)
	}

	func cleanupStaging() async {
		guard pairingImported else { message = "Import the existing pairing record first."; return }
		busy = "Removing leftover lab files"; defer { busy = nil }
		let request = jsonString(["modern": Lab.isModern, "peer": Lab.peer, "pairing_path": Lab.pairingURL.path])
		let result = await Task.detached { rustJSON(zag_lab_cleanup_staging(request)) }.value
		record("staging cleanup: \((result["ok"] as? Bool) == true ? "removed \(result["removed"] ?? 0), remaining \(result["remaining"] ?? 0)" : "FAILED \(result["error"] ?? "")")")
	}

	nonisolated static func describe(_ run: [String: Any]) -> String {
		if let error = run["error"] as? String { return "L\(run["level"] ?? "?") R\(run["round"] ?? "?"): FAILED \(LabRedact.text(error))" }
		let mb = Double(run["archive_bytes"] as? Int ?? 0) / 1_048_576
		return String(format: "L%@ R%@: pkg %@ ms · %.1f MiB · connect %@ · transfer %@ · install %@ · total %@ ms · cleanup %@",
					  "\(run["level"] ?? "?")", "\(run["round"] ?? "?")", "\(run["package_ms"] ?? 0)", mb, "\(run["connect_ms"] ?? 0)",
					  "\(run["transfer_ms"] ?? 0)", "\(run["install_ms"] ?? 0)", "\(run["total_ms"] ?? 0)", (run["staged_cleanup_verified"] as? Bool) == true ? "✓" : "✗")
	}

	func importBenchExport(_ url: URL) {
		let scoped = url.startAccessingSecurityScopedResource()
		defer { if scoped { url.stopAccessingSecurityScopedResource() } }
		let target = Lab.support.appendingPathComponent("bench-export.zip")
		try? FileManager.default.removeItem(at: target)
		do { try FileManager.default.copyItem(at: url, to: target); benchExport = target } catch { message = "Import failed: \(error.localizedDescription)" }
	}

	var report: String {
		"Zag Transport Lab report\niOS \(UIDevice.current.systemVersion) · \(Lab.isModern ? "RemotePairing" : "lockdown") · transport \(transport.rawValue)\n\nResults\n" + results.joined(separator: "\n")
			+ "\n\nBenchmark\n" + benchSummary.joined(separator: "\n") + "\n\nJournal\n" + LabRedact.text(Journal.read())
	}
}

// MARK: - Views

struct LabView: View {
	@StateObject private var model = LabModel()
	@Environment(\.scenePhase) private var scenePhase
	@State private var importingPairing = false
	@State private var importingBench = false
	@State private var sharing: [Any]?
	@State private var showQR = false
	@State private var confirmSelfUpdate = false

	var body: some View {
		NavigationStack {
			List {
				Section {
					LabeledContent("Device path", value: Lab.isModern ? "RemotePairing (iOS 17+)" : "Lockdown (iOS 16)")
					Label(model.pairingImported ? "Pairing record copy imported" : "No pairing record", systemImage: model.pairingImported ? "checkmark.seal" : "seal")
					Button("Import Existing Pairing Record…") { importingPairing = true }
				} header: { Text("Pairing") } footer: {
					Text(Lab.isModern ? "Use Zag Store → RPPairing Diagnostics → Export Pairing File. The lab never pairs or replaces a pairing." : "Use the same lockdown pairing file Zag Store uses. The lab never pairs or replaces a pairing.")
				}

				Section("Transport") {
					Picker("Provider", selection: $model.transport) {
						ForEach(LabTransport.allCases) { Text($0.rawValue).tag($0) }
					}
					LabeledContent("Peer", value: Lab.peer)
					if model.transport == .wireGuard {
						if !model.keysExist {
							Button("Generate Keys for This Installation") { model.generateKeys() }
						} else {
							if model.clientKeyPending, let config = model.wireGuardConfig {
								Button("Share Configuration with WireGuard…") {
									let url = FileManager.default.temporaryDirectory.appendingPathComponent("ZagTransportLab.conf")
									try? config.write(to: url, atomically: true, encoding: .utf8)
									sharing = [url]
								}
								Button("Show Configuration QR Code") { showQR = true }
								Button("WireGuard Imported It: Forget Client Key", role: .destructive) { model.forgetClientKey() }
							}
							Button("Regenerate Keys (Re-import Needed)", role: .destructive) { model.generateKeys() }
							endpointStats
						}
					}
				}

				Section {
					Button("Verify Readiness (Identity, Inventory, AFC)") { Task { await model.verify() } }
					Button("Profile Install + Readback (Renewal Path)") { Task { await model.profileRoundTrip() } }
					Toggle("Hold background assertion during operations", isOn: $model.holdBackgroundAssertion)
					Button("Self-Update This Lab App…") { confirmSelfUpdate = true }
					if let outcome = model.selfUpdateOutcome { Text(outcome).font(.footnote) }
				} header: { Text("Validation") } footer: {
					Text("Self-update reinstalls this lab's own signed bundle through the selected transport; iOS terminates the lab while the endpoint runs inside it. On relaunch it records the outcome and re-verifies readiness automatically.")
				}

				Section {
					Button(model.benchExport == nil ? "Import Bench Payload Export…" : "Bench payload export imported ✓") { importingBench = true }
					Button("Run Benchmark (levels 6, 1, 0 × 3 rounds)") { Task { await model.runBench() } }
						.disabled(model.benchExport == nil)
					ForEach(model.benchSummary, id: \.self) { Text($0).font(.caption.monospaced()) }
				} header: { Text("Transfer Benchmark") } footer: {
					Text("Upgrades only the disposable Zag Bench Payload app, nine times, with identical content at each compression level.")
				}

				Section("Results") {
					Button("Copy Report") { UIPasteboard.general.string = model.report }
					Button("Remove Leftover Lab Files from Staging") { Task { await model.cleanupStaging() } }
					ForEach(model.results, id: \.self) { Text($0).font(.caption) }
				}
			}
			.navigationTitle("Transport Lab")
			.overlay(alignment: .bottom) {
				if let busy = model.busy { Text(busy + "…").padding(8).background(.thinMaterial, in: Capsule()).padding() }
			}
			.fileImporter(isPresented: $importingPairing, allowedContentTypes: [.propertyList, .xml, .data]) { r in if case .success(let u) = r { model.importPairing(u) } }
			.sheet(isPresented: Binding(get: { sharing != nil }, set: { if !$0 { sharing = nil } })) { ShareSheet(items: sharing ?? []) }
			.sheet(isPresented: $showQR) { QRView(text: model.wireGuardConfig ?? "") }
			.confirmationDialog("Self-update the lab?", isPresented: $confirmSelfUpdate) {
				Button("Reinstall This Lab Now") { Task { await model.selfUpdate() } }
			} message: { Text("iOS will close the lab. Reopen it afterwards; the result is recorded automatically.") }
			.alert(model.message ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) { Button("OK", role: .cancel) {} }
			.onChange(of: scenePhase) { model.scenePhaseChanged($0) }
		}
		.fileImporter(isPresented: $importingBench, allowedContentTypes: [.zip, .data]) { r in if case .success(let u) = r { model.importBenchExport(u) } }
	}

	private var endpointStats: some View {
		let s = model.stats
		return VStack(alignment: .leading, spacing: 2) {
			Text(verbatim: "Endpoint \((s["running"] as? Bool) == true ? "running" : "stopped") on 127.0.0.1:\(s["port"].map { "\($0)" } ?? "-")")
			Text(verbatim: "Handshake: \(s["seconds_since_handshake"].map { "\($0) s ago" } ?? "none yet")")
			Text(verbatim: "Reflected \(s["packets_reflected"].map { "\($0)" } ?? "0") packets · dropped \(s["packets_dropped_filter"].map { "\($0)" } ?? "0") · errors \(s["decapsulate_errors"].map { "\($0)" } ?? "0")")
		}.font(.caption.monospaced())
	}
}

struct ShareSheet: UIViewControllerRepresentable {
	let items: [Any]
	func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
	func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct QRView: View {
	let text: String
	var body: some View {
		let filter = CIFilter.qrCodeGenerator()
		filter.message = Data(text.utf8)
		let image = filter.outputImage.flatMap { CIContext().createCGImage($0.transformed(by: CGAffineTransform(scaleX: 10, y: 10)), from: $0.extent.applying(CGAffineTransform(scaleX: 10, y: 10))) }
		return VStack(spacing: 16) {
			if let image { Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit().padding() }
			Text("Scan in WireGuard → Add a tunnel → Create from QR code. Contains this installation's client key; do not share it.").font(.footnote).padding()
		}
	}
}

@main
struct TransportLabApp: App {
	var body: some Scene { WindowGroup { LabView() } }
}
