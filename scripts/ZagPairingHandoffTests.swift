import Foundation
import CryptoKit

/// Pairing delivery protocol v1 (docs/PAIRING-HANDOFF-PROTOCOL.md), with a
/// reference implementation of the Mac's side: what zLoader must produce is
/// exactly what these tests seal and wrap.
@main struct ZagPairingHandoffTests {
	nonisolated(unsafe) static var failures = 0
	typealias H = ZagPairingHandoff
	typealias Bootstrap = ZagIdentityHandoffEnvelope.Bootstrap

	static func expect(_ condition: Bool, _ label: String) {
		if condition { print("PASS  \(label)") } else { print("FAIL  \(label)"); failures += 1 }
	}

	static func main() {
		envelope()
		protocolChecks()
		modernProtocolChecks()
		decisions()
		failureNotices()
		dispositions()
		cleanupValidation()
		retainedOutcomes()
		replacement()
		if failures > 0 { print("\(failures) pairing handoff test(s) failed"); exit(1) }
		print("All pairing handoff tests passed")
	}

	static let udid = "00008020-001A2B3C4D5E6F70"

	static func bootstrap(pairingTransfer: Int? = 1, expiresIn: TimeInterval = 300) -> Bootstrap {
		var json: [String: Any] = [
			"id": UUID().uuidString, "expires": Date().timeIntervalSince1970 + expiresIn,
			"secret": Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64EncodedString(),
			"udid": udid, "bundle": "app.zagstore.ios.ABCDE12345", "team": "ABCDE12345",
			"keyScope": String(repeating: "a", count: 64), "certificate": Data([1, 2, 3]).base64EncodedString(),
		]
		if let pairingTransfer { json["pairingTransfer"] = pairingTransfer }
		return try! JSONDecoder().decode(Bootstrap.self, from: JSONSerialization.data(withJSONObject: json))
	}

	static func record(host: String = "HOST-A", udid: String? = udid) -> Data {
		var plist: [String: Any] = [
			"HostID": host, "SystemBUID": "BUID", "HostCertificate": Data([1]), "HostPrivateKey": Data([2]),
			"RootCertificate": Data([3]), "DeviceCertificate": Data([4]), "EscrowBag": Data(count: 1024),
		]
		if let udid { plist["UDID"] = udid }
		return try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
	}

	/// What the app writes after consent.
	static func appRequest(_ boot: Bootstrap, current: H.Current? = nil, expires: TimeInterval? = nil,
	                       udid: String = udid, accepts: [H.Format] = H.accepted()) -> (key: Curve25519.KeyAgreement.PrivateKey, bytes: Data, wire: Data) {
		let key = Curve25519.KeyAgreement.PrivateKey()
		let request = H.Request(protocolVersion: 1, transaction: UUID(), bootstrap: boot.id,
			expires: expires ?? min(boot.expires, Date().timeIntervalSince1970 + H.lifetime),
			recipient: key.publicKey.rawRepresentation, udid: udid, bundle: boot.bundle, transport: .lockdown,
			accepts: accepts, current: current)
		let bytes = try! H.encode(request)
		return (key, bytes, try! boot.wrap(bytes, label: H.requestLabel, limit: H.maxPayloadSize))
	}

	/// The Mac's side: authenticate the request, seal the record, wrap it.
	static func macResponse(_ boot: Bootstrap, requestWire: Data, record: Data, udid: String = udid,
	                        format: H.Format = .lockdownPairRecordV1) throws -> Data {
		let requestBytes = try boot.unwrap(requestWire, label: H.requestLabel, limit: H.maxPayloadSize, wireLimit: H.maxWireSize)
		let request = try H.decodeRequest(requestBytes)
		guard request.bootstrap == boot.id, H.sameDevice(request.udid, boot.udid) else { throw H.Failure.binding }
		let sealed = try H.seal(.init(protocolVersion: 1, format: format, udid: udid, record: record), for: requestBytes)
		return try boot.wrap(sealed, label: H.responseLabel, limit: H.maxPayloadSize)
	}

	/// The Mac's failure notice, as zLoader's pairing_failure_wire builds it:
	/// the exact transaction string and SHA-256 of the exact request bytes.
	static func failureJSON(requestBytes: Data, transaction: String? = nil, digest: String? = nil,
	                        reason: String = "preparation-failed", version: Any = 1, extra: [String: Any] = [:]) -> Data {
		let sent = (try! JSONSerialization.jsonObject(with: requestBytes) as! [String: Any])["transaction"] as! String
		var json: [String: Any] = ["protocolVersion": version, "transaction": transaction ?? sent,
			"requestSHA256": digest ?? SHA256.hash(data: requestBytes).map { String(format: "%02x", $0) }.joined(), "reason": reason]
		json.merge(extra) { $1 }
		return try! JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
	}

	/// The app's side: authenticate under the failure label, then verify.
	static func appFailure(_ boot: Bootstrap, wire: Data, requestBytes: Data, now: Date = .now) -> H.FailureNotice? {
		guard let notice = try? boot.unwrap(wire, label: H.failureLabel, limit: H.maxFailureSize, wireLimit: H.maxWireSize) else { return nil }
		return try? H.verifyFailure(notice, request: requestBytes, now: now)
	}

	static func appOpen(_ boot: Bootstrap, wire: Data, request: (key: Curve25519.KeyAgreement.PrivateKey, bytes: Data, wire: Data)) throws -> H.Payload {
		let sealed = try boot.unwrap(wire, label: H.responseLabel, limit: H.maxPayloadSize, wireLimit: H.maxWireSize)
		return try H.open(sealed, request: request.bytes, recipient: request.key)
	}

	static func envelope() {
		let boot = bootstrap()
		expect(boot.pairingTransfer == 1, "the bootstrap carries the Mac's pairing capability")
		expect(bootstrap(pairingTransfer: nil).pairingTransfer == nil, "older bootstraps without the field still decode")
		let large = Data(count: 40 * 1024)
		expect((try? boot.wrap(large, label: "x")) == nil, "identity labels keep the 16 KB limit")
		expect((try? boot.wrap(large, label: "x", limit: H.maxPayloadSize)) != nil, "pairing labels allow pair-record sizes")
		let wire = try! boot.wrap(Data("hello".utf8), label: H.requestLabel)
		expect((try? boot.unwrap(wire, label: H.responseLabel)) == nil, "a request can never be read as a response (label binding)")
		expect((try? bootstrap().unwrap(wire, label: H.requestLabel)) == nil, "another setup's secret cannot authenticate the file")
	}

	static func modernProtocolChecks() {
		let boot = bootstrap()
		let key = Curve25519.KeyAgreement.PrivateKey()
		let request = H.Request(protocolVersion: 1, transaction: UUID(), bootstrap: boot.id,
			expires: boot.expires, recipient: key.publicKey.rawRepresentation,
			udid: boot.udid, bundle: boot.bundle, transport: .rppairing,
			accepts: H.accepted(transport: .rppairing), current: nil)
		let raw = try! H.encode(request)
		let rec = Data("synthetic modern pairing bytes".utf8)
		let payload = H.Payload(protocolVersion: 1, format: .remotePairRecordV1, udid: boot.udid, record: rec)
		do {
			let sealed = try H.seal(payload, for: raw)
			let opened = try H.open(sealed, request: raw, recipient: key)
			expect(opened.record == rec && opened.format == .remotePairRecordV1, "modern encrypted round trip")
			expect((try? H.open(sealed, request: raw, recipient: Curve25519.KeyAgreement.PrivateKey())) == nil, "modern response rejects another recipient")
		} catch { expect(false, "modern round trip failed") }
		expect((try? H.seal(.init(protocolVersion: 1, format: .lockdownPairRecordV1, udid: boot.udid, record: rec), for: raw)) == nil, "modern request rejects lockdown response")
		expect((try? H.seal(payload, for: appRequest(boot).bytes)) == nil, "legacy request rejects modern response")
	}

	static func protocolChecks() {
		let boot = bootstrap()
		let request = appRequest(boot)
		let rec = record()
		do {
			let wire = try macResponse(boot, requestWire: request.wire, record: rec)
			let payload = try appOpen(boot, wire: wire, request: request)
			expect(payload.record == rec && payload.format == .lockdownPairRecordV1, "the record arrives intact for the exact request")
			expect(wire.count < H.maxWireSize, "a realistic record fits the wire limit (\(wire.count) bytes)")
		} catch { expect(false, "round trip failed: \(error)") }

		// Replay: a response for one request cannot be opened by another.
		let other = appRequest(boot)
		if let wire = try? macResponse(boot, requestWire: request.wire, record: rec) {
			expect((try? appOpen(boot, wire: wire, request: other)) == nil, "a response cannot be replayed against a new request")
		}

		// Tampering inside the HMAC is impossible without the secret; with a
		// forged secret the outer check fails first.
		if let wire = try? macResponse(bootstrap(), requestWire: appRequest(bootstrap()).wire, record: rec) {
			expect((try? appOpen(boot, wire: wire, request: request)) == nil, "a response from another setup is refused")
		}

		expect((try? macResponse(boot, requestWire: request.wire, record: rec, udid: "1111111111111111111111111111111111111111")).flatMap {
			try? appOpen(boot, wire: $0, request: request) } == nil, "a record addressed to another device is refused")

		let expired = appRequest(boot, expires: Date().timeIntervalSince1970 - 1)
		expect((try? macResponse(boot, requestWire: expired.wire, record: rec)) == nil, "the Mac refuses an expired request")
		let tooLong = appRequest(boot, expires: Date().timeIntervalSince1970 + H.lifetime + 60)
		expect((try? H.decodeRequest(tooLong.bytes)) == nil, "a request cannot outlive the ten-minute window")

		expect((try? macResponse(boot, requestWire: request.wire, record: Data(count: H.maxRecordSize + 1))) == nil,
		       "an oversized record is refused")
		let badUDID = appRequest(boot, udid: "not-a-udid")
		expect((try? H.decodeRequest(badUDID.bytes)) == nil, "a malformed device identifier is refused")

		let current = H.Current(hostIDDigest: H.digest(hostID: "HOST-A"), verified: true)
		let withCurrent = appRequest(boot, current: current)
		let decoded = try? H.decodeRequest(withCurrent.bytes)
		expect(decoded?.current == current, "the request reports the installed pairing as a digest only")
		expect(String(data: withCurrent.bytes, encoding: .utf8)?.contains("HOST-A") == false, "the HostID itself never leaves the device")

		let ack = H.Acknowledgement(protocolVersion: 1, transaction: UUID(), status: .staged, reason: nil,
		                            hostIDDigest: current.hostIDDigest, installationVerified: false)
		let ackWire = try! boot.wrap(JSONEncoder().encode(ack), label: H.acknowledgementLabel)
		let read = (try? boot.unwrap(ackWire, label: H.acknowledgementLabel)).flatMap { try? JSONDecoder().decode(H.Acknowledgement.self, from: $0) }
		expect(read == ack, "the Mac can authenticate and decode the acknowledgement")
		let json = String(data: try! JSONEncoder().encode(ack), encoding: .utf8) ?? ""
		expect(json.contains("\"status\":\"staged\""), "statuses use the documented strings")
	}

	static func failureNotices() {
		let boot = bootstrap()
		let request = appRequest(boot)
		let wrap = { (json: Data) in try! boot.wrap(json, label: H.failureLabel) }
		expect(H.accepted() == [.lockdownPairRecordV1, .pairingFailureV1], "requests advertise pairing-failure-v1 next to the record format")
		expect(!H.cleanupEvidenceEnabled && H.accepted(cleanupEvidence: true) == [.lockdownPairRecordV1, .pairingFailureV1, .pairingDispositionV1],
		       "cleanup evidence is off unless built with ZAG_PAIRING_CLEANUP_DEV, and then adds pairing-disposition-v1")
		expect(String(data: request.bytes, encoding: .utf8)?.contains("\"accepts\":[\"lockdown-pair-record-v1\",\"pairing-failure-v1\"]") == true,
		       "the capability is spelled exactly as the Mac expects")

		let good = wrap(failureJSON(requestBytes: request.bytes))
		expect(appFailure(boot, wire: good, requestBytes: request.bytes)?.reason == "preparation-failed", "an exact failure notice for the pending request is accepted")

		// Label binding: a failure is never a response and vice versa.
		expect((try? boot.unwrap(good, label: H.responseLabel)) == nil, "a failure notice cannot be read as a pairing response")
		let asResponse = try! boot.wrap(failureJSON(requestBytes: request.bytes), label: H.responseLabel)
		expect(appFailure(boot, wire: asResponse, requestBytes: request.bytes) == nil, "a notice under the response label is refused (wrong label)")
		if let response = try? macResponse(boot, requestWire: request.wire, record: record()) {
			expect(appFailure(boot, wire: response, requestBytes: request.bytes) == nil, "a sealed response is never taken for a failure")
		}
		expect(appFailure(bootstrap(), wire: good, requestBytes: request.bytes) == nil, "another setup's secret cannot authenticate a failure (HMAC)")

		// Binding to the exact request.
		let other = appRequest(boot)
		expect(appFailure(boot, wire: good, requestBytes: other.bytes) == nil, "a failure for one request cannot end another (replay)")
		let sent = (try! JSONSerialization.jsonObject(with: request.bytes) as! [String: Any])["transaction"] as! String
		expect(appFailure(boot, wire: wrap(failureJSON(requestBytes: request.bytes, transaction: sent.lowercased())), requestBytes: request.bytes) == nil,
		       "the transaction must be the request's exact string, not an equivalent spelling")
		expect(appFailure(boot, wire: wrap(failureJSON(requestBytes: request.bytes, transaction: UUID().uuidString)), requestBytes: request.bytes) == nil,
		       "a different transaction is refused")
		let digest = SHA256.hash(data: request.bytes).map { String(format: "%02x", $0) }.joined()
		expect(appFailure(boot, wire: wrap(failureJSON(requestBytes: request.bytes, digest: digest.uppercased())), requestBytes: request.bytes) == nil,
		       "the request digest must be lowercase hex, exactly")
		var tampered = request.bytes; tampered[tampered.count - 2] ^= 1
		let tamperedDigest = SHA256.hash(data: tampered).map { String(format: "%02x", $0) }.joined()
		expect(appFailure(boot, wire: wrap(failureJSON(requestBytes: request.bytes, digest: tamperedDigest)), requestBytes: request.bytes) == nil,
		       "a digest of different request bytes is refused")

		// Shape and allowlist.
		expect(appFailure(boot, wire: wrap(failureJSON(requestBytes: request.bytes, reason: "Error: lockdownd said no")), requestBytes: request.bytes) == nil,
		       "only allowlisted reasons are accepted (no raw errors)")
		expect(appFailure(boot, wire: wrap(failureJSON(requestBytes: request.bytes, extra: ["record": "AAAA"])), requestBytes: request.bytes) == nil,
		       "extra fields are refused")
		expect(appFailure(boot, wire: wrap(failureJSON(requestBytes: request.bytes, version: 2)), requestBytes: request.bytes) == nil, "protocol version 2 is refused")
		expect(appFailure(boot, wire: wrap(failureJSON(requestBytes: request.bytes, version: true)), requestBytes: request.bytes) == nil, "a boolean version is refused")
		var missing = try! JSONSerialization.jsonObject(with: failureJSON(requestBytes: request.bytes)) as! [String: Any]
		missing["reason"] = nil
		expect(appFailure(boot, wire: wrap(try! JSONSerialization.data(withJSONObject: missing)), requestBytes: request.bytes) == nil, "a missing field is refused")
		expect((try? boot.wrap(Data(count: H.maxFailureSize + 1), label: H.failureLabel)).flatMap { appFailure(boot, wire: $0, requestBytes: request.bytes) } == nil,
		       "an oversized notice is refused")

		// Expiry and capability.
		let expired = appRequest(boot, expires: Date().timeIntervalSince1970 + 5)
		let late = wrap(failureJSON(requestBytes: expired.bytes))
		expect(appFailure(boot, wire: late, requestBytes: expired.bytes, now: Date().addingTimeInterval(10)) == nil, "a failure after the request expired is refused")
		let older = appRequest(boot, accepts: [.lockdownPairRecordV1])
		expect(appFailure(boot, wire: wrap(failureJSON(requestBytes: older.bytes)), requestBytes: older.bytes) == nil,
		       "without the advertised capability a failure is never accepted")

		// The capability is not a record format.
		let fake = try? H.seal(.init(protocolVersion: 1, format: .pairingFailureV1, udid: udid, record: record()), for: request.bytes)
		expect(fake == nil, "nothing can be sealed as a pairing-failure record")
	}

	static let P = H.digest(hostID: "PREVIOUS-HOST"), C = H.digest(hostID: "CANDIDATE-HOST")
	static let R = String(repeating: "ab", count: 32)

	static func storage(_ active: String?, file: Bool? = nil, pending: Bool = false, busy: Bool = false) -> H.StorageState {
		.init(activeHostIDDigest: active, pairingFileExists: file ?? (active != nil), pendingReplacement: pending, transportBusy: busy)
	}

	static func decide(_ status: H.Status = .kept, reason: String? = nil, sha: String? = R, current: H.Current? = H.Current(hostIDDigest: P, verified: true),
	                   candidate: String? = C, storage s: H.StorageState = storage(P), session: Bool = true) -> H.Disposition? {
		H.disposition(status: status, reason: reason, requestSHA256: sha, requestCurrent: current,
		              candidateHostIDDigest: candidate, storage: s, verifiedSession: session)
	}

	static func dispositions() {
		let made = decide()
		expect(made == H.Disposition(requestSHA256: R, candidate: .init(hostIDDigest: C), active: .init(hostIDDigest: P, verifiedSession: true),
		                             staged: false, rollbackPending: false), "kept, previous pairing installed and re-verified: evidence is written")
		for reason in ["library-rejected", "storage", "busy"] {
			expect(decide(.rejected, reason: reason) != nil, "rejected (\(reason)) with the previous pairing restored: evidence is written")
		}
		let refused: [(H.Disposition?, String)] = [
			(decide(session: false), "a previously verified pairing that is not verified again"),
			(decide(storage: storage(C)), "the candidate installed"),
			(decide(storage: storage(P, pending: true)), "a rollback still pending"),
			(decide(storage: storage(P, busy: true)), "the transport busy (a pairing change may be running)"),
			(decide(storage: storage(nil, file: true)), "an unreadable pairing file"),
			(decide(storage: storage(H.digest(hostID: "OTHER"))), "a pairing other than the request's previous one"),
			(decide(storage: storage(nil)), "no pairing installed although the request had one"),
			(decide(.activated), "activated"), (decide(.staged), "staged"), (decide(.unchanged), "unchanged"),
			(decide(.declined), "declined"), (decide(.unsupported), "unsupported"),
			(decide(.rejected, reason: "device-rejected-pairing"), "rejected: the device does not trust the candidate"),
			(decide(.rejected, reason: "device-mismatch"), "rejected: another device"),
			(decide(.rejected, reason: "invalid-record"), "rejected: unreadable record"),
			(decide(.rejected, reason: "expired"), "rejected: expired"), (decide(.rejected), "rejected without a reason"),
			(decide(candidate: nil), "no delivered candidate"), (decide(candidate: C.uppercased()), "an uppercase candidate digest"),
			(decide(sha: nil), "no request digest"), (decide(sha: "abc"), "a malformed request digest"),
			(decide(current: H.Current(hostIDDigest: P.uppercased(), verified: true)), "a malformed previous digest"),
			(decide(current: nil, storage: storage(P)), "no previous pairing but one installed now"),
			(decide(current: nil, storage: storage(nil), session: true), "no previous pairing but a verified session claimed"),
		]
		for (result, label) in refused { expect(result == nil, "no evidence with \(label)") }
		expect(decide(current: nil, storage: storage(nil), session: false)?.active == .init(hostIDDigest: nil, verifiedSession: false),
		       "no previous pairing and nothing installed: evidence with a null active pairing")
		expect(decide(current: H.Current(hostIDDigest: P, verified: false), session: false)?.active.verifiedSession == false,
		       "a previous pairing that was not verified need not be verified again")

		// Encoding: explicit null, and version 1 answers unchanged.
		let nullActive = try! JSONEncoder().encode(decide(current: nil, storage: storage(nil), session: false)!)
		expect(String(data: nullActive, encoding: .utf8)!.contains("\"hostIDDigest\":null"), "an absent active pairing is an explicit null")
		let plain = H.Acknowledgement(protocolVersion: 1, transaction: UUID(), status: .kept, reason: nil, hostIDDigest: nil, installationVerified: false)
		let keys = Set((try! JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as! [String: Any]).keys)
		expect(keys == ["protocolVersion", "transaction", "status", "installationVerified"], "without evidence the acknowledgement has exactly the version 1 keys")
	}

	/// A request as this build would write it with cleanup evidence enabled.
	static func cleanupRequest(current: H.Current?) -> Data {
		appRequest(bootstrap(), current: current, accepts: H.accepted(cleanupEvidence: true)).bytes
	}

	static func ackJSON(_ request: Data, status: H.Status = .kept, reason: String? = nil, disposition: H.Disposition?) -> [String: Any] {
		let transaction = UUID(uuidString: (try! JSONSerialization.jsonObject(with: request) as! [String: Any])["transaction"] as! String)!
		let ack = H.Acknowledgement(protocolVersion: 1, transaction: transaction, status: status, reason: reason, hostIDDigest: nil,
		                            installationVerified: false, disposition: disposition)
		return try! JSONSerialization.jsonObject(with: JSONEncoder().encode(ack)) as! [String: Any]
	}

	static func permitted(_ json: [String: Any], _ request: Data, delivered: String = C) -> Bool {
		H.cleanupPermitted(acknowledgement: try! JSONSerialization.data(withJSONObject: json), request: request, deliveredHostIDDigest: delivered)
	}

	static func cleanupValidation() {
		let current = H.Current(hostIDDigest: P, verified: true)
		let request = cleanupRequest(current: current)
		let evidence = H.Disposition(requestSHA256: H.sha256(request), candidate: .init(hostIDDigest: C),
		                             active: .init(hostIDDigest: P, verifiedSession: true), staged: false, rollbackPending: false)
		let good = ackJSON(request, disposition: evidence)
		expect(permitted(good, request), "the Mac may unpair only its delivered host, with exact evidence for its request")
		expect(permitted(ackJSON(request, status: .rejected, reason: "busy", disposition: evidence), request), "rejected (busy) with evidence permits cleanup")

		func changed(_ path: [String], _ value: Any?) -> [String: Any] {
			func set(_ dictionary: [String: Any], _ path: ArraySlice<String>) -> [String: Any] {
				var copy = dictionary
				if path.count == 1 { copy[path.first!] = value } else {
					copy[path.first!] = set(copy[path.first!] as! [String: Any], path.dropFirst())
				}
				return copy
			}
			return set(good, path[...])
		}
		let mutations: [([String: Any], String)] = [
			(changed(["disposition"], nil), "no evidence"),
			(changed(["disposition", "version"], 2), "evidence version 2"),
			(changed(["disposition", "version"], 1.5), "a fractional version"),
			(changed(["disposition", "requestSHA256"], H.sha256(cleanupRequest(current: current))), "another request's digest (replay)"),
			(changed(["disposition", "requestSHA256"], H.sha256(request).uppercased()), "an uppercase request digest"),
			(changed(["disposition", "candidate", "hostIDDigest"], H.digest(hostID: "SOMEONE-ELSE")), "a candidate other than the delivered host"),
			(changed(["disposition", "candidate", "state"], "removed"), "a candidate state other than discarded"),
			(changed(["disposition", "candidate", "extra"], true), "an extra candidate field"),
			(changed(["disposition", "active", "hostIDDigest"], C), "the candidate still active"),
			(changed(["disposition", "active", "hostIDDigest"], H.digest(hostID: "OTHER")), "an active pairing other than the previous one"),
			(changed(["disposition", "active", "hostIDDigest"], NSNull()), "no active pairing although the request had one"),
			(changed(["disposition", "active", "hostIDDigest"], nil), "a missing active digest (not null)"),
			(changed(["disposition", "active", "verifiedSession"], false), "a previously verified pairing not verified again"),
			(changed(["disposition", "active", "verifiedSession"], 1), "a number for a boolean"),
			(changed(["disposition", "active", "verifiedSession"], "true"), "a string for a boolean"),
			(changed(["disposition", "staged"], true), "staged"),
			(changed(["disposition", "staged"], nil), "a missing staged field"),
			(changed(["disposition", "rollbackPending"], true), "a rollback pending"),
			(changed(["disposition", "rollbackPending"], 0), "a number for rollbackPending"),
			(changed(["disposition", "note"], "x"), "an extra evidence field"),
			(changed(["transaction"], UUID().uuidString), "another transaction"),
			(changed(["transaction"], NSNull()), "no transaction"),
			(changed(["status"], "activated"), "status activated"),
			(changed(["status"], "staged"), "status staged"),
			(changed(["status"], "declined"), "status declined"),
			(changed(["status"], "rejected"), "rejected without a reason"),
			(changed(["reason"], "busy"), "kept with a reason"),
			(changed(["hostIDDigest"], P), "an acknowledgement digest other than the candidate"),
			(changed(["protocolVersion"], 2), "protocol version 2"),
			(changed(["setupOutcome"], "retained"), "a request-less extension mixed in"),
			(changed(["extra"], true), "an extra acknowledgement field"),
		]
		for (json, label) in mutations { expect(!permitted(json, request), "no cleanup with \(label)") }
		expect(!permitted(ackJSON(request, status: .rejected, reason: "device-rejected-pairing", disposition: evidence), request),
		       "no cleanup after the device refused the candidate")
		expect(!permitted(good, request, delivered: H.digest(hostID: "SOMEONE-ELSE")), "no cleanup of a host the Mac did not deliver for this request")
		let other = cleanupRequest(current: current)
		expect(!permitted(good, other), "evidence for one request never permits cleanup for another (replay)")
		let withoutCapability = appRequest(bootstrap(), current: current).bytes
		expect(!permitted(good, withoutCapability), "no cleanup unless the request advertised pairing-disposition-v1")
		expect(!H.cleanupPermitted(acknowledgement: Data("not json".utf8), request: request, deliveredHostIDDigest: C), "malformed evidence prevents cleanup")

		// No previous pairing, and a previous pairing that was not verified.
		let fresh = cleanupRequest(current: nil)
		let freshEvidence = H.Disposition(requestSHA256: H.sha256(fresh), candidate: .init(hostIDDigest: C),
		                                  active: .init(hostIDDigest: nil, verifiedSession: false), staged: false, rollbackPending: false)
		let freshAck = ackJSON(fresh, status: .rejected, reason: "storage", disposition: freshEvidence)
		expect(permitted(freshAck, fresh), "no previous pairing: cleanup with a null active pairing")
		var claimed = freshAck
		claimed["disposition"] = { var d = freshAck["disposition"] as! [String: Any]
			var a = d["active"] as! [String: Any]; a["verifiedSession"] = true; d["active"] = a; return d }()
		expect(!permitted(claimed, fresh), "no previous pairing: a verified session claim is contradictory")
		let unverified = cleanupRequest(current: H.Current(hostIDDigest: P, verified: false))
		let unverifiedEvidence = H.Disposition(requestSHA256: H.sha256(unverified), candidate: .init(hostIDDigest: C),
		                                       active: .init(hostIDDigest: P, verifiedSession: false), staged: false, rollbackPending: false)
		expect(permitted(ackJSON(unverified, disposition: unverifiedEvidence), unverified),
		       "an unverified previous pairing: cleanup does not require it to be verified")
	}

	static func retainedOutcomes() {
		func ack(_ outcome: H.SetupOutcome?, retained: H.Retained? = nil, transaction: UUID? = nil, status: H.Status = .declined) -> Data {
			try! JSONEncoder().encode(H.Acknowledgement(protocolVersion: 1, transaction: transaction, status: status, reason: nil, hostIDDigest: nil,
			                                            installationVerified: false, setupOutcome: outcome, retained: retained))
		}
		let kept = H.Retained(hostIDDigest: P, verified: true)
		expect(H.setupOutcome(acknowledgement: ack(.retained, retained: kept)) == .retained, "retained with a verified digest is read as retained")
		expect(H.setupOutcome(acknowledgement: ack(.declined)) == .declined, "declined is read as declined")
		expect(H.setupOutcome(acknowledgement: ack(.failed)) == .failed, "failed is read as failed")
		expect(H.setupOutcome(acknowledgement: ack(nil)) == nil, "a version 1 answer has no outcome: plain declined")
		let invalid: [(Data, String)] = [
			(ack(.retained), "retained without evidence"),
			(ack(.retained, retained: .init(hostIDDigest: P, verified: false)), "retained but not verified"),
			(ack(.retained, retained: .init(hostIDDigest: P.uppercased(), verified: true)), "an uppercase digest"),
			(ack(.declined, retained: kept), "declined with retained evidence"),
			(ack(.retained, retained: kept, transaction: UUID()), "an outcome after a request"),
			(ack(.retained, retained: kept, status: .unsupported), "an outcome on unsupported"),
		]
		for (data, label) in invalid { expect(H.setupOutcome(acknowledgement: data) == nil, "the outcome is ignored with \(label)") }
		var json = try! JSONSerialization.jsonObject(with: ack(.retained, retained: kept)) as! [String: Any]
		json["retained"] = ["hostIDDigest": P, "verified": true, "extra": 1]
		expect(H.setupOutcome(acknowledgement: try! JSONSerialization.data(withJSONObject: json)) == nil, "the outcome is ignored with an extra retained field")
		json["retained"] = ["hostIDDigest": P, "verified": 1]
		expect(H.setupOutcome(acknowledgement: try! JSONSerialization.data(withJSONObject: json)) == nil, "the outcome is ignored with a number for verified")
	}

	static func decisions() {
		expect(H.decide(installedHostID: nil, deliveredHostID: "A") == .install, "no pairing: install after consent")
		expect(H.decide(installedHostID: "A", deliveredHostID: "A") == .unchanged, "same pairing: nothing is replaced")
		expect(H.decide(installedHostID: "B", deliveredHostID: "A") == .needsReplaceConsent, "different pairing (for example from AppTesters) needs explicit replacement")
		expect(H.sameDevice("00008020-001a2b3c4d5e6f70", udid), "device identifiers compare case-insensitively")
	}

	static func replacement() {
		let root = FileManager.default.temporaryDirectory.appendingPathComponent("zag-pairing-handoff-\(UUID().uuidString)")
		try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		let store = ZagLegacyPairingStore(pairingURL: root.appendingPathComponent("pairingFile.plist"),
		                                  identityURL: root.appendingPathComponent("identity.plist"))
		_ = try? store.install(record(host: "APPTESTERS"), keepPrevious: false) { _ in true }
		try? store.saveIdentity(udid: udid, name: "iPad", model: "iPad6,4", forHost: "APPTESTERS")
		let original = try! Data(contentsOf: store.pairingURL)

		_ = try? store.install(record(host: "ZLOADER"), keepPrevious: true) { _ in true }
		expect(store.record()?.hostID == "ZLOADER" && store.hasPendingReplacement, "a replacement is installed with a rollback copy")
		expect(store.restoreIdentity() == nil, "the new pairing does not inherit the old device identity")

		// The app stops before the device confirms: the next launch rolls back.
		let relaunched = ZagLegacyPairingStore(pairingURL: store.pairingURL, identityURL: store.identityURL)
		expect((try? relaunched.rollBackReplacement()) == true, "an unconfirmed replacement is rolled back after interruption")
		expect((try? Data(contentsOf: store.pairingURL)) == original && store.restoreIdentity()?.udid == udid,
		       "the previous pairing and its verified identity return intact")
		expect(!store.hasPendingReplacement && (try? store.rollBackReplacement()) == false, "rollback runs once")

		_ = try? store.install(record(host: "ZLOADER"), keepPrevious: true) { _ in true }
		store.commitReplacement()
		expect(store.record()?.hostID == "ZLOADER" && !store.hasPendingReplacement, "a confirmed replacement is kept")

		var threw = false
		do { _ = try store.install(record(host: "BAD"), keepPrevious: true) { _ in false } } catch { threw = true }
		expect(threw && store.record()?.hostID == "ZLOADER" && !store.hasPendingReplacement,
		       "a record the library rejects changes nothing and leaves no rollback copy")
		try? store.remove()
		expect(!store.hasPairingFile && !store.hasPendingReplacement, "remove also clears rollback copies")
	}
}
