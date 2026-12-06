#if ZAG_BYOC_HANDOFF
import Foundation
import CryptoKit

/// One certificate handoff as Zag Store runs it (spec §5.3, §5.5–5.7). Safari
/// and Zag Store take turns in the foreground, so nothing here assumes it keeps
/// running: the transaction is saved in the vault on registration and every
/// `resume()` reads the gateway's state once and acts on it.
@MainActor
final class ZagCertificateHandoffFlow: ObservableObject {
	enum Phase: Equatable {
		case idle
		case registering
		/// The six digits to type into Safari.
		case code(String)
		case finishing
		case done(ImportResult)
		case failed(String)
	}

	enum ImportResult: Equatable {
		/// Imported; `selected` when it was also made the signing certificate.
		case imported(selected: Bool, profile: String)
		case duplicate
		case invalid(String)

		var outcome: String {
			switch self {
			case .imported: "imported"
			case .duplicate: "duplicate"
			case .invalid: "invalid"
			}
		}
	}

	@Published private(set) var phase: Phase = .idle

	private let vault: ZagHandoffVault
	private let client: (String) -> ZagHandoffClient
	private let importer: (ZagCertificateHandoff.Contents) async -> ImportResult
	private var working = false
	private var cancellationRequested = false

	init(vault: ZagHandoffVault, client: @escaping (String) -> ZagHandoffClient = { ZagHandoffClient(origin: $0) },
		 importer: @escaping (ZagCertificateHandoff.Contents) async -> ImportResult) {
		self.vault = vault
		self.client = client
		self.importer = importer
	}

	/// Whether a transaction is waiting (so the sheet is shown on launch).
	var hasPendingTransaction: Bool { vault.load() != nil }

	/// The clipboard must not outlive the registered verification transaction.
	var verificationCodeExpiry: Date? {
		guard case .code = phase, let transaction = vault.load() else { return nil }
		return Date(timeIntervalSince1970: TimeInterval(transaction.expiresAt))
	}

	/// A `zagstore://byoc-handoff` link was opened.
	func open(_ link: ZagCertificateHandoff.Link) async {
		guard !working else { return }
		let saved = vault.load()
		if saved?.link.id == link.id { return await resume() }
		working = true
		cancellationRequested = false
		defer { working = false }
		phase = .registering
		if let saved {
			// A newer link replaces an unfinished older transaction.
			try? await client(saved.link.origin).cancel(saved.link.id, secret: saved.secret)
			vault.delete()
		}
		guard !cancellationRequested else { return }
		do {
			let key = try ZagHandoffKey.create()
			let nonce = ZagCertificateHandoff.b64url(Data((0..<16).map { _ in UInt8.random(in: 0...255) }))
			let publicKey = ZagCertificateHandoff.b64url(key.publicKey.x963Representation)
			let registration = try await client(link.origin).register(link.id, recipientKey: publicKey, appNonce: nonce)
			let transaction = ZagHandoffTransaction(link: link, keyKind: key.kind, keyData: key.stored, appNonce: nonce,
													 secret: registration.secret, jobID: registration.jobID,
													 expiresAt: registration.expiresAt)
			do {
				guard !cancellationRequested else { throw CancellationError() }
				guard !transaction.isExpired else { throw ZagCertificateHandoff.Failure.expired }
				let displayedCode = try code(transaction, key: key)
				try vault.save(transaction)
				phase = .code(displayedCode)
			} catch {
				try? await client(link.origin).cancel(link.id, secret: registration.secret)
				throw error
			}
		} catch {
			if !cancellationRequested { finish(.failed(message(for: error))) }
		}
	}

	/// Reads the shared state once (on launch, on every return to the
	/// foreground, and while waiting in front).
	func resume() async {
		guard !working, let transaction = vault.load() else { return }
		working = true
		defer { working = false }
		guard !transaction.isExpired else { return finish(.failed(Self.expired)) }
		do {
			let key = try ZagHandoffKey.restore(kind: transaction.keyKind, stored: transaction.keyData)
			let gateway = client(transaction.link.origin)
			let state = try await gateway.state(transaction.link.id, secret: transaction.secret)
			guard !cancellationRequested, !Task.isCancelled else { return }
			guard !transaction.isExpired else { return finish(.failed(Self.expired)) }
			guard state.job_id == transaction.jobID, state.expires_at == transaction.expiresAt else {
				return finish(.failed(message(for: ZagCertificateHandoff.Failure.invalidResponse)))
			}
			switch state.state {
			case "recipient_proposed":
				phase = .code(try code(transaction, key: key))
			case "sealed":
				phase = .finishing
				let envelope = try await gateway.redeem(transaction.link.id, secret: transaction.secret)
				guard !transaction.isExpired else { return finish(.failed(Self.expired)) }
				let result: ImportResult
				do {
					let contents = try ZagCertificateHandoff.parseFrame(
						ZagCertificateHandoff.open(envelope, transcript: transaction.transcript(publicKey: key.publicKey),
												   nonce: transaction.link.nonce, key: key))
					result = await importer(contents)
				} catch {
					result = .invalid("The certificate could not be opened. Import it manually.")
				}
				try? await gateway.result(transaction.link.id, secret: transaction.secret, outcome: result.outcome)
				finish(.done(result))
			case "redeemed":
				// A redeem whose answer was lost cannot be repeated (spec §10).
				try? await gateway.result(transaction.link.id, secret: transaction.secret, outcome: "invalid")
				finish(.failed("Setup did not finish. Import the certificate manually, or use Try Again in Safari."))
			case "reported":
				finish(.failed("This setup has already finished."))
			case "conflict":
				finish(.failed(Self.conflict))
			case "cancelled":
				finish(.failed("Setup was cancelled. Use Try Again in Safari, or import the certificate manually."))
			default:
				break
			}
		} catch {
			if cancellationRequested || Task.isCancelled { return }
			if phase == .finishing {
				return finish(.failed("Setup did not finish. Import the certificate manually, or use Try Again in Safari."))
			}
			if case ZagCertificateHandoff.Failure.unavailable = error { return }  // try again on the next read
			finish(.failed(message(for: error)))
		}
	}

	func cancel() async {
		guard phase != .finishing else { return }
		cancellationRequested = true
		let transaction = vault.load()
		finish(.failed("Setup cancelled. You can import the certificate manually."))
		if let transaction {
			try? await client(transaction.link.origin).cancel(transaction.link.id, secret: transaction.secret)
		}
	}

	private func finish(_ phase: Phase) {
		vault.delete()
		self.phase = phase
	}

	private func code(_ transaction: ZagHandoffTransaction, key: ZagHandoffKey) throws -> String {
		ZagCertificateHandoff.displayCode(ZagCertificateHandoff.code(nonce: transaction.link.nonce,
																	 transcript: try transaction.transcript(publicKey: key.publicKey)))
	}

	private static let expired = "This setup link expired. Sign again in Safari, or import the certificate manually."
	private static let conflict = "Setup stopped because another app answered this link. Use Try Again in Safari, or import the certificate manually."

	private func message(for error: Error) -> String {
		switch error as? ZagCertificateHandoff.Failure {
		case .conflict: Self.conflict
		case .gone, .expired, .notFound: Self.expired
		case .invalidPayload: "The certificate could not be opened. Import it manually."
		default: "Zag Store could not reach the setup service. Import the certificate manually, or try again."
		}
	}
}
#endif
