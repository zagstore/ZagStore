//
//  FR.swift
//  Feather
//
//  Created by samara on 22.04.2025.
//

import Foundation.NSURL
import UIKit.UIImage
import Zsign
import NimbleJSON
import AltSourceKit
import IDeviceSwift

enum FR {
	static func handlePackageFile(
		_ ipa: URL,
		download: Download? = nil,
		expectedSHA256: String? = nil,
		importedUUID: ((String) -> Void)? = nil,
		completion: @escaping (Error?) -> Void
	) {
		Task.detached {
			let handler = AppFileHandler(file: ipa, download: download, expectedSHA256: expectedSHA256)
			
			do {
				try await handler.copy()
				try await handler.extract()
				try await handler.move()
				try await handler.addToDatabase()
				try? await handler.clean()
				await MainActor.run {
					importedUUID?(handler.uuid)
					completion(nil)
				}
			} catch {
				try? await handler.clean()
				await MainActor.run {
					completion(error)
				}
			}
		}
	}
	
	static func signPackageFile(
		_ app: AppInfoPresentable,
		using options: Options,
		icon: UIImage?,
		certificate: CertificatePair?,
		signedUUID: ((String) -> Void)? = nil,
		preserveProfileKeychainGroups: Bool = false,
		completion: @escaping (Error?) -> Void,
        sha256Only: Bool = false
    ) {
		Task.detached {
			let handler = SigningHandler(app: app, options: options)
            handler.preserveProfileKeychainGroups = preserveProfileKeychainGroups
            handler.sha256Only = sha256Only
			handler.appCertificate = certificate
			handler.appIcon = icon
			
			do {
				try await handler.copy()
				try await handler.modify()
				try? await handler.clean()
				await MainActor.run {
					signedUUID?(handler.uuid)
					completion(nil)
				}
			} catch {
				try? await handler.clean()
				await MainActor.run {
					completion(error)
				}
			}
		}
	}
	
	/// Stores a validated certificate. Imports run one at a time, so the
	/// duplicate check and the save cannot interleave with another import.
	static func handleCertificateFiles(
		_ certificate: ZagValidatedCertificate,
		certificateName: String = "",
		isDefault: Bool = false,
		completion: @escaping (Error?) -> Void
	) {
		Task { @MainActor in
			let error = await ZagCertificateImportQueue.run { () -> Error? in
				do {
					try await storeCertificate(certificate, certificateName: certificateName, isDefault: isDefault)
					return nil
				} catch {
					return error
				}
			}
			completion(error)
		}
	}
	
	/// The save itself; callers run it inside `ZagCertificateImportQueue`.
	@MainActor
	static func storeCertificate(_ certificate: ZagValidatedCertificate, certificateName: String = "", isDefault: Bool = false) async throws {
		let existing = Set(Storage.shared.getAllCertificates().compactMap {
			Storage.shared.getProvisionFileDecoded(for: $0)?.UUID.lowercased()
		})
		guard !existing.contains(certificate.profileUUID) else { throw ZagCertificateImportError.duplicateProfile }
		let handler = CertificateFileHandler(
			certificate: certificate,
			nickname: certificateName.isEmpty ? nil : certificateName,
			isDefault: isDefault
		)
		try await handler.copy()
		try await handler.addToDatabase()
	}
	
	/// Validates a certificate from a link or bundled assets with the same
	/// policy as manual import, off the main thread.
	@MainActor
	static func validateCertificateFiles(p12URL: URL, provisionURL: URL, password: String) async -> ZagCertificateImportValidation.Result {
		let existing = Set(Storage.shared.getAllCertificates().compactMap {
			Storage.shared.getProvisionFileDecoded(for: $0)?.UUID.lowercased()
		})
		return await Task.detached(priority: .userInitiated) {
			ZagCertificateImportValidation.validate(p12: p12URL, provision: provisionURL, password: password, existingUUIDs: existing)
		}.value
	}
	
	/// Validates and installs a lockdown pairing file (iOS 16). The previous
	/// file is kept when the new one is invalid.
	@MainActor
	static func movePairing(_ url: URL) throws {
		try ZagRPPairingCore.shared.importLegacyPairing(from: url)
	}
	
	static func handleSource(
		_ urlString: String,
		competion: @escaping () -> Void
	) {
		guard let url = URL(string: urlString) else { return }
		
		NBFetchService().fetch(from: url) { (result: Result<ASRepository, Error>) in
			switch result {
			case .success(let data):
				let id = data.id ?? url.absoluteString
				
				if !Storage.shared.sourceExists(id) {
					Storage.shared.addSource(url, repository: data, id: id) { _ in
						competion()
					}
				} else {
					DispatchQueue.main.async {
						UIAlertController.showAlertWithOk(title: ZagAppLanguage.localized("Error"), message: ZagAppLanguage.localized("Repository already added."))
					}
				}
			case .failure(let error):
				DispatchQueue.main.async {
					UIAlertController.showAlertWithOk(title: ZagAppLanguage.localized("Error"), message: error.localizedDescription)
				}
			}
		}
	}
}
