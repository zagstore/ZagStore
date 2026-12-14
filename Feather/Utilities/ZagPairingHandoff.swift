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
		case remotePairRecordV1 = "remote-pair-record-v1"
		/// Capability, not a record format: the app understands `FailureNotice`.
		case pairingFailureV1 = "pairing-failure-v1"
		/// Capability: the app may add `Disposition` evidence to `kept` and
		/// `rejected` acknowledgements (docs/PAIRING-CLEANUP-EVIDENCE.md).
		case pairingDispositionV1 = "pairing-disposition-v1"
	}

	/// Cleanup evidence is experimental: offered only by builds compiled with
	/// ZAG_PAIRING_CLEANUP_DEV, which no committed configuration sets, until it
	/// has been validated on devices.
	static let cleanupEvidenceEnabled: Bool = {
		#if ZAG_PAIRING_CLEANUP_DEV
		return true
		#else
		return false
		#endif
	}()

	/// What a request from this build accepts.
	static func accepted(cleanupEvidence: Bool = cleanupEvidenceEnabled) -> [Format] {
		cleanupEvidence ? [.lockdownPairRecordV1, .pairingFailureV1, .pairingDispositionV1]
		                : [.lockdownPairRecordV1, .pairingFailureV1]
	}

	/// Bootstrap capability (`pairingCapabilities`): the Mac understands
	/// `setupOutcome` and `retained` on answers sent without a request.
	static let retainedCapability = "pairing-retained-v1"
	static let modernCapability = "remote-pair-record-v1"
	static let independentCapability = "pairing-without-identity-v1"

	static func accepted(transport: Transport) -> [Format] {
		transport == .rppairing ? [.remotePairRecordV1, .pairingFailureV1] : accepted()
	}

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
			case .invalid: return ZagAppLanguage.localized("The pairing transfer is invalid.")
			case .expired: return ZagAppLanguage.localized("The pairing transfer expired. Start setup again on the Mac.")
			case .binding: return ZagAppLanguage.localized("The pairing transfer does not match this device or app.")
			case .unsupportedFormat: return ZagAppLanguage.localized("The Mac sent a pairing format this device cannot use.")
			case .recordTooLarge: return ZagAppLanguage.localized("The pairing record from the Mac is too large.")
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
		/// reached to confirm it (Zag VPN not connected). Not final.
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
		/// Without a request, and only when the bootstrap lists
		/// `pairing-retained-v1`: what `declined` stands for.
		var setupOutcome: SetupOutcome? = nil
		/// With `setupOutcome == .retained` only.
		var retained: Retained? = nil
		/// Cleanup evidence; only after advertising `pairing-disposition-v1`.
		var disposition: Disposition? = nil
	}

	/// Every Mac accepts only `declined` without a transaction, so the
	/// extension says which of these it was. Older Macs ignore it.
	enum SetupOutcome: String, Codable, Sendable {
		/// A working pairing was kept; no request, so the Mac created no host.
		case retained
		/// The user chose Not Now or closed setup.
		case declined
		/// Setup ended without a request reaching the Mac.
		case failed
	}

	/// The kept pairing, confirmed by a live session for the bootstrap
	/// device immediately before the answer was written.
	struct Retained: Codable, Equatable, Sendable {
		let hostIDDigest: String
		let verified: Bool
	}

	/// Evidence that the host the Mac just delivered is not in use and that
	/// the previous pairing is back. Written only when every condition in
	/// `disposition(...)` holds; omitted means "never unpair".
	struct Disposition: Codable, Equatable, Sendable {
		var version = 1
		let requestSHA256: String
		let candidate: Candidate
		let active: Active
		let staged: Bool
		let rollbackPending: Bool

		struct Candidate: Codable, Equatable, Sendable {
			let hostIDDigest: String
			var state = "discarded"
		}

		struct Active: Codable, Equatable, Sendable {
			/// The installed pairing, or nil when none is installed.
			let hostIDDigest: String?
			let verifiedSession: Bool

			// An absent pairing is an explicit null, never a missing key.
			func encode(to encoder: Encoder) throws {
				var container = encoder.container(keyedBy: CodingKeys.self)
				try container.encode(hostIDDigest, forKey: .hostIDDigest)
				try container.encode(verifiedSession, forKey: .verifiedSession)
			}
		}
	}

	/// What the pairing store holds, read directly (not from a cache) after
	/// the final session and before the acknowledgement, with no suspension
	/// point in between.
	struct StorageState: Equatable, Sendable {
		let activeHostIDDigest: String?
		let pairingFileExists: Bool
		let pendingReplacement: Bool
		let transportBusy: Bool
	}

	/// Outcomes after which a delivered host may be unused, with the reject
	/// reasons where the record was this device's and the rollback is known.
	static let dispositionReasons: Set<String> = [RejectReason.library.rawValue, RejectReason.storage.rawValue,
	                                               RejectReason.busy.rawValue]

	/// The receiver's decision. Any unknown or inconsistent input gives nil.
	/// `verifiedSession` is the result of a session run after the outcome for
	/// the installed pairing (false when none ran).
	static func disposition(status: Status, reason: String?, requestSHA256: String?, requestCurrent: Current?,
	                        candidateHostIDDigest: String?, storage: StorageState, verifiedSession: Bool) -> Disposition? {
		guard status == .kept || (status == .rejected && reason.map(dispositionReasons.contains) == true),
		      let requestSHA256, isDigest(requestSHA256),
		      let candidate = candidateHostIDDigest, isDigest(candidate),
		      !storage.transportBusy, !storage.pendingReplacement,
		      storage.activeHostIDDigest != candidate,
		      // A pairing file that cannot be read is not evidence of anything.
		      storage.pairingFileExists == (storage.activeHostIDDigest != nil) else { return nil }
		if let current = requestCurrent {
			// The previous pairing must be the one installed now, and a
			// pairing reported as verified must be verified again.
			guard isDigest(current.hostIDDigest), storage.activeHostIDDigest == current.hostIDDigest,
			      !current.verified || verifiedSession else { return nil }
		} else {
			// No previous pairing: nothing may be installed now.
			guard storage.activeHostIDDigest == nil, !verifiedSession else { return nil }
		}
		return Disposition(requestSHA256: requestSHA256, candidate: .init(hostIDDigest: candidate),
			active: .init(hostIDDigest: storage.activeHostIDDigest, verifiedSession: verifiedSession),
			staged: false, rollbackPending: false)
	}

	static func sha256(_ data: Data) -> String {
		SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
	}

	/// 64 lowercase hex characters.
	static func isDigest(_ value: String) -> Bool {
		value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
	}

	/// The Mac's side, as a reference for zLoader and for tests: true only if
	/// an authenticated acknowledgement proves the host it delivered for this
	/// request may be unpaired. Strict: exact keys and JSON types, lowercase
	/// digests, the request's transaction and digest, and no contradiction.
	static func cleanupPermitted(acknowledgement bytes: Data, request requestBytes: Data,
	                             deliveredHostIDDigest delivered: String) -> Bool {
		func object(_ value: Any?, _ keys: Set<String>) -> [String: Any]? {
			guard let dictionary = value as? [String: Any], Set(dictionary.keys) == keys else { return nil }
			return dictionary
		}
		func bool(_ value: Any?) -> Bool? {
			guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
			return number.boolValue
		}
		func int(_ value: Any?) -> Int? {
			guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
			      !CFNumberIsFloatType(number) else { return nil }
			return number.intValue
		}
		func digest(_ value: Any?) -> String? {
			guard let string = value as? String, isDigest(string) else { return nil }
			return string
		}
		guard isDigest(delivered),
		      let request = (try? JSONSerialization.jsonObject(with: requestBytes)) as? [String: Any],
		      let transaction = request["transaction"] as? String,
		      let accepts = request["accepts"] as? [String], accepts.contains(Format.pairingDispositionV1.rawValue),
		      let ackJSON = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
		      Set(ackJSON.keys).isSubset(of: ["protocolVersion", "transaction", "status", "reason", "hostIDDigest",
		                                      "installationVerified", "disposition"]),
		      let disposition = ackJSON["disposition"],
		      int(ackJSON["protocolVersion"]) == protocolVersion,
		      ackJSON["transaction"] as? String == transaction,
		      ackJSON["setupOutcome"] == nil, ackJSON["retained"] == nil,
		      let status = ackJSON["status"] as? String,
		      status == Status.kept.rawValue
		        || (status == Status.rejected.rawValue && (ackJSON["reason"] as? String).map(dispositionReasons.contains) == true),
		      status == Status.rejected.rawValue || ackJSON["reason"] == nil || ackJSON["reason"] is NSNull,
		      ackJSON["hostIDDigest"] == nil || ackJSON["hostIDDigest"] is NSNull || digest(ackJSON["hostIDDigest"]) == delivered,
		      bool(ackJSON["installationVerified"]) != nil,
		      let evidence = object(disposition, ["version", "requestSHA256", "candidate", "active", "staged", "rollbackPending"]),
		      int(evidence["version"]) == 1,
		      digest(evidence["requestSHA256"]) == sha256(requestBytes),
		      let candidate = object(evidence["candidate"], ["hostIDDigest", "state"]),
		      digest(candidate["hostIDDigest"]) == delivered, candidate["state"] as? String == "discarded",
		      let active = object(evidence["active"], ["hostIDDigest", "verifiedSession"]),
		      let verifiedSession = bool(active["verifiedSession"]),
		      bool(evidence["staged"]) == false, bool(evidence["rollbackPending"]) == false else { return false }
		// Active pairing: null, or a digest that is not the candidate.
		let activeDigest: String?
		if active["hostIDDigest"] is NSNull {
			activeDigest = nil
		} else {
			guard let value = digest(active["hostIDDigest"]), value != delivered else { return false }
			activeDigest = value
		}
		// It must be exactly the pairing the request reported.
		switch request["current"] {
		case nil:
			return activeDigest == nil && !verifiedSession
		case let current as [String: Any]:
			guard let previous = digest(current["hostIDDigest"]), let previousVerified = bool(current["verified"]),
			      activeDigest == previous else { return false }
			return !previousVerified || verifiedSession
		default:
			return false
		}
	}

	/// The Mac's side for answers without a request (reference for zLoader):
	/// the outcome, or nil when the extension is absent or malformed, in
	/// which case the answer means plain `declined`.
	static func setupOutcome(acknowledgement bytes: Data) -> SetupOutcome? {
		guard let ack = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
		      ack["transaction"] == nil || ack["transaction"] is NSNull,
		      ack["status"] as? String == Status.declined.rawValue,
		      ack["disposition"] == nil,
		      let raw = ack["setupOutcome"] as? String, let outcome = SetupOutcome(rawValue: raw) else { return nil }
		switch (outcome, ack["retained"]) {
		case (.retained, let retained as [String: Any]):
			guard Set(retained.keys) == ["hostIDDigest", "verified"],
			      let digest = retained["hostIDDigest"] as? String, isDigest(digest),
			      let verified = retained["verified"] as? NSNumber, CFGetTypeID(verified) == CFBooleanGetTypeID(),
			      verified.boolValue else { return nil }
			return .retained
		case (.declined, nil), (.failed, nil):
			return outcome
		default:
			return nil
		}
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
		      digest == sha256(requestBytes) else {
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
		guard payload.format == (request.transport == .lockdown ? .lockdownPairRecordV1 : .remotePairRecordV1), request.accepts.contains(payload.format) else { throw Failure.unsupportedFormat }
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
		guard payload.format == (request.transport == .lockdown ? .lockdownPairRecordV1 : .remotePairRecordV1), request.accepts.contains(payload.format) else { throw Failure.unsupportedFormat }
		guard !payload.record.isEmpty, payload.record.count <= maxRecordSize else { throw Failure.recordTooLarge }
		guard sameDevice(payload.udid, request.udid) else { throw Failure.binding }
		return payload
	}
}
