//
//  ZagCertificateArchive.swift
//  Zag Store
//
//  One PKCS#12 policy (Zsign src/zag_pkcs12.h) for every place the app opens
//  a signing archive: manual import, handoff, certificate links, bundled
//  signing assets, Certificate Details and stored-certificate matching. The
//  signer reads the same archives with the same OpenSSL.
//
//  The separate Apple ID flow (ZagImportedSigningIdentity) still needs a
//  keychain SecIdentity and keeps Apple's decoder.
//

import CryptoKit
import Foundation
import OSLog
import ZsignSwift

enum ZagCertificateArchive {
	/// Inspects an archive with its password exactly as given; "" is an
	/// explicitly empty password. Costly for high iteration counts: prefer
	/// `inspectDetached` from the main actor.
	static func inspect(_ archive: Data, password: String) -> Zsign.PKCS12Inspection {
		let result = Zsign.inspectPKCS12(archive, password: password)
		// The algorithm family and outcome only: never the password, the
		// certificate or anything that identifies its owner.
		Logger.misc.info("PKCS#12 inspection: \(result.failure ?? "accepted", privacy: .public) [\(result.family, privacy: .public)]")
		return result
	}

	static func inspectDetached(_ archive: Data, password: String) async -> Zsign.PKCS12Inspection {
		await Task.detached(priority: .userInitiated) { inspect(archive, password: password) }.value
	}

	/// A short, actionable explanation of a refusal.
	static func message(for failure: String?) -> String {
		switch failure {
		case "integrity-failed":
			return ZagAppLanguage.localized("The P12 password is incorrect. Passwords are case-sensitive and used exactly as entered, including spaces.")
		case "no-integrity":
			return ZagAppLanguage.localized("This P12 has no password-based integrity protection, so it cannot be verified. Export it again with a password.")
		case "unsupported-algorithm":
			return ZagAppLanguage.localized("This P12 uses encryption Zag Store does not support. Export it again from your provider, or with AES-256 encryption.")
		case "iteration-limit":
			return ZagAppLanguage.localized("This P12 uses an unusually expensive key derivation. Export it again with standard settings.")
		case "password-encoding":
			return ZagAppLanguage.localized("The password contains a character that cannot be used.")
		case "multiple-identities":
			return ZagAppLanguage.localized("This P12 contains more than one signing identity. Export only the certificate you want to use.")
		case "no-identity":
			return ZagAppLanguage.localized("This P12 does not contain both a signing certificate and its private key.")
		case "key-mismatch":
			return ZagAppLanguage.localized("The private key in this P12 does not belong to any certificate in it.")
		case "ambiguous-certificate":
			return ZagAppLanguage.localized("This P12 contains several certificates for the same key. Export only the current certificate.")
		case "trailing-data":
			return ZagAppLanguage.localized("This P12 has unexpected data appended to it. Download or export it again.")
		case "too-large":
			return ZagAppLanguage.localized("This file is too large to be a signing certificate.")
		case "malformed", "decode-failed":
			return ZagAppLanguage.localized("This file is damaged or is not a PKCS#12 (.p12 or .pfx) certificate.")
		default:
			return ZagAppLanguage.localized("The P12 could not be checked. Try again, or export the certificate again.")
		}
	}

	// MARK: Stored identities

	/// Records each stored archive's signing certificate beside it, so stored
	/// identities are matched by verified certificate, not by the profile's
	/// DeveloperCertificates, and an archive is not decrypted again each time
	/// it is matched. Valid only for the exact archive bytes it was made from.
	private struct Record: Codable {
		var version = 1
		let archiveSHA256: String
		let certificate: Data
	}
	static let recordName = ".zag-identity.json"

	static func sha256(_ data: Data) -> String {
		SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
	}

	static func writeRecord(certificate: Data, archive: Data, in directory: URL) throws {
		let data = try JSONEncoder().encode(Record(archiveSHA256: sha256(archive), certificate: certificate))
		try data.write(to: directory.appendingPathComponent(recordName), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
	}

	/// The stored archive's signing certificate, from its record or, for a
	/// certificate imported before records existed, by inspecting it once.
	/// nil when the archive is missing, unreadable or no longer accepted:
	/// one such certificate never prevents others from being used or imported.
	nonisolated static func storedCertificate(directory: URL, password: String) -> Data? {
		guard let archiveURL = FileManager.default.getPath(in: directory, for: Storage.FileRequest.certificate.rawValue),
			  let archive = try? Data(contentsOf: archiveURL) else { return nil }
		let recordURL = directory.appendingPathComponent(recordName)
		if let bytes = try? Data(contentsOf: recordURL), let record = try? JSONDecoder().decode(Record.self, from: bytes),
		   record.version == 1, record.archiveSHA256 == sha256(archive) {
			return record.certificate
		}
		guard let certificate = inspect(archive, password: password).certificate else { return nil }
		// Best effort: an unwritable record only means inspecting again later.
		try? writeRecord(certificate: certificate, archive: archive, in: directory)
		return certificate
	}

	@MainActor
	static func storedCertificate(for pair: CertificatePair) -> Data? {
		guard let directory = Storage.shared.getUuidDirectory(for: pair) else { return nil }
		return storedCertificate(directory: directory, password: pair.password ?? "")
	}

	@MainActor
	static func storedCertificates(_ pairs: [CertificatePair], priority: TaskPriority = .userInitiated) async -> [Data?] {
		let entries = pairs.map { (Storage.shared.getUuidDirectory(for: $0), $0.password ?? "") }
		return await Task.detached(priority: priority) {
			entries.map { directory, password in directory.flatMap { storedCertificate(directory: $0, password: password) } }
		}.value
	}

	/// Records certificates imported by earlier versions, in the background.
	/// Changes nothing else; failures are left for the next launch.
	@MainActor
	static func migrateStoredRecords() {
		let pairs = Storage.shared.getAllCertificates()
		guard !pairs.isEmpty else { return }
		Task { _ = await storedCertificates(pairs, priority: .utility) }
	}
}
