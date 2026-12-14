#if os(iOS) && canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
import SwiftUI
import CryptoKit

/// Receives the installation pairing offered by the trusted Mac during
/// Signing Setup (ZagPairingHandoff). Nothing is requested before the user
/// agrees. When a pairing is already installed it is checked first; a
/// working one is kept by default, and asking the Mac for a new one (which
/// creates a new trusted host) needs explicit consent before the request.
/// The Mac is told exactly what happened.
@MainActor
final class ZagPairingHandoffReceiver: ObservableObject {
	typealias Handoff = ZagPairingHandoff
	typealias Bootstrap = ZagIdentityHandoffEnvelope.Bootstrap

	enum Phase: Equatable {
		/// A pairing is installed; a live session is confirming it.
		case checkingExisting
		case offer
		case waiting
		case confirmReplace
		case activating
		case activated(String)
		case staged
		case unchanged(verified: Bool)
		case kept
		case declined
		case failed(String)
		/// The record was received and checked, but the device services
		/// could not be reached. The same record can be activated again
		/// until setup expires, without a new request to the computer.
		case activationPaused(ZagRPPairingCore.ModernDesktopActivationFailure)
		case unsupported
	}

	@Published private(set) var phase: Phase
	@Published private(set) var installationVerified = false
	/// The installed pairing as checked when the offer was shown.
	@Published private(set) var existing: Existing = .none
	let bootstrap: Bootstrap
	/// Mac, PC or neutral wording, from the bootstrap. Presentation only.
	let host: ZagHostComputer

	enum Existing: Equatable {
		case none
		/// A lockdown session just confirmed it with this exact device.
		case verified(String)
		/// Installed, but not confirmed now (unreachable, busy, refused).
		case unverified
	}

	private var key: Curve25519.KeyAgreement.PrivateKey?
	private var requestBytes: Data?
	private var transaction: UUID?
	/// Held in memory only while the user decides on a replacement.
	private var received: Handoff.Payload?
	/// The user agreed, before the request, to replace the installed pairing.
	private var replacementConsented = false
	private var generation = UUID()
	/// Kept after the key is discarded, for cleanup evidence: none is secret.
	private var requestSHA256: String?
	private var requestCurrent: Handoff.Current?
	private var offersDisposition = false
	private var candidateHostIDDigest: String?
	/// A received modern record waiting for the tunnel. Memory only, wiped
	/// with `received`, and usable only while the bootstrap is valid.
	private var pendingModern: (payload: Handoff.Payload, digest: String)?

	/// The Mac lists pairing-retained-v1 in the bootstrap.
	private var offersRetainedOutcome: Bool {
		bootstrap.pairingCapabilities?.contains(Handoff.retainedCapability) == true
	}

	static func isOffered(by bootstrap: Bootstrap) -> Bool {
		(bootstrap.pairingTransfer ?? 0) >= Handoff.protocolVersion
	}

	private var modern: Bool { !ZagDeviceTransport.current.isLegacy }

	init(bootstrap: Bootstrap) {
		self.bootstrap = bootstrap
		self.host = ZagHostComputer(platform: bootstrap.hostPlatform)
		let version = ProcessInfo.processInfo.operatingSystemVersion
		let modernSupported = (version.majorVersion == 17 && version.minorVersion >= 4 || (18...26).contains(version.majorVersion))
			&& bootstrap.pairingCapabilities?.contains(Handoff.modernCapability) == true
		phase = ZagDeviceTransport.current.isLegacy || modernSupported ? .offer : .unsupported
	}

	/// Clears files from earlier transactions and answers at once when this
	/// device cannot use a desktop pair record.
	func start() {
		removeTransferFiles(includingAcknowledgement: true)
		if phase == .unsupported { acknowledge(.unsupported, reason: nil); return }
		// Initial modern activation only. Keep any existing local record,
		// even if currently unreachable. Do not generate a replacement host.
		if modern && (ZagRPPairingCore.shared.pairingFileExists || ZagRPPairingCore.shared.localPairingCleanupPending) {
			phase = .kept
			acknowledge(.declined, reason: nil)
			return
		}
		// Checking from the first frame, so no offer is shown that ignores
		// the installed pairing.
		if ZagRPPairingCore.shared.legacyRecord != nil {
			phase = .checkingExisting
			Task { await checkExisting() }
		}
	}

	/// Confirms the installed pairing with this exact device before anything
	/// is offered, so a working pairing can simply be kept.
	func checkExisting() async {
		guard phase == .offer || phase == .checkingExisting, ZagRPPairingCore.shared.legacyRecord != nil else { return }
		let attempt = generation
		phase = .checkingExisting
		let result = await ZagRPPairingCore.shared.verifyLegacyPairing(expectedUDID: bootstrap.udid)
		guard generation == attempt, phase == .checkingExisting else { return }
		if case .verified(let device) = result { existing = .verified(device.name) } else { existing = .unverified }
		phase = .offer
	}

	/// Keeps the working pairing without asking the Mac for anything, so no
	/// new trusted host is created. Sent as `declined` without a transaction:
	/// the only request-less answers every Mac version accepts are declined
	/// and unsupported. A Mac listing pairing-retained-v1 also gets the kept
	/// pairing's digest, confirmed by a session just before the answer.
	func keepCurrent() async {
		guard phase == .offer, case .verified = existing else { return }
		let attempt = generation
		let core = ZagRPPairingCore.shared
		phase = .checkingExisting
		let result = await core.verifyLegacyPairing(expectedUDID: bootstrap.udid)
		guard generation == attempt, phase == .checkingExisting else { return }
		// No suspension point from here to the answer, so the digest is the
		// pairing this session confirmed.
		let storage = core.legacyStorageState()
		guard case .verified(let device) = result, let digest = storage.activeHostIDDigest,
		      !storage.pendingReplacement else {
			existing = .unverified
			phase = .offer
			return
		}
		existing = .verified(device.name)
		cancel()
		phase = .kept
		acknowledge(.declined, reason: nil, outcome: .retained, retained: .init(hostIDDigest: digest, verified: true))
	}

	func decline() {
		cancel()
		phase = .declined
		acknowledge(.declined, reason: nil, outcome: .declined)
	}

	/// Closing setup is an answer: an open offer is declined and an open
	/// replacement question keeps the current pairing.
	func dismissed() {
		guard Self.isOffered(by: bootstrap) else { return }
		switch phase {
		case .offer, .checkingExisting: decline()
		case .confirmReplace:
			wipeReceived()
			phase = .kept
			Task { await answerWithEvidence(.kept, reason: nil) }
		case .waiting:
			cancel()
			phase = .declined
			acknowledge(.declined, reason: nil)
		case .activationPaused:
			// The record was never activated; the computer is told so.
			wipeReceived()
			if transaction != nil { acknowledge(.rejected, reason: Handoff.RejectReason.busy.rawValue) }
			cancel()
		case .failed where transaction == nil:
			// No request reached the Mac; tell a Mac that understands it.
			cancel()
			if offersRetainedOutcome { acknowledge(.declined, reason: nil, outcome: .failed) }
		default: cancel()
		}
	}

	func cancel() {
		generation = UUID()
		replacementConsented = false
		wipeReceived()
		discardKey()
		removeTransferFiles(includingAcknowledgement: false)
	}

	/// CryptoKit zeroes the private key's storage when it is released.
	private func discardKey() {
		key = nil
		requestBytes = nil
	}

	/// The user agreed: ask the Mac for the pairing and wait for it. With a
	/// pairing installed, only an explicit replacement consent may ask,
	/// because the request makes the Mac create a new trusted host.
	func accept(replacingCurrent: Bool = false) async {
		guard phase == .offer || isRetryable else { return }
		// A retry (no request reached the Mac) keeps the consent already given.
		let consented = replacingCurrent || (isRetryable && replacementConsented)
		guard modern || ZagRPPairingCore.shared.legacyRecord == nil || consented else { return }
		if modern && (ZagRPPairingCore.shared.pairingFileExists || ZagRPPairingCore.shared.localPairingCleanupPending || replacingCurrent) {
			decline()
			return
		}
		replacementConsented = consented
		let attempt = UUID()
		generation = attempt
		removeTransferFiles(includingAcknowledgement: true)
		let core = ZagRPPairingCore.shared
		let recipient = Curve25519.KeyAgreement.PrivateKey()
		let request = Handoff.Request(
			protocolVersion: Handoff.protocolVersion,
			transaction: UUID(),
			bootstrap: bootstrap.id,
			expires: min(bootstrap.expires, Date().timeIntervalSince1970 + Handoff.lifetime),
			recipient: recipient.publicKey.rawRepresentation,
			udid: bootstrap.udid,
			bundle: bootstrap.bundle,
			transport: modern ? .rppairing : .lockdown,
			accepts: Handoff.accepted(transport: modern ? .rppairing : .lockdown),
			current: modern ? nil : core.legacyRecord.map { Handoff.Current(hostIDDigest: Handoff.digest(hostID: $0.hostID),
			                                                    verified: core.pairedIdentity != nil) })
		do {
			try request.validate()
			let bytes = try Handoff.encode(request)
			try bootstrap.wrap(bytes, label: Handoff.requestLabel, limit: Handoff.maxPayloadSize)
				.write(to: ZagIdentityHandoff.file(Handoff.requestPath), options: [.atomic, .completeFileProtection])
			key = recipient
			requestBytes = bytes
			transaction = request.transaction
			requestSHA256 = Handoff.sha256(bytes)
			requestCurrent = request.current
			offersDisposition = request.accepts.contains(.pairingDispositionV1)
			candidateHostIDDigest = nil
			phase = .waiting
			ZagLogger.shared.info("Pairing Handoff", "Pairing requested from the Mac")
		} catch {
			fail(host.pick(mac: "Zag Store could not ask the Mac for the pairing. Start setup again on the Mac.",
			pc: "Zag Store could not ask the PC for the pairing. Start setup again on the PC.",
			computer: "Zag Store could not ask the computer for the pairing. Start setup again on the computer."), reason: .storage)
			return
		}
		await waitForResponse(attempt: attempt, expires: request.expires)
	}

	/// The Mac answers one request per setup, so asking again only helps
	/// when no request reached it.
	var isRetryable: Bool {
		if case .failed = phase { return transaction == nil && (try? bootstrap.validate()) != nil }
		return false
	}

	private func waitForResponse(attempt: UUID, expires: TimeInterval) async {
		while generation == attempt, !Task.isCancelled, Date().timeIntervalSince1970 < expires,
		      (try? bootstrap.validate()) != nil {
			// The Mac writes in place, so a file that does not authenticate
			// yet may still be arriving; only an authenticated one is used.
			let wire = try? ZagIdentityHandoff.read(Handoff.responsePath, limit: Handoff.maxWireSize)
			if let wire, let notice = try? bootstrap.unwrap(wire, label: Handoff.failureLabel,
			                                                 limit: Handoff.maxFailureSize, wireLimit: Handoff.maxWireSize) {
				if let url = try? ZagIdentityHandoff.file(Handoff.responsePath) { try? FileManager.default.removeItem(at: url) }
				// Only a notice for exactly this pending request ends it; any
				// other authenticated notice is dropped and waiting goes on.
				if let requestBytes, key != nil, (try? Handoff.verifyFailure(notice, request: requestBytes)) != nil {
					preparationFailed()
					return
				}
				ZagLogger.shared.warning("Pairing Handoff", "Ignored a failure notice that does not match this request")
			} else if let wire, let sealed = try? bootstrap.unwrap(wire, label: Handoff.responseLabel,
			                                                      limit: Handoff.maxPayloadSize, wireLimit: Handoff.maxWireSize) {
				// One response per request, whatever its content.
				if let url = try? ZagIdentityHandoff.file(Handoff.responsePath) { try? FileManager.default.removeItem(at: url) }
				// The key opens exactly one response; drop it whatever the outcome.
				guard let key, let requestBytes else { return }
				discardKey()
				do {
					let payload = try Handoff.open(sealed, request: requestBytes, recipient: key)
					await handle(payload)
				} catch let failure as Handoff.Failure {
					fail(Self.message(for: Self.reason(for: failure), host: host), reason: Self.reason(for: failure))
				} catch {
					fail(ZagIdentityHandoffEnvelope.Failure.binding.localizedDescription, reason: .device)
				}
				return
			}
			do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
		}
		guard generation == attempt, !Task.isCancelled else { return }
		fail(host.pick(mac: "The Mac did not send the pairing in time. Start setup again on the Mac, or import a pairing file manually.",
			pc: "The PC did not send the pairing in time. Start setup again on the PC, or import a pairing file manually.",
			computer: "The computer did not send the pairing in time. Start setup again on the computer, or import a pairing file manually."),
		     reason: .expired)
	}

	private func handle(_ payload: Handoff.Payload) async {
		guard ZagPairingHandoff.sameDevice(payload.udid, bootstrap.udid) else {
			fail(host.pick(mac: "The pairing from the Mac is for a different device.",
			pc: "The pairing from the PC is for a different device.",
			computer: "The pairing from the computer is for a different device."), reason: .device)
			return
		}
		if modern {
			guard payload.format == .remotePairRecordV1,
			      let dict = try? PropertyListSerialization.propertyList(from: payload.record, options: [], format: nil) as? [String: Any],
			      let identifier = dict["identifier"] as? String, UUID(uuidString: identifier) != nil else {
				fail(Self.message(for: .record, host: host), reason: .record)
				return
			}
			await activateModern(payload, digest: Handoff.digest(hostID: identifier))
			return
		}
		guard let delivered = try? ZagLegacyPairingRecord.parse(payload.record) else {
			fail(host.pick(mac: "The pairing from the Mac is not a valid pairing record.",
			pc: "The pairing from the PC is not a valid pairing record.",
			computer: "The pairing from the computer is not a valid pairing record."), reason: .record)
			return
		}
		candidateHostIDDigest = Handoff.digest(hostID: delivered.hostID)
		let installed = ZagRPPairingCore.shared.legacyRecord?.hostID
		if Handoff.decide(installedHostID: installed, deliveredHostID: delivered.hostID) == .needsReplaceConsent {
			guard replacementConsented else {
				received = payload
				phase = .confirmReplace
				return
			}
			await activate(payload, replacing: true)
			return
		}
		await activate(payload, replacing: false)
	}

	private func activateModern(_ payload: Handoff.Payload, digest: String) async {
		let attempt = generation
		phase = .activating
		let outcome = await ZagRPPairingCore.shared.activateModernDesktopPairing(payload.record, expectedUDID: bootstrap.udid) { [weak self] in
			guard let self else { return false }
			return self.generation == attempt && self.phase == .activating && (try? self.bootstrap.validate()) != nil
		}
		guard generation == attempt, phase == .activating else { return }
		let device: ZagPairedDeviceIdentity
		switch outcome {
		case .activated(let identity):
			device = identity
		case .failed(let failure):
			ZagLogger.shared.warning("Pairing Handoff", "Modern activation stopped at \(failure)")
			if failure.allowsRetryWithSameRecord, (try? bootstrap.validate()) != nil {
				// Nothing changed on the device. Keep the checked record so
				// the user can connect a tunnel and retry this step only.
				pendingModern = (payload, digest)
				phase = .activationPaused(failure)
				return
			}
			fail(Self.message(for: failure, host: host), reason: Self.reason(for: failure))
			return
		}
		// Pairing activation and ownership verification are distinct. Allow
		// the initial health check to release the serialized transport.
		let deadline = Date().addingTimeInterval(45)
		while ZagRPPairingCore.shared.isTransportBusy && Date() < deadline &&
		      generation == attempt && (try? bootstrap.validate()) != nil {
			try? await Task.sleep(nanoseconds: 100_000_000)
			if Task.isCancelled { return }
		}
		guard generation == attempt, phase == .activating else { return }
		if !ZagRPPairingCore.shared.isTransportBusy, (try? bootstrap.validate()) != nil {
			await verifyInstallation()
		}
		guard generation == attempt, phase == .activating else { return }
		phase = .activated(device.name)
		acknowledge(.activated, reason: nil, hostIDDigest: digest)
	}

	/// Activates the already received record again, after the user connected
	/// a tunnel. Never sends a new request, so no new trusted host is created.
	func retryActivation() async {
		guard case .activationPaused = phase, let pending = pendingModern else { return }
		pendingModern = nil
		guard (try? bootstrap.validate()) != nil else {
			var record = pending.payload.record
			record.resetBytes(in: record.startIndex..<record.endIndex)
			fail(Self.message(for: .expired, host: host), reason: .expired)
			return
		}
		await activateModern(pending.payload, digest: pending.digest)
	}

	/// The user's answer when a different pairing is already installed.
	func confirmReplacement(_ replace: Bool) async {
		guard phase == .confirmReplace, let payload = received else { return }
		received = nil
		guard replace else {
			phase = .kept
			await answerWithEvidence(.kept, reason: nil)
			return
		}
		await activate(payload, replacing: true)
	}

	private func activate(_ payload: Handoff.Payload, replacing: Bool) async {
		phase = .activating
		var record = payload.record
		defer { record.resetBytes(in: record.startIndex..<record.endIndex) }
		let hostDigest = (try? ZagLegacyPairingRecord.parse(record)).map { Handoff.digest(hostID: $0.hostID) }
		let outcome = await ZagRPPairingCore.shared.activateDesktopPairing(record, expectedUDID: bootstrap.udid, replacing: replacing)
		switch outcome {
		case .activated(let device):
			await verifyInstallation()
			phase = .activated(device.name)
			acknowledge(.activated, reason: nil, hostIDDigest: hostDigest)
		case .staged:
			phase = .staged
			acknowledge(.staged, reason: nil, hostIDDigest: hostDigest)
		case .unchanged(let verified):
			if verified { await verifyInstallation() }
			phase = .unchanged(verified: verified)
			acknowledge(.unchanged, reason: nil, hostIDDigest: hostDigest)
		case .needsReplaceConsent:
			received = payload
			phase = .confirmReplace
		case .rejected(let reason):
			wipeReceived()
			discardKey()
			phase = .failed(Self.message(for: reason, host: host))
			await answerWithEvidence(.rejected, reason: reason)
		}
	}

	/// A staged pairing becomes active once the device answers. The Mac is
	/// told while its setup is still open.
	func retryVerification() async {
		guard phase == .staged || phase == .unchanged(verified: false) else { return }
		let result = await ZagRPPairingCore.shared.verifyLegacyPairing(expectedUDID: bootstrap.udid)
		switch result {
		case .verified(let device):
			await verifyInstallation()
			phase = .activated(device.name)
			let digest = ZagRPPairingCore.shared.legacyRecord.map { Handoff.digest(hostID: $0.hostID) }
			acknowledge(.activated, reason: nil, hostIDDigest: digest)
		case .mismatch:
			fail(Self.message(for: .device, host: host), reason: .device)
		case .rejected:
			fail(Self.message(for: .trust, host: host), reason: .trust)
		case .unreachable, .busy, .noPairing:
			break
		}
	}

	/// Separately from pairing: whether this copy's signing ownership is
	/// verified on the device, so renewal can run without the Mac.
	private func verifyInstallation() async {
		installationVerified = (try? await ZagNativeAccountInstall.verifyRunningInstallation()) != nil
	}

	/// The Mac's authenticated "could not prepare" for this request. Terminal:
	/// the Mac creates no further host for this setup, so there is nothing to
	/// retry or acknowledge (version 1). Nothing on the device changed, and
	/// it never counts as a verified installation.
	private func preparationFailed() {
		generation = UUID()
		wipeReceived()
		discardKey()
		removeTransferFiles(includingAcknowledgement: false)
		installationVerified = false
		phase = .failed(host.pick(mac: "The Mac could not set up a pairing for this device, so nothing was changed. Reconnect the device to the Mac, tap Trust if asked, and start setup again, or import a pairing file in Settings › Installation.",
			pc: "The PC could not set up a pairing for this device, so nothing was changed. Reconnect the device to the PC, tap Trust if asked, and start setup again, or import a pairing file in Settings › Installation.",
			computer: "The computer could not set up a pairing for this device, so nothing was changed. Reconnect the device to the computer, tap Trust if asked, and start setup again, or import a pairing file in Settings › Installation."))
		ZagLogger.shared.info("Pairing Handoff", "Outcome: the Mac could not prepare a pairing")
	}

	private func fail(_ message: String, reason: Handoff.RejectReason) {
		wipeReceived()
		discardKey()
		phase = .failed(message)
		// Every Mac refuses `rejected` without a transaction; with no request
		// the user can try again, and closing setup answers for it.
		if transaction != nil { acknowledge(.rejected, reason: reason.rawValue) }
	}

	/// `kept` or `rejected` after a request, with cleanup evidence when this
	/// build advertised it and every condition holds (Handoff.disposition).
	private func answerWithEvidence(_ status: Handoff.Status, reason: Handoff.RejectReason?) async {
		let verifiedSession = await confirmInstalledPairing(status, reason: reason)
		// No suspension point from here to the write: every pairing change
		// runs on the main actor, so the evidence describes exactly the state
		// the acknowledgement reports.
		let evidence = offersDisposition
			? Handoff.disposition(status: status, reason: reason?.rawValue, requestSHA256: requestSHA256,
			                      requestCurrent: requestCurrent, candidateHostIDDigest: candidateHostIDDigest,
			                      storage: ZagRPPairingCore.shared.legacyStorageState(), verifiedSession: verifiedSession)
			: nil
		acknowledge(status, reason: reason?.rawValue, disposition: evidence)
	}

	/// One session for the pairing installed after the outcome, only when it
	/// can lead to evidence: advertised, a delivered candidate, an eligible
	/// outcome, and a previous pairing to confirm.
	private func confirmInstalledPairing(_ status: Handoff.Status, reason: Handoff.RejectReason?) async -> Bool {
		guard offersDisposition, candidateHostIDDigest != nil, requestCurrent != nil,
		      status == .kept || reason.map({ Handoff.dispositionReasons.contains($0.rawValue) }) == true else { return false }
		if case .verified = await ZagRPPairingCore.shared.verifyLegacyPairing(expectedUDID: bootstrap.udid) { return true }
		return false
	}

	private func acknowledge(_ status: Handoff.Status, reason: String?, hostIDDigest: String? = nil,
	                         outcome: Handoff.SetupOutcome? = nil, retained: Handoff.Retained? = nil,
	                         disposition: Handoff.Disposition? = nil) {
		// The outcome extension only without a request, and only for a Mac
		// that listed it; older Macs get the version 1 answer unchanged.
		let extended = transaction == nil && status == .declined && offersRetainedOutcome
		let acknowledgement = Handoff.Acknowledgement(protocolVersion: Handoff.protocolVersion, transaction: transaction,
			status: status, reason: reason, hostIDDigest: hostIDDigest, installationVerified: installationVerified,
			setupOutcome: extended ? outcome : nil, retained: extended && outcome == .retained ? retained : nil,
			disposition: transaction != nil ? disposition : nil)
		guard (try? bootstrap.validate()) != nil,
		      let bytes = try? JSONEncoder().encode(acknowledgement),
		      let wire = try? bootstrap.wrap(bytes, label: Handoff.acknowledgementLabel),
		      let url = try? ZagIdentityHandoff.file(Handoff.acknowledgementPath) else { return }
		try? wire.write(to: url, options: [.atomic, .completeFileProtection])
		removeTransferFiles(includingAcknowledgement: false)
		ZagLogger.shared.info("Pairing Handoff", "Outcome: \(status.rawValue)\(reason.map { " (\($0))" } ?? "")")
	}

	private func wipeReceived() {
		if var record = received?.record { record.resetBytes(in: record.startIndex..<record.endIndex) }
		received = nil
		if var record = pendingModern?.payload.record { record.resetBytes(in: record.startIndex..<record.endIndex) }
		pendingModern = nil
	}

	private func removeTransferFiles(includingAcknowledgement: Bool) {
		var paths = [Handoff.requestPath, Handoff.responsePath]
		if includingAcknowledgement { paths.append(Handoff.acknowledgementPath) }
		for path in paths {
			if let url = try? ZagIdentityHandoff.file(path) { try? FileManager.default.removeItem(at: url) }
		}
	}

	private static func reason(for failure: Handoff.Failure) -> Handoff.RejectReason {
		switch failure {
		case .binding: return .device
		case .unsupportedFormat: return .format
		case .recordTooLarge, .invalid: return .record
		case .expired: return .expired
		}
	}

	/// English catalogue keys; the view localises them.
	static func message(for reason: Handoff.RejectReason, host: ZagHostComputer) -> String {
		switch reason {
		case .device: return host.pick(mac: "The pairing from the Mac does not match this device. Nothing was changed.",
			pc: "The pairing from the PC does not match this device. Nothing was changed.",
			computer: "The pairing from the computer does not match this device. Nothing was changed.")
		case .record, .format: return host.pick(mac: "The pairing from the Mac is not a valid pairing record. Nothing was changed.",
			pc: "The pairing from the PC is not a valid pairing record. Nothing was changed.",
			computer: "The pairing from the computer is not a valid pairing record. Nothing was changed.")
		case .trust: return host.pick(mac: "This device does not trust the pairing from the Mac. Reconnect it to the Mac, tap Trust, and start setup again.",
			pc: "This device does not trust the pairing from the PC. Reconnect it to the PC, tap Trust, and start setup again.",
			computer: "This device does not trust the pairing from the computer. Reconnect it to the computer, tap Trust, and start setup again.")
		case .busy: return ZagVPNController.shared.usesExternalTunnel
			? host.pick(mac: "The device could not confirm the new pairing, so the current pairing was kept. Connect your VPN app and start setup again on the Mac.",
				pc: "The device could not confirm the new pairing, so the current pairing was kept. Connect your VPN app and start setup again on the PC.",
				computer: "The device could not confirm the new pairing, so the current pairing was kept. Connect your VPN app and start setup again on the computer.")
			: host.pick(mac: "The device could not confirm the new pairing, so the current pairing was kept. Connect Zag VPN and start setup again on the Mac.",
				pc: "The device could not confirm the new pairing, so the current pairing was kept. Connect Zag VPN and start setup again on the PC.",
				computer: "The device could not confirm the new pairing, so the current pairing was kept. Connect Zag VPN and start setup again on the computer.")
		case .expired: return host.pick(mac: "The setup expired. Start setup again on the Mac.",
			pc: "The setup expired. Start setup again on the PC.",
			computer: "The setup expired. Start setup again on the computer.")
		case .library: return ZagAppLanguage.localized("This pairing record could not be loaded. Nothing was changed.")
		case .storage: return ZagAppLanguage.localized("The pairing could not be saved. Nothing was changed.")
		}
	}

	/// Why a received modern record could not be activated, by stage.
	static func message(for failure: ZagRPPairingCore.ModernDesktopActivationFailure, host: ZagHostComputer) -> String {
		let external = ZagVPNController.shared.usesExternalTunnel
		switch failure {
		case .tunnelUnavailable:
			return external
				? "The pairing was received and checked, but this device's services could not be reached, so it is not active yet. Connect your VPN app, then tap Retry Activation."
				: "The pairing was received and checked, but this device's services could not be reached, so it is not active yet. Connect Zag VPN, then tap Retry Activation."
		case .sessionSetup:
			return ZagAppLanguage.localized("The pairing was received, but the secure session with this device could not be set up. Nothing was changed. Check the VPN connection, then tap Retry Activation.")
		case .busy:
			return ZagAppLanguage.localized("Another device operation was running, so the pairing is not active yet. Nothing was changed. Wait a moment, then tap Retry Activation.")
		case .pairingRejected:
			return host.pick(mac: "This device refused the pairing created by the Mac. Nothing was changed. Keep the device connected to the Mac and start Signing Setup again.",
				pc: "This device refused the pairing created by the PC. Nothing was changed. Keep the device connected to the PC and start Signing Setup again.",
				computer: "This device refused the pairing created by the computer. Nothing was changed. Keep the device connected to the computer and start Signing Setup again.")
		case .identityMismatch:
			return host.pick(mac: "The pairing from the Mac does not match this device. Nothing was changed.",
				pc: "The pairing from the PC does not match this device. Nothing was changed.",
				computer: "The pairing from the computer does not match this device. Nothing was changed.")
		case .invalidRecord:
			return host.pick(mac: "The pairing from the Mac is not a valid pairing record. Nothing was changed.",
				pc: "The pairing from the PC is not a valid pairing record. Nothing was changed.",
				computer: "The pairing from the computer is not a valid pairing record. Nothing was changed.")
		case .legacyTransport:
			return ZagAppLanguage.localized("This device uses a pairing file instead of computer pairing. Set it up in Settings › Installation.")
		case .existingPairing:
			return ZagAppLanguage.localized("This device already has an installation pairing, so it was kept. Nothing was changed.")
		case .storage:
			return ZagAppLanguage.localized("The pairing was checked but could not be saved on this device. Nothing was changed.")
		case .cancelled:
			return host.pick(mac: "The setup expired. Start setup again on the Mac.",
				pc: "The setup expired. Start setup again on the PC.",
				computer: "The setup expired. Start setup again on the computer.")
		case .other:
			return host.pick(mac: "The pairing could not be activated. Nothing was changed. Start Signing Setup again on the Mac.",
				pc: "The pairing could not be activated. Nothing was changed. Start Signing Setup again on the PC.",
				computer: "The pairing could not be activated. Nothing was changed. Start Signing Setup again on the computer.")
		}
	}

	static func reason(for failure: ZagRPPairingCore.ModernDesktopActivationFailure) -> Handoff.RejectReason {
		switch failure {
		case .busy, .tunnelUnavailable, .sessionSetup, .existingPairing, .other: return .busy
		case .pairingRejected: return .trust
		case .identityMismatch: return .device
		case .invalidRecord: return .record
		case .legacyTransport: return .format
		case .storage: return .storage
		case .cancelled: return .expired
		}
	}
}

/// The pairing step of Signing Setup, shown when the Mac offers it.
struct ZagPairingHandoffSection: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@ObservedObject var receiver: ZagPairingHandoffReceiver
	@ObservedObject private var pairing = ZagRPPairingCore.shared
	@ObservedObject private var vpn = ZagVPNController.shared
	/// This copy can't run Zag VPN, so device services use the user's own VPN app.
	private var external: Bool { vpn.usesExternalTunnel }
	@State private var confirmingReplacement = false
	@State private var confirmingNewRequest = false

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		Section {
			Group {
			switch receiver.phase {
			case .checkingExisting:
				ProgressView(ZagAppLanguage.localized("Checking the current pairing…"))
			case .offer:
				switch receiver.existing {
				case .verified(let name):
					Text(verbatim: receiver.host.template(mac: "Installation pairing with {0} is already working. Keep it, and the Mac creates nothing new.",
						pc: "Installation pairing with {0} is already working. Keep it, and the PC creates nothing new.",
						computer: "Installation pairing with {0} is already working. Keep it, and the computer creates nothing new.", arguments: [ZagAppLanguage.argument(name)]))
					Button(ZagAppLanguage.localized("Keep Current Pairing")) { Task { await receiver.keepCurrent() } }
					Button(ZagAppLanguage.localized("Request a New Pairing…")) { confirmingNewRequest = true }
				case .unverified:
					Text(verbatim: (external
						? receiver.host.localized(mac: "This device has an installation pairing that could not be confirmed now. Connect your VPN app and check again, or ask the Mac for a new one.",
							pc: "This device has an installation pairing that could not be confirmed now. Connect your VPN app and check again, or ask the PC for a new one.",
							computer: "This device has an installation pairing that could not be confirmed now. Connect your VPN app and check again, or ask the computer for a new one.")
						: receiver.host.localized(mac: "This device has an installation pairing that could not be confirmed now. Connect Zag VPN and check again, or ask the Mac for a new one.",
							pc: "This device has an installation pairing that could not be confirmed now. Connect Zag VPN and check again, or ask the PC for a new one.",
							computer: "This device has an installation pairing that could not be confirmed now. Connect Zag VPN and check again, or ask the computer for a new one.")))
					Button(ZagAppLanguage.localized("Check Again")) { Task { await receiver.checkExisting() } }
					Button(ZagAppLanguage.localized("Request a New Pairing…")) { confirmingNewRequest = true }
					Button(ZagAppLanguage.localized("Not Now"), role: .cancel) { receiver.decline() }
				case .none:
					Text(verbatim: external
						? receiver.host.localized(mac: "The Mac can also set up installation pairing, so Zag Store can install and renew apps without a computer. Connect your VPN app before requesting the pairing.",
							pc: "This PC can also set up installation pairing, so Zag Store can install and renew apps on its own. Connect your VPN app before requesting the pairing.",
							computer: "This computer can also set up installation pairing, so Zag Store can install and renew apps on its own. Connect your VPN app before requesting the pairing.")
						: receiver.host.localized(mac: "The Mac can also set up installation pairing, so Zag Store can install and renew apps without a computer. Connect Zag VPN before requesting the pairing.",
							pc: "This PC can also set up installation pairing, so Zag Store can install and renew apps on its own. Connect Zag VPN before requesting the pairing.",
							computer: "This computer can also set up installation pairing, so Zag Store can install and renew apps on its own. Connect Zag VPN before requesting the pairing."))
					Button { Task { await receiver.accept() } } label: {
						Text(verbatim: receiver.host.localized(mac: "Use Pairing from This Mac",
						pc: "Use Pairing from This PC",
						computer: "Use Pairing from This Computer")).multilineTextAlignment(.center)
							.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
					}
					Button(role: .cancel) { receiver.decline() } label: {
						Text(verbatim: ZagAppLanguage.localized("Not Now")).multilineTextAlignment(.center)
							.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
					}
				}
			case .waiting:
				VStack(alignment: .leading, spacing: 12) {
					VStack(spacing: 8) {
						ProgressView()
						Text(verbatim: receiver.host.localized(mac: "Waiting for the Mac…",
						pc: "Waiting for the PC…",
						computer: "Waiting for the computer…")).multilineTextAlignment(.center)
					}
					.frame(maxWidth: .infinity)
					.padding(.vertical, 4)
					Divider()
					Text(verbatim: ZagAppLanguage.localized("If this device asks whether to trust the computer, tap Trust and enter the passcode."))
						.font(.footnote).foregroundStyle(.secondary)
				}
				.padding(.vertical, 4)
			case .confirmReplace:
				Text(verbatim: ZagAppLanguage.template("This device already has a different installation pairing{0}. Replacing it is checked with the device first; if the check fails, the current pairing is kept.", arguments: [ZagAppLanguage.argument(pairing.pairedIdentity.map { " (\($0.name))" } ?? "")]))
				Button(ZagAppLanguage.localized("Replace Current Pairing"), role: .destructive) { confirmingReplacement = true }
				Button(ZagAppLanguage.localized("Keep Current Pairing")) { Task { await receiver.confirmReplacement(false) } }
			case .activating:
				VStack(spacing: 8) {
					ProgressView()
					Text(verbatim: ZagAppLanguage.localized("Confirming pairing with this device…")).multilineTextAlignment(.center)
				}
				.frame(maxWidth: .infinity)
				.padding(.vertical, 8)
			case .activated(let name):
				VStack(alignment: .leading, spacing: 12) {
					Label(ZagAppLanguage.template("Pairing active for {0}", arguments: [ZagAppLanguage.argument(name)]), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
					Divider()
					installationLine
				}
				.padding(.vertical, 4)
			case .staged:
				Text(verbatim: ZagAppLanguage.localized(external
					? "Pairing received and validated. Connect your VPN app so this device can confirm it; until then installation is not available."
					: "Pairing received and validated. Connect Zag VPN so this device can confirm it; until then installation is not available."))
				Button(ZagAppLanguage.localized("Check Again")) { Task { await receiver.retryVerification() } }
			case .unchanged(let verified):
				Text(verbatim: ZagAppLanguage.localized(verified ? "This pairing is already active. Nothing was changed."
					: external ? "This pairing is already installed. Connect your VPN app to confirm it."
					: "This pairing is already installed. Connect Zag VPN to confirm it."))
				if verified { installationLine } else {
					Button(ZagAppLanguage.localized("Check Again")) { Task { await receiver.retryVerification() } }
				}
			case .kept:
				Text(verbatim: ZagAppLanguage.localized("The current pairing was kept."))
			case .declined:
				Text(verbatim: ZagAppLanguage.localized("Pairing was not transferred. You can import a pairing file in Settings › Installation."))
			case .activationPaused(let failure):
				Text(verbatim: ZagAppLanguage.localized(ZagPairingHandoffReceiver.message(for: failure, host: receiver.host)))
				Button { Task { await receiver.retryActivation() } } label: {
					Text(verbatim: ZagAppLanguage.localized("Retry Activation")).multilineTextAlignment(.center)
						.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
				}
			case .failed(let message):
				Text(verbatim: ZagAppLanguage.localized(message))
				if receiver.isRetryable {
					Button(ZagAppLanguage.localized("Try Again")) { Task { await receiver.accept() } }
				}
			case .unsupported:
				Text(verbatim: ZagAppLanguage.localized("This device pairs on the device itself. Set it up in Settings › Installation."))
			}
			}
			.alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
			.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
		} header: {
			Text(verbatim: ZagAppLanguage.localized("Installation Pairing"))
		}
		.confirmationDialog(ZagAppLanguage.localized("Request a new pairing?"), isPresented: $confirmingNewRequest, titleVisibility: .visible) {
			Button(ZagAppLanguage.localized("Request New Pairing"), role: .destructive) { Task { await receiver.accept(replacingCurrent: true) } }
			Button(ZagAppLanguage.localized("Keep Current Pairing"), role: .cancel) { if case .verified = receiver.existing { Task { await receiver.keepCurrent() } } }
		} message: {
			Text(verbatim: receiver.host.localized(mac: "The Mac creates a new trusted host for this device. It replaces the current pairing only after this device confirms it; otherwise the current pairing is kept. Installed apps stay installed.",
						pc: "The PC creates a new trusted host for this device. It replaces the current pairing only after this device confirms it; otherwise the current pairing is kept. Installed apps stay installed.",
						computer: "The computer creates a new trusted host for this device. It replaces the current pairing only after this device confirms it; otherwise the current pairing is kept. Installed apps stay installed."))
		}
		.confirmationDialog(ZagAppLanguage.localized("Replace the current pairing?"), isPresented: $confirmingReplacement, titleVisibility: .visible) {
			Button(ZagAppLanguage.localized("Replace"), role: .destructive) { Task { await receiver.confirmReplacement(true) } }
			Button(ZagAppLanguage.localized("Keep Current Pairing"), role: .cancel) { Task { await receiver.confirmReplacement(false) } }
		} message: {
			Text(verbatim: ZagAppLanguage.localized("Apps installed with the current pairing stay installed."))
		}
	}

	@ViewBuilder
	private var installationLine: some View {
		Text(verbatim: ZagAppLanguage.localized(receiver.installationVerified
			? "This copy is verified for renewal on this device."
			: "Installation ownership is not verified yet. Renewal of this copy needs a verified installation."))
			.font(.footnote).foregroundStyle(.secondary)
	}
}
#endif
