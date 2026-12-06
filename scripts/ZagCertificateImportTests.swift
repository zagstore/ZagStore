// Certificate import tests (scripts/test-zag-certificate-import.sh): the
// app's own validation, stored-identity records, file handler and import
// queue, compiled for macOS with the same Zsign PKCS#12 policy, against
// synthetic fixtures. Storage and Core Data are replaced by the shims below.
import Foundation
import OSLog

// MARK: Shims for app types the tested files refer to

extension Logger {
	static let misc = Logger(subsystem: "app.zagstore.tests", category: "Misc")
}

final class CertificatePair {
	var uuid: String?
	var password: String?
	init(uuid: String?, password: String?) { self.uuid = uuid; self.password = password }
}

final class Storage {
	static let shared = Storage()
	enum FileRequest: String {
		case certificate = "p12"
		case provision = "mobileprovision"
	}
	var root = URL(fileURLWithPath: "/nonexistent")
	var saveError: Error?
	var saved: [(uuid: String, password: String?)] = []

	var pairs: [CertificatePair] = []
	func getAllCertificates() -> [CertificatePair] { pairs }

	func getUuidDirectory(for cert: CertificatePair) -> URL? {
		cert.uuid.map { root.appendingPathComponent($0) }
	}

	func addCertificate(uuid: String, password: String?, nickname: String?, ppq: Bool, expiration: Date,
						isDefault: Bool, completion: @escaping (Error?) -> Void) {
		if let saveError { completion(saveError); return }
		saved.append((uuid, password))
		completion(nil)
	}
}

extension FileManager {
	func certificates(_ uuid: String) -> URL { Storage.shared.root.appendingPathComponent(uuid) }
}

// MARK: Harness

let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])
func fixture(_ name: String) -> Data { try! Data(contentsOf: fixtures.appendingPathComponent(name)) }
let leaf1 = fixture("leaf1.der")
var passed = 0
func check(_ value: Bool, _ label: String) {
	guard value else { print("FAIL: \(label)"); exit(1) }
	passed += 1
	print("PASS: \(label)")
}
let work = FileManager.default.temporaryDirectory.appendingPathComponent("zag-import-\(UUID().uuidString)")

func entry(_ archive: String, uuid: String = UUID().uuidString) -> URL {
	let directory = work.appendingPathComponent(uuid)
	try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
	try! fixture(archive).write(to: directory.appendingPathComponent("certificate.p12"))
	try! fixture("profile-leaf1.mobileprovision").write(to: directory.appendingPathComponent("profile.mobileprovision"))
	return directory
}

@main
struct ZagCertificateImportTests {
	static func main() async {
		try! FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: work) }
		Storage.shared.root = work
		assetPasswords()
		validation()
		storedRecords()
		await queue()
		await fileHandler()
		print("SUCCESS: \(passed) certificate import checks passed")
	}

	/// Bundled signing assets: exactly one trailing line break and a leading
	/// byte order mark belong to the file; everything else is the password.
	static func assetPasswords() {
		let cases: [([UInt8], String?)] = [
			(Array("pw\n".utf8), "pw"), (Array("pw\r\n".utf8), "pw"), (Array("pw\r".utf8), "pw"),
			(Array("pw".utf8), "pw"), (Array("pw\n\n".utf8), "pw\n"), (Array("pw\r\n\r\n".utf8), "pw\r\n"),
			(Array(" pw \n".utf8), " pw "), (Array("\tpw".utf8), "\tpw"), ([0xEF, 0xBB, 0xBF] + Array("pw\n".utf8), "pw"),
			([], ""), (Array("\n".utf8), ""), (Array("P\u{e4}ss\n".utf8), "P\u{e4}ss"), ([0x70, 0xFF, 0x0A], nil),
			(Array("\n\rpw".utf8), "\n\rpw"),
		]
		for (bytes, expected) in cases {
			check(ZagSigningAssetPassword.decode(Data(bytes)) == expected, "cert.txt \(bytes) decodes to \(String(describing: expected))")
		}
	}

	static func validation() {
		let profile = fixture("profile-leaf1.mobileprovision")
		func validate(_ archive: String, _ password: String, profile: Data = profile, existing: Set<String> = [])
			-> ZagCertificateImportValidation.Result {
			ZagCertificateImportValidation.validate(p12: fixture(archive), profile: profile, password: password, existingUUIDs: existing)
		}
		let accepted = validate("modern-aes256-sha256mac.p12", "test-only")
		check(accepted.validated?.certificate == leaf1 && accepted.validated?.p12 == fixture("modern-aes256-sha256mac.p12"),
			  "validation returns the verified certificate and exactly the bytes it checked")
		for (archive, password) in [("null-password.p12", ""), ("empty-password.p12", ""), ("pbmac1-unicode.p12", "P\u{e4}ss-\u{442}\u{435}\u{441}\u{442}-\u{5bc6}\u{78bc}"),
									("no-localkeyid.p12", "test-only"), ("aes128-sha256mac.p12", "test-only"),
									("des-cbc-pbes2.p12", "test-only"), ("trailing-newline.p12", "test-only")] {
			check(validate(archive, password).isValid, "\(archive) is accepted (Apple's importer refuses or misreads it)")
		}
		let refusals: [(String, String, String)] = [
			("modern-aes256-sha256mac.p12", "test-only ", "incorrect"),
			("modern-aes256-sha256mac.p12", "", "incorrect"),
			("no-mac.p12", "test-only", "no password-based integrity"),
			("two-identities.p12", "test-only", "more than one signing identity"),
			("key-mismatch.p12", "test-only", "does not belong"),
			("trailing-payload.p12", "test-only", "unexpected data"),
			("iter-mac-8m.p12", "test-only", "expensive"),
		]
		for (archive, password, text) in refusals {
			let result = validate(archive, password)
			check(!result.isValid && result.validated == nil && result.message.contains(text), "\(archive) with \"\(password)\" is refused: \(text)")
		}
		check(validate("modern-aes256-sha256mac.p12", "test-only", profile: fixture("profile-leaf2.mobileprovision")).message
				.contains("does not match the provisioning profile"), "a certificate outside the profile is refused")
		let uuid = accepted.validated!.profileUUID
		check(!validate("modern-aes256-sha256mac.p12", "test-only", existing: [uuid]).isValid, "an existing profile UUID is refused")
		// Handoff inspects once and passes the result in: no second decryption.
		let inspection = ZagCertificateArchive.inspect(fixture("modern-aes256-sha256mac.p12"), password: "test-only")
		check(ZagCertificateImportValidation.validate(p12: fixture("modern-aes256-sha256mac.p12"), profile: profile, password: "test-only",
													 existingUUIDs: [], inspection: inspection).isValid, "a supplied inspection is reused")
	}

	static func storedRecords() {
		let record = ZagCertificateArchive.recordName
		// An entry imported by an earlier version (no record) is inspected once
		// and recorded; afterwards the record answers without decrypting.
		let legacy = entry("pbmac1.p12")
		check(ZagCertificateArchive.storedCertificate(directory: legacy, password: "test-only") == leaf1, "an older entry is identified by its verified certificate")
		check(FileManager.default.fileExists(atPath: legacy.appendingPathComponent(record).path), "its record is written")
		check(ZagCertificateArchive.storedCertificate(directory: legacy, password: "not used") == leaf1, "the record answers without the archive being decrypted")
		// A record never outlives the exact archive it describes.
		try! fixture("modern-aes256-sha256mac.p12").write(to: legacy.appendingPathComponent("certificate.p12"))
		check(ZagCertificateArchive.storedCertificate(directory: legacy, password: "wrong") == nil, "a replaced archive is checked again, not trusted from the old record")
		try! Data("{not json".utf8).write(to: legacy.appendingPathComponent(record))
		check(ZagCertificateArchive.storedCertificate(directory: legacy, password: "test-only") == leaf1, "a damaged record is rebuilt from the archive")
		let forged = entry("modern-aes256-sha256mac.p12")
		try! ZagCertificateArchive.writeRecord(certificate: fixture("leaf2.der"), archive: fixture("pbmac1.p12"), in: forged)
		check(ZagCertificateArchive.storedCertificate(directory: forged, password: "test-only") == leaf1, "a record for other bytes is ignored")
		// Entries that cannot be read never block the others (handoff duplicate check).
		let missing = work.appendingPathComponent(UUID().uuidString)
		let unreadable = entry("modern-aes256-sha256mac.p12")
		chmod(unreadable.appendingPathComponent("certificate.p12").path, 0)
		let wrongPassword = entry("modern-aes256-sha256mac.p12")
		let good = entry("legacy-rc2-3des-sha1mac.p12")
		let results = [missing, unreadable, wrongPassword, good].enumerated().map { index, directory in
			ZagCertificateArchive.storedCertificate(directory: directory, password: index == 2 ? "wrong" : "test-only")
		}
		check(results == [nil, nil, nil, leaf1], "missing, unreadable and undecryptable entries are skipped; the good one is found")
		check(!FileManager.default.fileExists(atPath: wrongPassword.appendingPathComponent(record).path), "nothing is recorded for an entry that failed")
		chmod(unreadable.appendingPathComponent("certificate.p12").path, 0o600)
		// Concurrent lookups agree.
		let group = DispatchGroup(), lock = NSLock()
		var answers: [Data?] = []
		for _ in 0..<16 {
			DispatchQueue.global().async(group: group) {
				let answer = ZagCertificateArchive.storedCertificate(directory: entry("rc4-128.p12"), password: "test-only")
				lock.lock(); answers.append(answer); lock.unlock()
			}
		}
		group.wait()
		check(answers.count == 16 && answers.allSatisfy { $0 == leaf1 }, "16 concurrent first-time lookups all succeed")
	}

	@MainActor
	static func queue() async {
		var order: [String] = []
		async let first: Void = ZagCertificateImportQueue.run {
			order.append("first start")
			try? await Task.sleep(nanoseconds: 200_000_000)
			order.append("first end")
		}
		try? await Task.sleep(nanoseconds: 20_000_000)
		async let second: Void = ZagCertificateImportQueue.run { order.append("second") }
		_ = await (first, second)
		check(order == ["first start", "first end", "second"], "imports run one at a time, in order")
		let value = await ZagCertificateImportQueue.run { 42 }
		check(value == 42, "the queue returns the import's result")
	}

	static func fileHandler() async {
		let validated = ZagCertificateImportValidation.validate(p12: fixture("pbmac1-empty.p12"), profile: fixture("profile-leaf1.mobileprovision"),
															   password: "", existingUUIDs: []).validated!
		let before = Set((try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? [])
		Storage.shared.saveError = NSError(domain: "test", code: 1)
		let failing = CertificateFileHandler(certificate: validated)
		var failed = false
		do { try await failing.copy(); try await failing.addToDatabase() } catch { failed = true }
		check(failed && Set((try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? []) == before,
			  "a failed save leaves no files behind")
		Storage.shared.saveError = nil
		let handler = CertificateFileHandler(certificate: validated, nickname: "Synthetic")
		try! await handler.copy()
		try! await handler.addToDatabase()
		let saved = Storage.shared.saved.last!
		let directory = work.appendingPathComponent(saved.uuid)
		check(saved.password == "", "an explicitly empty password is stored as empty")
		check((try? Data(contentsOf: directory.appendingPathComponent("certificate.p12"))) == validated.p12,
			  "the stored archive is exactly the validated bytes")
		check(ZagCertificateArchive.storedCertificate(directory: directory, password: "not used") == leaf1,
			  "the stored identity's record is written at import")
	}
}
