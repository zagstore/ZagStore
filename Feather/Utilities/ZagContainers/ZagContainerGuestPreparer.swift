//
//  ZagContainerGuestPreparer.swift
//  Zag Store — Zag Containers
//
//  Turns an imported app into a guest package for the Zag Containers host:
//  validate, remove what a container cannot run, apply LiveContainer's
//  executable patch, sign every Mach-O under the host's identifier, package.
//  Patching and signing are passed in so this runs unchanged in tests.
//

import Foundation

enum ZagContainerGuestPreparer {
	/// Components a container host cannot run. Signature folders and profiles
	/// are dropped too: the guest is re-signed file by file.
	static let unsupported = ["PlugIns", "Extensions", "Watch", "AppClips", "SC_Info", "embedded.mobileprovision"]

	enum Stage: Equatable { case validating, patching, signing, packaging }

	struct Input {
		let bundleIdentifier: String
		let executable: String
		let version: String?
		let build: String?
	}

	/// Validates a copy of the bundle. Throws a user-facing reason when the app
	/// cannot run in a container.
	static func validate(_ app: URL) throws -> Input {
		typealias F = ZagContainerGuestPackage.Failure
		let data: Data
		do { data = try Data(contentsOf: app.appendingPathComponent("Info.plist")) } catch { throw F.unsupported("The app has no Info.plist.") }
		guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
			throw F.unsupported("The app's Info.plist cannot be read.")
		}
		let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.")
		guard let id = info["CFBundleIdentifier"] as? String, !id.isEmpty, id.count <= 255, !id.hasPrefix("."),
			  id.unicodeScalars.allSatisfy(allowed.contains) else { throw F.unsupported("The app's bundle identifier is not valid.") }
		guard let exe = info["CFBundleExecutable"] as? String, ZagContainerGuestPackage.isSafeRelativePath(exe), !exe.contains("/") else {
			throw F.unsupported("The app's executable name is not valid.")
		}
		if let platforms = info["CFBundleSupportedPlatforms"] as? [String], !platforms.contains("iPhoneOS") {
			throw F.unsupported("This is not an iPhone or iPad app.")
		}
		let exeURL = app.appendingPathComponent(exe)
		guard (try? exeURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, machOKind(exeURL) != nil else {
			throw F.unsupported("The app's executable is missing or not a 64-bit iOS binary.")
		}
		if let walker = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [.isSymbolicLinkKey]) {
			for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
				throw F.unsupported("The app contains a symbolic link (\(url.lastPathComponent)), which containers do not support.")
			}
		}
		return Input(bundleIdentifier: id, executable: exe, version: info["CFBundleShortVersionString"] as? String,
					 build: info["CFBundleVersion"] as? String)
	}

	/// Prepares `source` (an imported, unsigned app bundle, left untouched) in
	/// `work` and returns the package. `patch` converts the executable and
	/// reports a segment count mismatch; `sign` signs the given Mach-O files
	/// and returns the signing team.
	static func prepare(source: URL, hostIdentifier: String, work: URL,
						stage: (Stage) -> Void = { _ in },
						patch: (URL, String) throws -> Bool,
						seal: (Data) throws -> Data, sign: ([URL]) throws -> String) throws -> (package: URL, manifest: ZagContainerGuestPackage.Manifest) {
		let fm = FileManager.default
		try fm.createDirectory(at: work, withIntermediateDirectories: true)
		let app = work.appendingPathComponent("Guest.app")
		try fm.copyItem(at: source, to: app)
		defer { try? fm.removeItem(at: app) }

		stage(.validating)
		let input = try validate(app)
		for name in unsupported where fm.fileExists(atPath: app.appendingPathComponent(name).path) {
			try fm.removeItem(at: app.appendingPathComponent(name))
		}
		for url in allFiles(in: app, directories: true) where url.lastPathComponent == "_CodeSignature" {
			try? fm.removeItem(at: url)
		}

		stage(.patching)
		let mismatch = try patch(app, input.executable)

		stage(.signing)
		let machOs = allFiles(in: app, directories: false).filter { machOKind($0) != nil }
		let team = try sign(machOs.sorted { $0.pathComponents.count > $1.pathComponents.count })

		stage(.packaging)
		let package = work.appendingPathComponent(input.bundleIdentifier + "." + ZagContainerGuestPackage.fileExtension)
		let manifest = try ZagContainerGuestPackage.write(app: app, bundleIdentifier: input.bundleIdentifier, executable: input.executable,
														   version: input.version, build: input.build, teamIdentifier: team,
														   hostIdentifier: hostIdentifier, segCountMismatch: mismatch, to: package, seal: seal)
		return (package, manifest)
	}

	static func allFiles(in root: URL, directories: Bool) -> [URL] {
		guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey]) else { return [] }
		return walker.compactMap { $0 as? URL }.filter {
			let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
			return directories ? values?.isDirectory == true : values?.isRegularFile == true
		}
	}

	/// "thin64" or "fat" for 64-bit Mach-O and universal files, otherwise nil.
	static func machOKind(_ url: URL) -> String? {
		guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
		defer { try? handle.close() }
		guard let magic = try? handle.read(upToCount: 4), magic.count == 4 else { return nil }
		switch [UInt8](magic) {
		case [0xcf, 0xfa, 0xed, 0xfe]: return "thin64"
		case [0xca, 0xfe, 0xba, 0xbe]: return "fat"
		default: return nil
		}
	}
}
