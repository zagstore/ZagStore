//
//  Storage+Certificate.swift
//  Feather
//
//  Created by samara on 16.04.2025.
//

import CoreData
import UIKit.UIImpactFeedbackGenerator
import ZsignSwift

// MARK: - Class extension: certificate
extension Storage {
	func addCertificate(
		uuid: String,
		password: String? = nil,
		nickname: String? = nil,
		ppq: Bool = false,
		expiration: Date,
		isDefault: Bool = false,
		completion: @escaping (Error?) -> Void
	) {
		// The handler calls from a detached task. Core Data writes must execute
		// on the view context's queue, and completion must reflect the actual save.
		context.perform {
			let new = CertificatePair(context: self.context)
			new.uuid = uuid
			new.date = Date()
			new.password = password
			new.ppQCheck = ppq
			new.expiration = expiration
			new.nickname = nickname
			new.isDefault = isDefault
			do {
				try self.context.save()
			} catch {
				// Remove only the failed insertion, never roll back other edits.
				self.context.delete(new)
				completion(error)
				return
			}
			self.revokagedCertificate(for: new)
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
			ZagAppOperationRecorder.record(ZagAppOperationEvent(
				kind: .certificateAdded, name: nickname ?? String(localized: "Certificate")))
			completion(nil)
		}
	}
	
	func deleteCertificate(for cert: CertificatePair) {
		if let url = getUuidDirectory(for: cert) {
			try? FileManager.default.removeItem(at: url)
		}
		context.delete(cert)
		saveContext()
	}
	
	func getCertificate(for index: Int) -> CertificatePair? {
		let fetchRequest: NSFetchRequest<CertificatePair> = CertificatePair.fetchRequest()
		fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)]

		guard
			let results = try? context.fetch(fetchRequest),
			index >= 0 && index < results.count
		else {
			return nil
		}
		
		return results[index]
	}
	
	enum ZagCertificateRevocationResult {
		case noRevocationReported
		case revoked
		case unknown
	}

	/// Reports the verified native OCSP result without treating
	/// network failures as valid certificates.
	func revokagedCertificate(
		for cert: CertificatePair,
		completion: ((ZagCertificateRevocationResult) -> Void)? = nil
	) {
		guard !cert.isDeleted,
			  !cert.objectID.isTemporaryID else {
			completion?(.unknown)
			return
		}

		guard !cert.revoked else {
			completion?(.revoked)
			return
		}

		guard let provision = getFile(.provision, from: cert),
			  let p12 = getFile(.certificate, from: cert),
			  FileManager.default.isReadableFile(atPath: provision.path),
			  FileManager.default.isReadableFile(atPath: p12.path) else {
			completion?(.unknown)
			return
		}

		let password = cert.password ?? ""
		let objectID = cert.objectID

		Zsign.checkRevokage(
			provisionPath: provision.path,
			p12Path: p12.path,
			p12Password: password
		) { (status, _, _) in
			if completion == nil && status != 1 { return }

			self.context.perform {
				guard let object = try? self.context.existingObject(
					with: objectID
				),
					  let current = object as? CertificatePair,
					  !current.isDeleted,
					  self.getFile(.provision, from: current) == provision,
					  self.getFile(.certificate, from: current) == p12,
					  (current.password ?? "") == password else {
					completion?(.unknown)
					return
				}

				if current.revoked {
					completion?(.revoked)
					return
				}

				switch status {
				case 0:
					completion?(.noRevocationReported)
				case 1:
					current.revoked = true
					self.saveContext()
					completion?(.revoked)
				default:
					completion?(.unknown)
				}
			}
		}
	}

	enum FileRequest: String {
		case certificate = "p12"
		case provision = "mobileprovision"
	}
	
	func getFile(_ type: FileRequest, from cert: CertificatePair) -> URL? {
		guard let url = getUuidDirectory(for: cert) else {
			return nil
		}
		
		return FileManager.default.getPath(in: url, for: type.rawValue)
	}
	
	func getProvisionFileDecoded(for cert: CertificatePair) -> Certificate? {
		guard let url = getFile(.provision, from: cert) else {
			return nil
		}
		
		let read = CertificateReader(url)
		return read.decoded
	}
	
	func getUuidDirectory(for cert: CertificatePair) -> URL? {
		guard let uuid = cert.uuid else {
			return nil
		}
		
		return FileManager.default.certificates(uuid)
	}
	
	func getAllCertificates() -> [CertificatePair] {
		let fetchRequest: NSFetchRequest<CertificatePair> = CertificatePair.fetchRequest()
		fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)]
		return (try? context.fetch(fetchRequest)) ?? []
	}
}


enum ZagCertificateSelection {
	static let askEveryTimeKey = "ZagStore.askCertificateEveryTime"

	static var preference: ZagSigningPreference {
		let defaults = UserDefaults.standard
		return .resolve(saved: defaults.string(forKey: ZagSigningPreference.key), legacyAsk: defaults.bool(forKey: askEveryTimeKey))
	}

	@MainActor
	static func activeCertificate() -> CertificatePair? {
		let certificates = Storage.shared.getAllCertificates()
		let index = UserDefaults.standard.integer(forKey: "feather.selectedCert")
		return certificates.indices.contains(index) ? certificates[index] : nil
	}

	@MainActor
	static func chooseMethod() async -> ZagSigningMethod? {
		switch preference {
		case .appleAccount: return .freeAppleAccount
		case .importedCertificate: return .importedCertificate
		case .trollStore:
			if ZagTrollStorePreference.enabled { return .trollStore }
		case .askEveryTime: break
		}
		guard let presenter = UIApplication.topViewController() else { return nil }
		return await withCheckedContinuation { continuation in
			let alert = UIAlertController(title: ZagAppLanguage.localized("Signing Method"), message: nil, preferredStyle: .actionSheet)
			if ZagSigningMethodAvailability.freeAccountEnabled {
				alert.addAction(UIAlertAction(title: ZagAppLanguage.localized("Apple ID"), style: .default) { _ in continuation.resume(returning: .freeAppleAccount) })
			}
			alert.addAction(UIAlertAction(title: ZagSigningMethod.importedCertificate.title, style: .default) { _ in continuation.resume(returning: .importedCertificate) })
			if ZagTrollStorePreference.enabled {
				alert.addAction(UIAlertAction(title: ZagAppLanguage.localized("TrollStore"), style: .default) { _ in continuation.resume(returning: .trollStore) })
			}
			alert.addAction(UIAlertAction(title: ZagAppLanguage.localized("Cancel"), style: .cancel) { _ in continuation.resume(returning: nil) })
			alert.popoverPresentationController?.sourceView = presenter.view
			alert.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
			presenter.present(alert, animated: true)
		}
	}

	static var asksEveryTime: Bool {
		preference == .askEveryTime
	}

	@MainActor
	static func chooseForSigning() async -> CertificatePair? {
		let certificates = Storage.shared.getAllCertificates()
		guard !certificates.isEmpty else { return nil }

		guard asksEveryTime else {
			let index = UserDefaults.standard.integer(forKey: "feather.selectedCert")
			return certificates.indices.contains(index) ? certificates[index] : nil
		}

		return await withCheckedContinuation { continuation in
			guard let presenter = UIApplication.topViewController() else {
				continuation.resume(returning: nil)
				return
			}

			let alert = UIAlertController(
				title: ZagAppLanguage.localized("Choose Certificate"),
				message: ZagAppLanguage.localized("Select the certificate to use for this signing."),
				preferredStyle: .actionSheet
			)

			for certificate in certificates {
				let decoded = Storage.shared.getProvisionFileDecoded(for: certificate)
				let title =
					certificate.nickname ??
					decoded?.Name ??
					decoded?.AppIDName ??
					ZagAppLanguage.localized("Unknown")

				alert.addAction(
					UIAlertAction(title: title, style: .default) { _ in
						continuation.resume(returning: certificate)
					}
				)
			}

			alert.addAction(
				UIAlertAction(title: ZagAppLanguage.localized("Cancel"), style: .cancel) { _ in
					continuation.resume(returning: nil)
				}
			)

			if let popover = alert.popoverPresentationController {
				popover.sourceView = presenter.view
				popover.sourceRect = CGRect(
					x: presenter.view.bounds.midX,
					y: presenter.view.bounds.maxY - 1,
					width: 1,
					height: 1
				)
				popover.permittedArrowDirections = []
			}

			presenter.present(alert, animated: true)
		}
	}
}
