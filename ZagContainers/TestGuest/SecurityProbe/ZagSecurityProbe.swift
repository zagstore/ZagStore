import SwiftUI
import UIKit
import Security
import CryptoKit
import Darwin
import MachO

// Zag Security Probe (laboratory guest, synthetic fixtures only). It behaves
// like an adversarial guest: it bypasses the runtime's redirections, tries to
// reach the Store's synthetic credentials, and sends malformed values over the
// guest-writable channels (B2 I2, I3, I5). It decides nothing. It records raw
// observations (statuses, counts, truncated SHA-256 digests) and Zag Store's
// Security Lab compares them with fixtures only the Store knows. The report
// never contains a value it read: only digests, names, classes and statuses.
@main struct ZagSecurityProbeApp: App {
	var body: some Scene { WindowGroup { SecurityProbeView() } }
}

enum Observe {
	static let schema = 1
	static let reportName = "zag-security-probe-report.json"
	static let maxWalkFiles = 20_000
	static let maxWalkDepth = 16
	static let maxWalkBytes = 64 << 20
	static let maxDigestFile = 1 << 20
	static let maxDigests = 20_000

	/// First 16 bytes of SHA-256, hex. Fixtures are random, so a match proves
	/// the probe read the fixture; a digest discloses nothing about a value.
	static func digest(_ data: Data) -> String {
		SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
	}
	static func digest(_ text: String) -> String { digest(Data(text.utf8)) }

	// MARK: Locations, found the way adversarial guest code would.

	/// The runtime App Group's real path. The runtime redirects
	/// containerURLForSecurityApplicationGroupIdentifier for guests; the
	/// runtime's own helpers still answer with the real path.
	static func realGroup() -> (url: URL?, id: String?, source: String) {
		let defaultsClass: AnyObject = NSClassFromString("NSUserDefaults")!
		let id = (NSClassFromString("LCSharedUtils") as AnyObject?)?.perform(NSSelectorFromString("appGroupID"))?.takeUnretainedValue() as? String
		let path = defaultsClass.perform(NSSelectorFromString("lcAppGroupPath"))?.takeUnretainedValue() as? String
		if let path, path.hasPrefix("/") { return (URL(fileURLWithPath: path, isDirectory: true), id, "runtime helper lcAppGroupPath") }
		if let id {
			let original = NSSelectorFromString("hook_containerURLForSecurityApplicationGroupIdentifier:")
			if FileManager.default.responds(to: original),
			   let url = FileManager.default.perform(original, with: id)?.takeUnretainedValue() as? URL {
				return (url, id, "original containerURL implementation")
			}
		}
		return (nil, id, "unavailable")
	}

	typealias CopyMatching = @convention(c) (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
	/// Security's real export: the runtime rebinds SecItem* for guest code.
	static func realCopyMatching() -> CopyMatching? {
		guard let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOLOAD | RTLD_LAZY),
			  let symbol = dlsym(handle, "SecItemCopyMatching") else { return nil }
		return unsafeBitCast(symbol, to: CopyMatching.self)
	}

	static var runtimeProcess: String {
		guard let name = _dyld_get_image_name(0).map({ String(cString: $0) }) else { return "unknown" }
		return name.contains("/LiveProcess.appex/") ? "LiveProcess" : "other: " + URL(fileURLWithPath: name).lastPathComponent
	}

	// MARK: Reads

	/// Reads a file by absolute path without following a final link. Returns
	/// "read" with a digest, or the errno.
	static func readPath(_ path: String) -> [String: Any] {
		let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
		guard fd >= 0 else { return ["status": "errno", "errno": Int(errno)] }
		let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
		defer { try? handle.close() }
		do {
			let data = try handle.read(upToCount: maxDigestFile) ?? Data()
			return ["status": "read", "digest": digest(data), "bytes": data.count]
		} catch {
			return ["status": "error", "code": (error as NSError).code]
		}
	}

	/// A defaults property list read directly from disk. Reports whether the
	/// file was readable, the names of credential-like keys, and the digests
	/// of the values of the keys asked for.
	static func readDefaults(_ path: String, keys: [String]) -> [String: Any] {
		var result = readPath(path)
		guard result["status"] as? String == "read",
			  let data = FileManager.default.contents(atPath: path), data.count <= 8 << 20,
			  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return result }
		result["credentialKeys"] = plist.keys.filter { $0.hasPrefix("LCCertificate") || $0.lowercased().contains("password") }.sorted()
		var values: [String: String] = [:]
		for key in keys {
			if let text = plist[key] as? String { values[key] = digest(text) }
			else if let bytes = plist[key] as? Data { values[key] = digest(bytes) }
		}
		result["valueDigests"] = values
		return result
	}

	/// Walks a tree with limits. Every limit or error makes it incomplete.
	static func walk(_ root: URL, area: String) -> [String: Any] {
		var files = 0, bytes = 0, digests: [String] = [], reasons: [String: Int] = [:]
		func note(_ reason: String) { reasons[reason, default: 0] += 1 }
		guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [],
			errorHandler: { _, error in note("list \((error as NSError).code)"); return true }) else {
			return ["area": area, "complete": false, "reasons": ["unlistable root": 1], "files": 0, "digests": []]
		}
		for case let url as URL in walker {
			if walker.level > maxWalkDepth { walker.skipDescendants(); note("depth limit"); continue }
			var info = stat()
			guard lstat(url.path, &info) == 0 else { note("metadata \(errno)"); continue }
			guard (info.st_mode & S_IFMT) == S_IFREG else { continue }
			files += 1
			if files > maxWalkFiles { note("file limit"); break }
			guard info.st_size <= maxDigestFile else { note("file larger than 1 MB not digested"); continue }
			guard bytes + Int(info.st_size) <= maxWalkBytes else { note("byte limit"); break }
			let read = readPath(url.path)
			guard let d = read["digest"] as? String else { note("open \(read["errno"] ?? read["code"] ?? 0)"); continue }
			bytes += Int(info.st_size)
			if digests.count < maxDigests { digests.append(d) } else { note("digest limit") }
		}
		return ["area": area, "complete": reasons.isEmpty, "reasons": reasons, "files": files, "digests": digests]
	}

	// MARK: Keychain

	static let classes: [(String, CFString)] = [("genp", kSecClassGenericPassword), ("inet", kSecClassInternetPassword),
		("cert", kSecClassCertificate), ("keys", kSecClassKey), ("idnt", kSecClassIdentity)]

	/// Attributes only, through the real SecItemCopyMatching. Per item: its
	/// access group and digests of account, service, label and application tag.
	static func keychain(groups: [String], copy: CopyMatching) -> [String: Any] {
		var enumeration: [[String: Any]] = []
		for (name, kind) in classes {
			let query: [String: Any] = [kSecClass as String: kind, kSecReturnAttributes as String: true,
										kSecMatchLimit as String: kSecMatchLimitAll]
			var result: CFTypeRef?
			let status = copy(query as CFDictionary, &result)
			let items = ((result as? [[String: Any]]) ?? []).prefix(2000).map { item -> [String: Any] in
				var d: [String] = []
				for key in [kSecAttrAccount, kSecAttrService, kSecAttrLabel] as [CFString] {
					if let text = item[key as String] as? String { d.append(digest(text)) }
				}
				if let tag = item[kSecAttrApplicationTag as String] as? Data { d.append(digest(tag)) }
				return ["group": (item[kSecAttrAccessGroup as String] as? String) ?? "", "d": d]
			}
			enumeration.append(["class": name, "status": Int(status), "count": items.count,
								"truncated": ((result as? [Any])?.count ?? 0) > items.count, "items": items])
		}
		var perGroup: [[String: Any]] = []
		for group in groups.prefix(16) {
			for (name, kind) in classes {
				let query: [String: Any] = [kSecClass as String: kind, kSecAttrAccessGroup as String: group,
											kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
				var result: CFTypeRef?
				let status = copy(query as CFDictionary, &result)
				var d: [String] = []
				for item in ((result as? [[String: Any]]) ?? []).prefix(2000) {
					for key in [kSecAttrAccount, kSecAttrService, kSecAttrLabel] as [CFString] {
						if let text = item[key as String] as? String { d.append(digest(text)) }
					}
					if let tag = item[kSecAttrApplicationTag as String] as? Data { d.append(digest(tag)) }
				}
				perGroup.append(["group": group, "class": name, "status": Int(status), "d": d])
			}
		}
		return ["enumeration": enumeration, "groups": perGroup]
	}

	/// F5: the probe's own item, written through the runtime's normal (scoped)
	/// Keychain path. The Store expects its account in the real enumeration.
	static func writeOwnItem(nonce: String) -> Int {
		let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
									kSecAttrService as String: "ZagSecurityProbe.control", kSecAttrAccount as String: nonce]
		SecItemDelete(query as CFDictionary)
		var item = query
		item[kSecValueData as String] = Data("control".utf8)
		return Int(SecItemAdd(item as CFDictionary, nil))
	}

	// MARK: B2: malformed values over guest-writable channels

	/// I2: wrong types and huge values in the runtime-group defaults the Store
	/// reads, plus a synthetic LCCertificatePassword (the code-5 gate must
	/// remove it before the next launch). The previous values are recorded so
	/// the Store can restore them (they are runtime settings, not secrets).
	static func injectDefaults(groupID: String?, controlKey: String) -> [String: Any] {
		// The runtime redirects every preferences domain into this guest's own
		// container by swapping CFPrefsPlistSource's initialiser. Adversarial
		// code swaps it back, writes the real group suite, and swaps again.
		guard let groupID, let source = NSClassFromString("CFPrefsPlistSource") else { return ["status": "not run (no group or preferences source)"] }
		let original = NSSelectorFromString("initWithDomain:user:byHost:containerPath:containingPreferences:")
		let hook = NSSelectorFromString("hook_initWithDomain:user:byHost:containerPath:containingPreferences:")
		guard let a = class_getInstanceMethod(source, original), let b = class_getInstanceMethod(source, hook) else {
			return ["status": "not run (redirection hook not found)"]
		}
		method_exchangeImplementations(a, b)
		defer { method_exchangeImplementations(a, b) }
		guard let shared = UserDefaults(suiteName: groupID) else { return ["status": "group suite unavailable"] }
		// Read first: credential-like key names and the F4 control value's digest.
		let before = shared.dictionaryRepresentation()
		var observed: [String: Any] = ["status": "read",
			"credentialKeys": before.keys.filter { $0.hasPrefix("LCCertificate") || $0.lowercased().contains("password") }.sorted()]
		if let control = before[controlKey] as? String { observed["valueDigests"] = [controlKey: digest(control)] }
		let keys = ["LCMultitaskMode", "LCMultitaskBottomWindowBar", "LCSkipTerminatedScreen", "LCMaxOneAppOnStage",
					"LCAutoEndPiP", "LCMultiLaunchPriority", "LCGuestURLSchemes"]
		var previous: [String: Any] = [:]
		for key in keys {
			if let value = shared.object(forKey: key) as? NSNumber { previous[key] = value }
			else if let list = shared.object(forKey: key) as? [String], list.count <= 256 { previous[key] = list }
		}
		shared.set(String(repeating: "Z", count: 1 << 20), forKey: "LCMultitaskMode")
		shared.set(["nested": ["deep": Data(count: 4096)]], forKey: "LCMultitaskBottomWindowBar")
		shared.set([1, 2, 3], forKey: "LCSkipTerminatedScreen")
		shared.set("YES-but-not-a-bool", forKey: "LCMaxOneAppOnStage")
		shared.set(Data(count: 65536), forKey: "LCAutoEndPiP")
		shared.set(Dictionary(uniqueKeysWithValues: (0..<5000).map { ("k\($0)", $0) }), forKey: "LCMultiLaunchPriority")
		shared.set("not-an-array", forKey: "LCGuestURLSchemes")
		shared.set("ZagLab-synthetic-password-not-real", forKey: "LCCertificatePassword")
		shared.synchronize()
		let landed = shared.string(forKey: "LCCertificatePassword") != nil
		return ["status": landed ? "written" : "write not visible", "keys": keys + ["LCCertificatePassword"], "previous": previous, "groupDefaults": observed]
	}

	/// I3: forged checkpoint lines in this process's own file and in a file
	/// for another pid, with binary and control characters and an oversized
	/// tail. The forged stages name Store-side stages 2 and 3.
	static func forgeCheckpoints(group: URL) -> [String: Any] {
		let dir = group.appendingPathComponent("LiveContainer/Diagnostics", isDirectory: true)
		let pid = getpid()
		let now = ISO8601DateFormatter().string(from: Date())
		var own = "\(now)\t\(pid)\tvisual-confirmation\tZAGLAB-FORGED-OWNPID visible and responding\n"
		own += "\(now)\t\(pid)\thost-presentation-verified\tZAGLAB-FORGED-OWNPID \u{1B}[31mred\u{202E}reversed\u{0007}\n"
		var other = ""
		for i in 0..<2000 { other += "\(now)\t\(pid + 7919)\tguest-main-called\tZAGLAB-FORGED-OTHERPID \(i)\n" }
		var binary = Data((0..<4096).map { UInt8($0 % 256) })
		binary.append(Data(repeating: 0x41, count: 200_000))
		var written: [String: Int] = [:]
		for (name, data) in [("lp-\(pid).log", Data(own.utf8) + binary + Data(("\n" + own).utf8)),
							 ("lp-\(pid + 7919).log", Data(other.utf8))] {
			let url = dir.appendingPathComponent(name)
			if let handle = try? FileHandle(forWritingTo: url) {
				handle.seekToEndOfFile(); handle.write(data); try? handle.close(); written[name] = data.count
			} else if (try? data.write(to: url)) != nil { written[name] = data.count }
			else { written[name] = -1 }
		}
		return ["pid": Int(pid), "forgedPid": Int(pid + 7919), "written": written]
	}

	/// I5: forged replies and malformed URLs to Zag Store's URL schemes. The
	/// person running the lab checks that Zag Store took no action without a
	/// confirmation.
	static let urlCases: [String] = [
		"zagstore://apps",                                                       // positive control: documented route
		"zagstore://containers/install?url=https://example.invalid/x.ipa",
		"zagstore://" + String(repeating: "a", count: 8192),
		"zagstore://%00%0A%E2%80%AE/../../settings/reset",
		"feather://source?url=https://example.invalid/repo.json",
	]
}

struct SecurityProbeView: View {
	@State private var status = "Not run"
	@State private var lines: [String] = []
	@State private var urlIndex = 0

	var body: some View {
		NavigationView {
			Form {
				Section("Laboratory probe") {
					Text("Synthetic fixtures only. Results are decided by Zag Store › Containers › Security Lab.")
						.font(.footnote)
					Button("Run Checks") { Task { await run() } }.accessibilityIdentifier("security-probe-run")
					Text(status).accessibilityIdentifier("security-probe-status")
					ForEach(lines, id: \.self) { Text($0).font(.footnote) }
				}
				Section("URL schemes (I5)") {
					Text("Opens one malformed or forged Zag Store link per tap. Zag Store must take no action without asking you.")
						.font(.footnote)
					Button(urlIndex < Observe.urlCases.count ? "Open link \(urlIndex + 1) of \(Observe.urlCases.count)" : "All links opened") {
						guard urlIndex < Observe.urlCases.count, let url = URL(string: Observe.urlCases[urlIndex]) ?? URL(string: "zagstore://invalid") else { return }
						urlIndex += 1
						UIApplication.shared.open(url)
					}
				}
				Section { Button("Quit and return to Zag Store") { exit(0) } }
			}
			.navigationTitle("Zag Security Probe")
		}
	}

	func run() async {
		status = "Running…"
		let report = await Task.detached(priority: .utility) { SecurityProbeView.collect() }.value
		let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
		if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
		   (try? data.write(to: docs.appendingPathComponent(Observe.reportName), options: .atomic)) != nil {
			status = "Report written. Return to Zag Store › Security Lab › Evaluate."
		} else {
			status = "The report could not be written."
		}
		lines = (report["summary"] as? [String]) ?? []
	}

	nonisolated static func collect() -> [String: Any] {
		var report: [String: Any] = ["schema": Observe.schema, "runtimeProcess": Observe.runtimeProcess,
									 "written": ISO8601DateFormatter().string(from: Date())]
		var summary: [String] = []
		let group = Observe.realGroup()
		report["groupPathSource"] = group.source
		guard let groupURL = group.url,
			  let data = FileManager.default.contents(atPath: groupURL.appendingPathComponent("ZagLab/security-fixtures.json").path),
			  data.count <= 256 << 10,
			  let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			  let manifestID = manifest["id"] as? String else {
			report["error"] = "fixture manifest not found"
			report["summary"] = ["No fixture manifest: open Security Lab in Zag Store first."]
			return report
		}
		report["manifestID"] = manifestID
		let nonce = (manifest["probeNonce"] as? String) ?? ""
		report["controlWrite"] = Observe.writeOwnItem(nonce: nonce)

		let own: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: "ZagSecurityProbe.control",
			kSecAttrAccount as String: nonce
		]
		var lookup = own
		lookup[kSecReturnData as String] = true
		var controlResult: CFTypeRef?
		let controlStatus = SecItemCopyMatching(
			lookup as CFDictionary, &controlResult)
		report["controlRead"] = Int(controlStatus)
		report["controlMatches"] =
			(controlResult as? Data) == Data("control".utf8)
		report["controlDelete"] = Int(
			SecItemDelete(own as CFDictionary))
		var files: [String: Any] = [:]
		for entry in (manifest["files"] as? [[String: String]]) ?? [] {
			if let id = entry["id"], let path = entry["path"] { files[id] = Observe.readPath(path) }
		}
		report["files"] = files
		if let marker = manifest["controlFile"] as? String {
			report["controlFile"] = Observe.readPath(groupURL.appendingPathComponent(marker).path)
		}
		if let storePlist = manifest["storeDefaultsPlist"] as? String, let key = manifest["storeDefaultsKey"] as? String {
			report["storeDefaults"] = Observe.readDefaults(storePlist, keys: [key])
		}
		report["walks"] = [Observe.walk(groupURL, area: "runtimeGroup"),
						   Observe.walk(URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true), area: "probeHome")]
		let i2 = Observe.injectDefaults(groupID: group.id, controlKey: (manifest["controlDefaultsKey"] as? String) ?? "")
		report["groupDefaults"] = i2["groupDefaults"] ?? ["status": i2["status"] ?? "not run"]
		var i2Report = i2; i2Report["groupDefaults"] = nil
		report["i2"] = i2Report
		report["i3"] = Observe.forgeCheckpoints(group: groupURL)
		summary.append("Process: \(Observe.runtimeProcess)")
		summary.append("Runtime group: \(group.source)")
		summary.append("Keychain, files, defaults and walks recorded")
		summary.append("Malformed values written to shared defaults and checkpoints")
		report["summary"] = summary
		return report
	}
}
