import Foundation

struct ZagPairedDeviceIdentity: Codable, Equatable, Sendable {
	let name: String
	let model: String
	let udid: String

	init?(name: String, model: String, udid: String) {
		let normalized = udid.uppercased()
		let parts = normalized.split(separator: "-", omittingEmptySubsequences: false)
		let validShape = parts.map(\.count) == [8, 16] || parts.map(\.count) == [40]
		guard validShape, parts.joined().utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else { return nil }
		self.name = name.isEmpty ? "This \(ZagDeviceWording.noun)" : name
		self.model = model
		self.udid = normalized
	}
}

/// The existing Rust plist stores the host credentials. The companion record
/// binds the provisioning UDID to that exact host key without storing the
/// private key a second time or changing the plist used by existing installers.
struct ZagSavedPairing {
	private struct HostRecord: Decodable, Equatable {
		let identifier: String
		let publicKey: Data
		let privateKey: Data

		enum CodingKeys: String, CodingKey {
			case identifier
			case publicKey = "public_key"
			case privateKey = "private_key"
		}
	}

	private struct DeviceRecord: Codable {
		let hostIdentifier: String
		let hostPublicKey: Data
		let device: ZagPairedDeviceIdentity
	}

	let credentials: URL
	let metadata: URL

	private func host() -> HostRecord? {
		guard let data = try? Data(contentsOf: credentials), data.count <= 64 * 1024,
			  let record = try? PropertyListDecoder().decode(HostRecord.self, from: data),
			  !record.identifier.isEmpty, record.publicKey.count == 32, record.privateKey.count == 32 else { return nil }
		return record
	}

	var hasCredentials: Bool { host() != nil }

	func restore(cleanupPending: Bool) -> ZagPairedDeviceIdentity? {
		guard !cleanupPending, let host = host(), let data = try? Data(contentsOf: metadata),
			  let record = try? PropertyListDecoder().decode(DeviceRecord.self, from: data),
			  record.hostIdentifier == host.identifier, record.hostPublicKey == host.publicKey else { return nil }
		return ZagPairedDeviceIdentity(name: record.device.name, model: record.device.model, udid: record.device.udid)
	}

    /// Initial activation only. The caller must have authenticated the exact
    /// candidate over the local transport and checked its expected device ID.
    /// Commit the bound metadata first and the credentials last. A crash
    /// between moves leaves no usable pairing, and only an identical verified
    /// candidate can resume that incomplete initial activation.
    func installVerifiedInitial(from candidate: URL, device: ZagPairedDeviceIdentity) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: credentials.path) else { throw CocoaError(.fileWriteFileExists) }
        let parent = credentials.deletingLastPathComponent()
        guard metadata.deletingLastPathComponent() == parent else { throw CocoaError(.fileWriteInvalidFileName) }
        let source = ZagSavedPairing(credentials: candidate, metadata: metadata)
        guard source.hasCredentials else { throw CocoaError(.fileReadCorruptFile) }
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appendingPathComponent(".initial-pairing-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let staged = ZagSavedPairing(credentials: stage.appendingPathComponent("credentials.plist"), metadata: stage.appendingPathComponent("device.plist"))
        try fm.copyItem(at: candidate, to: staged.credentials)
        try staged.save(device)
        for url in [staged.credentials, staged.metadata] {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            #if os(iOS)
            try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
            #endif
        }
        guard staged.restore(cleanupPending: false) == device else { throw CocoaError(.fileReadCorruptFile) }
        // Resume only if metadata already matches this exact host public key
        // and live device identity. Never overwrite unrelated metadata.
        if fm.fileExists(atPath: metadata.path) {
            guard source.restore(cleanupPending: false) == device else { throw CocoaError(.fileWriteFileExists) }
        } else {
            try fm.moveItem(at: staged.metadata, to: metadata)
        }
        // FileManager.moveItem refuses an existing destination. This final
        // move publishes the record only after matching metadata is present.
        try fm.moveItem(at: staged.credentials, to: credentials)
    }

	func save(_ device: ZagPairedDeviceIdentity) throws {
		guard let host = host() else { throw CocoaError(.fileReadCorruptFile) }
		let record = DeviceRecord(hostIdentifier: host.identifier, hostPublicKey: host.publicKey, device: device)
		try PropertyListEncoder().encode(record).write(to: metadata, options: .atomic)
	}
}
