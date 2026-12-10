import Combine
import CoreData
import Foundation
import UIKit

/// Display values for Apps rows, read off the main thread: the free Apple ID
/// inventory entry, the renewed-profile expiry and the native icon file of
/// every signed app. Rows previously read and decoded these files in their
/// bodies, several times per row, which froze the first visit to Apps.
/// Actions still read the authoritative files when tapped.
@MainActor
final class ZagLibraryPresentation: ObservableObject {
	static let shared = ZagLibraryPresentation()

	struct Row: Sendable {
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		var native: ZagNativeAppInventory.Entry?
		#endif
		var receiptExpiry: Date?
		var nativeIcon: URL?
	}

	/// Nil until the first load finishes; rows then show a placeholder action.
	/// A reload keeps the last snapshot until the new one is ready.
	@Published private(set) var rows: [String: Row]?

	var isLoaded: Bool { rows != nil }
	private var observations = Set<AnyCancellable>()
	private var worker: Task<Void, Never>?
	private var revision = 0

	private init() {}

	/// The row for a stored signed app, or nil before the first load and for
	/// apps this store does not cover. Callers never read the files instead.
	func row(for app: AppInfoPresentable) -> Row? {
		guard let rows, app is Signed, let uuid = app.uuid else { return nil }
		return rows[uuid] ?? Row()
	}

	/// Starts loading in the background; safe to call repeatedly.
	func start() {
		guard observations.isEmpty else { return }
		#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
		ZagNativeAppInventory.changes.sink { [weak self] _ in self?.invalidate() }
			.store(in: &observations)
		#endif
		NotificationCenter.default.publisher(for: ZagRepositoryRowInventory.certificateReceiptChanged)
			.receive(on: DispatchQueue.main)
			.sink { [weak self] _ in self?.invalidate() }.store(in: &observations)
		NotificationCenter.default.publisher(for: .NSManagedObjectContextObjectsDidChange, object: Storage.shared.context)
			.sink { [weak self] notification in
				let keys = [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey,
							NSRefreshedObjectsKey, NSInvalidatedObjectsKey]
				if notification.userInfo?[NSInvalidatedAllObjectsKey] != nil ||
				   keys.contains(where: { key in
					   (notification.userInfo?[key] as? Set<NSManagedObject>)?.contains { $0 is Signed } == true
				   }) {
					self?.invalidate()
				}
			}.store(in: &observations)
		NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
			.receive(on: DispatchQueue.main)
			.sink { [weak self] _ in self?.invalidate() }.store(in: &observations)
		invalidate()
	}

	private func invalidate() {
		revision += 1
		guard worker == nil else { return }
		worker = Task { [weak self] in await self?.refresh() }
	}

	private func refresh() async {
		defer { worker = nil }
		while !Task.isCancelled {
			// Collapse notifications from the same operation.
			try? await Task.sleep(nanoseconds: 30_000_000)
			let generation = revision
			let request = Signed.fetchRequest()
			// Rows read each app's certificate; fetched here in one batch so
			// that never faults a database read while rendering.
			request.relationshipKeyPathsForPrefetching = ["certificate"]
			guard let signed = try? Storage.shared.context.fetch(request) else { return }
			let ids = signed.compactMap(\.uuid).filter { UUID(uuidString: $0) != nil }
			let value = await Task.detached(priority: .utility) { Self.load(ids) }.value
			guard generation == revision else { continue }
			rows = value
			return
		}
	}

	nonisolated private static func load(_ ids: [String]) -> [String: Row] {
		var rows: [String: Row] = [:]
		for id in ids {
			guard !Task.isCancelled else { break }
			var row = Row()
			#if canImport(ZagAppleAuth) && ZAG_ZSIGN_STRICT
			row.native = ZagNativeAppInventory.readEntry(id)
			let icon = ZagNativeAppInventory.iconFile(id)
			row.nativeIcon = FileManager.default.fileExists(atPath: icon.path) ? icon : nil
			#endif
			let receipt = ZagCertificateProfileReceipt.location(in: FileManager.default.signed(id))
			if let data = try? Data(contentsOf: receipt) {
				row.receiptExpiry = (try? JSONDecoder().decode(ZagCertificateProfileReceipt.self, from: data))?.effectiveExpiration
			}
			rows[id] = row
		}
		return rows
	}
}
