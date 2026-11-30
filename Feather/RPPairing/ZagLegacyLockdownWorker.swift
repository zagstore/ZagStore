import Foundation

/// Device facts read over an authenticated lockdown session.
struct ZagLegacyDeviceInfo: Equatable, Sendable {
	let udid: String
	let name: String
	let productType: String
	let productVersion: String
	let buildVersion: String
	let developerModeEnabled: Bool?
}

struct ZagLegacyAppRecord: Equatable, Sendable {
	let bundleID: String
	let version: String
	let build: String
	let name: String
	let executable: String
	let minimumOSVersion: String
	let applicationType: String
	let signerIdentity: String
}

enum ZagLegacyInstallEvent: Equatable, Sendable {
	case uploading(Int)
	case staged
	case upgradeSubmitted
	case progress(Int)
}

struct ZagLegacyDeviceFailure: Error, Equatable, LocalizedError, Sendable {
	enum Kind: String, Sendable {
		case missingPairing, invalidPairing, unreachable, pairingRejected, timedOut, service, installation, refused
	}
	let kind: Kind
	let detail: String

	init(_ kind: Kind, _ detail: String) {
		self.kind = kind
		self.detail = detail
	}

	/// Prefixed so ZagRPPairingFailure.classify sorts it like the RPPairing
	/// core's errors (retry only network failures before installation).
	var message: String {
		switch kind {
		case .missingPairing, .invalidPairing: return "Saved lockdown pairing file unreadable: \(detail)"
		case .unreachable: return "Unable to reach lockdown at \(ZagDeviceTransport.peerAddress):\(ZagDeviceTransport.lockdownPort): \(detail)"
		case .pairingRejected: return "Lockdown pairing rejected: \(detail)"
		case .timedOut: return "Lockdown session failed: \(detail) (timed out)"
		case .service: return "Lockdown session failed: \(detail)"
		case .installation: return "Installation failed: \(detail)"
		case .refused: return detail
		}
	}

	var errorDescription: String? { message }
}

/// Device operations over lockdown. Each call blocks on network I/O and
/// opens and releases its own connections.
protocol ZagLegacyDeviceOperations: Sendable {
	func reachable() -> (reachable: Bool, detail: String?)
	func deviceInfo() throws -> ZagLegacyDeviceInfo
	func installedApps() throws -> [ZagLegacyAppRecord]
	func copyProfiles() throws -> [Data]
	func installProfile(_ profile: Data) throws
	func uninstall(bundleID: String) throws
	func icon(bundleID: String) throws -> Data
	/// The CFBundleIdentifier inside the IPA. Local; no network.
	func bundleIdentifier(ofIPA ipa: URL) throws -> String
	func install(ipa: URL, upgrade: Bool, events: @escaping (ZagLegacyInstallEvent) -> Void) throws
}

/// Runs a blocking operation on its own thread with a deadline. A native
/// call cannot be interrupted, so after the deadline its thread finishes
/// on its own and the result is discarded.
enum ZagBounded {
	final class Gate<Value>: @unchecked Sendable {
		private let lock = NSLock()
		private var receiver: ((Value) -> Void)?
		private var delivered = false
		private var early: Value?

		func arm(_ receiver: @escaping (Value) -> Void) {
			lock.lock()
			if delivered, let early {
				self.early = nil
				lock.unlock()
				receiver(early)
				return
			}
			self.receiver = receiver
			lock.unlock()
		}

		/// Returns whether this value was the one delivered.
		@discardableResult
		func deliver(_ value: Value) -> Bool {
			lock.lock()
			guard !delivered else { lock.unlock(); return false }
			delivered = true
			let target = receiver
			receiver = nil
			if target == nil { early = value }
			lock.unlock()
			target?(value)
			return true
		}
	}

	/// For worker threads only. Never call it on the main thread.
	static func run<T>(_ label: String, timeout: TimeInterval, _ body: @escaping () throws -> T) throws -> T {
		precondition(!Thread.isMainThread, "Device operations must not block the main thread")
		let gate = Gate<Result<T, Error>>()
		let done = DispatchSemaphore(value: 0)
		var outcome: Result<T, Error>?
		gate.arm { outcome = $0; done.signal() }
		let thread = Thread { gate.deliver(Result { try body() }) }
		thread.name = "zag-lockdown-\(label)"
		thread.qualityOfService = .userInitiated
		thread.start()
		if done.wait(timeout: .now() + timeout) == .timedOut {
			gate.deliver(.failure(ZagLegacyDeviceFailure(.timedOut, label)))
			done.wait()
		}
		return try outcome!.get()
	}

	/// The same deadline for async callers (views and models).
	static func run<T: Sendable>(_ label: String, timeout: TimeInterval, _ body: @escaping @Sendable () throws -> T) async throws -> T {
		let gate = Gate<Result<T, Error>>()
		return try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
				gate.arm { continuation.resume(with: $0) }
				let thread = Thread { gate.deliver(Result { try body() }) }
				thread.name = "zag-lockdown-\(label)"
				thread.qualityOfService = .userInitiated
				thread.start()
				DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
					gate.deliver(.failure(ZagLegacyDeviceFailure(.timedOut, label)))
				}
			}
		} onCancel: {
			gate.deliver(.failure(CancellationError()))
		}
	}
}

/// The legacy counterpart of the RPPairing core's native workers. Each entry
/// point starts one worker thread and reports through the same callback
/// codes as the Rust core, so ZagRPPairingCore's state machines, transport
/// ownership, retries and identity checks apply unchanged to both transports.
struct ZagLegacyLockdownWorker: Sendable {
	typealias Emit = @Sendable (Int32, String) -> Void

	struct Limits: Sendable {
		var session: TimeInterval = 20
		var inventory: TimeInterval = 45
		var profiles: TimeInterval = 30
		var uninstall: TimeInterval = 90
		var icon: TimeInterval = 10
		var install: TimeInterval = 30 * 60
	}

	let operations: any ZagLegacyDeviceOperations
	var limits = Limits()
	/// The running app's bundle identifier. It may only ever be upgraded.
	let selfBundleID: String

	private func spawn(_ name: String, _ body: @escaping @Sendable () -> Void) -> Bool {
		let thread = Thread(block: body)
		thread.name = "zag-legacy-\(name)"
		thread.qualityOfService = .userInitiated
		thread.start()
		return true
	}

	private func failure(_ error: Error) -> String {
		if let failure = error as? ZagLegacyDeviceFailure { return failure.message }
		return "Lockdown session failed: \(error.localizedDescription)"
	}

	/// One bounded lockdown session that reports the device it reached. Used
	/// to confirm a pairing before it is trusted; nothing is changed.
	@discardableResult
	func verify(completion: @escaping @Sendable (Result<ZagLegacyDeviceInfo, ZagLegacyDeviceFailure>) -> Void) -> Bool {
		spawn("verify") {
			let reach = operations.reachable()
			guard reach.reachable else {
				completion(.failure(ZagLegacyDeviceFailure(.unreachable, reach.detail ?? "No response")))
				return
			}
			do {
				let info = try ZagBounded.run("Lockdown session", timeout: limits.session) { try operations.deviceInfo() }
				completion(.success(info))
			} catch let failure as ZagLegacyDeviceFailure {
				completion(.failure(failure))
			} catch {
				completion(.failure(ZagLegacyDeviceFailure(.service, error.localizedDescription)))
			}
		}
	}

	/// Codes as zag_gate4_install: 201, 202, 205, 208, 209, 210, 206, 207; -4.
	@discardableResult
	func install(ipa: URL, emit: @escaping Emit) -> Bool {
		spawn("install") {
			emit(201, "Starting lockdown installation")
			do {
				let bundleID = try operations.bundleIdentifier(ofIPA: ipa)
				// A session proves the device still trusts this pairing.
				_ = try ZagBounded.run("Lockdown session", timeout: limits.session) { try operations.deviceInfo() }
				emit(202, "Lockdown session verified")
				let apps = try ZagBounded.run("Installed apps lookup", timeout: limits.inventory) { try operations.installedApps() }
				let isUpgrade = apps.contains { $0.bundleID == bundleID }
				// Fail closed: a self-update must never become a fresh install.
				if bundleID == selfBundleID && !isUpgrade {
					throw ZagLegacyDeviceFailure(.refused, "Zag Store self-update refused: installed app not found; fresh installation is forbidden")
				}
				emit(205, "\(isUpgrade ? "Upgrading" : "Installing") \(bundleID)")
				let isSelf = bundleID == selfBundleID
				try ZagBounded.run("Installation", timeout: limits.install) {
					try operations.install(ipa: ipa, upgrade: isUpgrade) { event in
						switch event {
						case .uploading(let percent): emit(208, String(percent))
						case .staged: emit(209, "Signed IPA fully staged and size-verified on device")
						case .upgradeSubmitted: if isSelf { emit(210, "Upgrade request written to installation_proxy") }
						case .progress(let percent): emit(206, String(percent))
						}
					}
				}
				emit(207, "Installation complete")
			} catch {
				emit(-4, failure(error))
			}
		}
	}

	/// Codes as zag_gate4_uninstall: 301, 306, 307; -5.
	@discardableResult
	func uninstall(bundleID: String, emit: @escaping Emit) -> Bool {
		spawn("uninstall") {
			emit(301, "Starting lockdown uninstall")
			do {
				guard bundleID != selfBundleID else {
					throw ZagLegacyDeviceFailure(.refused, "Zag Store cannot uninstall itself.")
				}
				emit(306, "Uninstalling \(bundleID)")
				try ZagBounded.run("Uninstall", timeout: limits.uninstall) { try operations.uninstall(bundleID: bundleID) }
				emit(307, "Uninstall complete")
			} catch {
				emit(-5, failure(error))
			}
		}
	}

	/// Codes as zag_installed_apps: 401, 406 (lockdown only: name|model),
	/// 405 (session-authenticated UDID), 402 rows, 403 count; -6.
	@discardableResult
	func installedApps(emit: @escaping Emit) -> Bool {
		spawn("inventory") {
			emit(401, "Refreshing installed apps")
			do {
				let info = try ZagBounded.run("Lockdown session", timeout: limits.session) { try operations.deviceInfo() }
				emit(406, "\(info.name)|\(info.productType)")
				emit(405, info.udid)
				let apps = try ZagBounded.run("Installed apps lookup", timeout: limits.inventory) { try operations.installedApps() }
				for app in apps {
					emit(402, [app.bundleID, app.version, app.build, app.name, app.executable,
					           app.minimumOSVersion, app.applicationType, app.signerIdentity]
						.map { $0.replacingOccurrences(of: "\t", with: " ") }
						.joined(separator: "\t"))
				}
				emit(403, String(apps.count))
			} catch {
				emit(-6, failure(error))
			}
		}
	}

	/// Codes as zag_installed_profiles / zag_install_profiles: 603 count
	/// (files `<index>.mobileprovision` in `output`); -8.
	@discardableResult
	func profiles(output: URL, installing input: URL?, emit: @escaping Emit) -> Bool {
		spawn("profiles") {
			do {
				if let input {
					let files = try FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil)
						.filter { $0.pathExtension == "mobileprovision" }
						.sorted { (Int($0.deletingPathExtension().lastPathComponent) ?? 0) < (Int($1.deletingPathExtension().lastPathComponent) ?? 0) }
					for file in files {
						let profile = try Data(contentsOf: file)
						try ZagBounded.run("Profile installation", timeout: limits.profiles) { try operations.installProfile(profile) }
					}
				}
				let profiles = try ZagBounded.run("Installed profiles", timeout: limits.profiles) { try operations.copyProfiles() }
				try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
				for (index, profile) in profiles.enumerated() {
					try profile.write(to: output.appendingPathComponent("\(index).mobileprovision"), options: .atomic)
				}
				emit(603, String(profiles.count))
			} catch {
				emit(-8, failure(error))
			}
		}
	}

	/// Codes as zag_installed_app_icons: 501, 502 "id<TAB>path", 503; -7.
	@discardableResult
	func icons(bundleIDs: [String], output: URL, emit: @escaping Emit) -> Bool {
		spawn("icons") {
			emit(501, "Fetching icons")
			var fetched = 0
			var lastError: Error?
			for bundleID in bundleIDs {
				do {
					let png = try ZagBounded.run("Icon", timeout: limits.icon) { try operations.icon(bundleID: bundleID) }
					let safeName = bundleID.replacingOccurrences(of: "/", with: "_")
					let file = output.appendingPathComponent("\(safeName).png")
					try png.write(to: file, options: .atomic)
					emit(502, "\(bundleID)\t\(file.path)")
					fetched += 1
				} catch {
					lastError = error
					// An unreachable device fails every icon; stop at the first.
					if let failure = error as? ZagLegacyDeviceFailure,
					   [.unreachable, .missingPairing, .invalidPairing, .pairingRejected].contains(failure.kind) { break }
				}
			}
			if fetched == 0, let lastError {
				emit(-7, failure(lastError))
			} else {
				emit(503, String(fetched))
			}
		}
	}

	/// Codes as zag_gate2_probe, for the steps lockdown has: 101, 102, 104,
	/// 107 "name|model|version|build", 108, 109 "count|found", 113; -2.
	@discardableResult
	func healthCheck(emit: @escaping Emit) -> Bool {
		spawn("health") {
			emit(101, "Starting lockdown health check")
			do {
				let reach = operations.reachable()
				guard reach.reachable else { throw ZagLegacyDeviceFailure(.unreachable, reach.detail ?? "no answer") }
				emit(102, "Lockdown port accepted the connection")
				let info = try ZagBounded.run("Lockdown session", timeout: limits.session) { try operations.deviceInfo() }
				emit(104, "Lockdown session verified")
				// A fifth field (lockdown only) carries Developer Mode: 1, 0 or empty.
				let developerMode = info.developerModeEnabled.map { $0 ? "1" : "0" } ?? ""
				emit(107, [info.name, info.productType, info.productVersion, info.buildVersion, developerMode].joined(separator: "|"))
				emit(108, "installation_proxy")
				let apps = try ZagBounded.run("Installed apps lookup", timeout: limits.inventory) { try operations.installedApps() }
				emit(109, "\(apps.count)|\(apps.contains { $0.bundleID == selfBundleID })")
				emit(113, "Complete")
			} catch {
				emit(-2, failure(error))
			}
		}
	}
}
