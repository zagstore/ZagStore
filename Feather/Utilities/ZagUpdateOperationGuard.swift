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
