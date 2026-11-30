import Foundation
import CryptoKit

/// The Zag Store side of the zLoader interoperability check
/// (scripts/test-zag-pairing-zloader-interop.sh). It uses only the app's own
/// protocol code, exactly as ZagPairingHandoffReceiver does, so the desktop
/// sender is tested against the real receiver contract.
///
///   request BOOTSTRAP STATE [current-digest]   -> request wire on stdout
///   request-legacy BOOTSTRAP STATE             -> as an older app: no pairing-failure-v1
///   open BOOTSTRAP STATE RESPONSE              -> "HostID UDID" on stdout
///   failure BOOTSTRAP STATE WIRE               -> "preparation-failed"; the state
///                                                 (one-time key, request) is then
///                                                 deleted, as the app discards it
///   ack BOOTSTRAP STATE STATUS [digest] [reason] [verified]  -> ack wire
///   ack-null BOOTSTRAP STATUS                  -> ack wire, no transaction
@main struct ZagPairingInteropPeer {
	typealias H = ZagPairingHandoff
	typealias Bootstrap = ZagIdentityHandoffEnvelope.Bootstrap

	struct State: Codable {
		let key: Data
		let request: Data
		let transaction: UUID
	}

	static func main() {
		do { try run(Array(CommandLine.arguments.dropFirst())) } catch {
			FileHandle.standardError.write(Data("peer: \(error)\n".utf8))
			exit(1)
		}
	}

	static func bootstrap(_ path: String) throws -> Bootstrap {
		try JSONDecoder().decode(Bootstrap.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
	}

	static func run(_ args: [String]) throws {
		guard let mode = args.first else { throw H.Failure.invalid }
		switch mode {
		case "request", "request-legacy":
			let boot = try bootstrap(args[1])
			let key = Curve25519.KeyAgreement.PrivateKey()
			let request = H.Request(protocolVersion: H.protocolVersion, transaction: UUID(), bootstrap: boot.id,
				expires: min(boot.expires, Date().timeIntervalSince1970 + H.lifetime),
				recipient: key.publicKey.rawRepresentation, udid: boot.udid, bundle: boot.bundle,
				transport: .lockdown, accepts: mode == "request" ? H.accepted : [.lockdownPairRecordV1],
				current: args.count > 3 ? H.Current(hostIDDigest: args[3], verified: true) : nil)
			try request.validate()
			let bytes = try H.encode(request)
			try JSONEncoder().encode(State(key: key.rawRepresentation, request: bytes, transaction: request.transaction))
				.write(to: URL(fileURLWithPath: args[2]))
			FileHandle.standardOutput.write(try boot.wrap(bytes, label: H.requestLabel, limit: H.maxPayloadSize))
		case "open":
			let boot = try bootstrap(args[1])
			let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
			let wire = try Data(contentsOf: URL(fileURLWithPath: args[3]))
			let sealed = try boot.unwrap(wire, label: H.responseLabel, limit: H.maxPayloadSize, wireLimit: H.maxWireSize)
			let payload = try H.open(sealed, request: state.request,
			                         recipient: .init(rawRepresentation: state.key))
			guard H.sameDevice(payload.udid, boot.udid) else { throw H.Failure.binding }
			let record = try ZagLegacyPairingRecord.parse(payload.record)
			if let claimed = record.claimedUDID, !H.sameDevice(claimed, boot.udid) { throw H.Failure.binding }
			print(record.hostID, record.claimedUDID ?? "-")
		case "failure":
			// Exactly ZagPairingHandoffReceiver: authenticate under the failure
			// label, verify against the pending request, then drop the key.
			let boot = try bootstrap(args[1])
			let stateURL = URL(fileURLWithPath: args[2])
			let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: stateURL))
			let wire = try Data(contentsOf: URL(fileURLWithPath: args[3]))
			let notice = try boot.unwrap(wire, label: H.failureLabel, limit: H.maxFailureSize, wireLimit: H.maxWireSize)
			let verified = try H.verifyFailure(notice, request: state.request)
			try FileManager.default.removeItem(at: stateURL)
			print(verified.reason)
		case "ack":
			let boot = try bootstrap(args[1])
			let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
			guard let status = H.Status(rawValue: args[3]) else { throw H.Failure.invalid }
			let value = { (i: Int) in args.count > i && args[i] != "-" ? args[i] : nil }
			let ack = H.Acknowledgement(protocolVersion: H.protocolVersion, transaction: state.transaction, status: status,
				reason: value(5), hostIDDigest: value(4), installationVerified: value(6) == "true")
			FileHandle.standardOutput.write(try boot.wrap(JSONEncoder().encode(ack), label: H.acknowledgementLabel))
		case "ack-null":
			let boot = try bootstrap(args[1])
			guard let status = H.Status(rawValue: args[2]) else { throw H.Failure.invalid }
			let ack = H.Acknowledgement(protocolVersion: H.protocolVersion, transaction: nil, status: status,
				reason: nil, hostIDDigest: nil, installationVerified: false)
			FileHandle.standardOutput.write(try boot.wrap(JSONEncoder().encode(ack), label: H.acknowledgementLabel))
		default:
			throw H.Failure.invalid
		}
	}
}
