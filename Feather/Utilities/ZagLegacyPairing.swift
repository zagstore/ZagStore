import Foundation

/// A lockdown pairing record (the `.mobiledevicepairing` / `.plist` file a
/// computer creates when it pairs with the device). Structural checks only:
/// whether the device still trusts the host is proven by a lockdown session.
struct ZagLegacyPairingRecord: Equatable, Sendable {
	let hostID: String
	let systemBUID: String
	/// Present in most records. A claim until a session confirms it.
	let claimedUDID: String?

	static let maximumSize = 1 << 20
	static let requiredKeys = ["HostID", "SystemBUID", "HostCertificate", "HostPrivateKey",
	                           "RootCertificate", "DeviceCertificate"]

	enum Failure: Error, Equatable, LocalizedError {
		case tooLarge
		case notPropertyList
		case notPairingRecord
		case remotePairingRecord
		case incomplete([String])

		var errorDescription: String? {
			switch self {
			case .tooLarge: return ZagAppLanguage.localized("The file is too large to be a pairing file.")
			case .notPropertyList: return ZagAppLanguage.localized("The file is not a pairing file (it is not a property list).")
			case .notPairingRecord: return ZagAppLanguage.localized("The file is not a pairing record.")
			case .remotePairingRecord:
				return ZagAppLanguage.localized("This is an RPPairing record for iOS 17 or later. iOS 16 needs a lockdown pairing file (.mobiledevicepairing or .plist) created by a computer.")
			case .incomplete(let keys): return "The pairing file is incomplete (missing \(keys.joined(separator: ", ")))."
			}
		}
	}

	static func parse(_ data: Data) throws -> ZagLegacyPairingRecord {
		guard data.count <= maximumSize else { throw Failure.tooLarge }
		guard let object = try? PropertyListSerialization.propertyList(from: data, format: nil) else {
			throw Failure.notPropertyList
		}
		guard let record = object as? [String: Any] else { throw Failure.notPairingRecord }
		let missing = requiredKeys.filter { key in
			switch record[key] {
			case let value as String: return value.isEmpty
			case let value as Data: return value.isEmpty
			default: return true
			}
		}
		guard missing.isEmpty else {
			if record["public_key"] != nil || record["private_key"] != nil { throw Failure.remotePairingRecord }
			throw Failure.incomplete(missing)
		}
		guard let hostID = record["HostID"] as? String, !hostID.isEmpty,
		      let buid = record["SystemBUID"] as? String, !buid.isEmpty else {
			throw Failure.incomplete(["HostID", "SystemBUID"].filter { (record[$0] as? String)?.isEmpty != false })
		}
		let udid = (record["UDID"] as? String).flatMap { $0.isEmpty ? nil : $0 }
		return ZagLegacyPairingRecord(hostID: hostID, systemBUID: buid, claimedUDID: udid)
	}
}

/// The installed lockdown pairing file and the device identity proven for
/// it. The identity is bound to the record's HostID, so importing a
/// different pairing never carries over a previous device's identity.
struct ZagLegacyPairingStore {
	/// The path the heartbeat and lockdown clients read.
	let pairingURL: URL
	let identityURL: URL

	enum ImportError: Error, LocalizedError, Equatable {
		case unreadable
		case invalid(ZagLegacyPairingRecord.Failure)
		case rejectedByLibrary
		case couldNotSave(String)

		var errorDescription: String? {
			switch self {
			case .unreadable: return "The selected file could not be read."
			case .invalid(let failure): return failure.localizedDescription
			case .rejectedByLibrary: return ZagAppLanguage.localized("The device library could not load this pairing file.")
			case .couldNotSave(let reason): return "The pairing file could not be saved: \(reason)"
			}
		}
	}

	struct Identity: Codable, Equatable {
		let hostID: String
		let udid: String
		let name: String
		let model: String
	}

	var hasPairingFile: Bool { FileManager.default.fileExists(atPath: pairingURL.path) }

	/// The installed record, or nil when missing or structurally invalid.
	func record() -> ZagLegacyPairingRecord? {
		guard let data = try? Data(contentsOf: pairingURL) else { return nil }
		return try? ZagLegacyPairingRecord.parse(data)
	}

	/// Validates `source` and only then replaces the installed record. A
	/// failure at any step leaves the previous pairing file untouched.
	@discardableResult
	func importRecord(from source: URL, libraryAccepts: (URL) -> Bool) throws -> ZagLegacyPairingRecord {
		let scoped = source.startAccessingSecurityScopedResource()
		defer { if scoped { source.stopAccessingSecurityScopedResource() } }
		if let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize,
		   size > ZagLegacyPairingRecord.maximumSize {
			throw ImportError.invalid(.tooLarge)
		}
		guard let data = try? Data(contentsOf: source) else { throw ImportError.unreadable }
		return try install(data, keepPrevious: false, libraryAccepts: libraryAccepts)
	}

	/// Validates `data` and only then installs it. With `keepPrevious`, the
	/// replaced file is kept until `commitReplacement()` or restored by
	/// `rollBackReplacement()`, including after an interrupted run.
	@discardableResult
	func install(_ data: Data, keepPrevious: Bool, libraryAccepts: (URL) -> Bool) throws -> ZagLegacyPairingRecord {
		let record: ZagLegacyPairingRecord
		do { record = try ZagLegacyPairingRecord.parse(data) } catch let failure as ZagLegacyPairingRecord.Failure {
			throw ImportError.invalid(failure)
		}

		let directory = pairingURL.deletingLastPathComponent()
		let staged = directory.appendingPathComponent(".pairingFile-\(UUID().uuidString).plist")
		do {
			try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
			try data.write(to: staged, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
		} catch {
			throw ImportError.couldNotSave(error.localizedDescription)
		}
		defer { try? FileManager.default.removeItem(at: staged) }
		guard libraryAccepts(staged) else { throw ImportError.rejectedByLibrary }

		let previousHost = self.record()?.hostID
		do {
			if keepPrevious, hasPairingFile, !hasPendingReplacement {
				try FileManager.default.copyItem(at: pairingURL, to: previousURL)
				if FileManager.default.fileExists(atPath: identityURL.path) {
					try? FileManager.default.copyItem(at: identityURL, to: previousIdentityURL)
				}
			}
			if hasPairingFile {
				_ = try FileManager.default.replaceItemAt(pairingURL, withItemAt: staged)
			} else {
				try FileManager.default.moveItem(at: staged, to: pairingURL)
			}
		} catch {
			throw ImportError.couldNotSave(error.localizedDescription)
		}
		if previousHost != record.hostID { try? FileManager.default.removeItem(at: identityURL) }
		return record
	}

	private var previousURL: URL { pairingURL.appendingPathExtension("previous") }
	private var previousIdentityURL: URL { identityURL.appendingPathExtension("previous") }

	/// A replacement that has not been confirmed yet.
	var hasPendingReplacement: Bool { FileManager.default.fileExists(atPath: previousURL.path) }

	/// Keeps the new record and forgets the previous one.
	func commitReplacement() {
		try? FileManager.default.removeItem(at: previousURL)
		try? FileManager.default.removeItem(at: previousIdentityURL)
	}

	/// Restores the record (and its identity) that a pending replacement
	/// displaced. Returns false when there was nothing to restore.
	@discardableResult
	func rollBackReplacement() throws -> Bool {
		guard hasPendingReplacement else { return false }
		_ = try FileManager.default.replaceItemAt(pairingURL, withItemAt: previousURL)
		try? FileManager.default.removeItem(at: identityURL)
		if FileManager.default.fileExists(atPath: previousIdentityURL.path) {
			try? FileManager.default.moveItem(at: previousIdentityURL, to: identityURL)
		}
		return true
	}

	/// The identity proven for the installed record, if any.
	func restoreIdentity() -> Identity? {
		guard let current = record(), let data = try? Data(contentsOf: identityURL),
		      let identity = try? PropertyListDecoder().decode(Identity.self, from: data),
		      identity.hostID == current.hostID else { return nil }
		return identity
	}

	/// Stores an identity read over an authenticated session for the record
	/// that is installed now. Refused when the record changed meanwhile.
	func saveIdentity(udid: String, name: String, model: String, forHost hostID: String) throws {
		guard record()?.hostID == hostID else { throw ImportError.couldNotSave("The pairing file changed during the check.") }
		let data = try PropertyListEncoder().encode(Identity(hostID: hostID, udid: udid, name: name, model: model))
		try data.write(to: identityURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
	}

	/// Removes this app's copy of the pairing and its identity. The device's
	/// own trust record is not affected.
	func remove() throws {
		for url in [identityURL, pairingURL, previousURL, previousIdentityURL] where FileManager.default.fileExists(atPath: url.path) {
			try FileManager.default.removeItem(at: url)
		}
	}
}
