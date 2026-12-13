import Foundation

/// One update operation per installation. Every entry point (the avatar
/// popup, the Apps page, Update All, Sources, context menus, Home Screen quick
/// actions and Shortcuts) reaches ZagUpdateTransactionManager.prepare; this is
/// its check that no other update record (a source can list the same app
/// twice) is already updating the same installed bundle identifier.
enum ZagUpdateOperationGuard {
	/// The ID of another active update for `bundleID`, if any. `active` holds
	/// each running update's installed bundle identifier.
	static func conflictingUpdateID(for updateID: String, bundleID: String?, active: [String: String]) -> String? {
		guard let bundleID else { return nil }
		return active.first { $0.key != updateID && $0.value == bundleID }?.key
	}
}


/// Certificate ownership selection for repository updates. Never infer a new
/// owner from a global preference when there is conflicting local evidence.
enum ZagRepositoryUpdateCertificatePolicy {
    struct Record: Equatable {
        let version: String?
        let build: String?
        let certificateID: String?
        let staged: Bool
    }
    enum Decision: Equatable {
        case recorded(String)
        case confirmSelected
        case unavailable
    }
    static func resolve(records: [Record], version: String, build: String?,
                        selected: String?, interactive: Bool, nativeEvidence: Bool) -> Decision {
        guard !nativeEvidence else { return .unavailable }
        let committed = records.filter { !$0.staged }
        let exact = committed.filter { row in
            row.version == version && (build == nil || row.build == build)
        }
        let identities = Set(exact.compactMap(\.certificateID))
        if identities.count == 1, let id = identities.first,
           exact.allSatisfy({ $0.certificateID == id }) { return .recorded(id) }
        guard identities.count <= 1, interactive, let selected else { return .unavailable }
        // A different recorded certificate may belong to the installation.
        // Recovery must never override that evidence with a default.
        let known = Set(committed.compactMap(\.certificateID))
        guard known.isEmpty || known == [selected] else { return .unavailable }
        return .confirmSelected
    }
}
