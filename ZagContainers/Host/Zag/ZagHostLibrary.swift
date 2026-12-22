// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagHostLibrary.swift — Zag Containers host
//
//  Management operations on installed guests and their data profiles.
//  A data profile is a separate folder inside this host's own iOS sandbox.
//  Guests all run in the host's sandbox; profiles keep their files apart
//  but are not separate iOS security sandboxes.
//

import CryptoKit
import Foundation
import UIKit
import Security

@MainActor
enum ZagHostLibrary {
	static var installer: ZagGuestInstaller {
		ZagGuestInstaller(applications: LCPath.bundlePath, data: LCPath.dataPath, hostIdentifier: ZagHostIdentity.bundleIdentifier,
						  teamIdentifier: ZagHostIdentity.teamIdentifier, trustedKeys: ZagHostIdentity.trustedKeys)
	}

	static var guests: [LCAppModel] {
		(DataManager.shared.model.apps + DataManager.shared.model.hiddenApps)
			.filter { !$0.appInfo.isShared && $0.appInfo.relativeBundlePath != nil }
			.sorted { ($0.appInfo.displayName() ?? "").localizedCaseInsensitiveCompare($1.appInfo.displayName() ?? "") == .orderedAscending }
	}

	// MARK: Install (from a package Zag Store prepared)

	static func install(package: URL, approved: ZagGuestInstaller.Review) async throws -> LCAppModel {
		let installer = installer
		let result = try await Task.detached { try installer.install(package: package, approved: approved) }.value
		guard let info = LCAppInfo(bundlePath: LCPath.bundlePath.appendingPathComponent(result.bundleName).path) else {
			throw ZagDataArchive.Failure.refused("The installed guest could not be read.")
		}
		info.relativeBundlePath = result.bundleName
		info.isShared = false
		if !result.replaced {
			info.spoofSDKVersion = true
			if info.installationDate == nil { info.installationDate = Date.now }
		}
		let shared = DataManager.shared.model
		let wasHidden = shared.hiddenApps.contains { $0.appInfo.relativeBundlePath == result.bundleName }
		shared.apps.removeAll { $0.appInfo.relativeBundlePath == result.bundleName }
		shared.hiddenApps.removeAll { $0.appInfo.relativeBundlePath == result.bundleName }
		let model = LCAppModel(appInfo: info)
		if wasHidden { shared.hiddenApps.append(model) } else { shared.apps.append(model) }
		if let schemes = info.urlSchemes() as? [String], !schemes.isEmpty {
			let list = UserDefaults.lcShared().mutableArrayValue(forKey: "LCGuestURLSchemes")
			for scheme in schemes where !list.contains(scheme) { list.add(scheme) }
		}
		for container in model.uiContainers where container.keychainGroupId < 0 {
			container.makeLCContainerInfoPlist(appIdentifier: info.bundleIdentifier() ?? "", keychainGroupId: freeKeychainGroup(model) ?? 0)
		}
		NSLog("ZAG-CONTAINERS installed %@ (%@) data=%@ replaced=%d", result.bundleName, result.manifest.version ?? "", result.dataUUID, result.replaced)
		return model
	}

	// MARK: Profiles

	static func freeKeychainGroup(_ model: LCAppModel) -> Int? {
		var free = Set(0..<SharedModel.keychainAccessGroupCount)
		for container in model.uiContainers { free.remove(container.keychainGroupId) }
		return free.randomElement()
	}

	static func addProfile(_ model: LCAppModel, name: String, folderName: String = UUID().uuidString) throws -> LCContainer {
		guard let group = freeKeychainGroup(model), let bundleID = model.appInfo.bundleIdentifier() else {
			throw ZagDataArchive.Failure.refused("No more profiles can be added to this app.")
		}
		let folder = LCPath.dataPath.appendingPathComponent(folderName)
		for sub in ["Documents", "Library/Preferences", "Library/Caches", "tmp"] {
			try FileManager.default.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true)
		}
		let container = LCContainer(folderName: folderName, name: name, isShared: false)
		model.uiContainers.append(container)
		if model.uiDefaultDataFolder == nil {
			model.uiDefaultDataFolder = folderName
			model.appInfo.dataUUID = folderName
			model.uiSelectedContainer = container
		}
		model.appInfo.containers = model.uiContainers
		container.makeLCContainerInfoPlist(appIdentifier: bundleID, keychainGroupId: group)
		DataManager.shared.model.appDataFolderNames.append(folderName)
		model.objectWillChange.send()
		return container
	}

	static func rename(_ container: LCContainer, of model: LCAppModel, to name: String) {
		let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !name.isEmpty else { return }
		container.name = name
		container.makeLCContainerInfoPlist(appIdentifier: model.appInfo.bundleIdentifier() ?? "", keychainGroupId: container.keychainGroupId)
		model.appInfo.containers = model.uiContainers
		model.objectWillChange.send()
	}

	static func makeDefault(_ container: LCContainer, of model: LCAppModel) {
		model.appInfo.dataUUID = container.folderName
		model.uiDefaultDataFolder = container.folderName
		model.uiSelectedContainer = container
		model.objectWillChange.send()
	}

	/// Deletes a profile and its data. The app keeps at least one profile.
	static func deleteProfile(_ container: LCContainer, of model: LCAppModel) throws {
		guard model.uiContainers.count > 1 else { throw ZagDataArchive.Failure.refused("An app keeps at least one profile. Erase its data instead.") }
		try removeDataFolder(container.folderName)
		model.uiContainers.removeAll { $0.folderName == container.folderName }
		if model.uiDefaultDataFolder == container.folderName, let next = model.uiContainers.first { makeDefault(next, of: model) }
		if model.uiSelectedContainer?.folderName == container.folderName { model.uiSelectedContainer = model.uiContainers.first }
		model.appInfo.containers = model.uiContainers
		model.objectWillChange.send()
	}

	/// Erases a profile's data and leaves it empty, keeping its name.
	static func eraseProfile(_ container: LCContainer, of model: LCAppModel) throws {
		let group = container.keychainGroupId
		try removeDataFolder(container.folderName)
		for sub in ["Documents", "Library/Preferences", "Library/Caches", "tmp"] {
			try FileManager.default.createDirectory(at: LCPath.dataPath.appendingPathComponent(container.folderName + "/" + sub), withIntermediateDirectories: true)
		}
		container.makeLCContainerInfoPlist(appIdentifier: model.appInfo.bundleIdentifier() ?? "", keychainGroupId: group)
	}

	private static func removeDataFolder(_ name: String) throws {
		guard UUID(uuidString: name) != nil else { throw ZagDataArchive.Failure.refused("This profile cannot be removed here.") }
		let folder = LCPath.dataPath.appendingPathComponent(name)
		if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
		removeScopedPasswords(name)
		LCUtils.removeAppKeychain(dataUUID: name)
		DataManager.shared.model.appDataFolderNames.removeAll { $0 == name }
	}

	/// Only called by explicit profile erase/removal. Enumerate attributes,
	/// never password data, then delete by exact persistent reference.
	private static func removeScopedPasswords(_ name: String) {
		guard let uuid = UUID(uuidString: name) else { return }
		let prefix = "zag." + uuid.uuidString + "."
		for (kind, field) in [(kSecClassGenericPassword, kSecAttrService), (kSecClassInternetPassword, kSecAttrServer)] {
			let query: [String: Any] = [
				kSecClass as String: kind, kSecMatchLimit as String: kSecMatchLimitAll,
				kSecReturnAttributes as String: true, kSecReturnPersistentRef as String: true,
				kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
			]
			var result: CFTypeRef?
			guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
				  let items = result as? [[String: Any]] else { continue }
			for item in items {
				guard let service = item[field as String] as? String, service.hasPrefix(prefix),
					  let ref = item[kSecValuePersistentRef as String] as? Data else { continue }
				SecItemDelete([kSecValuePersistentRef as String: ref] as CFDictionary)
			}
		}
	}

	// MARK: Removal

	/// Removes the app. With `keepData`, its profiles stay and are reattached
	/// when the same app is installed again.
	static func remove(_ model: LCAppModel, keepData: Bool) throws {
		guard let relative = model.appInfo.relativeBundlePath, ZagGuestInstaller.isSafeRelativePath(relative), !relative.contains("/"),
			  let bundleID = model.appInfo.bundleIdentifier() else { throw ZagDataArchive.Failure.refused("This app cannot be removed here.") }
		let bundle = LCPath.bundlePath.appendingPathComponent(relative)
		let info = (try? Data(contentsOf: bundle.appendingPathComponent("LCAppInfo.plist")))
			.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
		if keepData { try installer.retain(bundleIdentifier: bundleID, info: info) }
		try FileManager.default.removeItem(at: bundle)
		if !keepData { for container in model.uiContainers { try? removeDataFolder(container.folderName) } }
		DataManager.shared.model.apps.removeAll { $0 == model }
		DataManager.shared.model.hiddenApps.removeAll { $0 == model }
		if let schemes = model.appInfo.urlSchemes() as? [String] {
			UserDefaults.lcShared().mutableArrayValue(forKey: "LCGuestURLSchemes").removeObjects(in: schemes)
		}
	}

	// MARK: Backup

	static var exportFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("ZagExports", isDirectory: true) }

	static func backup(_ container: LCContainer, of model: LCAppModel) async throws -> URL {
		let folder = LCPath.dataPath.appendingPathComponent(container.folderName)
		let bundleID = model.appInfo.bundleIdentifier() ?? ""
		let safeName = (model.appInfo.displayName() ?? "App").components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
		let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
		try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
		let output = exportFolder.appendingPathComponent("\(safeName)-\(stamp).\(ZagDataArchive.fileExtension)")
		let name = container.name
		try await Task.detached {
			try ZagDataArchive.export(profile: folder, bundleIdentifier: bundleID, profileName: name, to: output)
		}.value
		return output
	}

	/// Restores a backup as a new profile of `model`.
	static func restore(_ backup: URL, to model: LCAppModel) async throws -> LCContainer {
		let scoped = backup.startAccessingSecurityScopedResource()
		defer { if scoped { backup.stopAccessingSecurityScopedResource() } }
		let folderName = UUID().uuidString
		let destination = LCPath.dataPath.appendingPathComponent(folderName)
		let staging = LCPath.docPath.appendingPathComponent(ZagGuestInstaller.stagingName).appendingPathComponent("restore-" + folderName)
		let expected = model.appInfo.bundleIdentifier() ?? ""
		let manifest = try await Task.detached { try ZagDataArchive.restore(backup, into: destination, staging: staging) }.value
		guard manifest.bundleIdentifier == expected else {
			try? FileManager.default.removeItem(at: destination)
			throw ZagDataArchive.Failure.refused("This backup belongs to another app (\(manifest.bundleIdentifier)).")
		}
		guard let group = freeKeychainGroup(model) else {
			try? FileManager.default.removeItem(at: destination)
			throw ZagDataArchive.Failure.refused("No more profiles can be added to this app.")
		}
		let container = LCContainer(folderName: folderName, name: manifest.profileName + " (restored)", isShared: false)
		model.uiContainers.append(container)
		model.appInfo.containers = model.uiContainers
		container.makeLCContainerInfoPlist(appIdentifier: expected, keychainGroupId: group)
		DataManager.shared.model.appDataFolderNames.append(folderName)
		model.objectWillChange.send()
		return container
	}

	// MARK: Recovery and cleanup

	struct Orphan: Identifiable { let id: String; let size: Int64 }

	/// Removes what an interrupted operation can leave behind: the staging
	/// folder, packages and backups in the Inbox, and old exports. Installed
	/// guests are never touched: an install only replaces them in one swap.
	static func recover() {
		let fm = FileManager.default
		try? fm.removeItem(at: LCPath.docPath.appendingPathComponent(ZagGuestInstaller.stagingName))
		let inbox = LCPath.docPath.appendingPathComponent("Inbox")
		for item in (try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? []
		where [ZagGuestInstaller.fileExtension, "zagtransfer"].contains(item.pathExtension.lowercased()) {
			try? fm.removeItem(at: item)
		}
		try? fm.removeItem(at: exportFolder)
		purgeSigningMaterial()
	}

	/// The host holds no signing material. Removes any that an older host
	/// version or LiveContainer code path could have stored.
	static func purgeSigningMaterial() {
		let keys = ["LCCertificateData", "LCCertificatePassword", "LCCertificateUpdateDate"]
		let stores = [UserDefaults.standard, UserDefaults(suiteName: LCSharedUtils.appGroupID())].compactMap { $0 }
		for store in stores {
			for key in keys where store.object(forKey: key) != nil {
				store.removeObject(forKey: key)
				NSLog("ZAG-CONTAINERS removed %@ from the host", key)
			}
		}
	}

	/// Data folders that no installed guest uses and no removed guest kept.
	static func orphans() -> [Orphan] {
		var used = installer.retainedFolders()
		for model in DataManager.shared.model.apps + DataManager.shared.model.hiddenApps {
			for container in model.uiContainers { used.insert(container.folderName) }
		}
		let names = (try? FileManager.default.contentsOfDirectory(atPath: LCPath.dataPath.path)) ?? []
		return names.filter { UUID(uuidString: $0) != nil && !used.contains($0) }
			.map { Orphan(id: $0, size: size(of: LCPath.dataPath.appendingPathComponent($0))) }
	}

	static func deleteOrphan(_ orphan: Orphan) throws {
		guard orphans().contains(where: { $0.id == orphan.id }) else { return }
		try removeDataFolder(orphan.id)
	}

	nonisolated static func size(of url: URL) -> Int64 {
		let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isSymbolicLinkKey]
		guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
		var total: Int64 = 0
		for case let item as URL in walker {
			guard let values = try? item.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else { continue }
			total += Int64(values.totalFileAllocatedSize ?? 0)
		}
		return total
	}
}

/// This host's own identity: non-sensitive, read from its own embedded
/// profile (which every installed app carries in its bundle).
enum ZagHostIdentity {
	static let bundleIdentifier = Bundle.main.bundleIdentifier ?? ""

	private static let profile: [String: Any] = {
		guard let data = try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")),
			  let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
			  let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any]
		else { return [:] }
		return plist
	}()

	static var trustedKeys: [SecKey] {
		(profile["DeveloperCertificates"] as? [Data] ?? []).compactMap { bytes in
			guard let cert = SecCertificateCreateWithData(nil, bytes as CFData) else { return nil }
			return SecCertificateCopyKey(cert)
		}
	}

	static var teamIdentifier: String? { (profile["TeamIdentifier"] as? [String])?.first }
	static var expirationDate: Date? { profile["ExpirationDate"] as? Date }

	/// SHA-1 fingerprints of the certificates the host's profile allows:
	/// code signed by any of them can run in the host.
	static var certificateFingerprints: [String] {
		(profile["DeveloperCertificates"] as? [Data] ?? []).map { ZagDataArchive.hex(Insecure.SHA1.hash(data: $0)) }
	}
}
