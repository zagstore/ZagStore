//
//  CertificateFileHandler.swift
//  Feather
//
//  Created by samara on 15.04.2025.
//

import Foundation
import OSLog

final class CertificateFileHandler: NSObject {
	private let _fileManager = FileManager.default
	private let _uuid = UUID().uuidString
	
	private let _certificate: ZagValidatedCertificate
	private let _certNickname: String?
	private let _isDefault: Bool
	
	private var _certPair: Certificate?
	
	init(
		certificate: ZagValidatedCertificate,
		nickname: String? = nil,
		isDefault: Bool = false
	) {
		self._certificate = certificate
		self._certNickname = nickname
		self._isDefault = isDefault
		
		_certPair = try? Certificate.decode(profileData: certificate.profile)
		
		super.init()
	}
	
	func copy() async throws {
		guard
			(_certPair != nil)
		else {
			throw CertificateFileHandlerError.certNotValid
		}
		
		let destinationURL = try await _directory()

		try _fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
		do {
			// The bytes that were validated, never the source file read again.
			try _certificate.p12.write(to: destinationURL.appendingPathComponent("certificate.p12"), options: .withoutOverwriting)
			try _certificate.profile.write(to: destinationURL.appendingPathComponent("profile.mobileprovision"), options: .withoutOverwriting)
			try ZagCertificateArchive.writeRecord(certificate: _certificate.certificate, archive: _certificate.p12, in: destinationURL)
		} catch {
			// This UUID is unique to this attempt; never remove an existing identity.
			try? _fileManager.removeItem(at: destinationURL)
			throw error
		}
	}
	
	func addToDatabase() async throws {
		
		do {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				Storage.shared.addCertificate(
					uuid: _uuid,
					password: _certificate.password,
					nickname: _certNickname,
					ppq: _certPair?.PPQCheck ?? false,
					expiration: _certPair?.ExpirationDate ?? Date(),
					isDefault: _isDefault
				) { error in
					if let error { continuation.resume(throwing: error) }
					else { continuation.resume() }
				}
			}
			Logger.misc.info("[\(self._uuid)] Added to database")
		} catch {
			// The new database record was not committed. Clean only this attempt.
			let directory = try await _directory()
			try? _fileManager.removeItem(at: directory)
			throw error
		}
	}
	
	private func _directory() async throws -> URL {
		// Documents/Feather/Certificates/\(UUID)
		_fileManager.certificates(_uuid)
	}
}

private enum CertificateFileHandlerError: Error {
	case certNotValid
}
