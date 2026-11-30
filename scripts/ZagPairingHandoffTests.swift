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
		decisions()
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
	                       udid: String = udid) -> (key: Curve25519.KeyAgreement.PrivateKey, bytes: Data, wire: Data) {
		let key = Curve25519.KeyAgreement.PrivateKey()
		let request = H.Request(protocolVersion: 1, transaction: UUID(), bootstrap: boot.id,
			expires: expires ?? min(boot.expires, Date().timeIntervalSince1970 + H.lifetime),
			recipient: key.publicKey.rawRepresentation, udid: udid, bundle: boot.bundle, transport: .lockdown,
			accepts: [.lockdownPairRecordV1], current: current)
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
