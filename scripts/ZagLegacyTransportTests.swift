import Foundation

/// Behaviour tests for the iOS 16 lockdown transport: selection, pairing
/// validation and import safety, bounded operations, and the callback
/// protocol the legacy worker shares with the RPPairing core.
@main struct ZagLegacyTransportTests {
	nonisolated(unsafe) static var failures = 0

	static func expect(_ condition: Bool, _ label: String) {
		if condition { print("PASS  \(label)") } else { print("FAIL  \(label)"); failures += 1 }
	}

	static func main() async {
		selection()
		pairingRecord()
		store()
		bounded()
		await boundedAsync()
		worker()
		classification()
		text()
		if failures > 0 {
			print("\(failures) legacy transport test(s) failed")
			exit(1)
		}
		print("All legacy transport tests passed")
	}

	// MARK: Selection

	static func selection() {
		expect(ZagDeviceTransport.select(operatingSystemMajorVersion: 16) == .legacyLockdown, "iOS 16 selects lockdown")
		expect(ZagDeviceTransport.select(operatingSystemMajorVersion: 15) == .legacyLockdown, "older systems select lockdown")
		expect(ZagDeviceTransport.select(operatingSystemMajorVersion: 17) == .rpPairing, "iOS 17 selects RPPairing")
		expect(ZagDeviceTransport.select(operatingSystemMajorVersion: 26) == .rpPairing, "iOS 26 selects RPPairing")
		expect(ZagDeviceTransport.current == .rpPairing, "the host (newer than iOS 17 equivalent) selects RPPairing")
		expect(ZagDeviceTransport.legacyLockdown.servicePort == 62078, "lockdown probes port 62078")
		expect(ZagDeviceTransport.rpPairing.servicePort == 49152, "RPPairing probes port 49152")
		expect(ZagDeviceTransport.legacyLockdown.unsupportedReason(.createPairing) != nil, "lockdown cannot create a pairing on device")
		expect(ZagDeviceTransport.legacyLockdown.unsupportedReason(.install) == nil, "lockdown installs")
		expect(ZagDeviceTransport.legacyLockdown.unsupportedReason(.installProfiles) == nil, "lockdown installs profiles")
		expect(ZagDeviceTransport.rpPairing.unsupportedReason(.createPairing) == nil, "RPPairing keeps on-device pairing")
		expect(ZagDeviceTransport.allCases.allSatisfy { $0.unsupportedReason(.readProfiles) == nil }, "both transports read profiles")
	}

	// MARK: Pairing record

	static func lockdownRecord(host: String = "HOST-1", udid: String? = "00008030-001A2B3C4D5E6F70") -> Data {
		var record: [String: Any] = [
			"HostID": host, "SystemBUID": "BUID-1",
			"HostCertificate": Data([1]), "HostPrivateKey": Data([2]),
			"RootCertificate": Data([3]), "DeviceCertificate": Data([4]),
		]
		if let udid { record["UDID"] = udid }
		return try! PropertyListSerialization.data(fromPropertyList: record, format: .xml, options: 0)
	}

	static func pairingRecord() {
		let parsed = try? ZagLegacyPairingRecord.parse(lockdownRecord())
		expect(parsed?.hostID == "HOST-1" && parsed?.systemBUID == "BUID-1", "valid lockdown record parses")
		expect(parsed?.claimedUDID == "00008030-001A2B3C4D5E6F70", "claimed UDID is kept as a claim")
		expect((try? ZagLegacyPairingRecord.parse(lockdownRecord(udid: nil)))?.claimedUDID == nil, "UDID is optional")

		func failure(_ data: Data) -> ZagLegacyPairingRecord.Failure? {
			do { _ = try ZagLegacyPairingRecord.parse(data); return nil } catch let error as ZagLegacyPairingRecord.Failure { return error } catch { return nil }
		}
		let rp = try! PropertyListSerialization.data(fromPropertyList: ["public_key": Data([1]), "private_key": Data([2]), "identifier": "x"], format: .xml, options: 0)
		expect(failure(rp) == .remotePairingRecord, "an RPPairing record is rejected with an explanation")
		expect(failure(Data("not a plist".utf8)) == .notPropertyList, "garbage is rejected")
		let array = try! PropertyListSerialization.data(fromPropertyList: ["a"], format: .xml, options: 0)
		expect(failure(array) == .notPairingRecord, "a non-dictionary plist is rejected")
		let partial = try! PropertyListSerialization.data(fromPropertyList: ["HostID": "h", "SystemBUID": "b"], format: .xml, options: 0)
		if case .incomplete(let missing)? = failure(partial) {
			expect(missing.contains("HostPrivateKey") && missing.contains("DeviceCertificate"), "missing keys are named")
		} else { expect(false, "an incomplete record is rejected") }
		let empty = try! PropertyListSerialization.data(fromPropertyList: [
			"HostID": "", "SystemBUID": "b", "HostCertificate": Data([1]), "HostPrivateKey": Data([2]),
			"RootCertificate": Data([3]), "DeviceCertificate": Data([4])], format: .xml, options: 0)
		expect(failure(empty) != nil, "an empty HostID is rejected")
		expect(failure(Data(count: ZagLegacyPairingRecord.maximumSize + 1)) == .tooLarge, "oversized files are rejected")
	}

	// MARK: Store

	static func store() {
		let root = FileManager.default.temporaryDirectory.appendingPathComponent("zag-legacy-\(UUID().uuidString)")
		try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		let store = ZagLegacyPairingStore(pairingURL: root.appendingPathComponent("pairingFile.plist"),
		                                  identityURL: root.appendingPathComponent("identity.plist"))
		func source(_ data: Data) -> URL {
			let url = root.appendingPathComponent("in-\(UUID().uuidString).mobiledevicepairing")
			try! data.write(to: url)
			return url
		}

		expect(!store.hasPairingFile && store.record() == nil, "no pairing initially")
		let first = try? store.importRecord(from: source(lockdownRecord())) { _ in true }
		expect(first?.hostID == "HOST-1" && store.record()?.hostID == "HOST-1", "a valid file is installed")
		let installed = try! Data(contentsOf: store.pairingURL)

		var threw = false
		do { try store.importRecord(from: source(Data("junk".utf8))) { _ in true } } catch { threw = true }
		expect(threw && (try? Data(contentsOf: store.pairingURL)) == installed, "an invalid file leaves the previous pairing untouched")

		threw = false
		do { try store.importRecord(from: source(lockdownRecord(host: "HOST-2"))) { _ in false } } catch let error as ZagLegacyPairingStore.ImportError {
			threw = error == .rejectedByLibrary
		} catch {}
		expect(threw && (try? Data(contentsOf: store.pairingURL)) == installed, "a file the library rejects leaves the previous pairing untouched")
		let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: root.path))?.filter { $0.hasPrefix(".pairingFile-") } ?? []
		expect(leftovers.isEmpty, "staged copies are always removed")

		try? store.saveIdentity(udid: "UDID-A", name: "iPad", model: "iPad6,4", forHost: "HOST-1")
		expect(store.restoreIdentity()?.udid == "UDID-A", "identity is restored for the same host")
		threw = false
		do { try store.saveIdentity(udid: "UDID-B", name: "x", model: "y", forHost: "OTHER") } catch { threw = true }
		expect(threw && store.restoreIdentity()?.udid == "UDID-A", "identity for another host is refused")

		_ = try? store.importRecord(from: source(lockdownRecord(host: "HOST-1"))) { _ in true }
		expect(store.restoreIdentity()?.udid == "UDID-A", "re-importing the same host keeps the verified identity")
		_ = try? store.importRecord(from: source(lockdownRecord(host: "HOST-2"))) { _ in true }
		expect(store.record()?.hostID == "HOST-2", "a different pairing replaces the file")
		expect(store.restoreIdentity() == nil, "a different pairing never inherits the previous device identity")

		try? store.remove()
		expect(!store.hasPairingFile && !FileManager.default.fileExists(atPath: store.identityURL.path), "remove deletes the file and identity")
	}

	// MARK: Bounded operations

	static func bounded() {
		let worker = DispatchQueue(label: "bounded-test")
		let done = DispatchSemaphore(value: 0)
		worker.async {
			expect((try? ZagBounded.run("value", timeout: 2) { 42 }) == 42, "a bounded operation returns its value")

			let started = Date()
			var timedOut = false
			do {
				_ = try ZagBounded.run("hang", timeout: 0.2) { Thread.sleep(forTimeInterval: 3); return 1 }
			} catch let failure as ZagLegacyDeviceFailure { timedOut = failure.kind == .timedOut } catch {}
			let elapsed = Date().timeIntervalSince(started)
			expect(timedOut && elapsed < 1.5, "a hung operation is abandoned at its deadline (\(String(format: "%.2f", elapsed)) s)")

			var propagated = false
			do { _ = try ZagBounded.run("error", timeout: 2) { () throws -> Int in throw ZagLegacyDeviceFailure(.service, "boom") } }
			catch let failure as ZagLegacyDeviceFailure { propagated = failure.detail == "boom" } catch {}
			expect(propagated, "an operation's own error is reported")
			done.signal()
		}
		done.wait()
	}

	static func boundedAsync() async {
		let started = Date()
		var timedOut = false
		do {
			_ = try await ZagBounded.run("async hang", timeout: 0.2) { Thread.sleep(forTimeInterval: 3); return 1 }
		} catch let failure as ZagLegacyDeviceFailure { timedOut = failure.kind == .timedOut } catch {}
		expect(timedOut && Date().timeIntervalSince(started) < 1.5, "async callers are released at the deadline")

		let task = Task { try await ZagBounded.run("cancel", timeout: 10) { Thread.sleep(forTimeInterval: 3); return 1 } }
		try? await Task.sleep(nanoseconds: 100_000_000)
		let cancelStarted = Date()
		task.cancel()
		let result = await task.result
		var cancelled = false
		if case .failure(let error) = result { cancelled = error is CancellationError }
		expect(cancelled && Date().timeIntervalSince(cancelStarted) < 1, "cancellation releases the caller immediately")
	}

	// MARK: Worker

	final class FakeDevice: ZagLegacyDeviceOperations, @unchecked Sendable {
		var reach = true
		var infoError: ZagLegacyDeviceFailure?
		var hangInfo = false
		var apps: [ZagLegacyAppRecord] = []
		var bundle = "com.example.app"
		var profiles: [Data] = [Data([1]), Data([2])]
		var installedProfiles: [Data] = []
		var iconError: ZagLegacyDeviceFailure?
		var iconCalls = 0
		var uninstalled: [String] = []
		var lastUpgradeFlag: Bool?
		var developerMode: Bool? = true

		func reachable() -> (reachable: Bool, detail: String?) { (reach, reach ? nil : "Connection timed out") }
		func deviceInfo() throws -> ZagLegacyDeviceInfo {
			if hangInfo { Thread.sleep(forTimeInterval: 3) }
			if let infoError { throw infoError }
			return ZagLegacyDeviceInfo(udid: "00008030-001A2B3C4D5E6F70", name: "Test iPad", productType: "iPad6,4",
			                           productVersion: "16.7.16", buildVersion: "20H000", developerModeEnabled: developerMode)
		}
		func installedApps() throws -> [ZagLegacyAppRecord] { apps }
		func copyProfiles() throws -> [Data] { installedProfiles + profiles }
		func installProfile(_ profile: Data) throws { installedProfiles.append(profile) }
		func uninstall(bundleID: String) throws { uninstalled.append(bundleID) }
		func icon(bundleID: String) throws -> Data {
			iconCalls += 1
			if let iconError { throw iconError }
			return Data([0x89])
		}
		func bundleIdentifier(ofIPA ipa: URL) throws -> String { bundle }
		func install(ipa: URL, upgrade: Bool, events: @escaping (ZagLegacyInstallEvent) -> Void) throws {
			lastUpgradeFlag = upgrade
			events(.uploading(50)); events(.uploading(100)); events(.staged)
			if upgrade { events(.upgradeSubmitted) }
			events(.progress(40)); events(.progress(100))
		}
	}

	static func app(_ id: String) -> ZagLegacyAppRecord {
		ZagLegacyAppRecord(bundleID: id, version: "1.0", build: "6", name: "Na\tme", executable: "E", minimumOSVersion: "16.4",
		                   applicationType: "User", signerIdentity: "Apple Development: x (TEAM)")
	}

	/// Runs one worker entry point and returns its events up to a terminal code.
	static func collect(terminal: Set<Int32>, timeout: TimeInterval = 5,
	                    _ start: (@escaping ZagLegacyLockdownWorker.Emit) -> Bool) -> [(Int32, String)] {
		let lock = NSLock()
		var events: [(Int32, String)] = []
		let done = DispatchSemaphore(value: 0)
		_ = start { code, message in
			lock.lock(); events.append((code, message)); lock.unlock()
			if terminal.contains(code) { done.signal() }
		}
		_ = done.wait(timeout: .now() + timeout)
		lock.lock(); defer { lock.unlock() }
		return events
	}

	static func worker() {
		let ipa = URL(fileURLWithPath: "/tmp/x.ipa")
		var device = FakeDevice()
		var worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")

		var events = collect(terminal: [207, -4]) { worker.install(ipa: ipa, emit: $0) }
		expect(events.map(\.0) == [201, 202, 205, 208, 208, 209, 206, 206, 207], "fresh install reports the RPPairing install codes in order")
		expect(events.first { $0.0 == 205 }?.1 == "Installing com.example.app" && device.lastUpgradeFlag == false, "a new app is installed, not upgraded")
		expect(!events.contains { $0.0 == 210 }, "only a self-update reports the Upgrade request")

		device = FakeDevice(); device.bundle = "com.zag.self"; device.apps = [app("com.zag.self")]
		worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")
		events = collect(terminal: [207, -4]) { worker.install(ipa: ipa, emit: $0) }
		expect(events.contains { $0.0 == 210 } && device.lastUpgradeFlag == true && events.last?.0 == 207, "self-update upgrades in place and reports 210")

		device = FakeDevice(); device.bundle = "com.zag.self"
		worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")
		events = collect(terminal: [207, -4]) { worker.install(ipa: ipa, emit: $0) }
		expect(events.last?.0 == -4 && events.last?.1.contains("fresh installation is forbidden") == true && device.lastUpgradeFlag == nil,
		       "a self-update never becomes a fresh install")

		device = FakeDevice(); device.infoError = ZagLegacyDeviceFailure(.unreachable, "Connection refused")
		worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")
		events = collect(terminal: [207, -4]) { worker.install(ipa: ipa, emit: $0) }
		expect(events.map(\.0) == [201, -4] && events.last?.1.hasPrefix("Unable to reach lockdown at 10.7.0.1:62078") == true,
		       "an unreachable device fails before anything is installed")

		device = FakeDevice(); device.infoError = ZagLegacyDeviceFailure(.pairingRejected, "InvalidHostID")
		worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")
		events = collect(terminal: [207, -4]) { worker.install(ipa: ipa, emit: $0) }
		expect(events.last?.1.hasPrefix("Lockdown pairing rejected") == true, "a rejected pairing is reported as such")

		device = FakeDevice(); device.hangInfo = true
		worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")
		worker.limits.session = 0.2
		let started = Date()
		events = collect(terminal: [207, -4]) { worker.install(ipa: ipa, emit: $0) }
		expect(events.last?.0 == -4 && events.last?.1.contains("timed out") == true && Date().timeIntervalSince(started) < 1.5,
		       "a hung lockdown session fails at its deadline")

		device = FakeDevice(); device.apps = [app("a.b"), app("c.d")]
		worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")
		events = collect(terminal: [403, -6]) { worker.installedApps(emit: $0) }
		expect(events.map(\.0) == [401, 406, 405, 402, 402, 403], "inventory reports identity before rows")
		expect(events.first { $0.0 == 406 }?.1 == "Test iPad|iPad6,4", "inventory reports the session's device name and model")
		expect(events.first { $0.0 == 405 }?.1 == "00008030-001A2B3C4D5E6F70", "inventory reports the session-authenticated UDID")
		let row = events.first { $0.0 == 402 }?.1.split(separator: "\t", omittingEmptySubsequences: false) ?? []
		expect(row.count == 8 && row[3] == "Na me" && row[7] == "Apple Development: x (TEAM)", "rows keep the RPPairing field layout and cannot inject fields")
		expect(events.last?.1 == "2", "inventory reports the count")

		device = FakeDevice(); device.infoError = ZagLegacyDeviceFailure(.missingPairing, "No pairing file is installed.")
		worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")
		events = collect(terminal: [403, -6]) { worker.installedApps(emit: $0) }
		expect(events.map(\.0) == [401, -6] && events.last?.1.hasPrefix("Saved lockdown pairing file unreadable") == true,
		       "inventory without a pairing fails without reporting an identity")

		device = FakeDevice()
		worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")
		events = collect(terminal: [307, -5]) { worker.uninstall(bundleID: "com.zag.self", emit: $0) }
		expect(events.last?.0 == -5 && device.uninstalled.isEmpty, "Zag Store never uninstalls itself")
		events = collect(terminal: [307, -5]) { worker.uninstall(bundleID: "a.b", emit: $0) }
		expect(events.last?.0 == 307 && device.uninstalled == ["a.b"], "other apps are uninstalled")

		let output = FileManager.default.temporaryDirectory.appendingPathComponent("zag-profiles-\(UUID().uuidString)")
		let input = FileManager.default.temporaryDirectory.appendingPathComponent("zag-profiles-in-\(UUID().uuidString)")
		defer { try? FileManager.default.removeItem(at: output); try? FileManager.default.removeItem(at: input) }
		try! FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
		try! Data([9]).write(to: input.appendingPathComponent("1.mobileprovision"))
		try! Data([8]).write(to: input.appendingPathComponent("0.mobileprovision"))
		try! Data([7]).write(to: input.appendingPathComponent("10.mobileprovision"))
		device = FakeDevice()
		worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")
		events = collect(terminal: [603, -8]) { worker.profiles(output: output, installing: input, emit: $0) }
		expect(device.installedProfiles == [Data([8]), Data([9]), Data([7])], "profiles install in numeric index order")
		expect(events.last?.0 == 603 && events.last?.1 == "5" &&
		       (try? Data(contentsOf: output.appendingPathComponent("0.mobileprovision"))) == Data([8]),
		       "installing profiles returns the device's readback")

		device = FakeDevice(); device.iconError = ZagLegacyDeviceFailure(.unreachable, "down")
		worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")
		events = collect(terminal: [503, -7]) { worker.icons(bundleIDs: ["a", "b", "c"], output: output, emit: $0) }
		expect(events.last?.0 == -7 && device.iconCalls == 1, "icons stop at the first transport failure")

		device = FakeDevice(); device.apps = [app("com.zag.self")]; device.developerMode = false
		worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")
		events = collect(terminal: [113, -2]) { worker.healthCheck(emit: $0) }
		expect(events.map(\.0) == [101, 102, 104, 107, 108, 109, 113], "health check reports the lockdown stages")
		expect(events.first { $0.0 == 107 }?.1 == "Test iPad|iPad6,4|16.7.16|20H000|0", "health check carries Developer Mode as a fifth field")
		expect(events.first { $0.0 == 109 }?.1 == "1|true", "health check reports the app count and Zag Store")

		device = FakeDevice(); device.reach = false
		worker = ZagLegacyLockdownWorker(operations: device, selfBundleID: "com.zag.self")
		events = collect(terminal: [113, -2]) { worker.healthCheck(emit: $0) }
		expect(events.map(\.0) == [101, -2] && events.last?.1.contains("Unable to reach lockdown") == true,
		       "an unreachable port fails the health check without opening a session")
	}

	// MARK: Classification

	static func classification() {
		func kind(_ failure: ZagLegacyDeviceFailure, started: Bool = false) -> ZagRPPairingFailureKind {
			ZagRPPairingFailure.classify(failure.message, installationStarted: started)
		}
		expect(kind(.init(.unreachable, "Connection refused")) == .deviceUnreachable, "unreachable lockdown is retryable as unreachable")
		expect(kind(.init(.missingPairing, "none")) == .pairingFile, "a missing pairing file asks for a pairing file")
		expect(kind(.init(.invalidPairing, "bad")) == .pairingFile, "an unreadable pairing file asks for a pairing file")
		expect(kind(.init(.pairingRejected, "InvalidHostID")) == .pairingRejected, "a rejected pairing suggests re-pairing")
		expect(kind(.init(.timedOut, "Lockdown session")) == .connectionInterrupted, "a timed-out session is a connection problem")
		expect(kind(.init(.service, "installation_proxy did not connect.")) == .sessionSetup, "a service failure is a session problem")
		expect(kind(.init(.installation, "ApplicationVerificationFailed")) == .other, "an installer rejection is never retried")
		expect(kind(.init(.unreachable, "x"), started: true) == .installation, "nothing is retried once installation began")
		expect(!ZagRPPairingFailure.isRetryable(kind(.init(.pairingRejected, "x"))), "a rejected pairing is not retried")
		expect(ZagRPPairingFailure.isRetryable(kind(.init(.unreachable, "x"))), "an unreachable device is retried")
	}

	// MARK: Text

	static func text() {
		let t = ZagLegacyInstallationText.troubleshooting
		expect(t(false, false, false, false, nil).hasPrefix("Import a pairing file"), "without pairing the first step is importing one")
		expect(t(true, true, true, true, true) == ZagLegacyInstallationText.rejected, "a rejected pairing takes priority")
		expect(t(true, false, false, false, nil).contains("Connect Zag VPN"), "without the tunnel the user is told to connect Zag VPN")
		expect(t(true, false, true, false, nil).contains("Reconnect"), "with the tunnel the user is told to reconnect")
		expect(t(true, false, true, true, false).contains("Developer Mode"), "Developer Mode off is explained")
		expect(t(true, false, true, true, true).hasPrefix("Ready"), "a verified setup is ready")
		let renewal = ZagLegacyInstallationText.selfRenewal
		expect(renewal(true, false) == .pairingOnly, "a free Apple ID copy with pairing alone is not reported as renewable")
		expect(renewal(true, true) == .verified, "verified ownership makes the copy renewable")
		expect(renewal(false, false) == .notApplicable, "certificate-signed copies do not need self-renewal")
	}
}
