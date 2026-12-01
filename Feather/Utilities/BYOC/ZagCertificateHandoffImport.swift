#if ZAG_BYOC_HANDOFF
import Foundation
import Security

/// Imports a handed-off certificate through the existing validation, storage
/// and selection (spec §9.1–9.3).
@MainActor
enum ZagCertificateHandoffImport {
	static func run(_ contents: ZagCertificateHandoff.Contents) async -> ZagCertificateHandoffFlow.ImportResult {
		// The p12 must be exactly the identity that signed this running copy.
		guard let executable = Bundle.main.executableURL,
			  let signer = ZagCodeSignatureSigner.certificate(ofExecutable: executable) else {
			return .invalid("Zag Store could not read its own signing certificate. Import the certificate manually.")
		}
		guard let leaf = leafCertificate(contents.p12, password: contents.password) else {
			return .invalid("The certificate could not be opened with its password.")
		}
		guard leaf == signer else {
			return .invalid("This certificate did not sign this copy of Zag Store.")
		}

		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("byoc-handoff-\(UUID().uuidString)", isDirectory: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let p12URL = directory.appendingPathComponent("certificate.p12")
		let profileURL = directory.appendingPathComponent("profile.mobileprovision")
		do {
			try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
													attributes: [.protectionKey: FileProtectionType.complete])
			try contents.p12.write(to: p12URL, options: [.completeFileProtection, .withoutOverwriting])
			try contents.profile.write(to: profileURL, options: [.completeFileProtection, .withoutOverwriting])
		} catch {
			return .invalid("The certificate could not be saved temporarily.")
		}

		let existing = Storage.shared.getAllCertificates()
		let existingUUIDs = Set(existing.compactMap { Storage.shared.getProvisionFileDecoded(for: $0)?.UUID.lowercased() })
		guard let profileUUID = CertificateReader(profileURL).decoded?.UUID.lowercased() else {
			return .invalid("The provisioning profile could not be decoded.")
		}
		if existingUUIDs.contains(profileUUID) { return .duplicate }
		let validation = ZagCertificateImportValidation.validate(p12: p12URL, provision: profileURL,
																 password: contents.password, existingUUIDs: existingUUIDs)
		guard validation.isValid else { return .invalid(validation.message) }

		let fresh = installState(certificates: existing.count).isFresh
		let error: Error? = await withCheckedContinuation { continuation in
			FR.handleCertificateFiles(p12URL: p12URL, provisionURL: profileURL, p12Password: contents.password) {
				continuation.resume(returning: $0)
			}
		}
		if error != nil { return .invalid("The certificate could not be saved.") }
		if fresh { select(profileUUID) }
		return .imported(selected: fresh, profile: profileUUID)
	}

	/// Selects the imported certificate and the Certificate signing method:
	/// on a fresh installation automatically, otherwise only when the user
	/// taps Use This Certificate.
	static func select(_ profileUUID: String) {
		let certificates = Storage.shared.getAllCertificates()
		guard let index = certificates.firstIndex(where: {
			Storage.shared.getProvisionFileDecoded(for: $0)?.UUID.lowercased() == profileUUID
		}) else { return }
		UserDefaults.standard.set(index, forKey: "feather.selectedCert")
		UserDefaults.standard.set(ZagSigningPreference.importedCertificate.rawValue, forKey: ZagSigningPreference.key)
	}

	static func installState(certificates: Int) -> ZagHandoffInstallState {
		ZagHandoffInstallState(
			certificates: certificates,
			appleIDs: (try? ZagNativeAppleIDKeychain().catalog())?.accounts.count,
			pairingRecord: ZagRPPairingCore.shared.pairingFileExists,
			signingPreference: UserDefaults.standard.object(forKey: ZagSigningPreference.key) != nil)
	}

	private static func leafCertificate(_ p12: Data, password: String) -> Data? {
		var items: CFArray?
		guard SecPKCS12Import(p12 as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &items) == errSecSuccess,
			  let entries = items as? [[String: Any]],
			  let raw = entries.compactMap({ $0[kSecImportItemIdentity as String] }).first(where: {
				  CFGetTypeID($0 as CFTypeRef) == SecIdentityGetTypeID()
			  }) else { return nil }
		var certificate: SecCertificate?
		guard SecIdentityCopyCertificate(raw as! SecIdentity, &certificate) == errSecSuccess, let certificate else { return nil }
		return SecCertificateCopyData(certificate) as Data
	}
}
#endif
