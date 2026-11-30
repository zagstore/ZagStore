import Foundation
import CryptoKit

/// Desktop pairing delivery, protocol version 1. The trusted Mac that
/// installed this copy (zLoader) sends the device's lockdown pairing record
/// over the authenticated USB setup channel of `ZagIdentityHandoffEnvelope`.
/// The contract is docs/PAIRING-HANDOFF-PROTOCOL.md.
///
/// - The app writes a `Request` only after the user agrees. It names a fresh
///   X25519 recipient key, so a response is readable only by this request.
/// - The Mac seals a `Payload` to that key (`seal`). The request bytes are
///   the AES-GCM associated data and the HKDF salt, so a response for one
///   request can never be replayed against another.
/// - Every file is wrapped with the bootstrap HMAC under its own label.
/// - The app reports the outcome in an `Acknowledgement`. `staged` is not
///   final: a valid record that the device has not yet confirmed.
/// - When the request advertises `pairing-failure-v1`, the Mac may instead
///   answer on the response path with a `FailureNotice` (label
///   "pairing-failure"): a terminal, request-bound "could not prepare".
enum ZagPairingHandoff {
	static let protocolVersion = 1

	static let requestPath = "Library/Caches/ZagPairingRequest.json"
	static let responsePath = "Library/Caches/ZagPairingResponse.json"
	static let acknowledgementPath = "Library/Caches/ZagPairingAcknowledgement.json"

	static let requestLabel = "pairing-request"
	static let responseLabel = "pairing-response"
	static let failureLabel = "pairing-failure"
	static let acknowledgementLabel = "pairing-ack"
	/// A failure notice is a few short fields.
	static let maxFailureSize = 1024

	/// Lockdown pair records are a few kilobytes; this leaves room for
	/// escrow bags and certificate chains without accepting arbitrary data.
	static let maxRecordSize = 32 * 1024
	static let maxPayloadSize = 64 * 1024
	static let maxWireSize = 96 * 1024
	static let lifetime: TimeInterval = 600

	/// What a request accepts: the record format, plus capabilities. A Mac
	/// checks only that its format is listed, so older Macs ignore extras.
	enum Format: String, Codable, Sendable {
		/// The plist a computer stores for a paired device (lockdownd).
		case lockdownPairRecordV1 = "lockdown-pair-record-v1"
		/// Capability, not a record format: the app understands `FailureNotice`.
		case pairingFailureV1 = "pairing-failure-v1"
	}

	/// What every request from this version of the app accepts.
	static let accepted: [Format] = [.lockdownPairRecordV1, .pairingFailureV1]

	enum Transport: String, Codable, Sendable {
		case lockdown
		case rppairing
	}

	enum Failure: Error, Equatable, LocalizedError {
		case invalid
		case expired
		case binding
		case unsupportedFormat
		case recordTooLarge

		var errorDescription: String? {
			switch self {
			case .invalid: return "The pairing transfer is invalid."
			case .expired: return "The pairing transfer expired. Start setup again on the Mac."
			case .binding: return "The pairing transfer does not match this device or app."
			case .unsupportedFormat: return "The Mac sent a pairing format this device cannot use."
			case .recordTooLarge: return "The pairing record from the Mac is too large."
			}
		}
	}

	/// What the app already has, so the Mac can explain the outcome. Only a
	/// digest of the HostID is sent, never the record.
	struct Current: Codable, Equatable, Sendable {
		let hostIDDigest: String
		let verified: Bool
	}

	struct Request: Codable, Equatable, Sendable {
		let protocolVersion: Int
		let transaction: UUID
		let bootstrap: String
		let expires: TimeInterval
		let recipient: Data
		let udid: String
		let bundle: String
		let transport: Transport
		let accepts: [Format]
		let current: Current?

		func validate(now: Date = .now) throws {
			guard protocolVersion == ZagPairingHandoff.protocolVersion,
			      UUID(uuidString: bootstrap) != nil,
			      ZagPairingHandoff.isUDID(udid),
			      bundle.hasPrefix("app.zagstore.ios."),
			      recipient.count == 32,
			      !accepts.isEmpty else { throw Failure.invalid }
			let remaining = expires - now.timeIntervalSince1970
			guard remaining > 0, remaining <= ZagPairingHandoff.lifetime else { throw Failure.expired }
		}
	}

	/// The sealed content. `record` is the pair record plist, unmodified.
	struct Payload: Codable, Sendable {
		let protocolVersion: Int
		let format: Format
		let udid: String
		let record: Data
	}

	/// Same shape as the signing identity response.
	struct Response: Codable, Sendable {
		let sender: Data
		let box: Data
	}

	enum Status: String, Codable, Sendable {
		/// The record is installed and a lockdown session confirmed the
		/// exact device. Installation is now possible.
		case activated
		/// The record is valid and installed, but the device could not be
		/// reached to confirm it (LocalDevVPN not connected). Not final.
		case staged
		/// The app already had this exact pairing. Nothing was changed.
		case unchanged
		/// The user kept a different existing pairing.
		case kept
		/// The user declined the transfer.
		case declined
		/// The record failed validation or the device rejected it. Any
		/// previous pairing is still in place.
		case rejected
		/// This transport does not use desktop pair records (iOS 17 and
		/// later pair on the device).
		case unsupported
	}

	struct Acknowledgement: Codable, Equatable, Sendable {
		let protocolVersion: Int
		/// The request's transaction, or nil when no request was sent
		/// (declined or unsupported before a request).
		let transaction: UUID?
		let status: Status
		/// A stable code for `rejected` (see `RejectReason`).
		let reason: String?
		let hostIDDigest: String?
		/// True only when this installation's signing ownership was also
		/// verified on the device (renewal can run without the Mac).
		let installationVerified: Bool
	}

	enum RejectReason: String, Sendable {
		case format = "format"
		case device = "device-mismatch"
		case record = "invalid-record"
		case library = "library-rejected"
		case trust = "device-rejected-pairing"
		case storage = "storage"
		case busy = "busy"
		case expired = "expired"
	}

	/// The Mac could not prepare a pairing for this request (for example the
	/// device refused Trust). Terminal for the setup: the Mac creates no
	/// second host, and nothing on the device changes. Carries no error
	/// detail, record or identifier. Version 1 has no acknowledgement.
	struct FailureNotice: Equatable, Sendable {
		static let reasons: Set<String> = ["preparation-failed"]
		let reason: String
	}

	/// Checks an authenticated failure notice against the exact pending
	/// request: version, field set, reason, the request's own transaction
	/// string, the SHA-256 of its exact bytes, capability and expiry.
	static func verifyFailure(_ bytes: Data, request requestBytes: Data, now: Date = .now) throws -> FailureNotice {
		let request = try decodeRequest(requestBytes, now: now)
		guard request.accepts.contains(.pairingFailureV1) else { throw Failure.unsupportedFormat }
		guard bytes.count <= maxFailureSize,
		      let notice = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
		      Set(notice.keys) == ["protocolVersion", "transaction", "requestSHA256", "reason"],
		      let version = notice["protocolVersion"] as? NSNumber, CFGetTypeID(version) == CFNumberGetTypeID(),
		      version.intValue == protocolVersion, version.doubleValue == Double(protocolVersion),
		      let transaction = notice["transaction"] as? String,
		      let digest = notice["requestSHA256"] as? String,
		      let reason = notice["reason"] as? String, FailureNotice.reasons.contains(reason) else { throw Failure.invalid }
		// The transaction exactly as this request spelled it, not a re-encoding.
		guard let sent = (try? JSONSerialization.jsonObject(with: requestBytes) as? [String: Any])?["transaction"] as? String,
		      transaction == sent,
		      digest == SHA256.hash(data: requestBytes).map({ String(format: "%02x", $0) }).joined() else {
			throw Failure.binding
		}
		return FailureNotice(reason: reason)
	}

	/// What to do with a validated record, given what is installed.
	enum Decision: Equatable, Sendable {
		case install
		case unchanged
		case needsReplaceConsent
	}

	static func decide(installedHostID: String?, deliveredHostID: String) -> Decision {
		guard let installedHostID else { return .install }
		return installedHostID == deliveredHostID ? .unchanged : .needsReplaceConsent
	}

	static func isUDID(_ value: String) -> Bool {
		value.range(of: "^(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16})$", options: .regularExpression) != nil
	}

	static func sameDevice(_ a: String, _ b: String) -> Bool {
		a.caseInsensitiveCompare(b) == .orderedSame
	}

	static func digest(hostID: String) -> String {
		SHA256.hash(data: Data(hostID.utf8)).map { String(format: "%02x", $0) }.joined()
	}

	static func encode(_ request: Request) throws -> Data {
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
		return try encoder.encode(request)
	}

	static func decodeRequest(_ bytes: Data, now: Date = .now) throws -> Request {
		guard bytes.count <= maxPayloadSize, let request = try? JSONDecoder().decode(Request.self, from: bytes) else {
			throw Failure.invalid
		}
		try request.validate(now: now)
		return request
	}

	private static func key(_ privateKey: Curve25519.KeyAgreement.PrivateKey, peer: Data, request: Data) throws -> SymmetricKey {
		let secret = try privateKey.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: peer))
		return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(SHA256.hash(data: request)),
			sharedInfo: Data("Zag Store pairing handoff v1".utf8), outputByteCount: 32)
	}

	/// The Mac's side. Kept here as the reference implementation and for
	/// tests; the app itself never seals.
	static func seal(_ payload: Payload, for requestBytes: Data, now: Date = .now) throws -> Data {
		let request = try decodeRequest(requestBytes, now: now)
		guard payload.format == .lockdownPairRecordV1, request.accepts.contains(payload.format) else { throw Failure.unsupportedFormat }
		guard payload.record.count <= maxRecordSize else { throw Failure.recordTooLarge }
		let clear = try JSONEncoder().encode(payload)
		let ephemeral = Curve25519.KeyAgreement.PrivateKey()
		let symmetric = try key(ephemeral, peer: request.recipient, request: requestBytes)
		guard let box = try AES.GCM.seal(clear, using: symmetric, authenticating: requestBytes).combined else {
			throw Failure.invalid
		}
		return try JSONEncoder().encode(Response(sender: ephemeral.publicKey.rawRepresentation, box: box))
	}

	/// Opens and checks a response for exactly this request and device.
	static func open(_ bytes: Data, request requestBytes: Data, recipient: Curve25519.KeyAgreement.PrivateKey,
	                 now: Date = .now) throws -> Payload {
		let request = try decodeRequest(requestBytes, now: now)
		guard bytes.count <= maxPayloadSize, request.recipient == recipient.publicKey.rawRepresentation,
		      let response = try? JSONDecoder().decode(Response.self, from: bytes) else { throw Failure.binding }
		let symmetric = try key(recipient, peer: response.sender, request: requestBytes)
		var clear: Data
		do {
			clear = try AES.GCM.open(AES.GCM.SealedBox(combined: response.box), using: symmetric, authenticating: requestBytes)
		} catch {
			throw Failure.binding
		}
		defer { clear.resetBytes(in: clear.startIndex..<clear.endIndex) }
		guard let payload = try? JSONDecoder().decode(Payload.self, from: clear),
		      payload.protocolVersion == protocolVersion else { throw Failure.invalid }
		guard payload.format == .lockdownPairRecordV1, request.accepts.contains(payload.format) else { throw Failure.unsupportedFormat }
		guard !payload.record.isEmpty, payload.record.count <= maxRecordSize else { throw Failure.recordTooLarge }
		guard sameDevice(payload.udid, request.udid) else { throw Failure.binding }
		return payload
	}
}
