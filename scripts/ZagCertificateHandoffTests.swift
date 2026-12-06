import Foundation
import CryptoKit

// Test harness for the BYOC certificate handoff (App side), compiled with
// Feather/Utilities/BYOC/{ZagCertificateHandoff,ZagCertificateHandoffFlow,ZagCodeSignatureSigner}.swift
// by scripts/test-zag-byoc-handoff.sh. Synthetic data only.
//   unit
//   keygen                         -> {"private","public"} (software key, base64url)
//   open VECTOR.json               (Node-sealed vectors and tamper cases)
//   signer BINARY SIGNER.der OTHER.der
//   e2e BASE TOKEN VAULT LINK SHA256 register|resume

typealias H = ZagCertificateHandoff
nonisolated(unsafe) var failures = 0
func check(_ condition: Bool, _ name: String) {
	if condition { print("PASS \(name)") } else { print("FAIL \(name)"); failures += 1 }
}
func fail(_ message: String) -> Never { FileHandle.standardError.write(Data((message + "\n").utf8)); exit(2) }
func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

struct FileVault: ZagHandoffVault {
	let url: URL
	func load() -> ZagHandoffTransaction? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ZagHandoffTransaction.self, from: $0) } }
	func save(_ transaction: ZagHandoffTransaction) throws { try JSONEncoder().encode(transaction).write(to: url, options: .atomic) }
	func delete() { try? FileManager.default.removeItem(at: url) }
}

let id = String(repeating: "ab", count: 16), job = String(repeating: "cd", count: 16)
let nonce32 = H.b64url(Data(repeating: 7, count: 32))

func unit() {
	let good = "zagstore://byoc-handoff?v=1&h=\(id)&n=\(nonce32)&o=zagstore.app"
	check(H.Link.parse(URL(string: good)!) == H.Link(id: id, nonce: Data(repeating: 7, count: 32), origin: "zagstore.app"), "link: valid")
	let bad = [
		good.replacingOccurrences(of: "o=zagstore.app", with: "o=preview.zagstore.app"),
		good.replacingOccurrences(of: "o=zagstore.app", with: "o=evil.example"),
		good.replacingOccurrences(of: "v=1", with: "v=2"),
		good.replacingOccurrences(of: "zagstore://", with: "feather://"),
		good.replacingOccurrences(of: "byoc-handoff", with: "byoc-handoff.evil"),
		good.replacingOccurrences(of: id, with: id.uppercased()),
		good.replacingOccurrences(of: id, with: String(id.dropLast())),
		good.replacingOccurrences(of: nonce32, with: String(nonce32.dropLast())),
		good.replacingOccurrences(of: nonce32, with: nonce32 + "="),
		good + "&x=1", good + "&h=\(id)", good + "#f",
		good.replacingOccurrences(of: "?", with: "/path?"),
		good.replacingOccurrences(of: "byoc-handoff", with: "u:p@byoc-handoff"),
		good.replacingOccurrences(of: "byoc-handoff", with: "byoc-handoff:443"),
		"zagstore://byoc-handoff?v=1&h=\(id)&o=zagstore.app&o=zagstore.app",
	]
	for (index, text) in bad.enumerated() {
		check(URL(string: text).flatMap { H.Link.parse($0) } == nil, "link: rejects case \(index)")
	}

	// Frame parsing
	func frame(_ p12: Int, _ profile: Int, _ password: Int, extra: Int = 0, magic: String = "ZHP1") -> Data {
		var data = Data(magic.utf8)
		for n in [p12, profile, password] { data += withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
		return data + Data(repeating: 1, count: p12) + Data(repeating: 2, count: profile) + Data(repeating: 0x61, count: password + extra)
	}
	let parsed = try? H.parseFrame(frame(3, 4, 5))
	check(parsed?.p12 == Data(repeating: 1, count: 3) && parsed?.profile == Data(repeating: 2, count: 4) && parsed?.password == "aaaaa", "frame: valid")
	// Beta 8: a zero-length password is an explicitly empty password.
	check((try? H.parseFrame(frame(3, 4, 0)))?.password == "", "frame: an empty password is kept as an empty password")
	for (index, data) in [frame(0, 4, 5), frame(3, 0, 5), frame(3, 4, 5, extra: 1), frame(3, 4, 5).dropLast(),
						  frame(3, 4, 5, magic: "ZHP2"), frame(H.maxP12 + 1, 1, 1), frame(1, 1, H.maxPassword + 1), Data("ZHP1".utf8)].enumerated() {
		check((try? H.parseFrame(Data(data))) == nil, "frame: rejects case \(index)")
	}
	var badUTF8 = frame(1, 1, 1); badUTF8[badUTF8.count - 1] = 0xFF
	check((try? H.parseFrame(badUTF8)) == nil, "frame: rejects invalid UTF-8 password")
	check(H.maxEnvelope == 2_101_361 && H.maxFrame == 2_101_264, "limits match the specification")

	// Transcript validation
	let key = H.b64url(Data([4]) + Data(repeating: 9, count: 64)), app = H.b64url(Data(repeating: 1, count: 16))
	check((try? H.transcript(id: id, jobID: job, expiresAt: 1, origin: "preview.zagstore.app", recipientKey: key, appNonce: app)) != nil, "transcript: valid")
	let invalid: [() throws -> Data] = [
		{ try H.transcript(id: id + "\"", jobID: job, expiresAt: 1, origin: "preview.zagstore.app", recipientKey: key, appNonce: app) },
		{ try H.transcript(id: id, jobID: job, expiresAt: 0, origin: "preview.zagstore.app", recipientKey: key, appNonce: app) },
		{ try H.transcript(id: id, jobID: job, expiresAt: 1, origin: "Preview.zagstore.app", recipientKey: key, appNonce: app) },
		{ try H.transcript(id: id, jobID: job, expiresAt: 1, origin: "a\",\"b", recipientKey: key, appNonce: app) },
		{ try H.transcript(id: id, jobID: job, expiresAt: 1, origin: "preview.zagstore.app", recipientKey: app, appNonce: app) },
		{ try H.transcript(id: id, jobID: job, expiresAt: 1, origin: "preview.zagstore.app", recipientKey: key, appNonce: key) },
	]
	for (index, call) in invalid.enumerated() {
		check((try? call()) == nil, "transcript: rejects case \(index)")
	}
	check(H.displayCode("012345") == "012 345", "code: display grouping")

	// Fresh installation is conservative: every fact known and empty.
	check(ZagHandoffInstallState(certificates: 0, appleIDs: 0, pairingRecord: false, signingPreference: false, onboardingCompleted: false).isFresh, "fresh: all empty")
	for (index, state) in [
		ZagHandoffInstallState(certificates: 1, appleIDs: 0, pairingRecord: false, signingPreference: false, onboardingCompleted: false),
		ZagHandoffInstallState(certificates: 0, appleIDs: 1, pairingRecord: false, signingPreference: false, onboardingCompleted: false),
		ZagHandoffInstallState(certificates: 0, appleIDs: 0, pairingRecord: true, signingPreference: false, onboardingCompleted: false),
		ZagHandoffInstallState(certificates: 0, appleIDs: 0, pairingRecord: false, signingPreference: true),
		ZagHandoffInstallState(certificates: nil, appleIDs: 0, pairingRecord: false, signingPreference: false, onboardingCompleted: false),
		ZagHandoffInstallState(certificates: 0, appleIDs: nil, pairingRecord: false, signingPreference: false, onboardingCompleted: false),
		ZagHandoffInstallState(certificates: 0, appleIDs: 0, pairingRecord: nil, signingPreference: false, onboardingCompleted: false),
		ZagHandoffInstallState(certificates: 0, appleIDs: 0, pairingRecord: false, signingPreference: nil, onboardingCompleted: false),
		ZagHandoffInstallState(certificates: 0, appleIDs: 0, pairingRecord: false, signingPreference: false, onboardingCompleted: true),
		ZagHandoffInstallState(certificates: 0, appleIDs: 0, pairingRecord: false, signingPreference: false),
	].enumerated() {
		check(!state.isFresh, "fresh: existing or unknown case \(index)")
	}

	// Saved transactions survive termination (Codable, software key restores).
	let software = P256.KeyAgreement.PrivateKey()
	let transaction = ZagHandoffTransaction(link: H.Link(id: id, nonce: Data(repeating: 7, count: 32), origin: "preview.zagstore.app"),
											keyKind: .software, keyData: software.rawRepresentation, appNonce: app,
											secret: nonce32, jobID: job, expiresAt: Int(Date().timeIntervalSince1970) + 60)
	let restored = try? JSONDecoder().decode(ZagHandoffTransaction.self, from: JSONEncoder().encode(transaction))
	check(restored == transaction, "transaction: round trip")
	check((try? ZagHandoffKey.restore(kind: .software, stored: software.rawRepresentation))?.publicKey.x963Representation
		  == software.publicKey.x963Representation, "transaction: key restores")
}

func keygen() {
	let key = P256.KeyAgreement.PrivateKey()
	let out = ["private": H.b64url(key.rawRepresentation), "public": H.b64url(key.publicKey.x963Representation)]
	print(String(data: try! JSONSerialization.data(withJSONObject: out, options: .sortedKeys), encoding: .utf8)!)
}

func openVectors(_ path: String) {
	guard let data = FileManager.default.contents(atPath: path),
		  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
		  let fields = json["fields"] as? [String: Any], let privateText = json["private"] as? String,
		  let privateRaw = H.unb64url(privateText, length: 32),
		  let key = try? ZagHandoffKey.restore(kind: .software, stored: privateRaw),
		  let nB = (json["nB"] as? String).flatMap({ H.unb64url($0, length: 32) }),
		  let cases = json["cases"] as? [[String: Any]] else { fail("bad vector file") }
	guard let t = try? H.transcript(id: fields["id"] as! String, jobID: fields["job_id"] as! String,
									expiresAt: fields["expires_at"] as! Int, origin: fields["origin"] as! String,
									recipientKey: fields["recipient_key"] as! String, appNonce: fields["app_nonce"] as! String) else { fail("transcript") }
	check(hex(t) == json["transcript"] as? String, "vectors: transcript equals Node")
	check(hex(t) == json["transcript_python"] as? String, "vectors: transcript equals independent Python")
	check(H.code(nonce: nB, transcript: t) == json["code"] as? String, "vectors: code equals Node")
	check(H.code(nonce: Data(repeating: 0, count: 32), transcript: t) != json["code"] as? String, "vectors: code depends on nB")
	for item in cases {
		let name = item["name"] as! String
		let envelope = Data(base64Encoded: item["envelope"] as! String)!
		let useT = (item["transcript"] as? String).map { Data(hexString: $0) } ?? t
		let useN = (item["nB"] as? String).flatMap { H.unb64url($0, length: 32) } ?? nB
		let opened = try? H.parseFrame(H.open(envelope, transcript: useT, nonce: useN, key: key))
		if let expect = item["expect"] as? [String: String] {
			check(opened.map { hex(Data(SHA256.hash(data: $0.p12))) } == expect["p12"]
				  && opened.map { hex(Data(SHA256.hash(data: $0.profile))) } == expect["profile"]
				  && opened?.password == expect["password"], "open: \(name)")
		} else {
			check(opened == nil, "open: rejects \(name)")
		}
	}
	// A different recipient key cannot open the valid envelope.
	if let valid = cases.first(where: { $0["expect"] != nil }), let envelope = Data(base64Encoded: valid["envelope"] as! String) {
		let other = try! ZagHandoffKey.restore(kind: .software, stored: P256.KeyAgreement.PrivateKey().rawRepresentation)
		check((try? H.open(envelope, transcript: t, nonce: nB, key: other)) == nil, "open: rejects another recipient key")
	}
}

extension Data {
	init(hexString: String) {
		var bytes = [UInt8](), chars = Array(hexString)
		stride(from: 0, to: chars.count - 1, by: 2).forEach { bytes.append(UInt8(String(chars[$0...$0 + 1]), radix: 16)!) }
		self.init(bytes)
	}
}

func signer(_ binary: String, _ expected: String, _ other: String) {
	let found = ZagCodeSignatureSigner.certificate(ofExecutable: URL(fileURLWithPath: binary))
	let want = FileManager.default.contents(atPath: expected), notWant = FileManager.default.contents(atPath: other)
	check(found != nil, "signer: extracted from \(URL(fileURLWithPath: binary).lastPathComponent)")
	check(found == want, "signer: equals the signing certificate")
	check(found != notWant, "signer: differs from the profile's other certificate")
	// Truncation reaches the signature only in a thin file (a fat file ends with its last slice).
	if let data = FileManager.default.contents(atPath: binary), data.prefix(4) == Data([0xCF, 0xFA, 0xED, 0xFE]) {
		var truncated = data.prefix(data.count - 64)
		check(ZagCodeSignatureSigner.signatureBlob(in: Data(truncated)) == nil
			  || ZagCodeSignatureSigner.certificate(ofExecutable: { let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString); try! truncated.write(to: u); return u }()) == nil,
			  "signer: truncated signature is rejected")
		truncated = Data()
		check(ZagCodeSignatureSigner.signatureBlob(in: Data(repeating: 0, count: 64)) == nil, "signer: non-Mach-O is rejected")
	}
}

@MainActor
func e2e(base: String, token: String, vault: String, link: String, expected: String, mode: String) async {
	let configuration = URLSessionConfiguration.ephemeral
	configuration.httpAdditionalHeaders = ["Authorization": token]
	let session = URLSession(configuration: configuration)
	var imported = false
	let flow = ZagCertificateHandoffFlow(vault: FileVault(url: URL(fileURLWithPath: vault)),
										 client: { _ in ZagHandoffClient(base: URL(string: base)!, session: session) }) { contents in
		let digest = hex(Data(SHA256.hash(data: contents.p12 + contents.profile + Data(contents.password.utf8))))
		imported = digest == expected
		return imported ? .imported(selected: true, profile: "synthetic") : .invalid("digest mismatch")
	}
	if mode == "register" {
		guard let parsed = H.Link.parse(URL(string: link)!) else { fail("link rejected") }
		await flow.open(parsed)
		guard case .code(let code) = flow.phase else { fail("no code: \(flow.phase)") }
		print("CODE \(code)")
		return  // the process ends, as if iOS terminated Zag Store while Safari is in front
	}
	for _ in 0..<150 {
		await flow.resume()
		if case .done = flow.phase { break }
		if case .failed(let message) = flow.phase { fail("failed: \(message)") }
		try? await Task.sleep(nanoseconds: 100_000_000)
	}
	check(flow.phase == .done(.imported(selected: true, profile: "synthetic")) && imported, "e2e: App redeemed, opened and imported")
	check(!FileManager.default.fileExists(atPath: vault), "e2e: saved transaction deleted after the result")
}

@main
enum Harness {
	@MainActor static func main() async {
		let args = CommandLine.arguments
		switch args.count > 1 ? args[1] : "" {
		case "unit": unit()
		case "keygen": keygen()
		case "open" where args.count == 3: openVectors(args[2])
		case "signer" where args.count == 5: signer(args[2], args[3], args[4])
		case "e2e" where args.count == 8:
			await e2e(base: args[2], token: args[3], vault: args[4], link: args[5], expected: args[6], mode: args[7])
		default: fail("usage: unit | keygen | open VECTOR | signer BIN SIGNER OTHER | e2e BASE TOKEN VAULT LINK SHA register|resume")
		}
		if failures > 0 { print("\(failures) FAILED"); exit(1) }
	}
}
