//
//  ZagContainerGuestPackage.swift
//  Zag Store — Zag Containers
//
//  A prepared guest as one file, handed to the Zag Containers host. It holds
//  only the patched, signed app bundle and non-sensitive metadata: never a
//  certificate, key, profile, password or session.
//
//  Layout:  "ZAGGUEST" | version (1 byte) | zero | signature length (UInt16 LE) | manifest length
//           (UInt32 LE) | manifest JSON | signature | file contents, in manifest order.
//  The host refuses anything that does not match the manifest exactly
//  (ZagGuestInstaller.swift in the host patch), so a truncated or altered
//  transfer cannot install.
//

import CryptoKit
import Foundation

enum ZagContainerGuestPackage {
	static let magic = Data("ZAGGUEST".utf8)
	static let version: UInt8 = 2
	static let fileExtension = "zagguest"
	static let maximumManifestBytes = 8 << 20

	struct Manifest: Codable, Equatable {
		struct File: Codable, Equatable {
			let path: String
			let size: UInt64
			let sha256: String
			let executable: Bool
		}
		var format = 2
		let bundleIdentifier: String
		let bundleName: String
		let executable: String
		let version: String?
		let build: String?
		let teamIdentifier: String
		let hostIdentifier: String
		let segCountMismatch: Bool
		/// Shown by the host when the user confirms the install.
		var displayName: String? = nil
		let directories: [String]
		let files: [File]
	}

	enum Failure: LocalizedError {
		case unsupported(String)
		var errorDescription: String? {
			switch self { case .unsupported(let reason): return reason }
		}
	}

	/// Writes `app` (already patched and signed) as a package at `output`.
	static func write(app: URL, bundleIdentifier: String, executable: String, version: String?, build: String?,
					  teamIdentifier: String, hostIdentifier: String, segCountMismatch: Bool, to output: URL, seal: (Data) throws -> Data) throws -> Manifest {
		let fm = FileManager.default
		let root = app.standardizedFileURL.resolvingSymlinksInPath()
		guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]) else {
			throw Failure.unsupported("The app could not be read.")
		}
		var directories: [String] = []
		var files: [(url: URL, entry: Manifest.File)] = []
		for case let url as URL in walker {
			let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
			let path = String(url.standardizedFileURL.resolvingSymlinksInPath().path.dropFirst(root.path.count + 1))
			guard isSafeRelativePath(path) else { throw Failure.unsupported("Unsupported file name: \(path)") }
			if values.isSymbolicLink == true { throw Failure.unsupported("Symbolic links are not supported: \(path)") }
			if values.isDirectory == true { directories.append(path); continue }
			guard values.isRegularFile == true else { throw Failure.unsupported("Unsupported file: \(path)") }
			let attributes = try fm.attributesOfItem(atPath: url.path)
			let permissions = (attributes[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
			let (size, digest) = try hash(url)
			files.append((url, .init(path: path, size: size, sha256: digest, executable: permissions & 0o111 != 0)))
		}
		guard files.contains(where: { $0.entry.path == executable }) else { throw Failure.unsupported("The app's executable is missing.") }
		let info = (try? Data(contentsOf: app.appendingPathComponent("Info.plist")))
			.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
		let displayName = (info?["CFBundleDisplayName"] as? String ?? info?["CFBundleName"] as? String).map { String($0.prefix(80)) }
		let manifest = Manifest(bundleIdentifier: bundleIdentifier, bundleName: bundleIdentifier + ".app", executable: executable,
								version: version, build: build, teamIdentifier: teamIdentifier, hostIdentifier: hostIdentifier,
								segCountMismatch: segCountMismatch, displayName: displayName, directories: directories.sorted(), files: files.map(\.entry))
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.sortedKeys]
		let json = try encoder.encode(manifest)
		guard json.count <= maximumManifestBytes else { throw Failure.unsupported("The app has too many files.") }

		guard fm.createFile(atPath: output.path, contents: nil) else { throw Failure.unsupported("The package could not be created.") }
		let out = try FileHandle(forWritingTo: output)
		defer { try? out.close() }
		let signature = try seal(ZagGuestSeal.message(json))
		guard (1...1024).contains(signature.count) else { throw Failure.unsupported("Invalid guest signature.") }
		var header = magic
		header.append(contentsOf: [Self.version, 0])
		withUnsafeBytes(of: UInt16(signature.count).littleEndian) { header.append(contentsOf: $0) }
		withUnsafeBytes(of: UInt32(json.count).littleEndian) { header.append(contentsOf: $0) }
		try out.write(contentsOf: header + json + signature)
		for file in files {
			let input = try FileHandle(forReadingFrom: file.url)
			defer { try? input.close() }
			var written: UInt64 = 0
			while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
				try out.write(contentsOf: chunk)
				written += UInt64(chunk.count)
			}
			guard written == file.entry.size else { throw Failure.unsupported("\(file.entry.path) changed while packaging.") }
		}
		return manifest
	}

	static func hash(_ url: URL) throws -> (UInt64, String) {
		let input = try FileHandle(forReadingFrom: url)
		defer { try? input.close() }
		var hasher = SHA256()
		var size: UInt64 = 0
		while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
			hasher.update(data: chunk)
			size += UInt64(chunk.count)
		}
		return (size, hasher.finalize().map { String(format: "%02x", $0) }.joined())
	}

	/// A relative path of ordinary components: no "..", ".", empty parts,
	/// leading "/", backslash, control characters or NUL.
	static func isSafeRelativePath(_ path: String) -> Bool {
		guard !path.isEmpty, path.utf8.count <= 1024, !path.hasPrefix("/"), !path.contains("\\") else { return false }
		guard !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return false }
		return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { $0 != "" && $0 != "." && $0 != ".." }
	}
}
