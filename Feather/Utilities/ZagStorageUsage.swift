import Foundation
import Darwin

// Zag Store storage: what the device volume reports and what Zag Store's own
// sandbox and bundle occupy. Foundation and Darwin only, so
// scripts/ZagStorageUsageTests.swift compiles it on the host.
//
// Measurement rules:
// - Sizes are allocated blocks (st_blocks × 512), the disk-usage figure, not
//   logical lengths. APFS clones and compression can still make the physical
//   saving of a deletion smaller than shown, so figures are presented as
//   measured estimates.
// - Each file is attributed to exactly one category (longest matching root).
// - Symbolic links are never followed, the scan never leaves the starting
//   volume, and a file with several hard links is counted once.
// - Files that disappear or cannot be read during the scan are skipped and
//   counted, never treated as errors of the whole scan.
// - Nothing outside Zag Store's own bundle and data container is read.

enum ZagStorageCategory: String, CaseIterable, Codable, Sendable {
	case appBundle
	case importedApps
	case signedApps
	case exportedPackages
	case temporary
	case artworkCaches
	case repositoryCaches
	case otherCaches
	case logs
	case signingAndPairing
	case appData

	var title: String {
		switch self {
		case .appBundle: return "Zag Store App"
		case .importedApps: return "Downloaded Apps"
		case .signedApps: return ZagAppLanguage.localized("Signed Apps")
		case .exportedPackages: return "Exported Packages"
		case .temporary: return "Temporary Files"
		case .artworkCaches: return ZagAppLanguage.localized("Artwork & Image Cache")
		case .repositoryCaches: return ZagAppLanguage.localized("Repository & News Cache")
		case .otherCaches: return ZagAppLanguage.localized("Other Caches")
		case .logs: return "Logs & Diagnostics"
		case .signingAndPairing: return "Certificates & Pairing"
		case .appData: return "Settings & Databases"
		}
	}

	var explanation: String {
		switch self {
		case .appBundle: return ZagAppLanguage.localized("Zag Store itself, as installed by iOS.")
		case .importedApps: return ZagAppLanguage.localized("Apps downloaded or imported into Zag Store, kept so they can be signed again.")
		case .signedApps: return ZagAppLanguage.localized("Signed copies Zag Store keeps for installing and renewing apps. Manage them in Apps.")
		case .exportedPackages: return ZagAppLanguage.localized("IPA files you exported from Zag Store.")
		case .temporary: return ZagAppLanguage.localized("Working files from downloads, extraction and signing.")
		case .artworkCaches: return ZagAppLanguage.localized("App icons, screenshots and artwork. Downloaded again when needed.")
		case .repositoryCaches: return ZagAppLanguage.localized("Saved repository responses and news. Downloaded again when needed.")
		case .otherCaches: return ZagAppLanguage.localized("Other data iOS may also remove when storage is low.")
		case .logs: return ZagAppLanguage.localized("Diagnostic logs kept on this device.")
		case .signingAndPairing: return ZagAppLanguage.localized("Certificates, pairing records and signing state. Required for signing and installing.")
		case .appData: return ZagAppLanguage.localized("Settings, repository lists, activity history and other Zag Store data.")
		}
	}
}

struct ZagStorageAmount: Codable, Equatable, Sendable {
	var bytes: Int64 = 0
	var files: Int = 0
}

struct ZagVolumeCapacity: Codable, Equatable, Sendable {
	let total: Int64
	/// Free space now, excluding purgeable data (`volumeAvailableCapacity`).
	let available: Int64
	/// What iOS would make available for important data, including purgeable
	/// space it can reclaim (`volumeAvailableCapacityForImportantUsage`).
	let availableForImportantUse: Int64?

	var used: Int64 { max(0, total - available) }

	/// Purgeable space iOS reports it could reclaim, if larger than nothing.
	var purgeableEstimate: Int64? {
		guard let important = availableForImportantUse, important > available else { return nil }
		return important - available
	}
}

struct ZagStorageReport: Codable, Equatable, Sendable {
	let measuredAt: Date
	let duration: TimeInterval
	let volume: ZagVolumeCapacity?
	let categories: [ZagStorageCategory: ZagStorageAmount]
	/// Entries skipped because they vanished or could not be read.
	let skippedEntries: Int

	var total: Int64 { categories.values.reduce(0) { $0 + $1.bytes } }
	func amount(_ category: ZagStorageCategory) -> ZagStorageAmount { categories[category] ?? ZagStorageAmount() }

	/// The device bar: Zag Store, the rest of used space, and free space.
	/// Zag Store is capped at the volume's used space so the parts never
	/// exceed the capacity (the bundle can live on another volume).
	func deviceSegments() -> (zagStore: Int64, other: Int64, available: Int64)? {
		guard let volume, volume.total > 0 else { return nil }
		let zag = min(total, volume.used)
		return (zag, volume.used - zag, volume.available)
	}
}

/// Category roots relative to the measured locations.
struct ZagStorageLayout: Sendable {
	struct Rule: Sendable {
		let path: String
		let category: ZagStorageCategory
	}
	let container: URL
	let bundle: URL
	let rules: [Rule]

	static func standard(container: URL, bundle: URL, bundleIdentifier: String?) -> ZagStorageLayout {
		func path(_ relative: String) -> String { container.appendingPathComponent(relative).standardizedFileURL.path }
		var rules: [Rule] = [
			Rule(path: path("Documents/Unsigned"), category: .importedApps),
			Rule(path: path("Documents/Signed"), category: .signedApps),
			Rule(path: path("Documents/Archives"), category: .exportedPackages),
			Rule(path: path("Documents/Certificates"), category: .signingAndPairing),
			Rule(path: path("tmp"), category: .temporary),
			Rule(path: path("Library/Caches"), category: .otherCaches),
			Rule(path: path("Library/Caches/thewonderofyou.Feather.datacache"), category: .artworkCaches),
			Rule(path: path("Library/Caches/ZagFeaturedArtwork"), category: .artworkCaches),
			Rule(path: path("Library/Caches/ZagStore/InstalledAppIcons"), category: .artworkCaches),
			Rule(path: path("Library/Caches/ZagNews"), category: .repositoryCaches),
			Rule(path: path("Library/Application Support/ZagStore/zag-store.log"), category: .logs),
			Rule(path: path("Library/Application Support/ZagStartup"), category: .logs),
			Rule(path: path("Library/Application Support/ZagFirstLaunch"), category: .logs),
			Rule(path: path("Library/Application Support/ZagStore"), category: .signingAndPairing),
		]
		if let bundleIdentifier, !bundleIdentifier.isEmpty {
			// URLCache stores its database here.
			rules.append(Rule(path: path("Library/Caches/\(bundleIdentifier)"), category: .repositoryCaches))
		}
		return ZagStorageLayout(container: container.standardizedFileURL, bundle: bundle.standardizedFileURL,
								rules: rules.sorted { $0.path.count > $1.path.count })
	}

	/// The category of a file inside the container: the longest matching root,
	/// else app data. The bundle is measured separately.
	func category(forPath path: String) -> ZagStorageCategory {
		for rule in rules where path == rule.path || path.hasPrefix(rule.path + "/") {
			return rule.category
		}
		return .appData
	}
}

enum ZagStorageScanner {
	struct Cancelled: Error {}

	/// Measures the container and bundle. Checks `isCancelled` every few
	/// hundred entries and throws `Cancelled` when asked to stop.
	static func measure(layout: ZagStorageLayout, volume: ZagVolumeCapacity?,
						now: () -> Date = Date.init,
						isCancelled: () -> Bool = { Task.isCancelled }) throws -> ZagStorageReport {
		let started = now()
		var totals: [ZagStorageCategory: ZagStorageAmount] = [:]
		var seenLinks = Set<FileIdentity>()
		var skipped = 0
		let containerDevice = try walk(layout.container, isCancelled: isCancelled, skipped: &skipped) { path, info in
			// The bundle can sit inside the container in simulators; never count it twice.
			guard !(path == layout.bundle.path || path.hasPrefix(layout.bundle.path + "/")) else { return }
			add(info, to: layout.category(forPath: path), totals: &totals, seenLinks: &seenLinks)
		}
		_ = containerDevice
		_ = try walk(layout.bundle, isCancelled: isCancelled, skipped: &skipped) { _, info in
			add(info, to: .appBundle, totals: &totals, seenLinks: &seenLinks)
		}
		return ZagStorageReport(measuredAt: now(), duration: now().timeIntervalSince(started), volume: volume,
								categories: totals, skippedEntries: skipped)
	}

	struct FileInfo {
		let allocated: Int64
		let links: UInt16
		let identity: FileIdentity
	}

	struct FileIdentity: Hashable {
		let device: Int32
		let inode: UInt64
	}

	private static func add(_ info: FileInfo, to category: ZagStorageCategory,
							totals: inout [ZagStorageCategory: ZagStorageAmount], seenLinks: inout Set<FileIdentity>) {
		if info.links > 1, !seenLinks.insert(info.identity).inserted { return }
		var amount = totals[category] ?? ZagStorageAmount()
		amount.bytes += info.allocated
		amount.files += 1
		totals[category] = amount
	}

	/// Walks a tree with fts: physical (no symlink following), one volume.
	@discardableResult
	private static func walk(_ root: URL, isCancelled: () -> Bool, skipped: inout Int,
							 visit: (String, FileInfo) -> Void) throws -> Int32? {
		let rootPath = root.path
		var rootStat = stat()
		guard lstat(rootPath, &rootStat) == 0 else { return nil }
		return try rootPath.withCString { pointer -> Int32? in
			var paths: [UnsafeMutablePointer<CChar>?] = [strdup(pointer), nil]
			defer { free(paths[0]) }
			guard let stream = fts_open(&paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return nil }
			defer { fts_close(stream) }
			var count = 0
			while let entry = fts_read(stream) {
				count += 1
				if count % 256 == 0, isCancelled() { throw Cancelled() }
				switch Int32(entry.pointee.fts_info) {
				case FTS_F:
					guard let st = entry.pointee.fts_statp?.pointee, let cPath = entry.pointee.fts_path else { continue }
					visit(String(cString: cPath), FileInfo(allocated: Int64(st.st_blocks) * 512, links: UInt16(truncatingIfNeeded: st.st_nlink),
														  identity: FileIdentity(device: st.st_dev, inode: st.st_ino)))
				case FTS_NS, FTS_ERR, FTS_DNR:
					skipped += 1
				default:
					// Directories, symbolic links (not followed) and specials:
					// directory blocks are negligible and not attributed.
					continue
				}
			}
			return rootStat.st_dev
		}
	}

	/// Reads capacities for the volume holding `url`. Returns nil when iOS
	/// does not report them.
	static func volumeCapacity(at url: URL) -> ZagVolumeCapacity? {
		guard let values = try? url.resourceValues(forKeys: [
			.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey
		]), let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity, total > 0 else {
			return nil
		}
		#if os(iOS) || os(macOS)
		let important = values.volumeAvailableCapacityForImportantUsage
		#else
		let important: Int64? = nil
		#endif
		return ZagVolumeCapacity(total: Int64(total), available: Int64(available), availableForImportantUse: important)
	}
}

// MARK: - Cleanup policy

/// What may be cleared, and how. Valuable or required data is never offered.
enum ZagStorageCleanupPolicy {
	enum Treatment: Equatable, Sendable {
		/// Disposable; a light confirmation is enough.
		case disposable
		/// Valuable to the user; confirm with the amount first.
		case confirm
		/// Required; shown, never cleared here.
		case protected(reason: String)
		/// Managed elsewhere (Apps page).
		case managedElsewhere(String)
	}

	static func treatment(of category: ZagStorageCategory) -> Treatment {
		switch category {
		case .artworkCaches, .repositoryCaches: return .disposable
		case .temporary: return .disposable
		case .logs: return .disposable
		case .importedApps, .exportedPackages: return .confirm
		case .signedApps: return .managedElsewhere("Signed copies are needed to install and renew apps. Remove individual apps in Apps.")
		case .signingAndPairing: return .protected(reason: "Required for signing and installing.")
		case .appData: return .protected(reason: "Settings, repositories and history.")
		case .otherCaches: return .protected(reason: "In use by Zag Store; iOS clears it automatically when storage is low.")
		case .appBundle: return .protected(reason: "Managed by iOS.")
		}
	}

	/// Temporary files untouched for this long are considered abandoned.
	static let abandonedAge: TimeInterval = 6 * 3600

	/// Top-level temporary entries that are safe to delete: older than
	/// `abandonedAge`, and none while any operation is running.
	static func abandonedTemporaryEntries(in directory: URL, now: Date, operationsActive: Bool,
										  fileManager: FileManager = .default) -> [URL] {
		guard !operationsActive,
			  let entries = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey]) else {
			return []
		}
		return entries.filter { url in
			guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey]) else { return false }
			guard let modified = values.contentModificationDate else { return false }
			return now.timeIntervalSince(modified) >= abandonedAge && newestModification(url, fileManager: fileManager).map { now.timeIntervalSince($0) >= abandonedAge } ?? true
		}
	}

	/// The newest modification time inside a directory (without following
	/// links), so a folder with fresh contents is never treated as abandoned.
	static func newestModification(_ url: URL, fileManager: FileManager) -> Date? {
		var newest = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
		guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: [], errorHandler: { _, _ in true }) else {
			return newest
		}
		var checked = 0
		for case let item as URL in enumerator {
			checked += 1
			if checked > 20_000 { return Date() }
			if let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
			   date > (newest ?? .distantPast) {
				newest = date
			}
		}
		return newest
	}

	/// Cache folders that only hold rebuildable downloads.
	static func disposableCacheFolders(container: URL) -> [URL] {
		["Library/Caches/ZagNews", "Library/Caches/ZagFeaturedArtwork", "Library/Caches/ZagStore/InstalledAppIcons"]
			.map { container.appendingPathComponent($0, isDirectory: true) }
	}
}
