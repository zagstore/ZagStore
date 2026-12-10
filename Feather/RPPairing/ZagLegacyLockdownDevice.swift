import Foundation
import IDeviceSwift
import Minizip

/// The real lockdown operations, through IDeviceSwift's LegacyLockdown.
struct ZagLegacyLockdownDevice: ZagLegacyDeviceOperations {
	func reachable() -> (reachable: Bool, detail: String?) {
		let result = LegacyLockdown.reachability(timeout: 3)
		return (result.reachable, result.error)
	}

	func deviceInfo() throws -> ZagLegacyDeviceInfo {
		let info = try mapped { try LegacyLockdown.deviceInfo() }
		return ZagLegacyDeviceInfo(udid: info.udid, name: info.name, productType: info.productType,
		                           productVersion: info.productVersion, buildVersion: info.buildVersion,
		                           developerModeEnabled: info.developerModeEnabled)
	}

	func installedApps() throws -> [ZagLegacyAppRecord] {
		try mapped { try LegacyLockdown.installedApps() }.map {
			ZagLegacyAppRecord(bundleID: $0.bundleID, version: $0.version, build: $0.build, name: $0.name,
			                   executable: $0.executable, minimumOSVersion: $0.minimumOSVersion,
			                   applicationType: $0.applicationType, signerIdentity: $0.signerIdentity)
		}
	}

	func copyProfiles() throws -> [Data] { try mapped { try LegacyLockdown.copyProfiles() } }
	func installProfile(_ profile: Data) throws { try mapped { try LegacyLockdown.installProfile(profile) } }
	func uninstall(bundleID: String) throws { try mapped { try LegacyLockdown.uninstall(bundleID: bundleID) } }
	func icon(bundleID: String) throws -> Data { try mapped { try LegacyLockdown.icon(bundleID: bundleID) } }

	func install(ipa: URL, upgrade: Bool, events: @escaping (ZagLegacyInstallEvent) -> Void) throws {
		try mapped {
			try LegacyLockdown.install(ipa: ipa, upgrade: upgrade) { event in
				switch event {
				case .uploading(let percent): events(.uploading(percent))
				case .staged: events(.staged)
				case .upgradeSubmitted: events(.upgradeSubmitted)
				case .progress(let percent): events(.progress(percent))
				case .sessionVerified, .installing: break
				}
			}
		}
	}

	func bundleIdentifier(ofIPA ipa: URL) throws -> String {
		guard let identifier = ZagIPAInfo.bundleIdentifier(of: ipa) else {
			throw ZagLegacyDeviceFailure(.refused, "The signed IPA has no readable bundle identifier.")
		}
		return identifier
	}

	private func mapped<T>(_ body: () throws -> T) throws -> T {
		do {
			return try body()
		} catch let failure as LegacyLockdown.Failure {
			let kind: ZagLegacyDeviceFailure.Kind
			switch failure.kind {
			case .missingPairing: kind = .missingPairing
			case .invalidPairing: kind = .invalidPairing
			case .unreachable: kind = .unreachable
			case .pairingRejected: kind = .pairingRejected
			case .timedOut: kind = .timedOut
			case .service: kind = .service
			case .installation: kind = .installation
			case .refused: kind = .refused
			}
			throw ZagLegacyDeviceFailure(kind, failure.message)
		}
	}
}

/// Reads `Payload/<name>.app/Info.plist` from an IPA without extracting it.
enum ZagIPAInfo {
	static func bundleIdentifier(of ipa: URL) -> String? {
		guard let info = infoPlist(of: ipa) else { return nil }
		return (info["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
	}

	static func infoPlist(of ipa: URL) -> [String: Any]? {
		guard let file = ipa.path.withCString({ unzOpen64($0) }) else { return nil }
		defer { unzClose(file) }
		var status = unzGoToFirstFile(file)
		var entries = 0
		while status == UNZ_OK, entries < 150_000 {
			entries += 1
			var info = unz_file_info64()
			guard unzGetCurrentFileInfo64(file, &info, nil, 0, nil, 0, nil, 0) == UNZ_OK,
			      (1...4096).contains(info.size_filename) else { return nil }
			var name = [CChar](repeating: 0, count: Int(info.size_filename) + 1)
			guard unzGetCurrentFileInfo64(file, &info, &name, UInt(name.count), nil, 0, nil, 0) == UNZ_OK else { return nil }
			let path = String(cString: name)
			if isTopLevelInfoPlist(path) {
				guard info.uncompressed_size > 0, info.uncompressed_size <= 4 << 20,
				      unzOpenCurrentFile(file) == UNZ_OK else { return nil }
				defer { unzCloseCurrentFile(file) }
				var data = Data(count: Int(info.uncompressed_size))
				let read = data.withUnsafeMutableBytes { unzReadCurrentFile(file, $0.baseAddress, UInt32($0.count)) }
				guard read == Int32(data.count) else { return nil }
				return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
			}
			status = unzGoToNextFile(file)
		}
		return nil
	}

	/// `Payload/X.app/Info.plist` exactly; never a nested bundle's.
	static func isTopLevelInfoPlist(_ path: String) -> Bool {
		let parts = path.split(separator: "/", omittingEmptySubsequences: false)
		return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[1].count > 4
			&& parts[2] == "Info.plist"
	}
}
