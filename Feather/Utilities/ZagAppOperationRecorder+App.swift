import Foundation
import CoreData
import AltSourceKit

// App-side conveniences for recording App Activity outcomes from the
// existing coordinators. Each call records an outcome that has already
// happened; none of them start or change an operation.

extension ZagAppOperationRecorder {
	static var iconsDirectory: URL {
		(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
			?? FileManager.default.temporaryDirectory).appendingPathComponent("ZagActivityIcons", isDirectory: true)
	}

	/// The icon SigningHandler kept for a signed copy, if it exists.
	static func signedIcon(_ signedUUID: String?) -> String? {
		guard let signedUUID, UUID(uuidString: signedUUID) != nil else { return nil }
		let name = signedUUID + ".png"
		return FileManager.default.fileExists(atPath: iconsDirectory.appendingPathComponent(name).path) ? name : nil
	}

	/// Keeps a copy of an app's icon with history, so a row keeps its
	/// artwork after the app is removed. Returns the copy's file name.
	static func snapshotIcon(at url: URL?, named name: String) -> String? {
		guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
		let destination = iconsDirectory.appendingPathComponent(name)
		do {
			try FileManager.default.createDirectory(at: iconsDirectory, withIntermediateDirectories: true)
			if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
			try FileManager.default.copyItem(at: url, to: destination)
			return name
		} catch {
			return nil
		}
	}

	/// A repository as it is now, captured for history.
	static func source(_ repository: ASRepository?, url: URL? = nil) -> ZagAppOperationSource? {
		guard let repository else { return nil }
		return ZagAppOperationSource(
			name: repository.name ?? url?.host ?? String(localized: "Repository"),
			identity: repository.id ?? url?.absoluteString ?? repository.website?.absoluteString,
			iconURL: repository.currentIconURL?.absoluteString)
	}

	/// Masked Apple Account labels by account ID, read from the account
	/// registry without touching the Keychain. Only already-masked text.
	static func maskedAppleAccounts() -> [UUID: String] {
		let key = ZagAppleAccountsFeature.configuration().namespace + ".registry.v2"
		guard let data = UserDefaults.standard.data(forKey: key),
			  let registry = try? JSONDecoder().decode(ZagAccountRegistry.self, from: data) else { return [:] }
		return Dictionary(registry.accounts.map { ($0.id, $0.maskedAppleID) }, uniquingKeysWith: { first, _ in first })
	}

	static func maskedAppleAccount(_ id: UUID?) -> String? {
		id.flatMap { maskedAppleAccounts()[$0] }
	}

	/// Records an outcome for a stored app (Imported or Signed record).
	static func recordApp(
		_ kind: ZagAppOperationKind,
		_ app: AppInfoPresentable,
		keys: [String] = [],
		source: ZagAppOperationSource? = nil,
		method: ZagAppOperationEvent.Method? = nil,
		failure: Error? = nil,
		phase: String? = nil
	) {
		var allKeys = keys
		if let uuid = app.uuid { allKeys.append((app.isSigned ? "signed:" : "imported:") + uuid) }
		record(ZagAppOperationEvent(
			kind: kind, keys: allKeys, name: app.name, bundleIdentifier: app.identifier, version: app.version,
			source: source, artwork: app.isSigned ? signedIcon(app.uuid) : nil, method: method,
			detail: failure.map(failureText), phase: phase))
	}

	/// Records an IPA import once it is in the library. The self-update
	/// import is never recorded: its outcome is the verified Updated event.
	/// Called on the main queue, where the view context lives.
	static func recordImport(uuid: String?, source: ZagAppOperationSource? = nil) {
		guard let uuid else { return }
		let request = Imported.fetchRequest()
		request.predicate = NSPredicate(format: "uuid == %@", uuid)
		request.fetchLimit = 1
		guard let imported = (try? Storage.shared.context.fetch(request))?.first else { return }
		recordApp(.imported, imported, source: source)
	}

	static func failureText(_ error: Error) -> String {
		let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
		return text.isEmpty ? String(localized: "The operation didn't finish.") : text
	}

	/// Cancellation is a choice, not a failure.
	static func isCancellation(_ error: Error) -> Bool {
		if error is CancellationError { return true }
		if (error as? URLError)?.code == .cancelled { return true }
		return String(describing: type(of: error)) == "ZagInstallCancelled"
	}
}
