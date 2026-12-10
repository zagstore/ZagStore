import Foundation

/// Which stored signed records the Apps page lists as Installed.
///
/// A bundle identifier is one installation slot on a device, so several stored
/// records under one identifier cannot all be installed. Before Beta 9, an
/// update with Install After Signing off left its signed copy uninstalled
/// under the installed app's identifier, and the Apps page listed it as a
/// second installed app. Of such a group only the record matching the version
/// the device reports is Installed; when several match, the newest. The rest
/// stay listed as signed copies. Nothing is deleted, uninstalled or re-signed,
/// and a group with no device report, or no matching record, is left as it is:
/// only a group the device's own version identifies is consolidated.
/// Independently signed variants have their own identifiers and are unaffected.
enum ZagInstalledRecordReconciliation {
	struct Record: Equatable {
		let uuid: String
		let identifier: String
		let version: String?
		let date: Date?
	}

	/// The UUIDs of `records` that remain Installed.
	static func installedUUIDs(_ records: [Record], deviceVersion: (String) -> String?) -> Set<String> {
		var kept = Set<String>()
		for (identifier, group) in Dictionary(grouping: records, by: \.identifier) {
			guard group.count > 1, let installed = deviceVersion(identifier) else {
				kept.formUnion(group.map(\.uuid))
				continue
			}
			let matching = group.filter { $0.version == installed }
			guard let newest = matching.max(by: { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }) else {
				kept.formUnion(group.map(\.uuid))
				continue
			}
			kept.insert(newest.uuid)
		}
		return kept
	}
}
