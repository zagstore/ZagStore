import Foundation
import Minizip

/// Checks an IPA's ZIP directory before anything is extracted
/// (scripts/test-zag-ipa-archive-safety.sh). The extractor (Zip) writes every
/// entry, symbolic links included, as a regular file under the destination,
/// so this rejects what it cannot extract faithfully and safely.
enum ZagIPAArchiveSafety {
	enum Failure: LocalizedError {
		case invalidArchive
		var errorDescription: String? { "The IPA contains an invalid file list and could not be opened." }
	}

	struct Limits: Sendable {
		var entries = 150_000
		/// Uncompressed size of any one file, as the directory declares it.
		/// The extractor never writes more than the declared size.
		var entryBytes: UInt64 = 8 * 1024 * 1024 * 1024
		var totalBytes: UInt64 = 16 * 1024 * 1024 * 1024
		var linkTargetBytes = 1024
	}

	static func isSafePath(_ name: String) -> Bool {
		let path = name.replacingOccurrences(of: "\\", with: "/")
		guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"), !hasDrivePrefix(path) else { return false }
		let segments = path.split(separator: "/")
		return !segments.isEmpty && !segments.contains { $0 == ".." || $0 == "." }
	}

	/// "C:" and similar, which some extractors treat as absolute.
	private static func hasDrivePrefix(_ path: String) -> Bool {
		let scalars = Array(path.unicodeScalars.prefix(2))
		return scalars.count == 2 && scalars[1] == ":" && (("a"..."z").contains(scalars[0]) || ("A"..."Z").contains(scalars[0]))
	}

	private static func segments(_ path: String) -> [Substring] {
		path.replacingOccurrences(of: "\\", with: "/").split(separator: "/")
	}

	/// A link is safe when its target is relative, stays inside the archive
	/// once resolved from the link's own folder, and is short and printable.
	static func isSafeLink(at path: String, target: String) -> Bool {
		let normalised = target.replacingOccurrences(of: "\\", with: "/")
		guard !normalised.isEmpty, !normalised.hasPrefix("/"), !normalised.contains("\0"),
		      !hasDrivePrefix(normalised) else { return false }
		var resolved = segments(path).dropLast()
		for part in normalised.split(separator: "/") {
			switch part {
			case ".": continue
			case "..":
				guard !resolved.isEmpty else { return false }
				resolved.removeLast()
			default: resolved.append(part)
			}
		}
		return !resolved.isEmpty
	}

	/// Check the same ZIP directory the extractor uses. Only link targets are
	/// read (each at most `linkTargetBytes`); no other file is decompressed.
	/// The caller owns the archive inside a private work directory.
	static func validate(_ archive: URL, limits: Limits = .init()) throws {
		guard let file = archive.path.withCString({ unzOpen64($0) }) else { throw Failure.invalidArchive }
		defer { unzClose(file) }
		var status = unzGoToFirstFile(file)
		var total: UInt64 = 0
		var entries = 0
		var paths: [[Substring]] = []
		var links = Set<[Substring]>()
		while status == UNZ_OK {
			entries += 1
			var info = unz_file_info64()
			guard entries <= limits.entries,
				  unzGetCurrentFileInfo64(file, &info, nil, 0, nil, 0, nil, 0) == UNZ_OK,
				  (1...4096).contains(info.size_filename),
				  info.uncompressed_size <= limits.entryBytes else { throw Failure.invalidArchive }
			let (size, overflow) = total.addingReportingOverflow(info.uncompressed_size)
			guard !overflow, size <= limits.totalBytes else { throw Failure.invalidArchive }
			total = size
			let length = Int(info.size_filename)
			var name = [CChar](repeating: 0, count: length + 1)
			guard unzGetCurrentFileInfo64(file, &info, &name, UInt(name.count), nil, 0, nil, 0) == UNZ_OK,
				  let path = String(bytes: name.prefix(length).map { UInt8(bitPattern: $0) }, encoding: .utf8),
				  isSafePath(path) else { throw Failure.invalidArchive }
			let parts = segments(path)
			if isSymbolicLink(info) {
				guard let target = try linkTarget(file, info: info, limit: limits.linkTargetBytes),
				      isSafeLink(at: path, target: target) else { throw Failure.invalidArchive }
				links.insert(parts)
			}
			paths.append(parts)
			status = unzGoToNextFile(file)
		}
		guard status == UNZ_END_OF_LIST_OF_FILE, entries > 0 else { throw Failure.invalidArchive }
		// Nothing may be placed inside a link, wherever it appears in the list.
		if !links.isEmpty {
			for parts in paths where parts.count > 1 {
				for end in 1..<parts.count where links.contains(Array(parts[..<end])) { throw Failure.invalidArchive }
			}
		}
	}

	/// A Unix (3) or macOS (19) entry whose mode is S_IFLNK.
	private static func isSymbolicLink(_ info: unz_file_info64) -> Bool {
		let host = info.version >> 8
		return (host == 3 || host == 19) && (info.external_fa >> 16) & 0o170000 == 0o120000
	}

	private static func linkTarget(_ file: unzFile, info: unz_file_info64, limit: Int) throws -> String? {
		guard info.uncompressed_size > 0, info.uncompressed_size <= UInt64(limit),
		      unzOpenCurrentFile(file) == UNZ_OK else { return nil }
		var bytes = [UInt8](repeating: 0, count: Int(info.uncompressed_size))
		let read = unzReadCurrentFile(file, &bytes, UInt32(bytes.count))
		// Reading to the end lets close verify the CRC.
		var extra: UInt8 = 0
		let more = unzReadCurrentFile(file, &extra, 1)
		guard unzCloseCurrentFile(file) == UNZ_OK, read == Int32(bytes.count), more == 0 else { return nil }
		return String(bytes: bytes, encoding: .utf8)
	}
}
