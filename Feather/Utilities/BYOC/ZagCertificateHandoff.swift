#if ZAG_BYOC_HANDOFF
import Foundation
import CryptoKit
import Security

/// BYOC certificate handoff (zag-byoc-cert-handoff-v1), App side, preview only.
/// The Safari page that uploaded a certificate seals it for a key created here,
/// after the user types the code shown here into that page. Specification:
/// docs/BYOC-CERTIFICATE-HANDOFF-SPEC.md (revision 2).
enum ZagCertificateHandoff {
	static let protocolName = "zag-byoc-cert-handoff-v1"
	/// BYOC origins this build accepts in a link (production only).
	static let allowedHosts: Set<String> = ["zagstore.app"]
	static let maxP12 = 1_048_576, maxProfile = 1_048_576, maxPassword = 4096
	/// What this app accepts beyond version 1, declared when it registers.
	static let features = ["empty-password"]
	static let maxFrame = 16 + maxP12 + maxProfile + maxPassword
	static let maxEnvelope = 4 + 65 + 12 + maxFrame + 16

	enum Failure: Error, Equatable {
		case invalidLink, invalidResponse, conflict, expired, gone, notFound, unavailable, invalidPayload
	}

	// MARK: Link

	struct Link: Equatable, Codable {
		let id: String
		let nonce: Data
		let origin: String

		/// `zagstore://byoc-handoff?v=1&h=<32 hex>&n=<base64url 32 bytes>&o=<host>`
		static func parse(_ url: URL, allowedHosts: Set<String> = ZagCertificateHandoff.allowedHosts) -> Link? {
			guard url.scheme?.lowercased() == "zagstore", url.host?.lowercased() == "byoc-handoff",
				  url.path.isEmpty || url.path == "/", url.absoluteString.utf8.count <= 512,
				  let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
				  parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
				  let items = parts.queryItems, items.count == 4,
				  Set(items.map(\.name)).count == 4 else { return nil }
			let value = { (name: String) in items.first { $0.name == name }?.value }
			guard value("v") == "1", let id = value("h"), isHex32(id),
				  let nonce = value("n").flatMap({ unb64url($0, length: 32) }),
				  let origin = value("o"), allowedHosts.contains(origin) else { return nil }
			return Link(id: id, nonce: nonce, origin: origin)
		}
	}

	// MARK: Transcript and code

	/// SHA-256 of the fixed-order JSON (spec §7.1). Every value is checked
	/// against an alphabet JSON never escapes.
	static func transcript(id: String, jobID: String, expiresAt: Int, origin: String,
						   recipientKey: String, appNonce: String) throws -> Data {
		guard isHex32(id), isHex32(jobID), expiresAt > 0,
			  origin.range(of: "^[a-z0-9.-]{1,253}$", options: .regularExpression) != nil,
			  unb64url(recipientKey, length: 65) != nil, unb64url(appNonce, length: 16) != nil else {
			throw Failure.invalidResponse
		}
		let json = "{\"app_nonce\":\"\(appNonce)\",\"expires_at\":\(expiresAt),\"id\":\"\(id)\",\"job_id\":\"\(jobID)\","
			+ "\"origin\":\"\(origin)\",\"protocol\":\"\(protocolName)\",\"recipient_key\":\"\(recipientKey)\"}"
		return Data(SHA256.hash(data: Data(json.utf8)))
	}

	/// First four bytes of HMAC-SHA-256(nB, "zag-byoc-sas" ‖ T), mod 10⁶.
	static func code(nonce: Data, transcript: Data) -> String {
		let mac = Data(HMAC<SHA256>.authenticationCode(for: Data("zag-byoc-sas".utf8) + transcript, using: SymmetricKey(data: nonce)))
		let value = mac.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
		return String(format: "%06u", value % 1_000_000)
	}

	static func displayCode(_ code: String) -> String { "\(code.prefix(3)) \(code.suffix(3))" }

	// MARK: Envelope and frame

	/// Opens `"ZHC1" | E.pub | iv | ct+tag` (spec §7.4).
	static func open(_ envelope: Data, transcript: Data, nonce: Data, key: ZagHandoffKey) throws -> Data {
		let bytes = Data(envelope)
		guard bytes.count >= 4 + 65 + 12 + 17 + 16, bytes.count <= maxEnvelope,
			  bytes.prefix(4) == Data("ZHC1".utf8) else { throw Failure.invalidPayload }
		do {
			let ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: bytes.subdata(in: 4..<69))
			let shared = try key.sharedSecret(with: ephemeral)
			let symmetric = shared.hkdfDerivedSymmetricKey(using: SHA256.self,
														   salt: Data(SHA256.hash(data: transcript + nonce)),
														   sharedInfo: Data("\(protocolName) key".utf8), outputByteCount: 32)
			let box = try AES.GCM.SealedBox(combined: bytes.subdata(in: 69..<bytes.count))
			return try AES.GCM.open(box, using: symmetric, authenticating: transcript)
		} catch {
			throw Failure.invalidPayload
		}
	}

	struct Contents {
		let p12: Data
		let profile: Data
		let password: String
	}

	/// `"ZHP1" | u32 p12 | u32 profile | u32 password | bytes` (spec §7.3).
	static func parseFrame(_ frame: Data) throws -> Contents {
		let bytes = Data(frame)
		guard bytes.count >= 16, bytes.count <= maxFrame, bytes.prefix(4) == Data("ZHP1".utf8) else { throw Failure.invalidPayload }
		let length = { (at: Int) in Int(bytes[at..<at + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }) }
		let p12 = length(4), profile = length(8), password = length(12)
		// A zero-length password is an explicitly empty one (Beta 8 and later;
		// the website sends it only to apps that accept it).
		guard (1...maxP12).contains(p12), (1...maxProfile).contains(profile), (0...maxPassword).contains(password),
			  16 + p12 + profile + password == bytes.count,
			  let text = String(data: bytes.subdata(in: 16 + p12 + profile..<bytes.count), encoding: .utf8) else {
			throw Failure.invalidPayload
		}
		return Contents(p12: bytes.subdata(in: 16..<16 + p12), profile: bytes.subdata(in: 16 + p12..<16 + p12 + profile), password: text)
	}

	// MARK: Encoding

	static func isHex32(_ text: String) -> Bool {
		text.utf8.count == 32 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
	}

	static func b64url(_ data: Data) -> String {
		data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
			.replacingOccurrences(of: "=", with: "")
	}

	static func unb64url(_ text: String, length: Int) -> Data? {
		guard !text.isEmpty, text.utf8.count <= 128,
			  text.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
		var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
		base += String(repeating: "=", count: (4 - base.count % 4) % 4)
		guard let data = Data(base64Encoded: base), data.count == length, b64url(data) == text else { return nil }
		return data
	}
}

// MARK: - Fresh installation

/// Whether an installation counts as fresh for the certificate handoff (spec
/// §9.3). Every fact must be known and empty; anything unknown means existing,
/// so accounts, certificates, pairing records and preferences are never
/// changed without the user asking.
struct ZagHandoffInstallState: Equatable {
	var certificates: Int?
	var appleIDs: Int?
	var pairingRecord: Bool?
	var signingPreference: Bool?
	var onboardingCompleted: Bool? = nil

	var isFresh: Bool { certificates == 0 && appleIDs == 0 && pairingRecord == false && signingPreference == false && onboardingCompleted == false }
}

// MARK: - Recipient key

/// The App's key-agreement key: Secure Enclave where available, otherwise a
/// software key (simulator, tests). It is kept only for one transaction.
struct ZagHandoffKey {
	enum Kind: String, Codable { case secureEnclave, software }
	let kind: Kind
	let stored: Data
	private let agree: (P256.KeyAgreement.PublicKey) throws -> SharedSecret
	let publicKey: P256.KeyAgreement.PublicKey

	static func create() throws -> ZagHandoffKey {
		if SecureEnclave.isAvailable, let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey() {
			return ZagHandoffKey(kind: .secureEnclave, stored: key.dataRepresentation, agree: key.sharedSecretFromKeyAgreement, publicKey: key.publicKey)
		}
		let key = P256.KeyAgreement.PrivateKey()
		return ZagHandoffKey(kind: .software, stored: key.rawRepresentation, agree: key.sharedSecretFromKeyAgreement, publicKey: key.publicKey)
	}

	static func restore(kind: Kind, stored: Data) throws -> ZagHandoffKey {
		switch kind {
		case .secureEnclave:
			let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: stored)
			return ZagHandoffKey(kind: kind, stored: stored, agree: key.sharedSecretFromKeyAgreement, publicKey: key.publicKey)
		case .software:
			let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: stored)
			return ZagHandoffKey(kind: kind, stored: stored, agree: key.sharedSecretFromKeyAgreement, publicKey: key.publicKey)
		}
	}

	func sharedSecret(with peer: P256.KeyAgreement.PublicKey) throws -> SharedSecret { try agree(peer) }
}

// MARK: - Saved transaction

/// What the App must keep while Safari is in front (spec §5.7): the link, its
/// key, R and the registration values. Kept in the Keychain, this device only,
/// and deleted at every terminal state.
struct ZagHandoffTransaction: Codable, Equatable {
	let link: ZagCertificateHandoff.Link
	let keyKind: ZagHandoffKey.Kind
	let keyData: Data
	let appNonce: String
	let secret: String
	let jobID: String
	let expiresAt: Int

	var isExpired: Bool { Date().timeIntervalSince1970 >= TimeInterval(expiresAt) }

	func transcript(publicKey: P256.KeyAgreement.PublicKey) throws -> Data {
		try ZagCertificateHandoff.transcript(id: link.id, jobID: jobID, expiresAt: expiresAt, origin: link.origin,
											 recipientKey: ZagCertificateHandoff.b64url(publicKey.x963Representation), appNonce: appNonce)
	}
}

protocol ZagHandoffVault {
	func load() -> ZagHandoffTransaction?
	func save(_ transaction: ZagHandoffTransaction) throws
	func delete()
}

struct ZagKeychainHandoffVault: ZagHandoffVault {
	private let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
										kSecAttrService as String: "app.zagstore.byoc-handoff",
										kSecAttrAccount as String: "current"]

	func load() -> ZagHandoffTransaction? {
		var result: CFTypeRef?
		var search = query
		search[kSecReturnData as String] = true
		guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
		return try? JSONDecoder().decode(ZagHandoffTransaction.self, from: data)
	}

	func save(_ transaction: ZagHandoffTransaction) throws {
		delete()
		var item = query
		item[kSecValueData as String] = try JSONEncoder().encode(transaction)
		item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
		guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw ZagCertificateHandoff.Failure.unavailable }
	}

	func delete() { SecItemDelete(query as CFDictionary) }
}

// MARK: - Gateway client

struct ZagHandoffClient {
	private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
		func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
						newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
			completionHandler(nil)
		}
	}

	struct State: Decodable { let state: String; let job_id: String; let expires_at: Int; let outcome: String? }
	private struct Registration: Decodable { let secret: String; let job_id: String; let expires_at: Int }

	let base: URL
	var session: URLSession = .shared

	/// The fixed path on the link's origin (HTTPS only).
	init(origin: String) {
		self.base = URL(string: "https://\(origin)/byoc-private/v1/handoff")!
	}

	/// Tests only: any base URL (for example a loopback gateway).
	init(base: URL, session: URLSession = .shared) {
		self.base = base
		self.session = session
	}

	func register(_ id: String, recipientKey: String, appNonce: String) async throws -> (secret: String, jobID: String, expiresAt: Int) {
		// ZAG_HANDOFF_FEATURES_V1: the page sends an empty password only to an app
		// that declares it (Beta 7 parses no empty password and declares nothing).
		let body = try JSONSerialization.data(withJSONObject: [
			"recipient_key": recipientKey, "app_nonce": appNonce, "features": ZagCertificateHandoff.features,
		] as [String: Any])
		let data = try await send(id, "recipient", method: "POST", secret: nil, body: body, type: "application/json")
		guard let answer = try? JSONDecoder().decode(Registration.self, from: data),
			  ZagCertificateHandoff.unb64url(answer.secret, length: 32) != nil,
			  ZagCertificateHandoff.isHex32(answer.job_id) else { throw ZagCertificateHandoff.Failure.invalidResponse }
		return (answer.secret, answer.job_id, answer.expires_at)
	}

	func state(_ id: String, secret: String) async throws -> State {
		let data = try await send(id, "state", method: "GET", secret: secret)
		guard let state = try? JSONDecoder().decode(State.self, from: data) else { throw ZagCertificateHandoff.Failure.invalidResponse }
		return state
	}

	func redeem(_ id: String, secret: String) async throws -> Data {
		try await send(id, "redeem", method: "POST", secret: secret, limit: ZagCertificateHandoff.maxEnvelope)
	}

	func result(_ id: String, secret: String, outcome: String) async throws {
		let body = try JSONSerialization.data(withJSONObject: ["outcome": outcome])
		_ = try await send(id, "result", method: "POST", secret: secret, body: body, type: "application/json")
	}

	func cancel(_ id: String, secret: String) async throws {
		_ = try await send(id, "cancel", method: "POST", secret: secret)
	}

	private func send(_ id: String, _ action: String, method: String, secret: String?, body: Data? = nil,
					  type: String? = nil, limit: Int = 4096) async throws -> Data {
		var request = URLRequest(url: base.appendingPathComponent(id).appendingPathComponent(action), timeoutInterval: 20)
		request.httpMethod = method
		request.httpBody = body
		request.cachePolicy = .reloadIgnoringLocalCacheData
		if let type { request.setValue(type, forHTTPHeaderField: "Content-Type") }
		if let secret { request.setValue(secret, forHTTPHeaderField: "X-Zag-Handoff-Secret") }
		let (data, response): (Data, URLResponse)
		do {
			(data, response) = try await session.data(for: request, delegate: RejectRedirects())
		} catch is URLError {
			throw ZagCertificateHandoff.Failure.unavailable
		}
		guard let http = response as? HTTPURLResponse else { throw ZagCertificateHandoff.Failure.unavailable }
		switch http.statusCode {
		case 200: break
		case 300..<400: throw ZagCertificateHandoff.Failure.invalidResponse
		case 404: throw ZagCertificateHandoff.Failure.notFound
		case 409: throw ZagCertificateHandoff.Failure.conflict
		case 410: throw ZagCertificateHandoff.Failure.gone
		default: throw ZagCertificateHandoff.Failure.unavailable
		}
		guard data.count <= limit else { throw ZagCertificateHandoff.Failure.invalidResponse }
		return data
	}
}
#endif
